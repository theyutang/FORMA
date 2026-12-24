import Dispatch
import FormaCore
import FormaThermal
import Foundation
import os

public enum WatchdogFallbackReason: String, Sendable, Equatable {
    case clientRequested = "client_requested"
    case heartbeatTimeout = "watchdog_heartbeat_timeout"
    case xpcDisconnected = "xpc_client_disconnected"
    case systemWillSleep = "system_will_sleep"
    case sensorAnomalyOrFailure = "sensor_anomaly_or_failure"
    case emergencyOverTemperature = "emergency_over_temperature"
    case daemonShuttingDown = "daemon_shutting_down"
}

public struct WatchdogRestoreRecord: Sendable, Equatable {
    public let reason: WatchdogFallbackReason
    public let timestamp: Date
    public let succeeded: Bool

    public init(reason: WatchdogFallbackReason, timestamp: Date, succeeded: Bool) {
        self.reason = reason
        self.timestamp = timestamp
        self.succeeded = succeeded
    }
}

private struct HelperAbortGateState: Sendable {
    var epoch: UInt64 = 0
    var isSleeping = false
    var isTerminating = false
}

private final class HelperTransactionState: @unchecked Sendable {
    var isManualOverrideActive = false
    var isSleeping = false
    var isTerminating = false
    var controllingConnectionID: UUID?
    var activeConnectionIDs: Set<UUID> = []
    var inFlightWriteOwners: [UUID: Int] = [:]
    var lastHeartbeatUptime: TimeInterval?
    var consecutiveSensorFailures = 0
    var watchdogTask: Task<Void, Never>?
    var watchdogGeneration: UInt64 = 0
    var restoreHistory: [WatchdogRestoreRecord] = []
}

private final class ClientSessionEndpoint: NSObject, FormaThermalHelperXPCProtocol, Sendable {
    let connectionID: UUID
    let service: ThermalHelperService

    init(connectionID: UUID, service: ThermalHelperService) {
        self.connectionID = connectionID
        self.service = service
    }

    func setFanTargetRPM(
        fanIndex: Int,
        targetRPM: Int,
        withReply reply: @escaping @Sendable (Bool, Int, String?) -> Void
    ) {
        service.handleSetFanTargetRPM(
            callerConnectionID: connectionID,
            fanIndex: fanIndex,
            targetRPM: targetRPM,
            withReply: reply
        )
    }

    func restoreSystemAutoControl(
        withReply reply: @escaping @Sendable (Bool, String?) -> Void
    ) {
        service.restoreSystemAutoControl(withReply: reply)
    }

    func heartbeat(
        withReply reply: @escaping @Sendable (Bool, Bool, String?) -> Void
    ) {
        service.handleHeartbeat(callerConnectionID: connectionID, withReply: reply)
    }

    func pingStatus(
        withReply reply: @escaping @Sendable (Bool, Bool, Int, String) -> Void
    ) {
        service.pingStatus(withReply: reply)
    }
}

public final class ThermalHelperService: NSObject, NSXPCListenerDelegate, FormaThermalHelperXPCProtocol, Sendable {
    private static let logger = Logger(subsystem: "com.forma.thermal-helper", category: "WatchdogService")
    private static let txQueueKey = DispatchSpecificKey<UInt8>()
    private static let txQueueMarker: UInt8 = 1

    private let hardware: any FanHardwareControlling
    private let authorizer: any XPCConnectionAuthorizing
    private let watchdogTimeoutSeconds: TimeInterval
    private let watchdogPollInterval: Duration
    private let emergencyAutoFallbackCelsius: Double
    private let maxConsecutiveSensorFailures: Int
    private let monotonicSeconds: @Sendable () -> TimeInterval
    private let wallClockNow: @Sendable () -> Date
    private let onSelfUpgradeExitRequested: (@Sendable () -> Void)?

    private let transactionQueue: DispatchQueue
    /// Dedicated serial queue for blocking fan target writes/settle waits so `transactionQueue`
    /// remains immediately responsive to Watchdog ticks, heartbeats, disconnects, sleep, and termination.
    private let fanWriteQueue: DispatchQueue
    private let state = HelperTransactionState()
    /// Leaf lock tracking sleep/termination/fallback epochs so in-flight settle loops abort within one poll interval.
    private let abortGateLock = OSAllocatedUnfairLock(initialState: HelperAbortGateState())
    /// Synchronously tracks live XPC connections the instant XPC interruption/invalidation callbacks fire,
    /// closing any sub-millisecond gap between mid-write disconnect and Watchdog arming.
    private let liveConnectionSetLock = OSAllocatedUnfairLock<Set<UUID>>(initialState: [])

    public init(
        hardware: any FanHardwareControlling = AppleSMCWriteController(),
        authorizer: any XPCConnectionAuthorizing = ThermalHelperCallerVerifier(),
        watchdogTimeoutSeconds: TimeInterval = ThermalHelperConstants.defaultWatchdogTimeoutSeconds,
        watchdogPollInterval: Duration = .milliseconds(500),
        emergencyAutoFallbackCelsius: Double = ThermalHelperConstants.defaultEmergencyAutoFallbackCelsius,
        maxConsecutiveSensorFailures: Int = ThermalHelperConstants.maxConsecutiveSensorFailuresBeforeFallback,
        monotonicSeconds: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        wallClockNow: @escaping @Sendable () -> Date = { Date() },
        onSelfUpgradeExitRequested: (@Sendable () -> Void)? = nil
    ) {
        self.hardware = hardware
        self.authorizer = authorizer
        self.watchdogTimeoutSeconds = max(watchdogTimeoutSeconds, 0.05)
        self.watchdogPollInterval = watchdogPollInterval
        self.emergencyAutoFallbackCelsius = emergencyAutoFallbackCelsius
        self.maxConsecutiveSensorFailures = max(maxConsecutiveSensorFailures, 1)
        self.monotonicSeconds = monotonicSeconds
        self.wallClockNow = wallClockNow
        self.onSelfUpgradeExitRequested = onSelfUpgradeExitRequested

        let queue = DispatchQueue(label: "com.forma.thermal-helper.transactions", qos: .userInitiated)
        queue.setSpecific(key: Self.txQueueKey, value: Self.txQueueMarker)
        self.transactionQueue = queue
        self.fanWriteQueue = DispatchQueue(label: "com.forma.thermal-helper.fan-writes", qos: .userInitiated)
        super.init()
    }

    deinit {
        performTransactionSync {
            self.state.watchdogTask?.cancel()
            self.state.watchdogTask = nil
        }
    }

    // MARK: - Linearizable Inspection Accessors

    public var isManualOverrideActive: Bool {
        performTransactionSync { state.isManualOverrideActive }
    }

    public var isSleeping: Bool {
        performTransactionSync { state.isSleeping }
    }

    public var isTerminating: Bool {
        performTransactionSync { state.isTerminating }
    }

    public var activeConnectionCount: Int {
        performTransactionSync { state.activeConnectionIDs.count }
    }

    public var consecutiveSensorFailures: Int {
        performTransactionSync { state.consecutiveSensorFailures }
    }

    public var restoreHistory: [WatchdogRestoreRecord] {
        performTransactionSync { state.restoreHistory }
    }

    // MARK: - NSXPCListenerDelegate

    public func listener(
        _ listener: NSXPCListener,
        shouldAcceptNewConnection newConnection: NSXPCConnection
    ) -> Bool {
        let decision = authorizer.authorize(connection: newConnection)
        if decision.requiresHelperReload {
            Self.logger.info("On-disk Helper binary upgraded by same signer; initiating graceful self-exit for launchd reload")
            if let reloadCallback = onSelfUpgradeExitRequested {
                DispatchQueue.global(qos: .userInitiated).async {
                    reloadCallback()
                }
            }
            return false
        }
        guard decision.isAuthorized else {
            return false
        }

        let connectionID = UUID()
        let accepted = performTransactionSync { () -> Bool in
            guard !state.isTerminating else {
                return false
            }
            _ = state.activeConnectionIDs.insert(connectionID)
            _ = liveConnectionSetLock.withLock { $0.insert(connectionID) }
            return true
        }

        guard accepted else {
            Self.logger.warning("Rejected XPC connection during daemon termination")
            return false
        }

        let sessionEndpoint = ClientSessionEndpoint(connectionID: connectionID, service: self)
        newConnection.exportedInterface = NSXPCInterface(with: FormaThermalHelperXPCProtocol.self)
        newConnection.exportedObject = sessionEndpoint

        newConnection.interruptionHandler = { [weak self] in
            self?.handleClientConnectionDisconnected(connectionID: connectionID, event: "interrupted")
        }
        newConnection.invalidationHandler = { [weak self] in
            self?.handleClientConnectionDisconnected(connectionID: connectionID, event: "invalidated")
        }

        newConnection.resume()
        Self.logger.info("Accepted authenticated XPC connection \(connectionID.uuidString, privacy: .public)")
        return true
    }

    // MARK: - FormaThermalHelperXPCProtocol (4 Whitelisted Methods Only, Serialized on transactionQueue)

    public func setFanTargetRPM(
        fanIndex: Int,
        targetRPM: Int,
        withReply reply: @escaping @Sendable (Bool, Int, String?) -> Void
    ) {
        handleSetFanTargetRPM(
            callerConnectionID: nil,
            fanIndex: fanIndex,
            targetRPM: targetRPM,
            withReply: reply
        )
    }

    fileprivate func handleSetFanTargetRPM(
        callerConnectionID: UUID?,
        fanIndex: Int,
        targetRPM: Int,
        withReply reply: @escaping @Sendable (Bool, Int, String?) -> Void
    ) {
        transactionQueue.async { [self] in
            executeSetFanTargetRPMOnQueue(
                callerConnectionID: callerConnectionID,
                fanIndex: fanIndex,
                targetRPM: targetRPM,
                withReply: reply
            )
        }
    }

    public func restoreSystemAutoControl(
        withReply reply: @escaping @Sendable (Bool, String?) -> Void
    ) {
        transactionQueue.async { [self] in
            let result = triggerImmediateAutoFallbackOnQueue(reason: .clientRequested)
            switch result {
            case .success:
                reply(true, nil)
            case let .failure(error):
                reply(false, error.localizedDescription)
            }
        }
    }

    public func heartbeat(
        withReply reply: @escaping @Sendable (Bool, Bool, String?) -> Void
    ) {
        handleHeartbeat(callerConnectionID: nil, withReply: reply)
    }

    fileprivate func handleHeartbeat(
        callerConnectionID: UUID?,
        withReply reply: @escaping @Sendable (Bool, Bool, String?) -> Void
    ) {
        transactionQueue.async { [self] in
            executeHeartbeatOnQueue(callerConnectionID: callerConnectionID, withReply: reply)
        }
    }

    public func pingStatus(
        withReply reply: @escaping @Sendable (Bool, Bool, Int, String) -> Void
    ) {
        transactionQueue.async { [self] in
            if state.isTerminating {
                reply(false, false, 0, ThermalHelperConstants.helperVersion)
                return
            }
            let fanCount = state.isSleeping ? 0 : ((try? hardware.readFanCount()) ?? 0)
            reply(true, state.isManualOverrideActive, fanCount, ThermalHelperConstants.helperVersion)
        }
    }

    // MARK: - System Sleep, Wake & Daemon Shutdown Hooks (Synchronous on transactionQueue)

    /// Invoked synchronously by `SystemPowerSleepObserver` BEFORE `IOAllowPowerChange` on `kIOMessageSystemWillSleep`.
    public func handleSystemWillSleep() {
        abortGateLock.withLock { gate in
            gate.isSleeping = true
            gate.epoch &+= 1
        }
        performTransactionSync {
            Self.logger.info("System entering sleep: locking sleep gate and forcing AppleSMC auto control restore")
            state.isSleeping = true
            _ = triggerImmediateAutoFallbackOnQueue(reason: .systemWillSleep, forceHardwareWriteEvenIfIdle: true)
            hardware.close()
        }
    }

    /// Invoked synchronously by `SystemPowerSleepObserver` on `kIOMessageSystemHasPoweredOn` or `kIOMessageSystemWillNotSleep`.
    public func handleSystemDidWake() {
        performTransactionSync {
            guard !state.isTerminating else { return }
            if state.isSleeping {
                state.isSleeping = false
                abortGateLock.withLock { gate in
                    gate.isSleeping = false
                }
                Self.logger.info("System powered on / sleep aborted: cleared Helper sleep gate (staying in auto mode)")
            }
        }
    }

    /// Invoked synchronously on `SIGTERM` / `SIGINT` AFTER `xpcListener.invalidate()` and BEFORE `Darwin.exit(0)`.
    public func handleDaemonTermination() {
        abortGateLock.withLock { gate in
            gate.isTerminating = true
            gate.epoch &+= 1
        }
        performTransactionSync {
            Self.logger.info("Helper daemon terminating: locking irreversible termination gate and restoring AppleSMC auto")
            state.isTerminating = true
            _ = triggerImmediateAutoFallbackOnQueue(reason: .daemonShuttingDown, forceHardwareWriteEvenIfIdle: true)
            hardware.close()
        }
    }

    // MARK: - Serialized Transaction Implementations (Must Run on transactionQueue)

    private func performTransactionSync<T>(_ work: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: Self.txQueueKey) == Self.txQueueMarker {
            return try work()
        }
        return try transactionQueue.sync(execute: work)
    }

    private func isConnectionStillLive(_ callerConnectionID: UUID?) -> Bool {
        guard let callerConnectionID else {
            return true
        }
        guard state.activeConnectionIDs.contains(callerConnectionID) else {
            return false
        }
        return liveConnectionSetLock.withLock { $0.contains(callerConnectionID) }
    }

    private func canProceedWithWrite(expectedEpoch: UInt64, callerConnectionID: UUID?) -> Bool {
        let gateOK = abortGateLock.withLock { gate in
            !gate.isTerminating && !gate.isSleeping && gate.epoch == expectedEpoch
        }
        guard gateOK else {
            return false
        }
        if let callerConnectionID {
            return liveConnectionSetLock.withLock { $0.contains(callerConnectionID) }
        }
        return true
    }

    private func executeSetFanTargetRPMOnQueue(
        callerConnectionID: UUID?,
        fanIndex: Int,
        targetRPM: Int,
        withReply reply: @escaping @Sendable (Bool, Int, String?) -> Void
    ) {
        guard !state.isTerminating else {
            reply(false, 0, "特权温控助手正在退出，已拒绝控速写入并保持自动温控")
            return
        }
        guard !state.isSleeping else {
            reply(false, 0, "系统处于休眠状态，已拒绝控速写入并保持自动温控")
            return
        }
        guard isConnectionStillLive(callerConnectionID) else {
            reply(false, 0, "调用方 XPC 连接已断开，拒绝执行滞留的控速指令")
            return
        }

        // Pre-flight admission / ongoing sensor health check (serialized on transactionQueue).
        let isInitialAdmission = !state.isManualOverrideActive
        switch evaluateSensorHealthOnQueue(isEnteringManualOverride: isInitialAdmission) {
        case .healthy:
            break
        case let .rejectOnly(message):
            // Transient 1st failure while already manual (or failed initial admission without prior manual override):
            // NEVER reset consecutiveSensorFailures and NEVER blindly write a new target RPM!
            reply(false, 0, message)
            return
        case let .fallbackAndReject(reason, message):
            _ = triggerImmediateAutoFallbackOnQueue(reason: reason, forceHardwareWriteEvenIfIdle: false)
            reply(false, 0, message)
            return
        }

        let opEpoch = abortGateLock.withLock { $0.epoch }
        if let callerConnectionID {
            state.inFlightWriteOwners[callerConnectionID, default: 0] += 1
        }

        // Execute hardware write and settle polling on `fanWriteQueue` so `transactionQueue`
        // keeps servicing Watchdog ticks, heartbeats, disconnects, sleep, and termination without starvation.
        fanWriteQueue.async { [self] in
            let writeResult: Result<ClampedFanTarget, Error>
            if !canProceedWithWrite(expectedEpoch: opEpoch, callerConnectionID: callerConnectionID) {
                writeResult = .failure(
                    FormaError.hardwareIOFailed(
                        component: "AppleSMC",
                        code: -13,
                        message: "写入前连接断开、状态回退或系统进入休眠/退出，已中止控速指令"
                    )
                )
            } else {
                do {
                    let clamped = try hardware.setFanTargetRPM(
                        fanIndex: fanIndex,
                        requestedRPM: targetRPM,
                        shouldContinue: { [weak self] in
                            self?.canProceedWithWrite(
                                expectedEpoch: opEpoch,
                                callerConnectionID: callerConnectionID
                            ) ?? false
                        }
                    )
                    writeResult = .success(clamped)
                } catch {
                    writeResult = .failure(error)
                }
            }

            transactionQueue.async { [self] in
                if let callerConnectionID {
                    if let remaining = state.inFlightWriteOwners[callerConnectionID], remaining > 1 {
                        state.inFlightWriteOwners[callerConnectionID] = remaining - 1
                    } else {
                        state.inFlightWriteOwners.removeValue(forKey: callerConnectionID)
                    }
                }

                let stillLive = isConnectionStillLive(callerConnectionID)
                let epochMatches = abortGateLock.withLock { $0.epoch == opEpoch }
                let canCommit = !state.isTerminating && !state.isSleeping && stillLive && epochMatches

                switch writeResult {
                case let .success(clamped):
                    guard canCommit else {
                        if !state.isTerminating,
                           !state.isSleeping,
                           !stillLive,
                           epochMatches,
                           (state.controllingConnectionID == nil || state.controllingConnectionID == callerConnectionID) {
                            _ = triggerImmediateAutoFallbackOnQueue(
                                reason: .xpcDisconnected,
                                forceHardwareWriteEvenIfIdle: true
                            )
                        }
                        reply(false, 0, "写入期间连接断开、触发回退或系统进入休眠/退出，已拒绝提交手动控速")
                        return
                    }

                    let nowUptime = monotonicSeconds()
                    armOrRefreshWatchdogOnQueue(atUptime: nowUptime, controllingConnectionID: callerConnectionID)
                    reply(true, clamped.effectiveRPM, nil)

                case let .failure(error):
                    if !state.isTerminating,
                       !state.isSleeping,
                       !stillLive,
                       epochMatches,
                       (state.controllingConnectionID == nil || state.controllingConnectionID == callerConnectionID) {
                        _ = triggerImmediateAutoFallbackOnQueue(
                            reason: .xpcDisconnected,
                            forceHardwareWriteEvenIfIdle: true
                        )
                    }
                    Self.logger.error("setFanTargetRPM failed: \(error.localizedDescription, privacy: .public)")
                    reply(false, 0, error.localizedDescription)
                }
            }
        }
    }

    private func executeHeartbeatOnQueue(
        callerConnectionID: UUID?,
        withReply reply: @escaping @Sendable (Bool, Bool, String?) -> Void
    ) {
        guard !state.isTerminating, !state.isSleeping else {
            reply(false, false, "系统休眠或助手退出中，已锁定原生自动温控")
            return
        }
        guard state.isManualOverrideActive else {
            reply(true, false, nil)
            return
        }
        if let caller = callerConnectionID,
           let owner = state.controllingConnectionID,
           caller != owner {
            reply(false, true, "当前心跳连接非控制持有者")
            return
        }
        guard isConnectionStillLive(callerConnectionID) else {
            _ = triggerImmediateAutoFallbackOnQueue(reason: .xpcDisconnected)
            reply(false, false, "调用方连接已失效，已回退原生自动温控")
            return
        }

        switch evaluateSensorHealthOnQueue(isEnteringManualOverride: false) {
        case .healthy:
            state.lastHeartbeatUptime = monotonicSeconds()
            reply(true, true, nil)

        case .rejectOnly:
            // Transient 1st sensor failure: keep heartbeat alive once without clearing consecutiveSensorFailures,
            // so the next consecutive failure immediately triggers fallback!
            state.lastHeartbeatUptime = monotonicSeconds()
            reply(true, true, nil)

        case let .fallbackAndReject(reason, message):
            _ = triggerImmediateAutoFallbackOnQueue(reason: reason)
            reply(false, false, message)
        }
    }

    private func handleClientConnectionDisconnected(connectionID: UUID, event: String) {
        // Immediately mark dead in atomic mirror so any concurrent in-flight transaction sees disconnect instantly
        _ = liveConnectionSetLock.withLock { $0.remove(connectionID) }

        transactionQueue.async { [self] in
            state.activeConnectionIDs.remove(connectionID)
            let hasInFlightWrite = (state.inFlightWriteOwners[connectionID] ?? 0) > 0

            guard state.isManualOverrideActive || hasInFlightWrite else {
                return
            }

            // Strictly check that the disconnected connection is the active controlling owner (or an unowned in-flight writer)!
            // Disconnecting an old/idle connection A MUST NEVER kill an override owned by newer connection B.
            let shouldFallback: Bool
            if let owner = state.controllingConnectionID {
                shouldFallback = (owner == connectionID)
            } else {
                shouldFallback = hasInFlightWrite || state.activeConnectionIDs.isEmpty
            }

            Self.logger.warning(
                "XPC client \(connectionID.uuidString, privacy: .public) \(event, privacy: .public); fallbackNeeded=\(shouldFallback)"
            )

            if shouldFallback {
                _ = triggerImmediateAutoFallbackOnQueue(
                    reason: .xpcDisconnected,
                    forceHardwareWriteEvenIfIdle: hasInFlightWrite
                )
            }
        }
    }

    private func armOrRefreshWatchdogOnQueue(atUptime uptime: TimeInterval, controllingConnectionID: UUID?) {
        state.isManualOverrideActive = true
        state.lastHeartbeatUptime = uptime
        // NOTE (QA P0-2): NEVER reset `consecutiveSensorFailures` here; only a verified safe temperature read may reset it!
        if let controllingConnectionID {
            state.controllingConnectionID = controllingConnectionID
        }

        guard state.watchdogTask == nil else {
            return
        }

        state.watchdogGeneration &+= 1
        let generation = state.watchdogGeneration
        let interval = watchdogPollInterval

        let task = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: interval)
                } catch {
                    break
                }
                guard let self, !Task.isCancelled else { break }
                let keepRunning = self.performWatchdogTick(expectedGeneration: generation)
                if !keepRunning {
                    break
                }
            }
        }

        state.watchdogTask = task
    }

    /// Runs atomically on `transactionQueue`. Returns `true` to continue supervising, or `false` once reverted to auto.
    private func performWatchdogTick(expectedGeneration: UInt64) -> Bool {
        performTransactionSync {
            guard state.isManualOverrideActive,
                  !state.isSleeping,
                  !state.isTerminating,
                  state.watchdogGeneration == expectedGeneration
            else {
                return false
            }

            if let owner = state.controllingConnectionID, !isConnectionStillLive(owner) {
                _ = triggerImmediateAutoFallbackOnQueue(reason: .xpcDisconnected)
                return false
            }

            guard let lastUptime = state.lastHeartbeatUptime else {
                _ = triggerImmediateAutoFallbackOnQueue(reason: .heartbeatTimeout)
                return false
            }

            let elapsed = monotonicSeconds() - lastUptime
            if elapsed >= watchdogTimeoutSeconds {
                Self.logger.error(
                    "Watchdog monotonic heartbeat timeout (\(String(format: "%.2f", elapsed), privacy: .public)s >= \(self.watchdogTimeoutSeconds)s); restoring auto control"
                )
                _ = triggerImmediateAutoFallbackOnQueue(reason: .heartbeatTimeout)
                return false
            }

            switch evaluateSensorHealthOnQueue(isEnteringManualOverride: false) {
            case .healthy, .rejectOnly:
                return true
            case let .fallbackAndReject(reason, _):
                _ = triggerImmediateAutoFallbackOnQueue(reason: reason)
                return false
            }
        }
    }

    private enum SensorHealthVerdict {
        case healthy
        case rejectOnly(message: String)
        case fallbackAndReject(reason: WatchdogFallbackReason, message: String)
    }

    private func evaluateSensorHealthOnQueue(isEnteringManualOverride: Bool) -> SensorHealthVerdict {
        do {
            let peak = try hardware.samplePeakDieTemperatureCelsius()
            guard peak.isFinite, peak > SMCDataDecoder.minimumValidCelsius else {
                return handleSensorReadFailureOnQueue(
                    isEnteringManualOverride: isEnteringManualOverride,
                    detail: "温度探头返回无效值"
                )
            }

            // Check emergency over-temperature FIRST (catches >= 105°C AND extreme >= 125°C without discarding!)
            if peak >= emergencyAutoFallbackCelsius {
                Self.logger.error(
                    "Emergency over-temperature (\(String(format: "%.1f", peak), privacy: .public)°C >= \(self.emergencyAutoFallbackCelsius)°C); enforcing AppleSMC auto control"
                )
                if isEnteringManualOverride {
                    // Record & enforce auto protection even on admission attempt
                    return .fallbackAndReject(
                        reason: .emergencyOverTemperature,
                        message: "核心温度已达保护阈值 (\(String(format: "%.1f", peak))°C)，拒绝切入手动控速并锁定自动温控"
                    )
                }
                return .fallbackAndReject(
                    reason: .emergencyOverTemperature,
                    message: "看门狗检测到核心温度超限 (\(String(format: "%.1f", peak))°C)，已自动回退原生 SMC 温控"
                )
            }

            // ONLY reset consecutiveSensorFailures after a genuine, finite, safe (< 105°C) temperature read!
            state.consecutiveSensorFailures = 0
            return .healthy
        } catch {
            Self.logger.warning("Watchdog temperature sample failed: \(error.localizedDescription, privacy: .public)")
            return handleSensorReadFailureOnQueue(
                isEnteringManualOverride: isEnteringManualOverride,
                detail: error.localizedDescription
            )
        }
    }

    private func handleSensorReadFailureOnQueue(
        isEnteringManualOverride: Bool,
        detail: String
    ) -> SensorHealthVerdict {
        state.consecutiveSensorFailures += 1

        // P0-2: First-time admission into manual override requires a valid live temperature reading immediately!
        if isEnteringManualOverride {
            return .rejectOnly(message: "准入温度检查失败（\(detail)），禁止无温度兜底切入手动风扇控速")
        }

        if state.consecutiveSensorFailures >= maxConsecutiveSensorFailures {
            return .fallbackAndReject(
                reason: .sensorAnomalyOrFailure,
                message: "连续 \(state.consecutiveSensorFailures) 次温度探头采样异常，已强制回退原生 SMC 自动温控"
            )
        }

        return .rejectOnly(message: "当前温度采样异常（\(detail)），暂拒更新风扇目标转速")
    }

    @discardableResult
    private func triggerImmediateAutoFallbackOnQueue(
        reason: WatchdogFallbackReason,
        forceHardwareWriteEvenIfIdle: Bool = false
    ) -> Result<Void, Error> {
        abortGateLock.withLock { $0.epoch &+= 1 }

        let wasManual = state.isManualOverrideActive
        let taskToCancel = state.watchdogTask

        state.isManualOverrideActive = false
        state.controllingConnectionID = nil
        state.lastHeartbeatUptime = nil
        state.consecutiveSensorFailures = 0
        state.watchdogGeneration &+= 1
        state.watchdogTask = nil

        taskToCancel?.cancel()

        guard wasManual
            || forceHardwareWriteEvenIfIdle
            || reason == .clientRequested
            || reason == .emergencyOverTemperature
        else {
            return .success(())
        }

        do {
            try hardware.restoreSystemAutoControl()
            let record = WatchdogRestoreRecord(reason: reason, timestamp: wallClockNow(), succeeded: true)
            state.restoreHistory.append(record)
            Self.logger.info("Watchdog fallback (\(reason.rawValue, privacy: .public)) restored SMC auto control")
            return .success(())
        } catch {
            let record = WatchdogRestoreRecord(reason: reason, timestamp: wallClockNow(), succeeded: false)
            state.restoreHistory.append(record)
            Self.logger.critical(
                "CRITICAL: Watchdog fallback (\(reason.rawValue, privacy: .public)) failed to restore SMC auto: \(error.localizedDescription, privacy: .public)"
            )
            return .failure(error)
        }
    }
}
