import Darwin
import Dispatch
import FormaCore
import Foundation
import IOKit
import os

public enum SMCReadSelector {
    public static let handleYPCEvent: UInt32 = 2
    public static let readKey: UInt8 = 5
    public static let getKeyFromIndex: UInt8 = 8
    public static let getKeyInfo: UInt8 = 9

    public static func isAllowedReadSubcommand(_ selector: UInt8) -> Bool {
        selector == readKey || selector == getKeyFromIndex || selector == getKeyInfo
    }
}

public struct SMCVersionData: Sendable, Equatable {
    public var major: UInt8 = 0
    public var minor: UInt8 = 0
    public var build: UInt8 = 0
    public var reserved: UInt8 = 0
    public var release: UInt16 = 0

    public init() {}
}

public struct SMCPLimitData: Sendable, Equatable {
    public var version: UInt16 = 0
    public var length: UInt16 = 0
    public var cpuPLimit: UInt32 = 0
    public var gpuPLimit: UInt32 = 0
    public var memPLimit: UInt32 = 0

    public init() {}
}

public struct SMCKeyInfoData: Sendable, Equatable {
    public var dataSize: UInt32 = 0
    public var dataType: UInt32 = 0
    public var dataAttributes: UInt8 = 0
    public var reservedPadding0: UInt8 = 0
    public var reservedPadding1: UInt8 = 0
    public var reservedPadding2: UInt8 = 0

    public init(dataSize: UInt32 = 0, dataType: UInt32 = 0, dataAttributes: UInt8 = 0) {
        self.dataSize = dataSize
        self.dataType = dataType
        self.dataAttributes = dataAttributes
    }
}

public typealias SMCBytesTuple32 = (
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
)

public struct SMCParamStruct: Sendable {
    public static let expectedByteSize = 80

    public var key: UInt32 = 0
    public var vers: SMCVersionData = SMCVersionData()
    public var pLimitData: SMCPLimitData = SMCPLimitData()
    public var keyInfo: SMCKeyInfoData = SMCKeyInfoData()
    public var result: UInt8 = 0
    public var status: UInt8 = 0
    public var data8: UInt8 = 0
    public var reservedPadding3: UInt8 = 0
    public var data32: UInt32 = 0
    public var bytes: SMCBytesTuple32 = (
        0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0
    )

    public init() {}

    public func prefixBytes(_ count: Int) -> [UInt8] {
        var copy = bytes
        let clamped = min(max(count, 0), 32)
        return withUnsafeBytes(of: &copy) { raw in
            Array(raw.prefix(clamped))
        }
    }

    public mutating func setBytes(_ slice: [UInt8]) {
        withUnsafeMutableBytes(of: &bytes) { raw in
            for idx in 0..<raw.count {
                raw[idx] = idx < slice.count ? slice[idx] : 0
            }
        }
    }
}

public struct SMCKeyDescriptor: Sendable, Equatable {
    public let keyCode: UInt32
    public let name: String
    public let dataType: String
    public let dataSize: UInt32

    public init(keyCode: UInt32, name: String, dataType: String, dataSize: UInt32) {
        self.keyCode = keyCode
        self.name = name
        self.dataType = dataType
        self.dataSize = dataSize
    }
}

public struct SMCDriver: Sendable {
    public var openConnection: @Sendable () -> (IOReturn, io_connect_t)
    public var closeConnection: @Sendable (io_connect_t) -> IOReturn
    public var callReadStruct: @Sendable (io_connect_t, SMCParamStruct) -> (IOReturn, SMCParamStruct)

    public init(
        openConnection: @escaping @Sendable () -> (IOReturn, io_connect_t),
        closeConnection: @escaping @Sendable (io_connect_t) -> IOReturn,
        callReadStruct: @escaping @Sendable (io_connect_t, SMCParamStruct) -> (IOReturn, SMCParamStruct)
    ) {
        self.openConnection = openConnection
        self.closeConnection = closeConnection
        self.callReadStruct = callReadStruct
    }

    public static let live = SMCDriver(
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
        callReadStruct: { conn, request in
            guard conn != 0, SMCReadSelector.isAllowedReadSubcommand(request.data8) else {
                return (kIOReturnBadArgument, SMCParamStruct())
            }
            var input = request
            var output = SMCParamStruct()
            var outputSize = MemoryLayout<SMCParamStruct>.size
            let kr = IOConnectCallStructMethod(
                conn,
                SMCReadSelector.handleYPCEvent,
                &input,
                MemoryLayout<SMCParamStruct>.size,
                &output,
                &outputSize
            )
            return (kr, output)
        }
    )
}

public struct SMCRawReadSnapshot: Sendable, Equatable {
    public let isConnected: Bool
    public let fanCount: Int?
    public let fans: [FanReading]
    public let temperatureValuesByKey: [String: Double]

    public init(
        isConnected: Bool,
        fanCount: Int?,
        fans: [FanReading],
        temperatureValuesByKey: [String: Double]
    ) {
        self.isConnected = isConnected
        self.fanCount = fanCount
        self.fans = fans
        self.temperatureValuesByKey = temperatureValuesByKey
    }
}

private struct SMCAtomicFlagState: Sendable {
    var isConnected = false
    var cachedFanCount: Int?
    var closeGeneration: UInt64 = 0
}

private final class SMCQueueMutableState: @unchecked Sendable {
    var connection: io_connect_t = 0
    var cachedKeyInfoByCode: [UInt32: SMCKeyDescriptor] = [:]
    var discoveredTemperatureDescriptors: [SMCKeyDescriptor]?
}

private struct SMCPassBudget {
    let expectedCloseGeneration: UInt64
    var allowSingleReconnect = true
    var transportFailed = false
}

public final class AppleSMCReadClient: Sendable {
    private static let queueKey = DispatchSpecificKey<UInt8>()
    private static let queueMarker: UInt8 = 1

    private let driver: SMCDriver
    private let ioQueue: DispatchQueue
    private let queueState = SMCQueueMutableState()
    private let flagLock = OSAllocatedUnfairLock(initialState: SMCAtomicFlagState())

    public init(driver: SMCDriver = .live) {
        self.driver = driver
        let queue = DispatchQueue(label: "com.forma.thermal.smc", qos: .utility)
        queue.setSpecific(key: Self.queueKey, value: Self.queueMarker)
        self.ioQueue = queue
    }

    deinit {
        close()
    }

    public var isConnected: Bool {
        flagLock.withLock { $0.isConnected }
    }

    public func close() {
        // Bump generation immediately so any in-flight multi-key read on ioQueue aborts on its next step
        flagLock.withLock { state in
            state.closeGeneration &+= 1
            state.isConnected = false
        }

        performOnIOQueueSync {
            self.closeConnectionOnQueue()
        }
    }

    public func readFanCount() -> Int? {
        if let cached = flagLock.withLock({ $0.cachedFanCount }) {
            return cached
        }

        return performOnIOQueueSync {
            if let existing = self.flagLock.withLock({ $0.cachedFanCount }) {
                return existing
            }
            let gen = self.flagLock.withLock { $0.closeGeneration }
            var budget = SMCPassBudget(expectedCloseGeneration: gen)

            guard self.ensureConnectedOnQueue(budget: &budget) else {
                return nil
            }
            guard let fnumVal = self.readDoubleOnQueue(name: "FNum", budget: &budget),
                  !budget.transportFailed,
                  let count = SMCDataDecoder.safeIntInRange(fnumVal, range: 0...8)
            else {
                if budget.transportFailed {
                    self.closeConnectionOnQueue()
                }
                return nil
            }

            self.flagLock.withLock { $0.cachedFanCount = count }
            return count
        }
    }

    public func readSnapshot() -> SMCRawReadSnapshot {
        performOnIOQueueSync {
            let gen = self.flagLock.withLock { $0.closeGeneration }
            var budget = SMCPassBudget(expectedCloseGeneration: gen)

            guard self.ensureConnectedOnQueue(budget: &budget) else {
                let knownFanCount = self.flagLock.withLock { $0.cachedFanCount }
                return SMCRawReadSnapshot(
                    isConnected: false,
                    fanCount: knownFanCount,
                    fans: [],
                    temperatureValuesByKey: [:]
                )
            }

            let fanCount: Int?
            if let fnumVal = self.readDoubleOnQueue(name: "FNum", budget: &budget),
               let parsedCount = SMCDataDecoder.safeIntInRange(fnumVal, range: 0...8) {
                self.flagLock.withLock { $0.cachedFanCount = parsedCount }
                fanCount = parsedCount
            } else {
                fanCount = self.flagLock.withLock { $0.cachedFanCount }
            }

            if self.shouldAbortPass(budget) {
                self.closeConnectionOnQueue()
                return SMCRawReadSnapshot(
                    isConnected: false,
                    fanCount: self.flagLock.withLock { $0.cachedFanCount },
                    fans: [],
                    temperatureValuesByKey: [:]
                )
            }

            var fans: [FanReading] = []
            if let fanCount, fanCount > 0 {
                fans.reserveCapacity(fanCount)
                for idx in 0..<fanCount {
                    if self.shouldAbortPass(budget) {
                        break
                    }
                    if let fan = self.readSingleFanOnQueue(index: idx, budget: &budget) {
                        fans.append(fan)
                    }
                }
            }

            if self.shouldAbortPass(budget) {
                self.closeConnectionOnQueue()
                return SMCRawReadSnapshot(
                    isConnected: false,
                    fanCount: self.flagLock.withLock { $0.cachedFanCount },
                    fans: [],
                    temperatureValuesByKey: [:]
                )
            }

            let tempDescriptors = self.discoverTemperatureDescriptorsIfNeededOnQueue(budget: &budget)
            var temperatures: [String: Double] = [:]
            temperatures.reserveCapacity(tempDescriptors.count)

            for descriptor in tempDescriptors {
                if self.shouldAbortPass(budget) {
                    break
                }
                guard let rawBytes = self.readRawBytesOnQueue(descriptor: descriptor, budget: &budget),
                      let celsius = SMCDataDecoder.decodeDouble(dataType: descriptor.dataType, bytes: rawBytes),
                      SMCDataDecoder.isValidCelsius(celsius)
                else {
                    continue
                }
                temperatures[descriptor.name] = celsius
            }

            if self.shouldAbortPass(budget) || self.queueState.connection == 0 {
                self.closeConnectionOnQueue()
                return SMCRawReadSnapshot(
                    isConnected: false,
                    fanCount: self.flagLock.withLock { $0.cachedFanCount },
                    fans: [],
                    temperatureValuesByKey: [:]
                )
            }

            return SMCRawReadSnapshot(
                isConnected: true,
                fanCount: fanCount,
                fans: fans,
                temperatureValuesByKey: temperatures
            )
        }
    }

    // MARK: - Serial Queue Execution & Bounded Self-Healing Reconnect

    private func performOnIOQueueSync<T>(_ work: () -> T) -> T {
        if DispatchQueue.getSpecific(key: Self.queueKey) == Self.queueMarker {
            return work()
        }
        return ioQueue.sync(execute: work)
    }

    private func shouldAbortPass(_ budget: SMCPassBudget) -> Bool {
        if budget.transportFailed {
            return true
        }
        let currentGen = flagLock.withLock { $0.closeGeneration }
        return currentGen != budget.expectedCloseGeneration
    }

    private func closeConnectionOnQueue() {
        let conn = queueState.connection
        queueState.connection = 0
        flagLock.withLock { $0.isConnected = false }
        if conn != 0 {
            _ = driver.closeConnection(conn)
            FormaLogger.thermal.debug("Closed read-only AppleSMC connection")
        }
    }

    private func ensureConnectedOnQueue(budget: inout SMCPassBudget) -> Bool {
        guard !shouldAbortPass(budget) else {
            return false
        }
        if queueState.connection != 0 {
            return true
        }
        let (kr, conn) = driver.openConnection()
        guard kr == KERN_SUCCESS, conn != 0 else {
            budget.transportFailed = true
            flagLock.withLock { $0.isConnected = false }
            return false
        }
        queueState.connection = conn
        flagLock.withLock { $0.isConnected = true }
        FormaLogger.thermal.debug("Opened read-only AppleSMC connection")
        return true
    }

    private func callWithBoundedReconnectOnQueue(
        _ request: SMCParamStruct,
        budget: inout SMCPassBudget
    ) -> (IOReturn, SMCParamStruct) {
        guard !shouldAbortPass(budget), ensureConnectedOnQueue(budget: &budget) else {
            return (kIOReturnNotOpen, SMCParamStruct())
        }

        let firstResult = driver.callReadStruct(queueState.connection, request)
        if firstResult.0 == KERN_SUCCESS {
            return firstResult
        }

        // Transport / Mach port failed: immediately close & zero stale handle
        closeConnectionOnQueue()

        // Allow at most ONE self-healing reconnect per snapshot pass to prevent reconnect storms
        guard budget.allowSingleReconnect, !shouldAbortPass(budget) else {
            budget.transportFailed = true
            return firstResult
        }
        budget.allowSingleReconnect = false

        let (reopenKr, freshConn) = driver.openConnection()
        guard reopenKr == KERN_SUCCESS, freshConn != 0 else {
            budget.transportFailed = true
            FormaLogger.thermal.warning(
                "AppleSMC self-healing reconnect failed (kr=0x\(String(UInt32(bitPattern: reopenKr), radix: 16), privacy: .public))"
            )
            return firstResult
        }

        queueState.connection = freshConn
        flagLock.withLock { $0.isConnected = true }

        let retryResult = driver.callReadStruct(freshConn, request)
        if retryResult.0 == KERN_SUCCESS {
            FormaLogger.thermal.info("AppleSMC self-healing reconnect succeeded")
            return retryResult
        }

        // Reconnect retry also failed: close immediately, mark pass failed, and report disconnected honestly
        closeConnectionOnQueue()
        budget.transportFailed = true
        FormaLogger.thermal.warning(
            "AppleSMC read still failed after single reconnect (kr=0x\(String(UInt32(bitPattern: retryResult.0), radix: 16), privacy: .public)); aborting pass"
        )
        return retryResult
    }

    private func resolveDescriptorOnQueue(
        name: String,
        budget: inout SMCPassBudget
    ) -> SMCKeyDescriptor? {
        let code = SMCDataDecoder.fourCC(name)
        if let cached = queueState.cachedKeyInfoByCode[code] {
            return cached
        }
        guard let descriptor = fetchKeyInfoOnQueue(keyCode: code, knownName: name, budget: &budget) else {
            return nil
        }
        queueState.cachedKeyInfoByCode[code] = descriptor
        return descriptor
    }

    private func fetchKeyInfoOnQueue(
        keyCode: UInt32,
        knownName: String? = nil,
        budget: inout SMCPassBudget
    ) -> SMCKeyDescriptor? {
        var req = SMCParamStruct()
        req.key = keyCode
        req.data8 = SMCReadSelector.getKeyInfo
        let (kr, out) = callWithBoundedReconnectOnQueue(req, budget: &budget)
        guard kr == KERN_SUCCESS, out.result == 0, out.keyInfo.dataSize > 0 else {
            return nil
        }
        let keyName = knownName ?? SMCDataDecoder.fourCCString(keyCode)
        let typeName = SMCDataDecoder.fourCCString(out.keyInfo.dataType)
        return SMCKeyDescriptor(
            keyCode: keyCode,
            name: keyName,
            dataType: typeName,
            dataSize: out.keyInfo.dataSize
        )
    }

    private func readRawBytesOnQueue(
        descriptor: SMCKeyDescriptor,
        budget: inout SMCPassBudget
    ) -> [UInt8]? {
        var req = SMCParamStruct()
        req.key = descriptor.keyCode
        req.keyInfo.dataSize = descriptor.dataSize
        req.data8 = SMCReadSelector.readKey
        let (kr, out) = callWithBoundedReconnectOnQueue(req, budget: &budget)
        guard kr == KERN_SUCCESS, out.result == 0 else {
            return nil
        }
        return out.prefixBytes(Int(descriptor.dataSize))
    }

    private func readDoubleOnQueue(name: String, budget: inout SMCPassBudget) -> Double? {
        guard !shouldAbortPass(budget),
              let descriptor = resolveDescriptorOnQueue(name: name, budget: &budget),
              let rawBytes = readRawBytesOnQueue(descriptor: descriptor, budget: &budget)
        else {
            return nil
        }
        return SMCDataDecoder.decodeDouble(dataType: descriptor.dataType, bytes: rawBytes)
    }

    private func readSingleFanOnQueue(index: Int, budget: inout SMCPassBudget) -> FanReading? {
        let prefix = "F\(index)"
        // Reality First: require genuine hardware F{i}Ac, F{i}Mn, and F{i}Mx; never invent 1000/4900 fallbacks!
        guard let actualVal = readDoubleOnQueue(name: "\(prefix)Ac", budget: &budget),
              let minVal = readDoubleOnQueue(name: "\(prefix)Mn", budget: &budget),
              let maxVal = readDoubleOnQueue(name: "\(prefix)Mx", budget: &budget),
              let currentRPM = SMCDataDecoder.safeIntInRange(actualVal, range: 0...100_000),
              let minRPM = SMCDataDecoder.safeIntInRange(minVal, range: 1...100_000),
              let maxRPM = SMCDataDecoder.safeIntInRange(maxVal, range: minRPM...100_000)
        else {
            if !budget.transportFailed {
                FormaLogger.thermal.warning(
                    "Skipping fan #\(index): missing or out-of-range hardware F\(index)Ac/Mn/Mx bounds"
                )
            }
            return nil
        }

        let targetVal = readDoubleOnQueue(name: "\(prefix)Tg", budget: &budget)
        let modeVal = readDoubleOnQueue(name: "\(prefix)Md", budget: &budget)
        if shouldAbortPass(budget) {
            return nil
        }

        let targetRPM = targetVal.flatMap { SMCDataDecoder.safeIntInRange($0, range: 0...100_000) }
        let rawModeCode = modeVal
            .flatMap { SMCDataDecoder.safeIntInRange($0, range: 0...255) }
            .map(UInt8.init)

        return FanReading(
            index: index,
            currentRPM: currentRPM,
            minimumSafeRPM: minRPM,
            maximumSafeRPM: maxRPM,
            targetRPM: targetRPM,
            rawModeCode: rawModeCode
        )
    }

    private func discoverTemperatureDescriptorsIfNeededOnQueue(
        budget: inout SMCPassBudget
    ) -> [SMCKeyDescriptor] {
        if let existing = queueState.discoveredTemperatureDescriptors {
            return existing
        }

        guard let countDescriptor = resolveDescriptorOnQueue(name: "#KEY", budget: &budget),
              let countBytes = readRawBytesOnQueue(descriptor: countDescriptor, budget: &budget),
              let totalKeys = SMCDataDecoder.decodeUInt32KeyCount(
                  dataType: countDescriptor.dataType,
                  bytes: countBytes
              ),
              totalKeys > 0
        else {
            return []
        }

        var discovered: [SMCKeyDescriptor] = []
        for idx in 0..<totalKeys {
            if shouldAbortPass(budget) {
                return []
            }

            var indexReq = SMCParamStruct()
            indexReq.data8 = SMCReadSelector.getKeyFromIndex
            indexReq.data32 = UInt32(idx)
            let (kr, idxOut) = callWithBoundedReconnectOnQueue(indexReq, budget: &budget)
            if shouldAbortPass(budget) {
                return []
            }
            guard kr == KERN_SUCCESS, idxOut.result == 0, idxOut.key != 0 else {
                continue
            }

            // Temperature domain keys in AppleSMC start with uppercase 'T' (0x54)
            let firstByte = UInt8((idxOut.key >> 24) & 0xFF)
            guard firstByte == 0x54 else { continue }

            let keyName = SMCDataDecoder.fourCCString(idxOut.key)
            guard !ThermalSensorCatalog.isExcludedSMCCalibrationKey(keyName) else {
                continue
            }

            guard let descriptor = fetchKeyInfoOnQueue(
                keyCode: idxOut.key,
                knownName: keyName,
                budget: &budget
            ) else {
                if shouldAbortPass(budget) {
                    return []
                }
                continue
            }

            // Strict temperature dataType whitelist: 'flt ', 'sp78', 'ioft'
            guard SMCDataDecoder.isSupportedTemperatureDataType(descriptor.dataType) else {
                continue
            }

            queueState.cachedKeyInfoByCode[idxOut.key] = descriptor
            discovered.append(descriptor)
        }

        discovered.sort { $0.name < $1.name }
        if !discovered.isEmpty {
            queueState.discoveredTemperatureDescriptors = discovered
            FormaLogger.thermal.info("Discovered \(discovered.count) candidate AppleSMC temperature keys")
        }
        return discovered
    }
}
