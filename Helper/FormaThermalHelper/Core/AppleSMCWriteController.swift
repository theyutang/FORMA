import Darwin
import Dispatch
import FormaCore
import FormaThermal
import Foundation
import IOKit
import os

public enum SMCWriteSelector {
    public static let handleYPCEvent: UInt32 = 2
    public static let readKey: UInt8 = 5
    public static let writeKey: UInt8 = 6
    public static let getKeyFromIndex: UInt8 = 8
    public static let getKeyInfo: UInt8 = 9
    public static let writableAttributeBit: UInt8 = 0x40

    /// Strictly whitelists ONLY fan mode (`F{0-7}Md`), fan target (`F{0-7}Tg`), and legacy M1 `Ftst` auto-restore.
    /// Arbitrary SMC key writes are unconditionally blocked at the driver boundary.
    public static func isAllowedWriteKeyName(_ keyName: String) -> Bool {
        let utf8 = Array(keyName.utf8)
        guard utf8.count == 4 else {
            return false
        }
        if keyName == "Ftst" {
            return true
        }
        guard utf8[0] == 0x46 else { // 'F'
            return false
        }
        let fanDigit = utf8[1]
        guard fanDigit >= 0x30 && fanDigit <= 0x37 else {
            return false
        }
        return (utf8[2] == 0x4D && utf8[3] == 0x64) // "Md"
            || (utf8[2] == 0x54 && utf8[3] == 0x67) // "Tg"
    }

    public static func isAllowedSubcommand(_ selector: UInt8, keyCode: UInt32) -> Bool {
        if selector == readKey || selector == getKeyFromIndex || selector == getKeyInfo {
            return true
        }
        if selector == writeKey {
            let keyName = SMCDataDecoder.fourCCString(keyCode)
            return isAllowedWriteKeyName(keyName)
        }
        return false
    }
}

public struct SMCWriteDriver: Sendable {
    public var openConnection: @Sendable () -> (IOReturn, io_connect_t)
    public var closeConnection: @Sendable (io_connect_t) -> IOReturn
    public var callStruct: @Sendable (io_connect_t, SMCParamStruct) -> (IOReturn, SMCParamStruct)

    public init(
        openConnection: @escaping @Sendable () -> (IOReturn, io_connect_t),
        closeConnection: @escaping @Sendable (io_connect_t) -> IOReturn,
        callStruct: @escaping @Sendable (io_connect_t, SMCParamStruct) -> (IOReturn, SMCParamStruct)
    ) {
        self.openConnection = openConnection
        self.closeConnection = closeConnection
        self.callStruct = callStruct
    }

    public static let live = SMCWriteDriver(
        openConnection: {
            for serviceClass in ["AppleSMC", "AppleSMCKeysEndpoint"] {
                guard let matching = IOServiceMatching(serviceClass) else { continue }
                let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
                guard service != IO_OBJECT_NULL else { continue }
                defer { IOObjectRelease(service) }

                var conn: io_connect_t = 0
                let kr = IOServiceOpen(service, mach_task_self_, 0, &conn)
                if kr == KERN_SUCCESS && conn != 0 {
                    return (KERN_SUCCESS, conn)
                }
            }
            return (kIOReturnNotFound, 0)
        },
        closeConnection: { conn in
            guard conn != 0 else { return KERN_SUCCESS }
            return IOServiceClose(conn)
        },
        callStruct: { conn, request in
            guard conn != 0 else {
                return (kIOReturnNotOpen, SMCParamStruct())
            }
            guard SMCWriteSelector.isAllowedSubcommand(request.data8, keyCode: request.key) else {
                return (kIOReturnNotPermitted, SMCParamStruct())
            }

            var input = request
            var output = SMCParamStruct()
            var outputSize = MemoryLayout<SMCParamStruct>.size
            let kr = IOConnectCallStructMethod(
                conn,
                SMCWriteSelector.handleYPCEvent,
                &input,
                MemoryLayout<SMCParamStruct>.size,
                &output,
                &outputSize
            )
            return (kr, output)
        }
    )
}

public protocol FanHardwareControlling: Sendable {
    func readFanCount() throws -> Int
    func setFanTargetRPM(fanIndex: Int, requestedRPM: Int) throws -> ClampedFanTarget
    func setFanTargetRPM(
        fanIndex: Int,
        requestedRPM: Int,
        shouldContinue: @escaping @Sendable () -> Bool
    ) throws -> ClampedFanTarget
    func restoreSystemAutoControl() throws
    func samplePeakDieTemperatureCelsius() throws -> Double
    func close()
}

public extension FanHardwareControlling {
    func setFanTargetRPM(
        fanIndex: Int,
        requestedRPM: Int,
        shouldContinue: @escaping @Sendable () -> Bool
    ) throws -> ClampedFanTarget {
        try setFanTargetRPM(fanIndex: fanIndex, requestedRPM: requestedRPM)
    }
}

private struct HelperKeyMetadata: Sendable {
    let keyCode: UInt32
    let name: String
    let dataType: String
    let dataSize: UInt32
    let dataAttributes: UInt8

    var isWritable: Bool {
        (dataAttributes & SMCWriteSelector.writableAttributeBit) != 0
    }
}

private final class HelperSMCQueueState: @unchecked Sendable {
    var connection: io_connect_t = 0
    var cachedMetadata: [UInt32: HelperKeyMetadata] = [:]
    /// Negative metadata cache for keys confirmed absent (`result != 0`) on current hardware (e.g. `Ftst`, `TC0P` on M4).
    var confirmedAbsentKeyCodes: Set<UInt32> = []
}

public final class AppleSMCWriteController: FanHardwareControlling, Sendable {
    private static let logger = Logger(subsystem: "com.forma.thermal-helper", category: "SMCWrite")
    private static let queueKey = DispatchSpecificKey<UInt8>()
    private static let queueMarker: UInt8 = 1

    /// Fast representative Apple Silicon / M4 die sensor probe list for low-overhead Watchdog safety checks.
    private static let watchdogProbeSensorKeys: [String] = [
        "TCMz", "TCMb", "Tp01", "Tp05", "Tp09", "Te05", "Tg0D", "TPDX", "TC0P", "TC0D"
    ]

    private let driver: SMCWriteDriver
    private let ioQueue: DispatchQueue
    private let readBackPollIntervalSeconds: TimeInterval
    private let maxReadBackAttempts: Int
    private let restoreEpochLock = OSAllocatedUnfairLock<UInt64>(initialState: 0)
    private let state = HelperSMCQueueState()

    public convenience init(driver: SMCWriteDriver = .live) {
        self.init(
            driver: driver,
            readBackPollIntervalSeconds: 0.05,
            maxReadBackAttempts: 28 // 0ms + 27 * 50ms = 1.35s asynchronous M4 firmware apply settle window
        )
    }

    public init(
        driver: SMCWriteDriver,
        readBackPollIntervalSeconds: TimeInterval,
        maxReadBackAttempts: Int
    ) {
        self.driver = driver
        self.readBackPollIntervalSeconds = max(readBackPollIntervalSeconds, 0.005)
        self.maxReadBackAttempts = max(maxReadBackAttempts, 1)
        let queue = DispatchQueue(label: "com.forma.thermal-helper.smc-write", qos: .userInitiated)
        queue.setSpecific(key: Self.queueKey, value: Self.queueMarker)
        self.ioQueue = queue
    }

    deinit {
        close()
    }

    public func close() {
        performSync {
            self.closeOnQueue()
        }
    }

    public func readFanCount() throws -> Int {
        try performSync {
            try self.ensureConnectedOnQueue()
            return try self.readFanCountOnQueue()
        }
    }

    public func setFanTargetRPM(fanIndex: Int, requestedRPM: Int) throws -> ClampedFanTarget {
        try setFanTargetRPM(fanIndex: fanIndex, requestedRPM: requestedRPM, shouldContinue: { true })
    }

    public func setFanTargetRPM(
        fanIndex: Int,
        requestedRPM: Int,
        shouldContinue: @escaping @Sendable () -> Bool
    ) throws -> ClampedFanTarget {
        guard fanIndex >= 0 && fanIndex <= 7 else {
            throw FormaError.invalidParameter("风扇索引 #\(fanIndex) 超出合法范围")
        }

        let expectedEpoch = restoreEpochLock.withLock { $0 }
        let isStillAllowed: @Sendable () -> Bool = { [restoreEpochLock] in
            restoreEpochLock.withLock { $0 == expectedEpoch } && shouldContinue()
        }

        struct PreparedTargetWrite: Sendable {
            let clamped: ClampedFanTarget
            let minRPM: Int
            let maxRPM: Int
            let modeKey: String
            let targetKey: String
            let modeMeta: HelperKeyMetadata
            let targetMeta: HelperKeyMetadata
            let targetBytes: [UInt8]
        }

        var modeWriteCommitted = false
        var prepared: PreparedTargetWrite?

        do {
            let writeSetup = try performSync { () -> PreparedTargetWrite in
                guard isStillAllowed() else {
                    throw Self.makeWriteAbortedError()
                }

                try self.ensureConnectedOnQueue()
                let fanCount = try self.readFanCountOnQueue()
                guard fanCount > 0 else {
                    throw FormaError.capabilityUnsupported("当前机型为无风扇被动散热架构，不支持风扇调速")
                }
                guard fanIndex < fanCount else {
                    throw FormaError.invalidParameter("风扇索引 #\(fanIndex) 超出本机风扇总数 (\(fanCount))")
                }

                let prefix = "F\(fanIndex)"

                // Always read live hardware F{i}Mn & F{i}Mx directly from AppleSMC; never trust caller bounds!
                guard let minDouble = try self.readDoubleOnQueue(name: "\(prefix)Mn"),
                      let maxDouble = try self.readDoubleOnQueue(name: "\(prefix)Mx"),
                      let minRPM = SMCDataDecoder.safeIntInRange(minDouble, range: 1...100_000),
                      let maxRPM = SMCDataDecoder.safeIntInRange(maxDouble, range: minRPM...100_000)
                else {
                    throw FormaError.hardwareIOFailed(
                        component: "AppleSMC",
                        code: -10,
                        message: "无法读取风扇 #\(fanIndex) 的真实安全转速上下限 (\(prefix)Mn/\(prefix)Mx)"
                    )
                }

                // Secondary hard clamp inside privileged Helper: strictly enforces [max(500, F{i}Mn), F{i}Mx], never 0 RPM!
                let clamped = try ThermalSafetyClamper.clamp(
                    requestedRPM: requestedRPM,
                    minimumSafeRPM: minRPM,
                    maximumSafeRPM: maxRPM
                )

                let modeKey = "\(prefix)Md"
                let targetKey = "\(prefix)Tg"

                guard let modeMeta = try self.resolveMetadataOnQueue(name: modeKey), modeMeta.isWritable,
                      let targetMeta = try self.resolveMetadataOnQueue(name: targetKey), targetMeta.isWritable
                else {
                    throw FormaError.capabilityUnsupported("硬件 SMC 键 \(modeKey) 或 \(targetKey) 不支持写入")
                }

                guard let manualModeBytes = SMCDataDecoder.encodeWriteBytes(
                    value: 1.0,
                    dataType: modeMeta.dataType,
                    dataSize: modeMeta.dataSize
                ),
                let targetBytes = SMCDataDecoder.encodeWriteBytes(
                    value: Double(clamped.effectiveRPM),
                    dataType: targetMeta.dataType,
                    dataSize: targetMeta.dataSize
                ) else {
                    throw FormaError.invalidParameter("无法按硬件格式编码风扇 #\(fanIndex) 目标转速")
                }

                let setup = PreparedTargetWrite(
                    clamped: clamped,
                    minRPM: minRPM,
                    maxRPM: maxRPM,
                    modeKey: modeKey,
                    targetKey: targetKey,
                    modeMeta: modeMeta,
                    targetMeta: targetMeta,
                    targetBytes: targetBytes
                )
                prepared = setup

                guard isStillAllowed() else {
                    throw Self.makeWriteAbortedError()
                }

                // Step 1: Enter manual mode (F{i}Md = 1) so M4 SMC internal fc0T loop stops overwriting F{i}Tg
                try self.writeRawBytesOnQueue(metadata: modeMeta, bytes: manualModeBytes)
                modeWriteCommitted = true

                guard isStillAllowed() else {
                    throw Self.makeWriteAbortedError()
                }

                // Step 2: Immediately write clamped target RPM (F{i}Tg = effectiveRPM) in the same ioQueue turn.
                try self.writeRawBytesOnQueue(metadata: targetMeta, bytes: targetBytes)
                return setup
            }

            // Step 3: Read-back verification with async firmware settle window (M4 Mac mini SMC commits writes over ~100-1000ms).
            // IMPORTANT: `Thread.sleep` runs OUTSIDE `ioQueue` so concurrent Watchdog / heartbeat sensor reads stay responsive!
            var readBackMode: Double?
            var readBackTarget: Double?
            var modeOK = false
            var targetOK = false
            var retriedTargetAfterModeSettled = false

            for attempt in 0..<maxReadBackAttempts {
                if attempt > 0 {
                    Thread.sleep(forTimeInterval: readBackPollIntervalSeconds)
                }

                enum PollOutcome {
                    case aborted
                    case settled
                    case pending
                }

                let outcome = try performSync { () -> PollOutcome in
                    guard isStillAllowed() else {
                        return .aborted
                    }
                    readBackMode = try self.readDoubleOnQueue(name: writeSetup.modeKey)
                    readBackTarget = try self.readDoubleOnQueue(name: writeSetup.targetKey)
                    modeOK = readBackMode.flatMap { SMCDataDecoder.safeIntInRange($0, range: 0...255) } == 1
                    targetOK = readBackTarget.map { $0.isFinite && abs($0 - Double(writeSetup.clamped.effectiveRPM)) <= 8.0 } ?? false

                    if modeOK && targetOK {
                        return .settled
                    }

                    // If F{i}Md=1 has settled while F{i}Tg is still at the auto-loop value (e.g. fc0T overwrote F{i}Tg in the first millisecond),
                    // re-issue F{i}Tg once so the target takes effect under active manual mode.
                    if modeOK && !targetOK && !retriedTargetAfterModeSettled && attempt >= 4 {
                        guard isStillAllowed() else {
                            return .aborted
                        }
                        retriedTargetAfterModeSettled = true
                        try self.writeRawBytesOnQueue(metadata: writeSetup.targetMeta, bytes: writeSetup.targetBytes)
                    }
                    return .pending
                }

                switch outcome {
                case .aborted:
                    throw Self.makeWriteAbortedError()
                case .settled:
                    break
                case .pending:
                    continue
                }
                break
            }

            guard modeOK, targetOK else {
                let fc0tAfter = performSync { () -> Double? in
                    guard isStillAllowed() else { return nil }
                    return try? self.readDoubleOnQueue(name: "fc0T")
                }
                let modeDesc = readBackMode.map { String(format: "%.1f", $0) } ?? "nil"
                let targetDesc = readBackTarget.map { String(format: "%.1f", $0) } ?? "nil"
                let fc0tDesc = fc0tAfter.map { String(format: "%.1f", $0) } ?? "nil"
                Self.logger.error(
                    "SMC readback mismatch after \(self.maxReadBackAttempts) polls: \(writeSetup.modeKey)=\(modeDesc, privacy: .public); \(writeSetup.targetKey)=\(targetDesc, privacy: .public) expected=\(writeSetup.clamped.effectiveRPM) fc0T=\(fc0tDesc, privacy: .public)"
                )
                throw FormaError.hardwareIOFailed(
                    component: "AppleSMC",
                    code: -12,
                    message: "SMC 写入回读校验未通过（\(writeSetup.modeKey)=\(modeDesc), \(writeSetup.targetKey)=\(targetDesc), 目标=\(writeSetup.clamped.effectiveRPM), fc0T=\(fc0tDesc)）"
                )
            }

            Self.logger.info(
                "Applied clamped fan #\(fanIndex) target=\(writeSetup.clamped.effectiveRPM) RPM (requested=\(requestedRPM), bounds=[\(writeSetup.minRPM), \(writeSetup.maxRPM)])"
            )
            return writeSetup.clamped
        } catch {
            if modeWriteCommitted, let prepared, isStillAllowed() {
                Self.logger.error(
                    "Failed writing/verifying \(prepared.targetKey, privacy: .public); executing verified 3x rollback of \(prepared.modeKey, privacy: .public)=0"
                )
                rollbackSingleFanAutoWithRetry(
                    fanIndex: fanIndex,
                    fallbackMeta: prepared.modeMeta,
                    isStillAllowed: isStillAllowed
                )
            }
            throw error
        }
    }

    public func restoreSystemAutoControl() throws {
        // Immediately signal any in-flight manual write polling/rollback to yield before touching SMC.
        restoreEpochLock.withLock { $0 &+= 1 }

        var restoredFanIndices: Set<Int> = []
        var failuresByFan: [Int: Error] = [:]
        var lastGlobalError: Error?
        var lastAttemptHadGlobalFailure = false
        var lastObservedFanCount: Int?
        var ftstRestored = false

        for attempt in 1...3 {
            lastAttemptHadGlobalFailure = false
            do {
                let writePhase = try performSync { () -> (fanCount: Int, pendingVerify: [Int], attemptFailures: [Int: Error]) in
                    try self.ensureConnectedOnQueue()
                    let fanCount = try self.readFanCountOnQueue()
                    var pendingVerify: [Int] = []
                    var attemptFailures: [Int: Error] = [:]

                    // Best-effort write across ALL un-restored fans: NEVER abort Fan 1..N when Fan 0 fails!
                    if fanCount > 0 {
                        for idx in 0..<fanCount {
                            if restoredFanIndices.contains(idx) {
                                continue
                            }
                            do {
                                try self.writeSingleFanAutoCommandOnQueue(fanIndex: idx, fallbackMeta: nil)
                                pendingVerify.append(idx)
                            } catch {
                                attemptFailures[idx] = error
                                Self.logger.warning(
                                    "Attempt #\(attempt) to write F\(idx)Md=0 failed: \(error.localizedDescription, privacy: .public)"
                                )
                            }
                        }
                    }

                    // Legacy M1 diagnostic key compatibility: on M4 'Ftst' is cached absent after first lookup
                    if !ftstRestored,
                       let ftstMeta = try? self.resolveMetadataOnQueue(name: "Ftst"),
                       ftstMeta.isWritable,
                       let zeroBytes = SMCDataDecoder.encodeWriteBytes(
                           value: 0.0,
                           dataType: ftstMeta.dataType,
                           dataSize: ftstMeta.dataSize
                       ) {
                        if (try? self.writeRawBytesOnQueue(metadata: ftstMeta, bytes: zeroBytes)) != nil {
                            ftstRestored = true
                        }
                    }

                    return (fanCount, pendingVerify, attemptFailures)
                }

                lastObservedFanCount = writePhase.fanCount
                var attemptFailures = writePhase.attemptFailures
                for (idx, err) in attemptFailures {
                    failuresByFan[idx] = err
                }

                // Shared settle poll window across all fans written in this attempt (keeps dual-fan worst case <= 1.35s/attempt,
                // 3 retries <= 4.05s < 5.0s XPC timeout, and sleeps OUTSIDE ioQueue so heartbeat reads never starve).
                var remainingVerify = writePhase.pendingVerify
                var lastReadBackByFan: [Int: Double?] = [:]

                if !remainingVerify.isEmpty {
                    for pollAttempt in 0..<maxReadBackAttempts {
                        if pollAttempt > 0 {
                            Thread.sleep(forTimeInterval: readBackPollIntervalSeconds)
                        }

                        let pollResult = performSync { () -> (verified: [Int], readErrors: [Int: Error], lastReadings: [Int: Double?]) in
                            var verified: [Int] = []
                            var readErrors: [Int: Error] = [:]
                            var readings: [Int: Double?] = [:]

                            for idx in remainingVerify {
                                let modeKey = "F\(idx)Md"
                                do {
                                    let readBack = try self.readDoubleOnQueue(name: modeKey)
                                    readings[idx] = readBack
                                    if let modeValue = readBack,
                                       SMCDataDecoder.safeIntInRange(modeValue, range: 0...255) == 0 {
                                        verified.append(idx)
                                    }
                                } catch {
                                    readErrors[idx] = error
                                }
                            }
                            return (verified, readErrors, readings)
                        }

                        for (idx, reading) in pollResult.lastReadings {
                            lastReadBackByFan[idx] = reading
                        }
                        if !pollResult.verified.isEmpty {
                            let verifiedSet = Set(pollResult.verified)
                            for idx in pollResult.verified {
                                restoredFanIndices.insert(idx)
                                failuresByFan.removeValue(forKey: idx)
                            }
                            remainingVerify.removeAll { verifiedSet.contains($0) }
                        }
                        if !pollResult.readErrors.isEmpty {
                            for (idx, err) in pollResult.readErrors {
                                attemptFailures[idx] = err
                                failuresByFan[idx] = err
                            }
                            remainingVerify.removeAll { pollResult.readErrors[$0] != nil }
                        }
                        if remainingVerify.isEmpty {
                            break
                        }
                    }

                    for idx in remainingVerify {
                        let desc = (lastReadBackByFan[idx] ?? nil).map { String(format: "%.1f", $0) } ?? "nil"
                        let err = FormaError.hardwareIOFailed(
                            component: "AppleSMC",
                            code: -21,
                            message: "回读 F\(idx)Md=\(desc) 未归零，自动温控回退校验失败"
                        )
                        attemptFailures[idx] = err
                        failuresByFan[idx] = err
                    }
                }

                if attemptFailures.isEmpty {
                    Self.logger.info("Restored native AppleSMC automatic fan control across \(writePhase.fanCount) fan(s)")
                    return
                }

                let summary = Self.formatFanRestoreFailures(
                    failuresByFan,
                    fanCount: writePhase.fanCount,
                    trailingGlobalError: nil
                )
                lastGlobalError = FormaError.hardwareIOFailed(
                    component: "AppleSMC",
                    code: -22,
                    message: summary
                )
                Self.logger.warning(
                    "Attempt #\(attempt) partial failure restoring AppleSMC auto control: \(summary, privacy: .public)"
                )
                performSync { self.closeOnQueue() }
            } catch {
                lastGlobalError = error
                lastAttemptHadGlobalFailure = true
                Self.logger.warning(
                    "Attempt #\(attempt) to restore AppleSMC auto control failed: \(error.localizedDescription, privacy: .public)"
                )
                performSync { self.closeOnQueue() }
            }
        }

        if !failuresByFan.isEmpty {
            let fanCount = lastObservedFanCount ?? (restoredFanIndices.union(failuresByFan.keys).max().map { $0 + 1 } ?? 0)
            let summary = Self.formatFanRestoreFailures(
                failuresByFan,
                fanCount: fanCount,
                trailingGlobalError: lastAttemptHadGlobalFailure ? lastGlobalError : nil
            )
            throw FormaError.hardwareIOFailed(
                component: "AppleSMC",
                code: -22,
                message: summary
            )
        }

        throw lastGlobalError ?? FormaError.hardwareIOFailed(
            component: "AppleSMC",
            code: -22,
            message: "连续 3 次写回原生 SMC 自动温控失败"
        )
    }

    /// Reads the peak die temperature across primary core sensors.
    /// Filters ONLY placeholder zero/cold readings (`<= 5.0°C`) and NEVER discards extreme high readings (`>= 125.0°C`),
    /// ensuring extreme thermal spikes (`>= 105°C` / `>= 125°C`) immediately trigger Watchdog over-temperature fallback!
    public func samplePeakDieTemperatureCelsius() throws -> Double {
        try performSync {
            try self.ensureConnectedOnQueue()
            var highest: Double?

            for key in Self.watchdogProbeSensorKeys {
                guard let rawBytesAndType = try self.readRawBytesIfPresentOnQueue(name: key) else {
                    continue
                }
                guard let value = SMCDataDecoder.decodeDouble(
                    dataType: rawBytesAndType.dataType,
                    bytes: rawBytesAndType.bytes
                ), value.isFinite else {
                    throw FormaError.hardwareIOFailed(
                        component: "AppleSMC",
                        code: -31,
                        message: "核心温度探头 \(key) 返回非有限异常浮点值 (NaN/Inf)"
                    )
                }

                // Ignore only uninitialized placeholder zeros (<= 5.0°C); preserve ALL elevated temperatures including >= 125°C!
                guard value > SMCDataDecoder.minimumValidCelsius else {
                    continue
                }

                if let currentMax = highest {
                    highest = max(currentMax, value)
                } else {
                    highest = value
                }
            }

            guard let peak = highest else {
                throw FormaError.hardwareIOFailed(
                    component: "AppleSMC",
                    code: -30,
                    message: "看门狗未能从 AppleSMC 读取到任何有效核心温度探头"
                )
            }
            return peak
        }
    }

    // MARK: - Private Serial Queue Helpers

    private func performSync<T>(_ block: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: Self.queueKey) == Self.queueMarker {
            return try block()
        }
        return try ioQueue.sync(execute: block)
    }

    private func ensureConnectedOnQueue() throws {
        if state.connection != 0 {
            return
        }
        let (kr, conn) = driver.openConnection()
        guard kr == KERN_SUCCESS, conn != 0 else {
            throw FormaError.hardwareIOFailed(
                component: "AppleSMC",
                code: kr,
                message: "无法打开特权 AppleSMC 连接 (kr=0x\(String(UInt32(bitPattern: kr), radix: 16)))"
            )
        }
        state.connection = conn
    }

    private func closeOnQueue() {
        let conn = state.connection
        state.connection = 0
        if conn != 0 {
            _ = driver.closeConnection(conn)
        }
    }

    private func callWithSingleReconnectOnQueue(_ request: SMCParamStruct) throws -> SMCParamStruct {
        try ensureConnectedOnQueue()
        let first = driver.callStruct(state.connection, request)
        if first.0 == KERN_SUCCESS {
            return first.1
        }

        // Reconnect once if handle went stale
        closeOnQueue()
        try ensureConnectedOnQueue()
        let retry = driver.callStruct(state.connection, request)
        guard retry.0 == KERN_SUCCESS else {
            closeOnQueue()
            throw FormaError.hardwareIOFailed(
                component: "AppleSMC",
                code: retry.0,
                message: "AppleSMC 调用失败 (selector=\(request.data8), kr=0x\(String(UInt32(bitPattern: retry.0), radix: 16)))"
            )
        }
        return retry.1
    }

    private func resolveMetadataOnQueue(name: String) throws -> HelperKeyMetadata? {
        let code = SMCDataDecoder.fourCC(name)
        if let cached = state.cachedMetadata[code] {
            return cached
        }
        if state.confirmedAbsentKeyCodes.contains(code) {
            return nil
        }

        var req = SMCParamStruct()
        req.key = code
        req.data8 = SMCWriteSelector.getKeyInfo
        let out = try callWithSingleReconnectOnQueue(req)
        if out.result != 0 || out.keyInfo.dataSize == 0 {
            state.confirmedAbsentKeyCodes.insert(code)
            return nil
        }

        let metadata = HelperKeyMetadata(
            keyCode: code,
            name: name,
            dataType: SMCDataDecoder.fourCCString(out.keyInfo.dataType),
            dataSize: out.keyInfo.dataSize,
            dataAttributes: out.keyInfo.dataAttributes
        )
        state.cachedMetadata[code] = metadata
        return metadata
    }

    private func readRawBytesIfPresentOnQueue(name: String) throws -> (dataType: String, bytes: [UInt8])? {
        guard let meta = try resolveMetadataOnQueue(name: name) else {
            return nil
        }
        var req = SMCParamStruct()
        req.key = meta.keyCode
        req.keyInfo.dataSize = meta.dataSize
        req.data8 = SMCWriteSelector.readKey
        let out = try callWithSingleReconnectOnQueue(req)
        guard out.result == 0 else {
            return nil
        }
        return (meta.dataType, out.prefixBytes(Int(meta.dataSize)))
    }

    private func readDoubleOnQueue(name: String) throws -> Double? {
        guard let raw = try readRawBytesIfPresentOnQueue(name: name) else {
            return nil
        }
        return SMCDataDecoder.decodeDouble(dataType: raw.dataType, bytes: raw.bytes)
    }

    private func writeRawBytesOnQueue(metadata: HelperKeyMetadata, bytes: [UInt8]) throws {
        guard SMCWriteSelector.isAllowedWriteKeyName(metadata.name) else {
            throw FormaError.invalidParameter("禁止写入非白名单 SMC 键：\(metadata.name)")
        }
        var req = SMCParamStruct()
        req.key = metadata.keyCode
        req.keyInfo.dataSize = metadata.dataSize
        req.data8 = SMCWriteSelector.writeKey
        req.setBytes(bytes)

        let out = try callWithSingleReconnectOnQueue(req)
        guard out.result == 0 else {
            throw FormaError.hardwareIOFailed(
                component: "AppleSMC",
                code: Int32(out.result),
                message: "写入 SMC 键 \(metadata.name) 失败 (smcResult=\(out.result), status=0x\(String(format: "%02X", out.status)))"
            )
        }
    }

    private func readFanCountOnQueue() throws -> Int {
        guard let rawCount = try readDoubleOnQueue(name: "FNum"),
              let count = SMCDataDecoder.safeIntInRange(rawCount, range: 0...8)
        else {
            throw FormaError.hardwareIOFailed(
                component: "AppleSMC",
                code: -15,
                message: "读取风扇数量 FNum 失败"
            )
        }
        return count
    }

    private static func makeWriteAbortedError() -> FormaError {
        FormaError.hardwareIOFailed(
            component: "AppleSMC",
            code: -13,
            message: "风扇写入期间已触发自动温控回退、休眠或连接断开，已中止本次写入"
        )
    }

    private static func formatFanRestoreFailures(
        _ failuresByFan: [Int: Error],
        fanCount: Int,
        trailingGlobalError: Error?
    ) -> String {
        let details = failuresByFan
            .keys
            .sorted()
            .compactMap { idx -> String? in
                guard let err = failuresByFan[idx] else { return nil }
                return "风扇 #\(idx) (F\(idx)Md): \(err.localizedDescription)"
            }
            .joined(separator: "；")
        let globalSuffix = trailingGlobalError.map { "；全局重试错误: \($0.localizedDescription)" } ?? ""
        return "自动温控回退未全部完成（共 \(fanCount) 枚风扇）：\(details)\(globalSuffix)"
    }

    private func writeSingleFanAutoCommandOnQueue(fanIndex: Int, fallbackMeta: HelperKeyMetadata?) throws {
        let modeKey = "F\(fanIndex)Md"
        let resolvedMeta = (try? resolveMetadataOnQueue(name: modeKey)) ?? fallbackMeta
        guard let modeMeta = resolvedMeta,
              modeMeta.isWritable,
              let autoBytes = SMCDataDecoder.encodeWriteBytes(
                  value: 0.0,
                  dataType: modeMeta.dataType,
                  dataSize: modeMeta.dataSize
              )
        else {
            throw FormaError.hardwareIOFailed(
                component: "AppleSMC",
                code: -20,
                message: "无法解析或编码 \(modeKey)=0 自动温控回退字节"
            )
        }

        try writeRawBytesOnQueue(metadata: modeMeta, bytes: autoBytes)
    }

    private func rollbackSingleFanAutoWithRetry(
        fanIndex: Int,
        fallbackMeta: HelperKeyMetadata,
        isStillAllowed: () -> Bool
    ) {
        let modeKey = "F\(fanIndex)Md"
        for attempt in 1...3 {
            guard isStillAllowed() else { return }
            do {
                let wrote = try performSync { () -> Bool in
                    guard isStillAllowed() else { return false }
                    try self.ensureConnectedOnQueue()
                    try self.writeSingleFanAutoCommandOnQueue(fanIndex: fanIndex, fallbackMeta: fallbackMeta)
                    return true
                }
                guard wrote else { return }

                var verifiedAuto = false
                var lastReadBack: Double?
                for pollAttempt in 0..<maxReadBackAttempts {
                    if pollAttempt > 0 {
                        Thread.sleep(forTimeInterval: readBackPollIntervalSeconds)
                    }
                    let pollOutcome = try performSync { () -> (aborted: Bool, value: Double?) in
                        guard isStillAllowed() else { return (true, nil) }
                        return (false, try self.readDoubleOnQueue(name: modeKey))
                    }
                    if pollOutcome.aborted {
                        return
                    }
                    lastReadBack = pollOutcome.value
                    if let modeValue = lastReadBack,
                       SMCDataDecoder.safeIntInRange(modeValue, range: 0...255) == 0 {
                        verifiedAuto = true
                        break
                    }
                }

                guard verifiedAuto else {
                    let desc = lastReadBack.map { String(format: "%.1f", $0) } ?? "nil"
                    throw FormaError.hardwareIOFailed(
                        component: "AppleSMC",
                        code: -21,
                        message: "回读 \(modeKey)=\(desc) 未归零，自动温控回退校验失败"
                    )
                }

                Self.logger.info("Verified rollback F\(fanIndex)Md=0 succeeded on attempt #\(attempt)")
                return
            } catch {
                guard isStillAllowed() else { return }
                Self.logger.error(
                    "Rollback F\(fanIndex)Md=0 attempt #\(attempt) failed: \(error.localizedDescription, privacy: .public)"
                )
                performSync { self.closeOnQueue() }
            }
        }
        Self.logger.critical("CRITICAL: All 3 rollback attempts for F\(fanIndex)Md=0 failed")
    }
}
