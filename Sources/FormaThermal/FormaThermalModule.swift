import AppKit
import FormaCore
import Foundation
import os

public final class ThermalActivityTokenBox: @unchecked Sendable {
    public let rawToken: any NSObjectProtocol

    public init(_ rawToken: any NSObjectProtocol) {
        self.rawToken = rawToken
    }
}

public struct ThermalProcessActivityAdapter: Sendable {
    public var begin: @Sendable (_ options: ProcessInfo.ActivityOptions, _ reason: String) -> ThermalActivityTokenBox
    public var end: @Sendable (_ token: ThermalActivityTokenBox) -> Void

    public init(
        begin: @escaping @Sendable (_ options: ProcessInfo.ActivityOptions, _ reason: String) -> ThermalActivityTokenBox,
        end: @escaping @Sendable (_ token: ThermalActivityTokenBox) -> Void
    ) {
        self.begin = begin
        self.end = end
    }

    public static let live = ThermalProcessActivityAdapter(
        begin: { options, reason in
            ThermalActivityTokenBox(ProcessInfo.processInfo.beginActivity(options: options, reason: reason))
        },
        end: { token in
            ProcessInfo.processInfo.endActivity(token.rawToken)
        }
    )
}

private struct ThermalModuleLifecycleBox: @unchecked Sendable {
    var samplingTask: Task<Void, Never>?
    var samplingTaskID: UUID?
    var activeSamplingInterval: Duration?
    var heartbeatTask: Task<Void, Never>?
    var heartbeatTaskID: UUID?
    var activeHeartbeatControlGeneration: UInt64?
    var wakeRecoveryTask: Task<Void, Never>?
    var heartbeatActivityToken: ThermalActivityTokenBox?
    var willSleepObserver: NSObjectProtocol?
    var didWakeObserver: NSObjectProtocol?
    var thermalStateObserver: NSObjectProtocol?
}

private struct SharedNonisolatedCacheState: Sendable {
    var cachedFanCount: Int?
    var cachedHelperStatus: HelperStatus = .notInstalled
    var isSleeping = false
}

public actor FormaThermalModule: FormaModule, ThermalControlling {
    private enum FanTransitionDirection: Sendable, Equatable {
        case rampingUp
        case rampingDown
    }

    private struct ActiveModeTransitionState: Sendable, Equatable {
        let ramp: FanModeTransitionRamp
        let startedUptime: TimeInterval
        var remainingDirectionsByFan: [Int: FanTransitionDirection]
        var pendingFanResolution: Bool
    }

    public nonisolated let moduleID: FormaModuleID = .thermal

    private let eventBus: FormaEventBus
    private let backend: any ThermalHardwareBackend
    private let helperClient: any ThermalHelperControlling
    private let sleepWakeCenter: NotificationCenter
    private let processNotificationCenter: NotificationCenter
    private let popoverSamplingInterval: Duration
    private let detailWindowSamplingInterval: Duration
    private let menuBarSamplingInterval: Duration
    private let activeControlSamplingInterval: Duration
    private let modeTransitionSamplingInterval: Duration
    private let heartbeatInterval: Duration
    private let wakeRecoveryDelay: Duration
    private let transientRetryDelay: Duration
    private let processActivity: ThermalProcessActivityAdapter
    private let monotonicSeconds: @Sendable () -> TimeInterval

    private let lifecycleBox = OSAllocatedUnfairLock(initialState: ThermalModuleLifecycleBox())
    private let sharedCacheLock = OSAllocatedUnfairLock(initialState: SharedNonisolatedCacheState())

    private var moduleEnabled = false
    private var currentRuntimeState: ModuleRuntimeState = .stopped
    private var currentSamplingMode: SamplingMode = .idle
    private var isSystemSleeping = false
    private var sleepWakeGeneration: UInt64 = 0
    /// Monotonic generation token guarding all async `await` boundaries against stale curve activation/update reentrancy.
    private var controlGeneration: UInt64 = 0
    /// Tracks the generation of an in-flight manual/curve activation so a superseded transition never sends a stale auto rollback.
    private var pendingManualControlGeneration: UInt64?
    private var currentControlMode: ThermalControlMode = .systemAuto
    private var preSleepControlMode: ThermalControlMode?
    private var activeCurve: FanCurveProfile?
    private var activeModeTransition: ActiveModeTransitionState?
    private var fixedTargetRPM: Int?
    private var fixedModeEmergencyProtectionActive = false
    private var fixedModeRampingDownFromEmergency = false
    private var consecutiveSensorReadFailures = 0
    private var consecutiveControlWriteFailures = 0
    private var lastAutoFallbackNotice: String?
    private var currentSmoothingProfile: ThermalSmoothingProfile
    private var currentTemperatureAggregation: ThermalTemperatureAggregation
    private var temperatureFilter = ThermalTemperatureEMAFilter()
    private var previousEffectiveCelsius: Double?
    private var lastAppliedTargetRPMByFan: [Int: Int] = [:]
    private var lastFanWriteUptimeByFan: [Int: TimeInterval] = [:]
    private var customCurvesByID: [String: FanCurveProfile] = [:]
    private var latestSnapshot: ThermalSnapshot = .empty
    private var stateSubscribers: [UUID: AsyncStream<ThermalSnapshot>.Continuation] = [:]

    public init(
        eventBus: FormaEventBus = FormaEventBus(),
        backend: any ThermalHardwareBackend = LiveThermalHardwareBackend(),
        helperClient: any ThermalHelperControlling = ThermalHelperXPCClient(),
        initialCustomCurves: [FanCurveProfile] = [],
        initialSmoothingProfile: ThermalSmoothingProfile = .balanced,
        initialTemperatureAggregation: ThermalTemperatureAggregation = .average,
        sleepWakeCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        processNotificationCenter: NotificationCenter = .default,
        popoverSamplingInterval: Duration = .milliseconds(2000),
        detailWindowSamplingInterval: Duration = .milliseconds(1500),
        menuBarSamplingInterval: Duration = .milliseconds(5000),
        activeControlSamplingInterval: Duration = .milliseconds(1200),
        modeTransitionSamplingInterval: Duration = .milliseconds(500),
        heartbeatInterval: Duration = ThermalHelperConstants.defaultHeartbeatInterval,
        wakeRecoveryDelay: Duration = .milliseconds(450),
        transientRetryDelay: Duration = .milliseconds(180),
        processActivity: ThermalProcessActivityAdapter = .live,
        monotonicSeconds: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.eventBus = eventBus
        self.backend = backend
        self.helperClient = helperClient
        self.currentSmoothingProfile = initialSmoothingProfile
        self.currentTemperatureAggregation = initialTemperatureAggregation
        self.sleepWakeCenter = sleepWakeCenter
        self.processNotificationCenter = processNotificationCenter
        self.popoverSamplingInterval = popoverSamplingInterval
        self.detailWindowSamplingInterval = detailWindowSamplingInterval
        self.menuBarSamplingInterval = menuBarSamplingInterval
        self.activeControlSamplingInterval = activeControlSamplingInterval
        self.modeTransitionSamplingInterval = modeTransitionSamplingInterval
        self.heartbeatInterval = heartbeatInterval
        self.wakeRecoveryDelay = wakeRecoveryDelay
        self.transientRetryDelay = transientRetryDelay
        self.processActivity = processActivity
        self.monotonicSeconds = monotonicSeconds

        var curveMap: [String: FanCurveProfile] = [:]
        for profile in initialCustomCurves {
            curveMap[profile.id] = profile
        }
        self.customCurvesByID = curveMap
    }

    deinit {
        Self.teardownNonisolatedResources(
            from: lifecycleBox,
            sleepWakeCenter: sleepWakeCenter,
            processCenter: processNotificationCenter,
            processActivity: processActivity,
            backend: backend
        )
    }

    /// Thread-safe synchronous accessor for `CapabilityProbeDataSource.readFanCount`.
    /// Never opens AppleSMC while the system is sleeping.
    public nonisolated func cachedOrProbedFanCount() -> Int? {
        let current = sharedCacheLock.withLock { $0 }
        if let cached = current.cachedFanCount {
            return cached
        }
        guard !current.isSleeping else {
            return nil
        }
        guard let probed = backend.readFanCount() else {
            return nil
        }
        return sharedCacheLock.withLock { latest in
            if latest.isSleeping {
                // Raced with willSleep: immediately re-close backend so no handle stays open during sleep
                backend.close()
                return latest.cachedFanCount
            }
            latest.cachedFanCount = probed
            return probed
        }
    }

    /// Thread-safe synchronous accessor for `CapabilityProbeDataSource.readHelperStatus`.
    public nonisolated func cachedHelperStatus() -> HelperStatus {
        sharedCacheLock.withLock { $0.cachedHelperStatus }
    }

    // MARK: - Curve Registry (Presets & Custom Curves)

    public static var builtInPresets: [FanCurveProfile] {
        [
            .activeCooling,
            .maxPerformance
        ]
    }

    public func upsertCustomCurve(_ profile: FanCurveProfile) async throws {
        customCurvesByID[profile.id] = profile

        if case let .customCurve(identifier) = currentControlMode,
           identifier == profile.id || identifier == profile.name {
            let curveChanged = (activeCurve != profile)
            activeCurve = profile
            previousEffectiveCelsius = nil
            lastFanWriteUptimeByFan.removeAll()
            temperatureFilter.reset()
            if curveChanged {
                activeModeTransition = ActiveModeTransitionState(
                    ramp: profile.resolvedTransitionRamp(fallbackSmoothingProfile: currentSmoothingProfile),
                    startedUptime: monotonicSeconds(),
                    remainingDirectionsByFan: [:],
                    pendingFanResolution: true
                )
            }
            if moduleEnabled && !isSystemSleeping {
                _ = await performHardwareSample(allowWhenIdle: true)
            }
        }
    }

    public func removeCustomCurve(id: String) async throws {
        let removed = customCurvesByID.removeValue(forKey: id)
        if case let .customCurve(identifier) = currentControlMode,
           identifier == id || (removed != nil && identifier == removed?.name) {
            try await restoreSystemAutoControl()
        }
    }

    public func availableCustomCurves() -> [FanCurveProfile] {
        customCurvesByID.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public func activeCurveProfile() -> FanCurveProfile? {
        activeCurve
    }

    // MARK: - FormaModule

    public var isEnabled: Bool {
        moduleEnabled
    }

    public var runtimeState: ModuleRuntimeState {
        currentRuntimeState
    }

    public var descriptor: FormaModuleDescriptor {
        let summary: String
        if !moduleEnabled {
            summary = "模块未启动"
        } else {
            let sensorCount = latestSnapshot.sensors.count
            let knownFanCount = sharedCacheLock.withLock { $0.cachedFanCount }
            let fanPart: String
            if let firstFan = latestSnapshot.fans.first {
                if latestSnapshot.fans.count == 1 {
                    fanPart = "风扇 \(firstFan.currentRPM) RPM"
                } else {
                    fanPart = "\(latestSnapshot.fans.count) 枚风扇在线"
                }
            } else if knownFanCount == 0 {
                fanPart = "无风扇被动散热"
            } else if !latestSnapshot.smcConnected {
                fanPart = "SMC 受限（IOHID 降级只读）"
            } else {
                fanPart = "只读监测就绪"
            }

            let cadencePart: String
            if currentControlMode != .systemAuto {
                cadencePart = "\(currentControlMode.displayName) · 看门狗保活中"
            } else if currentSamplingMode == .idle {
                cadencePart = "空闲 0 轮询"
            } else {
                cadencePart = "按需采样中"
            }
            summary = "\(fanPart) · \(sensorCount) 路温度探头 · \(cadencePart)"
        }

        return FormaModuleDescriptor(
            id: .thermal,
            state: currentRuntimeState,
            milestoneTag: "THRM-005",
            statusSummary: summary
        )
    }

    public func start() async throws {
        moduleEnabled = true
        sleepWakeGeneration &+= 1
        controlGeneration &+= 1
        isSystemSleeping = false
        sharedCacheLock.withLock { $0.isSleeping = false }
        installSystemObserversIfNeeded()
        await installHelperDisconnectHandler()

        guard moduleEnabled, !isSystemSleeping else { return }
        _ = await performHardwareSample(allowWhenIdle: true)
        reconcileSamplingAndHeartbeatLoops()
    }

    public func stop() async {
        let wasManual = (currentControlMode != .systemAuto)
        moduleEnabled = false
        sleepWakeGeneration &+= 1
        controlGeneration &+= 1
        pendingManualControlGeneration = nil
        isSystemSleeping = false
        currentSamplingMode = .idle
        currentControlMode = .systemAuto
        preSleepControlMode = nil
        activeCurve = nil
        activeModeTransition = nil
        fixedTargetRPM = nil
        fixedModeEmergencyProtectionActive = false
        fixedModeRampingDownFromEmergency = false
        consecutiveSensorReadFailures = 0
        consecutiveControlWriteFailures = 0
        lastAutoFallbackNotice = nil
        previousEffectiveCelsius = nil
        lastAppliedTargetRPMByFan.removeAll()
        lastFanWriteUptimeByFan.removeAll()
        temperatureFilter.reset()
        sharedCacheLock.withLock { $0.isSleeping = false }

        Self.teardownNonisolatedResources(
            from: lifecycleBox,
            sleepWakeCenter: sleepWakeCenter,
            processCenter: processNotificationCenter,
            processActivity: processActivity,
            backend: backend
        )

        if wasManual {
            try? await helperClient.restoreSystemAutoControl()
            await eventBus.publish(.thermalStateChanged(.systemAuto))
        }
        await helperClient.setDisconnectHandler(nil)
        await helperClient.disconnect()

        let updated = ThermalSnapshot(
            sensors: latestSnapshot.sensors,
            fans: latestSnapshot.fans,
            mode: .systemAuto,
            helperStatus: latestSnapshot.helperStatus,
            thermalPressure: latestSnapshot.thermalPressure,
            smcConnected: latestSnapshot.smcConnected,
            iohidSensorCount: latestSnapshot.iohidSensorCount,
            smoothedDrivingCelsius: nil,
            smoothingProfile: currentSmoothingProfile,
            temperatureAggregation: currentTemperatureAggregation,
            timestamp: Date()
        )
        latestSnapshot = updated

        let activeContinuations = Array(stateSubscribers.values)
        stateSubscribers.removeAll()
        for continuation in activeContinuations {
            continuation.finish()
        }

        await transitionRuntimeState(to: .stopped)
    }

    public func setSamplingMode(_ mode: SamplingMode) async {
        guard currentSamplingMode != mode else { return }
        currentSamplingMode = mode
        FormaLogger.thermal.debug("Thermal sampling mode updated to \(mode.rawValue, privacy: .public)")

        guard moduleEnabled else {
            cancelSamplingTaskOnly()
            return
        }

        reconcileSamplingAndHeartbeatLoops()
    }

    // MARK: - ThermalControlling

    public func currentSnapshot() async -> ThermalSnapshot {
        latestSnapshot
    }

    public func helperStatus() async -> HelperStatus {
        let status = await helperClient.currentHelperStatus()
        sharedCacheLock.withLock { $0.cachedHelperStatus = status }
        if latestSnapshot.helperStatus != status {
            let updated = ThermalSnapshot(
                sensors: latestSnapshot.sensors,
                fans: latestSnapshot.fans,
                mode: latestSnapshot.mode,
                helperStatus: status,
                thermalPressure: latestSnapshot.thermalPressure,
                smcConnected: latestSnapshot.smcConnected,
                iohidSensorCount: latestSnapshot.iohidSensorCount,
                smoothedDrivingCelsius: temperatureFilter.smoothedCelsius,
                smoothingProfile: currentSmoothingProfile,
                temperatureAggregation: currentTemperatureAggregation,
                lastAutoFallbackNotice: lastAutoFallbackNotice,
                timestamp: Date()
            )
            latestSnapshot = updated
            broadcastSnapshot(updated)
        }
        return status
    }

    public func registerPrivilegedHelper() async throws -> HelperStatus {
        let status = try await helperClient.registerDaemon()
        sharedCacheLock.withLock { $0.cachedHelperStatus = status }
        let updated = ThermalSnapshot(
            sensors: latestSnapshot.sensors,
            fans: latestSnapshot.fans,
            mode: latestSnapshot.mode,
            helperStatus: status,
            thermalPressure: latestSnapshot.thermalPressure,
            smcConnected: latestSnapshot.smcConnected,
            iohidSensorCount: latestSnapshot.iohidSensorCount,
            smoothedDrivingCelsius: temperatureFilter.smoothedCelsius,
            smoothingProfile: currentSmoothingProfile,
            temperatureAggregation: currentTemperatureAggregation,
            lastAutoFallbackNotice: lastAutoFallbackNotice,
            timestamp: Date()
        )
        latestSnapshot = updated
        broadcastSnapshot(updated)
        return status
    }

    public func readSnapshot() async throws -> ThermalSnapshot {
        guard moduleEnabled else {
            if sharedCacheLock.withLock({ $0.isSleeping }) {
                return latestSnapshot
            }
            // Allow one-shot read if invoked directly while not sleeping
            let raw = await backend.sampleRawStateAsync()
            let helperState = await helperClient.currentHelperStatus()
            sharedCacheLock.withLock { cache in
                if let count = raw.fanCount {
                    cache.cachedFanCount = count
                }
                cache.cachedHelperStatus = helperState
            }
            let oneShotSample = ThermalTemperatureEMAFilter.aggregate(
                for: activeCurve?.sensorCategory ?? .cpu,
                aggregation: currentTemperatureAggregation,
                in: raw.sensors
            )
            let oneShot = ThermalSnapshot(
                sensors: raw.sensors,
                fans: raw.fans,
                mode: currentControlMode,
                helperStatus: helperState,
                thermalPressure: raw.thermalPressure,
                smcConnected: raw.smcConnected,
                iohidSensorCount: raw.iohidSensorCount,
                smoothedDrivingCelsius: oneShotSample?.drivingCelsius,
                smoothingProfile: currentSmoothingProfile,
                temperatureAggregation: currentTemperatureAggregation,
                lastAutoFallbackNotice: lastAutoFallbackNotice,
                timestamp: raw.timestamp
            )
            latestSnapshot = oneShot
            return oneShot
        }

        guard !isSystemSleeping else {
            return latestSnapshot
        }
        return await performHardwareSample(allowWhenIdle: true)
    }

    public func setSmoothingProfile(_ profile: ThermalSmoothingProfile) async {
        guard currentSmoothingProfile != profile else { return }
        currentSmoothingProfile = profile
        FormaLogger.thermal.info("Thermal smoothing profile updated to \(profile.rawValue, privacy: .public)")
        publishUpdatedSettingsSnapshot()
    }

    public func setTemperatureAggregation(_ aggregation: ThermalTemperatureAggregation) async {
        guard currentTemperatureAggregation != aggregation else { return }
        currentTemperatureAggregation = aggregation
        temperatureFilter.reset()
        previousEffectiveCelsius = nil
        lastFanWriteUptimeByFan.removeAll()
        FormaLogger.thermal.info("Thermal temperature aggregation updated to \(aggregation.rawValue, privacy: .public)")

        if moduleEnabled && !isSystemSleeping {
            _ = await performHardwareSample(allowWhenIdle: currentControlMode != .systemAuto)
        } else {
            publishUpdatedSettingsSnapshot()
        }
    }

    private func publishUpdatedSettingsSnapshot() {
        let updated = ThermalSnapshot(
            sensors: latestSnapshot.sensors,
            fans: latestSnapshot.fans,
            mode: latestSnapshot.mode,
            helperStatus: latestSnapshot.helperStatus,
            thermalPressure: latestSnapshot.thermalPressure,
            smcConnected: latestSnapshot.smcConnected,
            iohidSensorCount: latestSnapshot.iohidSensorCount,
            smoothedDrivingCelsius: temperatureFilter.smoothedCelsius,
            smoothingProfile: currentSmoothingProfile,
            temperatureAggregation: currentTemperatureAggregation,
            lastAutoFallbackNotice: lastAutoFallbackNotice,
            timestamp: Date()
        )
        latestSnapshot = updated
        broadcastSnapshot(updated)
    }

    public func setMode(_ mode: ThermalControlMode) async throws {
        switch mode {
        case .systemAuto:
            try await restoreSystemAutoControl()

        case let .preset(presetIdentifier):
            guard moduleEnabled else {
                throw FormaError.moduleUnavailable(.thermal, reason: "温控模块尚未启动，请先调用 start() 再切换风扇控速模式")
            }
            guard !isSystemSleeping else {
                throw FormaError.moduleUnavailable(.thermal, reason: "系统处于休眠流程中，禁止开启手动风扇控速")
            }
            if ThermalPresetID.isLegacySilentPreset(presetIdentifier) {
                let canonicalPreset = ThermalPresetID.canonicalID(for: presetIdentifier)
                FormaLogger.thermal.info("Legacy silent preset (\(canonicalPreset, privacy: .public)) mapped to systemAuto")
                try await restoreSystemAutoControl()
                return
            }
            let resolvedCurve = try resolvePresetCurve(presetIdentifier)
            try await activateClosedLoopCurveControl(mode: mode, profile: resolvedCurve, isWakeRecovery: false)

        case let .customCurve(curveIdentifier):
            guard moduleEnabled else {
                throw FormaError.moduleUnavailable(.thermal, reason: "温控模块尚未启动，请先调用 start() 再切换风扇控速模式")
            }
            guard !isSystemSleeping else {
                throw FormaError.moduleUnavailable(.thermal, reason: "系统处于休眠流程中，禁止开启手动风扇控速")
            }
            let resolvedCurve = try resolveCustomCurve(curveIdentifier)
            try await activateClosedLoopCurveControl(mode: mode, profile: resolvedCurve, isWakeRecovery: false)

        case let .fixedRPM(requestedRPM):
            guard moduleEnabled else {
                throw FormaError.moduleUnavailable(.thermal, reason: "温控模块尚未启动，请先调用 start() 再切换风扇控速模式")
            }
            guard !isSystemSleeping else {
                throw FormaError.moduleUnavailable(.thermal, reason: "系统处于休眠流程中，禁止开启手动风扇控速")
            }
            try await activateFixedRPMControl(requestedRPM: requestedRPM, isWakeRecovery: false)
        }
    }

    public func restoreSystemAutoControl() async throws {
        let wasManual = (currentControlMode != .systemAuto)
        controlGeneration &+= 1
        let expectedControlGen = controlGeneration
        pendingManualControlGeneration = nil

        cancelHeartbeatTaskOnly()
        releaseHeartbeatActivityIfNeeded()
        currentControlMode = .systemAuto
        preSleepControlMode = nil
        activeCurve = nil
        activeModeTransition = nil
        fixedTargetRPM = nil
        fixedModeEmergencyProtectionActive = false
        fixedModeRampingDownFromEmergency = false
        consecutiveSensorReadFailures = 0
        consecutiveControlWriteFailures = 0
        lastAutoFallbackNotice = nil
        previousEffectiveCelsius = nil
        lastAppliedTargetRPMByFan.removeAll()
        lastFanWriteUptimeByFan.removeAll()

        // Immediately halt idle closed-loop polling BEFORE any XPC suspension so throwing XPC calls never leak timers!
        reconcileSamplingAndHeartbeatLoops()

        var helperRestoreError: Error?
        let helperState = await helperClient.currentHelperStatus()
        if controlGeneration == expectedControlGen, (wasManual || helperState == .connected) {
            do {
                try await helperClient.restoreSystemAutoControl()
            } catch {
                helperRestoreError = error
            }
        }

        // Only update loops/snapshot if a newer concurrent setMode didn't supersede this call while suspended
        if controlGeneration == expectedControlGen {
            reconcileSamplingAndHeartbeatLoops()
            await eventBus.publish(.thermalStateChanged(.systemAuto))

            if moduleEnabled && !isSystemSleeping {
                _ = await performHardwareSample(allowWhenIdle: true)
            } else {
                let refreshedHelper = await helperClient.currentHelperStatus()
                sharedCacheLock.withLock { $0.cachedHelperStatus = refreshedHelper }
                let updated = ThermalSnapshot(
                    sensors: latestSnapshot.sensors,
                    fans: latestSnapshot.fans,
                    mode: .systemAuto,
                    helperStatus: refreshedHelper,
                    thermalPressure: latestSnapshot.thermalPressure,
                    smcConnected: latestSnapshot.smcConnected,
                    iohidSensorCount: latestSnapshot.iohidSensorCount,
                    smoothedDrivingCelsius: temperatureFilter.smoothedCelsius,
                    smoothingProfile: currentSmoothingProfile,
                    temperatureAggregation: currentTemperatureAggregation,
                    timestamp: Date()
                )
                latestSnapshot = updated
                broadcastSnapshot(updated)
            }
        }

        if let helperRestoreError {
            throw helperRestoreError
        }
    }

    public func stateUpdates() async -> AsyncStream<ThermalSnapshot> {
        let id = UUID()
        var capturedContinuation: AsyncStream<ThermalSnapshot>.Continuation?
        let stream = AsyncStream<ThermalSnapshot>(bufferingPolicy: .bufferingNewest(16)) { continuation in
            capturedContinuation = continuation
        }
        if let continuation = capturedContinuation {
            stateSubscribers[id] = continuation
            continuation.onTermination = { @Sendable [weak self] _ in
                Task {
                    await self?.removeStateSubscriber(id: id)
                }
            }
        }
        return stream
    }

    // MARK: - Active Closed-Loop Curve Control & Watchdog Heartbeat

    private func resolvePresetCurve(_ key: String) throws -> FanCurveProfile {
        let canonicalID = ThermalPresetID.canonicalID(for: key)
        if let matched = Self.builtInPresets.first(where: { $0.id == canonicalID }) {
            return matched
        }
        throw FormaError.invalidParameter("未知的预设温控方案：\(key)")
    }

    /// Validates every fan's hardware bounds up front, clamps each fan strictly to its own `[F{i}Mn, F{i}Mx]`,
    /// and derives `canonicalFixedRPM` from the machine's full validated fan envelope `[min(F{i}Mn), max(F{i}Mx)]`
    /// so `fixedTargetRPM` is order-independent and stays consistent across initial activation and steady-state ticks.
    private static func resolveFixedRPMPlan(
        requestedRPM: Int,
        fans: [FanReading]
    ) throws -> (canonicalFixedRPM: Int, entries: [(fan: FanReading, clamped: ClampedFanTarget)]) {
        var entries: [(fan: FanReading, clamped: ClampedFanTarget)] = []
        entries.reserveCapacity(fans.count)
        var envelopeMin = Int.max
        var envelopeMax = Int.min

        for fan in fans {
            let clamped = try ThermalSafetyClamper.clamp(
                requestedRPM: requestedRPM,
                minimumSafeRPM: fan.minimumSafeRPM,
                maximumSafeRPM: fan.maximumSafeRPM
            )
            entries.append((fan: fan, clamped: clamped))
            envelopeMin = min(envelopeMin, clamped.minimumSafeRPM)
            envelopeMax = max(envelopeMax, clamped.maximumSafeRPM)
        }

        let canonicalFixedRPM = min(max(requestedRPM, envelopeMin), envelopeMax)
        return (canonicalFixedRPM, entries)
    }

    private func resolveCustomCurve(_ key: String) throws -> FanCurveProfile {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if let direct = customCurvesByID[trimmed] {
            return direct
        }
        if let byName = customCurvesByID.values.first(where: { $0.name == trimmed }) {
            return byName
        }
        throw FormaError.invalidParameter("未找到自定义温控曲线：\(key)")
    }

    private func isControlTransitionStillValid(
        expectedSleepGen: UInt64,
        expectedControlGen: UInt64
    ) -> Bool {
        moduleEnabled
            && !isSystemSleeping
            && sleepWakeGeneration == expectedSleepGen
            && controlGeneration == expectedControlGen
    }

    private static func hasSettledDuringTransition(
        appliedRPM: Int,
        targetGoal: Int,
        safeMin: Int,
        safeMax: Int,
        deadbandRPM: Int
    ) -> Bool {
        if targetGoal == safeMin || targetGoal == safeMax {
            return appliedRPM == targetGoal
        }
        let tolerance = max(deadbandRPM, 40)
        return abs(targetGoal - appliedRPM) <= tolerance
    }

    private func activateClosedLoopCurveControl(
        mode: ThermalControlMode,
        profile: FanCurveProfile,
        isWakeRecovery: Bool = false
    ) async throws {
        let isRedundantSameCurve = !isWakeRecovery && currentControlMode == mode && activeCurve == profile
        controlGeneration &+= 1
        let expectedControlGen = controlGeneration
        let expectedSleepGen = sleepWakeGeneration
        pendingManualControlGeneration = expectedControlGen
        defer {
            if pendingManualControlGeneration == expectedControlGen {
                pendingManualControlGeneration = nil
            }
        }
        if !isWakeRecovery {
            preSleepControlMode = nil
        }

        await installHelperDisconnectHandler()
        guard isControlTransitionStillValid(expectedSleepGen: expectedSleepGen, expectedControlGen: expectedControlGen) else {
            throw FormaError.moduleUnavailable(.thermal, reason: "温控状态在切换期间已变更，取消激活手动控速")
        }

        // Step 1: Require verified privileged XPC Helper connection (never fake mode switch!)
        let ping = try await helperClient.connectAndPing()
        guard isControlTransitionStillValid(expectedSleepGen: expectedSleepGen, expectedControlGen: expectedControlGen) else {
            throw FormaError.moduleUnavailable(.thermal, reason: "握手期间模块已休眠、停止或切回自动")
        }
        guard ping.isReachable else {
            throw FormaError.helperConnectionFailed(reason: "特权温控助手握手未就绪")
        }

        // Step 2: Sample fresh hardware state and verify fans + valid temperature sensors exist
        let raw = await backend.sampleRawStateAsync()
        guard isControlTransitionStillValid(expectedSleepGen: expectedSleepGen, expectedControlGen: expectedControlGen) else {
            backend.close()
            throw FormaError.moduleUnavailable(.thermal, reason: "采样期间模块已休眠、停止或切回自动")
        }

        if let count = raw.fanCount {
            sharedCacheLock.withLock { $0.cachedFanCount = count }
        }
        guard raw.fanCount != 0 else {
            throw FormaError.capabilityUnsupported("当前机型无主动风扇，不支持风扇曲线调速")
        }
        guard raw.smcConnected, !raw.fans.isEmpty else {
            throw FormaError.hardwareIOFailed(
                component: "AppleSMC",
                code: -1,
                message: "未能读取到有效风扇状态，禁止盲目启用自定义调速"
            )
        }
        guard let tempSample = ThermalTemperatureEMAFilter.aggregate(
            for: profile.sensorCategory,
            aggregation: currentTemperatureAggregation,
            in: raw.sensors
        ) else {
            throw FormaError.hardwareIOFailed(
                component: "ThermalSensor",
                code: -2,
                message: "未能读取到有效温度传感器读数，拒绝进入手动调速"
            )
        }

        let nowUptime = monotonicSeconds()
        var nextFilter = isRedundantSameCurve ? temperatureFilter : ThermalTemperatureEMAFilter()
        let smoothedCelsius = nextFilter.update(
            rawDrivingCelsius: tempSample.drivingCelsius,
            atUptime: nowUptime,
            profile: currentSmoothingProfile
        )
        let isInstantEmergency = ThermalSafetyClamper.shouldForceEmergencyMax(
            celsius: tempSample.instantPeakCelsius,
            emergencyThresholdCelsius: profile.emergencyThresholdCelsius
        )
        let resolvedTransitionRamp = profile.resolvedTransitionRamp(fallbackSmoothingProfile: currentSmoothingProfile)
        let stepZeroTransitionRamp: FanModeTransitionRamp? = isRedundantSameCurve
            ? activeModeTransition?.ramp
            : resolvedTransitionRamp
        let quantizationStep = max(currentSmoothingProfile.stepQuantizationRPM, 10)

        // Step 3: Evaluate & apply clamped target RPM to all active fans through Helper
        var appliedTargets: [Int: Int] = [:]
        var appliedWriteTimes: [Int: TimeInterval] = [:]
        var nextEffectiveCelsius: Double?
        var remainingTransitionDirections: [Int: FanTransitionDirection] = [:]

        do {
            for fan in raw.fans {
                let evaluation = try profile.evaluate(
                    currentCelsius: smoothedCelsius,
                    previousEffectiveCelsius: isRedundantSameCurve ? previousEffectiveCelsius : nil,
                    minimumSafeRPM: fan.minimumSafeRPM,
                    maximumSafeRPM: fan.maximumSafeRPM
                )
                let safeMin = max(fan.minimumSafeRPM, ThermalSafetyClamper.absoluteHardwareFloorRPM)
                let safeMax = max(fan.maximumSafeRPM, safeMin)
                let physicalStartRPM = min(max(fan.currentRPM, safeMin), safeMax)
                let startRPM = isRedundantSameCurve
                    ? (lastAppliedTargetRPMByFan[fan.index] ?? physicalStartRPM)
                    : physicalStartRPM
                let isFanEmergency = isInstantEmergency || evaluation.triggeredEmergencyProtection
                let clampedDesired = min(max(evaluation.target.effectiveRPM, safeMin), safeMax)
                let targetGoal = FanSpeedRampLimiter.quantize(
                    clampedDesired,
                    targetGoal: clampedDesired,
                    safeMin: safeMin,
                    safeMax: safeMax,
                    step: quantizationStep
                )
                let decision = FanSpeedRampLimiter.computeNextTarget(
                    desiredRPM: evaluation.target.effectiveRPM,
                    lastAppliedRPM: startRPM,
                    minimumSafeRPM: fan.minimumSafeRPM,
                    maximumSafeRPM: fan.maximumSafeRPM,
                    isEmergency: isFanEmergency,
                    elapsedSinceLastWrite: nil,
                    profile: currentSmoothingProfile,
                    transitionRamp: stepZeroTransitionRamp
                )
                let helperClampedRPM = try await helperClient.setFanTargetRPM(
                    fanIndex: fan.index,
                    targetRPM: decision.targetRPM
                )
                guard isControlTransitionStillValid(
                    expectedSleepGen: expectedSleepGen,
                    expectedControlGen: expectedControlGen
                ) else {
                    throw FormaError.moduleUnavailable(
                        .thermal,
                        reason: "下发风扇转速期间模块已停止、休眠或状态已变更"
                    )
                }
                appliedTargets[fan.index] = helperClampedRPM
                appliedWriteTimes[fan.index] = monotonicSeconds()
                nextEffectiveCelsius = evaluation.evaluatedCelsius

                if !isRedundantSameCurve, !isFanEmergency,
                   !Self.hasSettledDuringTransition(
                       appliedRPM: helperClampedRPM,
                       targetGoal: targetGoal,
                       safeMin: safeMin,
                       safeMax: safeMax,
                       deadbandRPM: currentSmoothingProfile.deadbandRPM
                   ) {
                    if targetGoal > helperClampedRPM {
                        remainingTransitionDirections[fan.index] = .rampingUp
                    } else if targetGoal < helperClampedRPM {
                        remainingTransitionDirections[fan.index] = .rampingDown
                    }
                }
            }
        } catch {
            if shouldRollbackHelperAfterActivationFailure(expectedControlGen: expectedControlGen) {
                try? await helperClient.restoreSystemAutoControl()
            }
            throw error
        }

        let nextModeTransition: ActiveModeTransitionState?
        if isRedundantSameCurve {
            nextModeTransition = activeModeTransition
        } else if !remainingTransitionDirections.isEmpty {
            nextModeTransition = ActiveModeTransitionState(
                ramp: resolvedTransitionRamp,
                startedUptime: nowUptime,
                remainingDirectionsByFan: remainingTransitionDirections,
                pendingFanResolution: false
            )
        } else {
            nextModeTransition = nil
        }

        // Step 4: Commit active control state, start 1.5s watchdog heartbeat + closed-loop sampling
        currentControlMode = mode
        preSleepControlMode = nil
        activeCurve = profile
        activeModeTransition = nextModeTransition
        fixedTargetRPM = nil
        fixedModeEmergencyProtectionActive = false
        fixedModeRampingDownFromEmergency = false
        consecutiveSensorReadFailures = 0
        consecutiveControlWriteFailures = 0
        lastAutoFallbackNotice = nil
        temperatureFilter = nextFilter
        previousEffectiveCelsius = nextEffectiveCelsius
        lastAppliedTargetRPMByFan = appliedTargets
        lastFanWriteUptimeByFan = appliedWriteTimes
        sharedCacheLock.withLock { $0.cachedHelperStatus = .connected }

        let updatedFans = raw.fans.map { fan in
            FanReading(
                index: fan.index,
                currentRPM: fan.currentRPM,
                minimumSafeRPM: fan.minimumSafeRPM,
                maximumSafeRPM: fan.maximumSafeRPM,
                targetRPM: appliedTargets[fan.index] ?? fan.targetRPM,
                rawModeCode: 1
            )
        }

        let snapshot = ThermalSnapshot(
            sensors: raw.sensors,
            fans: updatedFans,
            mode: mode,
            helperStatus: .connected,
            thermalPressure: raw.thermalPressure,
            smcConnected: raw.smcConnected,
            iohidSensorCount: raw.iohidSensorCount,
            smoothedDrivingCelsius: smoothedCelsius,
            smoothingProfile: currentSmoothingProfile,
            temperatureAggregation: currentTemperatureAggregation,
            lastAutoFallbackNotice: nil,
            timestamp: raw.timestamp
        )
        latestSnapshot = snapshot
        broadcastSnapshot(snapshot)

        await eventBus.publish(.thermalStateChanged(mode))
        guard isControlTransitionStillValid(expectedSleepGen: expectedSleepGen, expectedControlGen: expectedControlGen) else {
            return
        }
        reconcileSamplingAndHeartbeatLoops(deferInitialSample: true)
    }

    private func activateFixedRPMControl(
        requestedRPM: Int,
        isWakeRecovery: Bool = false
    ) async throws {
        controlGeneration &+= 1
        let expectedControlGen = controlGeneration
        let expectedSleepGen = sleepWakeGeneration
        pendingManualControlGeneration = expectedControlGen
        defer {
            if pendingManualControlGeneration == expectedControlGen {
                pendingManualControlGeneration = nil
            }
        }
        if !isWakeRecovery {
            preSleepControlMode = nil
        }

        await installHelperDisconnectHandler()
        guard isControlTransitionStillValid(expectedSleepGen: expectedSleepGen, expectedControlGen: expectedControlGen) else {
            throw FormaError.moduleUnavailable(.thermal, reason: "温控状态在切换期间已变更，取消激活固定转速")
        }

        let ping = try await helperClient.connectAndPing()
        guard isControlTransitionStillValid(expectedSleepGen: expectedSleepGen, expectedControlGen: expectedControlGen) else {
            throw FormaError.moduleUnavailable(.thermal, reason: "握手期间模块已休眠、停止或切回自动")
        }
        guard ping.isReachable else {
            throw FormaError.helperConnectionFailed(reason: "特权温控助手握手未就绪")
        }

        let raw = await backend.sampleRawStateAsync()
        guard isControlTransitionStillValid(expectedSleepGen: expectedSleepGen, expectedControlGen: expectedControlGen) else {
            backend.close()
            throw FormaError.moduleUnavailable(.thermal, reason: "采样期间模块已休眠、停止或切回自动")
        }

        if let count = raw.fanCount {
            sharedCacheLock.withLock { $0.cachedFanCount = count }
        }
        guard raw.fanCount != 0 else {
            throw FormaError.capabilityUnsupported("当前机型无主动风扇，不支持固定转速控制")
        }
        guard raw.smcConnected, !raw.fans.isEmpty else {
            throw FormaError.hardwareIOFailed(
                component: "AppleSMC",
                code: -1,
                message: "未能读取到有效风扇状态，禁止盲目启用固定转速"
            )
        }
        guard let tempSample = ThermalTemperatureEMAFilter.aggregate(
            for: .cpu,
            aggregation: currentTemperatureAggregation,
            in: raw.sensors
        ) else {
            throw FormaError.hardwareIOFailed(
                component: "ThermalSensor",
                code: -2,
                message: "未能读取到有效温度传感器读数，拒绝进入固定转速模式"
            )
        }

        let emergencyTriggered = ThermalSafetyClamper.shouldForceEmergencyMax(
            celsius: tempSample.instantPeakCelsius,
            emergencyThresholdCelsius: ThermalSafetyClamper.defaultEmergencyMaxCelsius
        )

        let fixedPlan = try Self.resolveFixedRPMPlan(requestedRPM: requestedRPM, fans: raw.fans)
        let canonicalFixedRPM = fixedPlan.canonicalFixedRPM
        var appliedTargets: [Int: Int] = [:]
        var appliedWriteTimes: [Int: TimeInterval] = [:]

        do {
            for entry in fixedPlan.entries {
                let fan = entry.fan
                let clamped = entry.clamped
                let safeMin = max(fan.minimumSafeRPM, ThermalSafetyClamper.absoluteHardwareFloorRPM)
                let safeMax = max(fan.maximumSafeRPM, safeMin)
                // Manual fixed RPM applies immediately to each fan's clamped target (or F{i}Mx if emergency overheat is active).
                let immediateTargetRPM = emergencyTriggered ? safeMax : clamped.effectiveRPM
                let helperClampedRPM = try await helperClient.setFanTargetRPM(
                    fanIndex: fan.index,
                    targetRPM: immediateTargetRPM
                )
                guard isControlTransitionStillValid(
                    expectedSleepGen: expectedSleepGen,
                    expectedControlGen: expectedControlGen
                ) else {
                    throw FormaError.moduleUnavailable(
                        .thermal,
                        reason: "下发固定转速期间模块已停止、休眠或状态已变更"
                    )
                }
                appliedTargets[fan.index] = helperClampedRPM
                appliedWriteTimes[fan.index] = monotonicSeconds()
            }
        } catch {
            if shouldRollbackHelperAfterActivationFailure(expectedControlGen: expectedControlGen) {
                try? await helperClient.restoreSystemAutoControl()
            }
            throw error
        }

        let nowUptime = monotonicSeconds()
        let smoothed = temperatureFilter.update(
            rawDrivingCelsius: tempSample.drivingCelsius,
            atUptime: nowUptime,
            profile: currentSmoothingProfile
        )

        let committedMode: ThermalControlMode = .fixedRPM(canonicalFixedRPM)
        currentControlMode = committedMode
        preSleepControlMode = nil
        activeCurve = nil
        activeModeTransition = nil
        fixedTargetRPM = canonicalFixedRPM
        fixedModeEmergencyProtectionActive = emergencyTriggered
        fixedModeRampingDownFromEmergency = false
        consecutiveSensorReadFailures = 0
        consecutiveControlWriteFailures = 0
        lastAutoFallbackNotice = nil
        previousEffectiveCelsius = nil
        lastAppliedTargetRPMByFan = appliedTargets
        lastFanWriteUptimeByFan = appliedWriteTimes
        sharedCacheLock.withLock { $0.cachedHelperStatus = .connected }

        let updatedFans = raw.fans.map { fan in
            FanReading(
                index: fan.index,
                currentRPM: fan.currentRPM,
                minimumSafeRPM: fan.minimumSafeRPM,
                maximumSafeRPM: fan.maximumSafeRPM,
                targetRPM: appliedTargets[fan.index] ?? fan.targetRPM,
                rawModeCode: 1
            )
        }

        let snapshot = ThermalSnapshot(
            sensors: raw.sensors,
            fans: updatedFans,
            mode: committedMode,
            helperStatus: .connected,
            thermalPressure: raw.thermalPressure,
            smcConnected: raw.smcConnected,
            iohidSensorCount: raw.iohidSensorCount,
            smoothedDrivingCelsius: smoothed,
            smoothingProfile: currentSmoothingProfile,
            temperatureAggregation: currentTemperatureAggregation,
            lastAutoFallbackNotice: nil,
            timestamp: raw.timestamp
        )
        latestSnapshot = snapshot
        broadcastSnapshot(snapshot)

        await eventBus.publish(.thermalStateChanged(committedMode))
        guard isControlTransitionStillValid(expectedSleepGen: expectedSleepGen, expectedControlGen: expectedControlGen) else {
            return
        }
        reconcileSamplingAndHeartbeatLoops()
    }

    private func applyActiveControlIfNeeded(
        to raw: RawThermalHardwareSample,
        expectedSleepGen: UInt64,
        expectedControlGen: UInt64
    ) async -> [FanReading] {
        let nowUptime = monotonicSeconds()
        let observedCategory = activeCurve?.sensorCategory ?? .cpu

        // Always keep EMA driving temperature fresh when sampling so UI displays continuous stable readings
        let tempSample = ThermalTemperatureEMAFilter.aggregate(
            for: observedCategory,
            aggregation: currentTemperatureAggregation,
            in: raw.sensors
        )
        if let tempSample {
            _ = temperatureFilter.update(
                rawDrivingCelsius: tempSample.drivingCelsius,
                atUptime: nowUptime,
                profile: currentSmoothingProfile
            )
        }

        guard currentControlMode != .systemAuto,
              isControlTransitionStillValid(expectedSleepGen: expectedSleepGen, expectedControlGen: expectedControlGen)
        else {
            return raw.fans
        }

        // Fixed RPM mode: smooth ramp to target + steady zero-rewrite unless real peak hits safety emergency redline (>= 100°C)
        if case let .fixedRPM(targetRPM) = currentControlMode {
            let effectiveTargetBase = fixedTargetRPM ?? targetRPM
            guard raw.smcConnected, !raw.fans.isEmpty, let tempSample else {
                consecutiveSensorReadFailures += 1
                if consecutiveSensorReadFailures < 2 {
                    FormaLogger.thermal.warning(
                        "Fixed RPM mode encountered transient empty/invalid SMC or sensor reading (#\(self.consecutiveSensorReadFailures)); holding manual mode for 1 retry"
                    )
                    return raw.fans
                }
                FormaLogger.thermal.error("Fixed RPM mode lost valid SMC/temperature readings consecutively; reverting immediately to systemAuto")
                await handleEmergencyRevertToAuto(
                    attemptHelperRestore: true,
                    notice: "连续未能读取有效温度/风扇传感器，已自动回退系统温控"
                )
                return raw.fans
            }
            consecutiveSensorReadFailures = 0

            let emergencyThreshold = ThermalSafetyClamper.defaultEmergencyMaxCelsius
            let emergencyReleaseThreshold = emergencyThreshold - 5.0
            let nextEmergency: Bool
            if fixedModeEmergencyProtectionActive {
                nextEmergency = tempSample.instantPeakCelsius >= emergencyReleaseThreshold
            } else {
                nextEmergency = ThermalSafetyClamper.shouldForceEmergencyMax(
                    celsius: tempSample.instantPeakCelsius,
                    emergencyThresholdCelsius: emergencyThreshold
                )
            }
            let exitingEmergency = fixedModeEmergencyProtectionActive && !nextEmergency
            let useEmergencyCooldownRamp = !nextEmergency && (exitingEmergency || fixedModeRampingDownFromEmergency)

            var updatedFans: [FanReading] = []
            updatedFans.reserveCapacity(raw.fans.count)
            var anyStillRampingFromEmergency = false

            for fan in raw.fans {
                do {
                    let clampedBase = try ThermalSafetyClamper.clamp(
                        requestedRPM: effectiveTargetBase,
                        minimumSafeRPM: fan.minimumSafeRPM,
                        maximumSafeRPM: fan.maximumSafeRPM
                    ).effectiveRPM
                    let safeMin = max(fan.minimumSafeRPM, ThermalSafetyClamper.absoluteHardwareFloorRPM)
                    let safeMax = max(fan.maximumSafeRPM, safeMin)
                    let previousRPM = lastAppliedTargetRPMByFan[fan.index] ?? min(max(fan.currentRPM, safeMin), safeMax)
                    let targetToWrite: Int?
                    if nextEmergency {
                        targetToWrite = (previousRPM != safeMax) ? safeMax : nil
                    } else if useEmergencyCooldownRamp {
                        let elapsedSinceLastWrite = lastFanWriteUptimeByFan[fan.index].map { max(nowUptime - $0, 0.0) }
                        let decision = FanSpeedRampLimiter.computeNextTarget(
                            desiredRPM: clampedBase,
                            lastAppliedRPM: previousRPM,
                            minimumSafeRPM: fan.minimumSafeRPM,
                            maximumSafeRPM: fan.maximumSafeRPM,
                            isEmergency: false,
                            elapsedSinceLastWrite: elapsedSinceLastWrite,
                            profile: currentSmoothingProfile,
                            exactTargetGoal: true
                        )
                        targetToWrite = decision.shouldWrite ? decision.targetRPM : nil
                        let projectedRPM = decision.shouldWrite ? decision.targetRPM : previousRPM
                        if projectedRPM != clampedBase {
                            anyStillRampingFromEmergency = true
                        }
                    } else {
                        // Steady-state manual fixed RPM: zero redundant writes once target is locked; snap immediately if target drifted.
                        targetToWrite = (previousRPM != clampedBase) ? clampedBase : nil
                    }

                    let appliedRPM: Int
                    if let targetToWrite {
                        let applied = try await writeFanTargetWithTransientRetry(
                            fanIndex: fan.index,
                            targetRPM: targetToWrite,
                            expectedSleepGen: expectedSleepGen,
                            expectedControlGen: expectedControlGen
                        )
                        guard isControlTransitionStillValid(
                            expectedSleepGen: expectedSleepGen,
                            expectedControlGen: expectedControlGen
                        ), currentControlMode != .systemAuto else {
                            return raw.fans
                        }
                        appliedRPM = applied
                        lastAppliedTargetRPMByFan[fan.index] = applied
                        lastFanWriteUptimeByFan[fan.index] = monotonicSeconds()
                    } else {
                        appliedRPM = previousRPM
                    }

                    updatedFans.append(
                        FanReading(
                            index: fan.index,
                            currentRPM: fan.currentRPM,
                            minimumSafeRPM: fan.minimumSafeRPM,
                            maximumSafeRPM: fan.maximumSafeRPM,
                            targetRPM: appliedRPM,
                            rawModeCode: 1
                        )
                    )
                } catch {
                    guard isControlTransitionStillValid(
                        expectedSleepGen: expectedSleepGen,
                        expectedControlGen: expectedControlGen
                    ) else {
                        return raw.fans
                    }
                    FormaLogger.thermal.error(
                        "Failed maintaining fixed RPM on fan #\(fan.index) (\(error.localizedDescription, privacy: .public)); reverting to systemAuto"
                    )
                    await handleEmergencyRevertToAuto(
                        attemptHelperRestore: true,
                        notice: Self.classifyFallbackNotice(for: error)
                    )
                    return raw.fans
                }
            }

            if isControlTransitionStillValid(expectedSleepGen: expectedSleepGen, expectedControlGen: expectedControlGen) {
                fixedModeEmergencyProtectionActive = nextEmergency
                fixedModeRampingDownFromEmergency = useEmergencyCooldownRamp && anyStillRampingFromEmergency
            }
            return updatedFans
        }

        // Curve / Preset mode: EMA smoothed driving temperature + instantaneous peak redline + fixed-step ramp limiter
        guard let profile = activeCurve else {
            return raw.fans
        }

        guard raw.smcConnected,
              !raw.fans.isEmpty,
              let tempSample,
              let smoothedCelsius = temperatureFilter.smoothedCelsius
        else {
            consecutiveSensorReadFailures += 1
            if consecutiveSensorReadFailures < 2 {
                FormaLogger.thermal.warning(
                    "Active curve encountered transient empty/invalid SMC or sensor reading (#\(self.consecutiveSensorReadFailures)); holding manual mode for 1 retry"
                )
                return raw.fans
            }
            FormaLogger.thermal.error("Active curve lost valid SMC/temperature readings consecutively; reverting immediately to systemAuto")
            await handleEmergencyRevertToAuto(
                attemptHelperRestore: true,
                notice: "连续未能读取有效温度/风扇传感器，已自动回退系统温控"
            )
            return raw.fans
        }
        consecutiveSensorReadFailures = 0

        let isInstantEmergency = ThermalSafetyClamper.shouldForceEmergencyMax(
            celsius: tempSample.instantPeakCelsius,
            emergencyThresholdCelsius: profile.emergencyThresholdCelsius
        )
        let quantizationStep = max(currentSmoothingProfile.stepQuantizationRPM, 10)

        // End any active mode transition once its safety timeout elapses or all fans have settled.
        if let transition = activeModeTransition {
            let transitionElapsed = max(nowUptime - transition.startedUptime, 0.0)
            let timedOut = transitionElapsed >= transition.ramp.maxDurationSeconds
            let finishedAllFans = !transition.pendingFanResolution && transition.remainingDirectionsByFan.isEmpty
            if timedOut || finishedAllFans {
                activeModeTransition = nil
            }
        }

        var updatedFans: [FanReading] = []
        updatedFans.reserveCapacity(raw.fans.count)
        var latestEvaluatedTemp = previousEffectiveCelsius

        for fan in raw.fans {
            do {
                let evaluation = try profile.evaluate(
                    currentCelsius: smoothedCelsius,
                    previousEffectiveCelsius: previousEffectiveCelsius,
                    minimumSafeRPM: fan.minimumSafeRPM,
                    maximumSafeRPM: fan.maximumSafeRPM
                )
                latestEvaluatedTemp = evaluation.evaluatedCelsius

                let safeMin = max(fan.minimumSafeRPM, ThermalSafetyClamper.absoluteHardwareFloorRPM)
                let safeMax = max(fan.maximumSafeRPM, safeMin)
                let previousRPM = lastAppliedTargetRPMByFan[fan.index] ?? min(max(fan.currentRPM, safeMin), safeMax)
                let elapsedSinceLastWrite = lastFanWriteUptimeByFan[fan.index].map { max(nowUptime - $0, 0.0) }
                let isFanEmergency = isInstantEmergency || evaluation.triggeredEmergencyProtection
                let clampedDesired = min(max(evaluation.target.effectiveRPM, safeMin), safeMax)
                let targetGoal = FanSpeedRampLimiter.quantize(
                    clampedDesired,
                    targetGoal: clampedDesired,
                    safeMin: safeMin,
                    safeMax: safeMax,
                    step: quantizationStep
                )

                var activeTransitionRampForFan: FanModeTransitionRamp?
                if isFanEmergency {
                    activeModeTransition?.remainingDirectionsByFan.removeValue(forKey: fan.index)
                    activeTransitionRampForFan = nil
                } else if var transition = activeModeTransition {
                    if transition.pendingFanResolution {
                        if !Self.hasSettledDuringTransition(
                            appliedRPM: previousRPM,
                            targetGoal: targetGoal,
                            safeMin: safeMin,
                            safeMax: safeMax,
                            deadbandRPM: currentSmoothingProfile.deadbandRPM
                        ) {
                            if targetGoal > previousRPM {
                                transition.remainingDirectionsByFan[fan.index] = .rampingUp
                                activeTransitionRampForFan = transition.ramp
                            } else if targetGoal < previousRPM {
                                transition.remainingDirectionsByFan[fan.index] = .rampingDown
                                activeTransitionRampForFan = transition.ramp
                            }
                            activeModeTransition = transition
                        }
                    } else if let expectedDirection = transition.remainingDirectionsByFan[fan.index] {
                        let directionReversed =
                            (expectedDirection == .rampingUp && targetGoal < previousRPM)
                            || (expectedDirection == .rampingDown && targetGoal > previousRPM)
                        let alreadySettled = Self.hasSettledDuringTransition(
                            appliedRPM: previousRPM,
                            targetGoal: targetGoal,
                            safeMin: safeMin,
                            safeMax: safeMax,
                            deadbandRPM: currentSmoothingProfile.deadbandRPM
                        )
                        if directionReversed || alreadySettled {
                            transition.remainingDirectionsByFan.removeValue(forKey: fan.index)
                            activeModeTransition = transition
                            activeTransitionRampForFan = nil
                        } else {
                            activeTransitionRampForFan = transition.ramp
                        }
                    }
                }

                let decision = FanSpeedRampLimiter.computeNextTarget(
                    desiredRPM: evaluation.target.effectiveRPM,
                    lastAppliedRPM: previousRPM,
                    minimumSafeRPM: fan.minimumSafeRPM,
                    maximumSafeRPM: fan.maximumSafeRPM,
                    isEmergency: isFanEmergency,
                    elapsedSinceLastWrite: elapsedSinceLastWrite,
                    profile: currentSmoothingProfile,
                    transitionRamp: activeTransitionRampForFan
                )

                let effectiveAppliedRPM: Int
                if decision.shouldWrite {
                    let applied = try await writeFanTargetWithTransientRetry(
                        fanIndex: fan.index,
                        targetRPM: decision.targetRPM,
                        expectedSleepGen: expectedSleepGen,
                        expectedControlGen: expectedControlGen
                    )
                    guard isControlTransitionStillValid(
                        expectedSleepGen: expectedSleepGen,
                        expectedControlGen: expectedControlGen
                    ), currentControlMode != .systemAuto else {
                        return raw.fans
                    }
                    effectiveAppliedRPM = applied
                    lastAppliedTargetRPMByFan[fan.index] = applied
                    lastFanWriteUptimeByFan[fan.index] = monotonicSeconds()
                } else {
                    effectiveAppliedRPM = previousRPM
                }

                if activeCurve == profile,
                   var transition = activeModeTransition,
                   transition.remainingDirectionsByFan[fan.index] != nil,
                   (isFanEmergency || Self.hasSettledDuringTransition(
                       appliedRPM: effectiveAppliedRPM,
                       targetGoal: targetGoal,
                       safeMin: safeMin,
                       safeMax: safeMax,
                       deadbandRPM: currentSmoothingProfile.deadbandRPM
                   )) {
                    transition.remainingDirectionsByFan.removeValue(forKey: fan.index)
                    activeModeTransition = transition
                }

                updatedFans.append(
                    FanReading(
                        index: fan.index,
                        currentRPM: fan.currentRPM,
                        minimumSafeRPM: fan.minimumSafeRPM,
                        maximumSafeRPM: fan.maximumSafeRPM,
                        targetRPM: effectiveAppliedRPM,
                        rawModeCode: 1
                    )
                )
            } catch {
                guard isControlTransitionStillValid(
                    expectedSleepGen: expectedSleepGen,
                    expectedControlGen: expectedControlGen
                ) else {
                    return raw.fans
                }
                FormaLogger.thermal.error(
                    "Failed updating fan #\(fan.index) target via XPC Helper (\(error.localizedDescription, privacy: .public)); reverting to systemAuto"
                )
                await handleEmergencyRevertToAuto(
                    attemptHelperRestore: true,
                    notice: Self.classifyFallbackNotice(for: error)
                )
                return raw.fans
            }
        }

        if isControlTransitionStillValid(expectedSleepGen: expectedSleepGen, expectedControlGen: expectedControlGen) {
            previousEffectiveCelsius = latestEvaluatedTemp
            if activeCurve == profile, var transition = activeModeTransition {
                transition.pendingFanResolution = false
                if transition.remainingDirectionsByFan.isEmpty {
                    activeModeTransition = nil
                } else {
                    activeModeTransition = transition
                }
            }
        }
        return updatedFans
    }

    private func writeFanTargetWithTransientRetry(
        fanIndex: Int,
        targetRPM: Int,
        expectedSleepGen: UInt64,
        expectedControlGen: UInt64
    ) async throws -> Int {
        do {
            let applied = try await helperClient.setFanTargetRPM(fanIndex: fanIndex, targetRPM: targetRPM)
            consecutiveControlWriteFailures = 0
            return applied
        } catch let firstError {
            guard isControlTransitionStillValid(
                expectedSleepGen: expectedSleepGen,
                expectedControlGen: expectedControlGen
            ) else {
                throw firstError
            }

            if Self.isFatalControlError(firstError) {
                throw firstError
            }

            consecutiveControlWriteFailures += 1
            if consecutiveControlWriteFailures >= 2 {
                throw firstError
            }

            FormaLogger.thermal.warning(
                "Transient fan #\(fanIndex) target write failure (\(firstError.localizedDescription, privacy: .public)); retrying once after brief backoff"
            )
            try? await Task.sleep(for: transientRetryDelay)

            guard isControlTransitionStillValid(
                expectedSleepGen: expectedSleepGen,
                expectedControlGen: expectedControlGen
            ) else {
                throw firstError
            }

            do {
                let applied = try await helperClient.setFanTargetRPM(fanIndex: fanIndex, targetRPM: targetRPM)
                consecutiveControlWriteFailures = 0
                return applied
            } catch let secondError {
                consecutiveControlWriteFailures += 1
                throw secondError
            }
        }
    }

    private nonisolated static func isFatalControlError(_ error: Error) -> Bool {
        if let formaError = error as? FormaError {
            switch formaError {
            case .helperConnectionFailed, .permissionDenied, .capabilityUnsupported, .safetyClampViolation:
                return true
            case let .hardwareIOFailed(_, _, message):
                return containsFatalHelperKeyword(message)
            default:
                return false
            }
        }
        return containsFatalHelperKeyword(error.localizedDescription)
    }

    private nonisolated static func containsFatalHelperKeyword(_ message: String) -> Bool {
        let fatalKeywords = [
            "过温",
            "超温",
            "看门狗",
            "已回退",
            "已自动恢复",
            "休眠",
            "正在退出",
            "连接已断开",
            "连接已失效",
            "未连接"
        ]
        return fatalKeywords.contains { message.contains($0) }
    }

    private nonisolated static func classifyFallbackNotice(for error: Error) -> String {
        if let formaError = error as? FormaError {
            switch formaError {
            case .helperConnectionFailed, .permissionDenied:
                return "特权温控助手连接中断，已自动回退系统温控"
            case let .hardwareIOFailed(_, _, message):
                if message.contains("过温") || message.contains("超温") {
                    return "检测到超温保护红线，已自动回退系统温控"
                }
                if message.contains("看门狗") || message.contains("已回退") || message.contains("已自动恢复") {
                    return "温控看门狗已触发安全保护，已自动回退系统温控"
                }
                if message.contains("连接已断开") || message.contains("连接已失效") || message.contains("未连接") {
                    return "特权温控助手连接中断，已自动回退系统温控"
                }
            default:
                break
            }
        }
        return "风扇目标转速写入连续失败，已自动回退系统温控"
    }

    private func installHelperDisconnectHandler() async {
        await helperClient.setDisconnectHandler { [weak self] in
            Task {
                await self?.handleHelperUnexpectedDisconnect()
            }
        }
    }

    private func handleHelperUnexpectedDisconnect(
        notice: String = "特权温控助手连接中断，已自动回退系统温控"
    ) async {
        let wasManual = (currentControlMode != .systemAuto)
        controlGeneration &+= 1
        let expectedControlGen = controlGeneration
        pendingManualControlGeneration = nil

        cancelHeartbeatTaskOnly()
        releaseHeartbeatActivityIfNeeded()
        currentControlMode = .systemAuto
        activeCurve = nil
        activeModeTransition = nil
        fixedTargetRPM = nil
        fixedModeEmergencyProtectionActive = false
        fixedModeRampingDownFromEmergency = false
        consecutiveSensorReadFailures = 0
        consecutiveControlWriteFailures = 0
        if wasManual {
            lastAutoFallbackNotice = notice
        }
        previousEffectiveCelsius = nil
        lastAppliedTargetRPMByFan.removeAll()
        lastFanWriteUptimeByFan.removeAll()
        reconcileSamplingAndHeartbeatLoops()

        let updatedHelperStatus = await helperClient.currentHelperStatus()
        sharedCacheLock.withLock { $0.cachedHelperStatus = updatedHelperStatus }

        guard controlGeneration == expectedControlGen else { return }

        if wasManual {
            FormaLogger.thermal.warning("Privileged Helper disconnected while in manual curve mode; reverted state to systemAuto")
            await eventBus.publish(.thermalStateChanged(.systemAuto))
        }

        let updated = ThermalSnapshot(
            sensors: latestSnapshot.sensors,
            fans: latestSnapshot.fans,
            mode: .systemAuto,
            helperStatus: updatedHelperStatus,
            thermalPressure: latestSnapshot.thermalPressure,
            smcConnected: latestSnapshot.smcConnected,
            iohidSensorCount: latestSnapshot.iohidSensorCount,
            smoothedDrivingCelsius: temperatureFilter.smoothedCelsius,
            smoothingProfile: currentSmoothingProfile,
            temperatureAggregation: currentTemperatureAggregation,
            lastAutoFallbackNotice: lastAutoFallbackNotice,
            timestamp: Date()
        )
        latestSnapshot = updated
        broadcastSnapshot(updated)
    }

    private func handleEmergencyRevertToAuto(
        attemptHelperRestore: Bool,
        notice: String? = nil
    ) async {
        let wasManual = (currentControlMode != .systemAuto)
        controlGeneration &+= 1
        let expectedControlGen = controlGeneration
        pendingManualControlGeneration = nil

        cancelHeartbeatTaskOnly()
        releaseHeartbeatActivityIfNeeded()
        currentControlMode = .systemAuto
        activeCurve = nil
        activeModeTransition = nil
        fixedTargetRPM = nil
        fixedModeEmergencyProtectionActive = false
        fixedModeRampingDownFromEmergency = false
        consecutiveSensorReadFailures = 0
        consecutiveControlWriteFailures = 0
        if wasManual, let notice {
            lastAutoFallbackNotice = notice
        }
        previousEffectiveCelsius = nil
        lastAppliedTargetRPMByFan.removeAll()
        lastFanWriteUptimeByFan.removeAll()
        reconcileSamplingAndHeartbeatLoops()

        if attemptHelperRestore {
            try? await helperClient.restoreSystemAutoControl()
        }

        guard controlGeneration == expectedControlGen else { return }

        let updatedHelperStatus = await helperClient.currentHelperStatus()
        sharedCacheLock.withLock { $0.cachedHelperStatus = updatedHelperStatus }

        guard controlGeneration == expectedControlGen else { return }

        let updated = ThermalSnapshot(
            sensors: latestSnapshot.sensors,
            fans: latestSnapshot.fans,
            mode: .systemAuto,
            helperStatus: updatedHelperStatus,
            thermalPressure: latestSnapshot.thermalPressure,
            smcConnected: latestSnapshot.smcConnected,
            iohidSensorCount: latestSnapshot.iohidSensorCount,
            smoothedDrivingCelsius: temperatureFilter.smoothedCelsius,
            smoothingProfile: currentSmoothingProfile,
            temperatureAggregation: currentTemperatureAggregation,
            lastAutoFallbackNotice: lastAutoFallbackNotice,
            timestamp: Date()
        )
        latestSnapshot = updated
        broadcastSnapshot(updated)

        if wasManual {
            await eventBus.publish(.thermalStateChanged(.systemAuto))
        }
    }

    // MARK: - Internal Sampling, Heartbeat & Sleep/Wake State Machine

    private var effectiveSamplingInterval: Duration? {
        let activeInterval = (activeModeTransition != nil)
            ? min(modeTransitionSamplingInterval, activeControlSamplingInterval)
            : activeControlSamplingInterval

        switch currentSamplingMode {
        case .detailWindowOpen:
            return (currentControlMode != .systemAuto)
                ? min(detailWindowSamplingInterval, activeInterval)
                : detailWindowSamplingInterval
        case .popoverOpen:
            return (currentControlMode != .systemAuto)
                ? min(popoverSamplingInterval, activeInterval)
                : popoverSamplingInterval
        case .menuBarVisible:
            return (currentControlMode != .systemAuto)
                ? min(menuBarSamplingInterval, activeInterval)
                : menuBarSamplingInterval
        case .idle:
            // Strictly ZERO polling in .idle when in .systemAuto; closed-loop sampling ONLY while actively controlling fans
            return (currentControlMode != .systemAuto) ? activeInterval : nil
        }
    }

    private func evaluateRuntimeState(from raw: RawThermalHardwareSample) -> ModuleRuntimeState {
        guard moduleEnabled else {
            return .stopped
        }
        if raw.smcConnected {
            return .running
        }
        if !raw.sensors.isEmpty {
            return .degraded
        }
        return .error
    }

    private func shouldRollbackHelperAfterActivationFailure(expectedControlGen: UInt64) -> Bool {
        if !moduleEnabled || isSystemSleeping {
            return true
        }
        // Only skip Helper rollback when a newer manual/curve control intent has already superseded this attempt
        // (either already committed as a non-auto mode or currently in-flight at the latest controlGeneration).
        let supersededByNewerManualIntent = (controlGeneration != expectedControlGen)
            && (currentControlMode != .systemAuto || pendingManualControlGeneration == controlGeneration)
        return !supersededByNewerManualIntent
    }

    private func reconcileSamplingAndHeartbeatLoops(deferInitialSample: Bool = false) {
        reconcileHeartbeatLoop()

        guard moduleEnabled, !isSystemSleeping, let interval = effectiveSamplingInterval else {
            // .idle + .systemAuto or sleeping or stopped -> strictly ZERO timers, ZERO background polling
            cancelSamplingTaskOnly()
            return
        }

        // P1-1: Reuse an already-running sampling loop if its interval has not changed (prevents unnecessary SMC churn
        // when toggling popover / menu bar visibility while closed-loop active control is running).
        let shouldKeepExistingSampling = lifecycleBox.withLock { box -> Bool in
            guard let task = box.samplingTask, !task.isCancelled else { return false }
            return box.activeSamplingInterval == interval
        }
        if shouldKeepExistingSampling {
            return
        }

        cancelSamplingTaskOnly()

        let taskID = UUID()
        let task = Task { [weak self] in
            defer {
                self?.clearSamplingTaskIfCurrent(taskID: taskID)
            }
            guard !Task.isCancelled else { return }
            if !deferInitialSample {
                if let strongSelf = self {
                    await strongSelf.sampleAndBroadcastIfActive()
                } else {
                    return
                }
            }

            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: interval)
                } catch {
                    break
                }
                guard let strongSelf = self, !Task.isCancelled else { break }
                await strongSelf.sampleAndBroadcastIfActive()
            }
        }

        lifecycleBox.withLock { box in
            box.samplingTask = task
            box.samplingTaskID = taskID
            box.activeSamplingInterval = interval
        }
    }

    private func reconcileHeartbeatLoop() {
        guard moduleEnabled, !isSystemSleeping, currentControlMode != .systemAuto else {
            cancelHeartbeatTaskOnly()
            releaseHeartbeatActivityIfNeeded()
            return
        }

        ensureHeartbeatActivityHeld()

        let expectedControlGen = controlGeneration
        // P1-1: Never cancel & restart an active watchdog heartbeat when only SamplingMode changes (e.g. popover /
        // menu bar visibility toggling), otherwise rapid UI toggles (< 1.5s) can starve the 5s Helper watchdog.
        let shouldKeepExistingHeartbeat = lifecycleBox.withLock { box -> Bool in
            guard let task = box.heartbeatTask, !task.isCancelled else { return false }
            return box.activeHeartbeatControlGeneration == expectedControlGen
        }
        if shouldKeepExistingHeartbeat {
            return
        }

        cancelHeartbeatTaskOnly()

        let interval = heartbeatInterval
        let taskID = UUID()
        let hbTask = Task { [weak self] in
            defer {
                self?.clearHeartbeatTaskIfCurrent(taskID: taskID)
            }
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: interval)
                } catch {
                    break
                }
                guard let self, !Task.isCancelled else { break }
                let keepAlive = await self.performHeartbeatStep(expectedControlGen: expectedControlGen)
                if !keepAlive {
                    break
                }
            }
        }

        lifecycleBox.withLock { box in
            box.heartbeatTask = hbTask
            box.heartbeatTaskID = taskID
            box.activeHeartbeatControlGeneration = expectedControlGen
        }
    }

    private func performHeartbeatStep(expectedControlGen: UInt64) async -> Bool {
        guard moduleEnabled,
              !isSystemSleeping,
              controlGeneration == expectedControlGen,
              currentControlMode != .systemAuto
        else {
            return false
        }

        do {
            let reply = try await helperClient.sendHeartbeat()
            guard moduleEnabled, !isSystemSleeping, controlGeneration == expectedControlGen else {
                return false
            }
            guard reply.accepted && reply.isManualOverrideActive else {
                FormaLogger.thermal.warning("Helper Watchdog declined heartbeat or reverted to auto; syncing module to systemAuto")
                await handleEmergencyRevertToAuto(
                    attemptHelperRestore: false,
                    notice: "温控看门狗已触发安全保护，已自动回退系统温控"
                )
                return false
            }
            return true
        } catch {
            guard controlGeneration == expectedControlGen else { return false }
            FormaLogger.thermal.warning(
                "Watchdog heartbeat send failed (\(error.localizedDescription, privacy: .public)); reverting module to systemAuto"
            )
            await handleHelperUnexpectedDisconnect(notice: "温控看门狗心跳通信异常，已自动回退系统温控")
            return false
        }
    }

    private func sampleAndBroadcastIfActive() async {
        guard !Task.isCancelled,
              moduleEnabled,
              !isSystemSleeping,
              (currentSamplingMode != .idle || currentControlMode != .systemAuto)
        else {
            return
        }
        _ = await performHardwareSample(allowWhenIdle: currentControlMode != .systemAuto)
    }

    @discardableResult
    private func performHardwareSample(allowWhenIdle: Bool) async -> ThermalSnapshot {
        guard moduleEnabled, !isSystemSleeping else {
            return latestSnapshot
        }
        if !allowWhenIdle && (Task.isCancelled || (currentSamplingMode == .idle && currentControlMode == .systemAuto)) {
            return latestSnapshot
        }

        let expectedSleepGen = sleepWakeGeneration
        let expectedControlGen = controlGeneration
        let raw = await backend.sampleRawStateAsync()

        // Re-validate actor state after async hardware suspension (guards against concurrent stop / sleep / DarkWake)
        guard moduleEnabled, !isSystemSleeping, sleepWakeGeneration == expectedSleepGen else {
            backend.close()
            return latestSnapshot
        }
        if !allowWhenIdle && (Task.isCancelled || (currentSamplingMode == .idle && currentControlMode == .systemAuto)) {
            return latestSnapshot
        }

        let updatedFans = await applyActiveControlIfNeeded(
            to: raw,
            expectedSleepGen: expectedSleepGen,
            expectedControlGen: expectedControlGen
        )
        let resolvedHelperStatus = await helperClient.currentHelperStatus()

        guard moduleEnabled, !isSystemSleeping, sleepWakeGeneration == expectedSleepGen else {
            backend.close()
            return latestSnapshot
        }

        sharedCacheLock.withLock { cache in
            if let count = raw.fanCount {
                cache.cachedFanCount = count
            }
            cache.cachedHelperStatus = resolvedHelperStatus
        }

        let nextState = evaluateRuntimeState(from: raw)
        await transitionRuntimeState(to: nextState)

        guard moduleEnabled, !isSystemSleeping, sleepWakeGeneration == expectedSleepGen else {
            return latestSnapshot
        }

        let snapshot = ThermalSnapshot(
            sensors: raw.sensors,
            fans: updatedFans,
            mode: currentControlMode,
            helperStatus: resolvedHelperStatus,
            thermalPressure: raw.thermalPressure,
            smcConnected: raw.smcConnected,
            iohidSensorCount: raw.iohidSensorCount,
            smoothedDrivingCelsius: temperatureFilter.smoothedCelsius,
            smoothingProfile: currentSmoothingProfile,
            temperatureAggregation: currentTemperatureAggregation,
            lastAutoFallbackNotice: lastAutoFallbackNotice,
            timestamp: raw.timestamp
        )

        latestSnapshot = snapshot
        broadcastSnapshot(snapshot)

        // If a mode transition just settled (0.5s -> 1.2s) or a custom-curve edit started one (1.2s -> 0.5s),
        // seamlessly adjust the sampling loop interval without triggering a duplicate immediate sample.
        if currentControlMode != .systemAuto, moduleEnabled, !isSystemSleeping {
            reconcileSamplingAndHeartbeatLoops(deferInitialSample: true)
        }
        return snapshot
    }

    private func broadcastSnapshot(_ snapshot: ThermalSnapshot) {
        for continuation in stateSubscribers.values {
            continuation.yield(snapshot)
        }
    }

    private func installSystemObserversIfNeeded() {
        let alreadyInstalled = lifecycleBox.withLock { $0.willSleepObserver != nil }
        guard !alreadyInstalled else { return }

        let sleepObs = sleepWakeCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task {
                await self?.handleSystemWillSleep()
            }
        }

        let wakeObs = sleepWakeCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task {
                await self?.handleSystemDidWake()
            }
        }

        let thermalObs = processNotificationCenter.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task {
                await self?.handleProcessThermalStateChanged()
            }
        }

        lifecycleBox.withLockUnchecked { box in
            box.willSleepObserver = sleepObs
            box.didWakeObserver = wakeObs
            box.thermalStateObserver = thermalObs
        }
    }

    private func handleSystemWillSleep() async {
        let wasManual = (currentControlMode != .systemAuto)
        if wasManual {
            preSleepControlMode = currentControlMode
        }
        sleepWakeGeneration &+= 1
        controlGeneration &+= 1
        pendingManualControlGeneration = nil
        isSystemSleeping = true
        currentControlMode = .systemAuto
        activeCurve = nil
        activeModeTransition = nil
        fixedTargetRPM = nil
        fixedModeEmergencyProtectionActive = false
        fixedModeRampingDownFromEmergency = false
        consecutiveSensorReadFailures = 0
        consecutiveControlWriteFailures = 0
        previousEffectiveCelsius = nil
        lastAppliedTargetRPMByFan.removeAll()
        lastFanWriteUptimeByFan.removeAll()
        temperatureFilter.reset()
        sharedCacheLock.withLock { $0.isSleeping = true }

        let extractedActivity = lifecycleBox.withLock { box -> ThermalActivityTokenBox? in
            box.wakeRecoveryTask?.cancel()
            box.wakeRecoveryTask = nil
            box.heartbeatTask?.cancel()
            box.heartbeatTask = nil
            box.heartbeatTaskID = nil
            box.activeHeartbeatControlGeneration = nil
            box.samplingTask?.cancel()
            box.samplingTask = nil
            box.samplingTaskID = nil
            box.activeSamplingInterval = nil
            let token = box.heartbeatActivityToken
            box.heartbeatActivityToken = nil
            return token
        }
        if let extractedActivity {
            processActivity.end(extractedActivity)
        }

        if latestSnapshot.mode != .systemAuto {
            let sleepUpdated = ThermalSnapshot(
                sensors: latestSnapshot.sensors,
                fans: latestSnapshot.fans,
                mode: .systemAuto,
                helperStatus: latestSnapshot.helperStatus,
                thermalPressure: latestSnapshot.thermalPressure,
                smcConnected: latestSnapshot.smcConnected,
                iohidSensorCount: latestSnapshot.iohidSensorCount,
                smoothedDrivingCelsius: nil,
                smoothingProfile: currentSmoothingProfile,
                temperatureAggregation: currentTemperatureAggregation,
                lastAutoFallbackNotice: lastAutoFallbackNotice,
                timestamp: Date()
            )
            latestSnapshot = sleepUpdated
            broadcastSnapshot(sleepUpdated)
        }

        if wasManual {
            try? await helperClient.restoreSystemAutoControl()
            await eventBus.publish(.thermalStateChanged(.systemAuto))
        }
        await helperClient.disconnect()
        backend.close()
        FormaLogger.thermal.info("Paused thermal sampling, restored auto fan control, and closed handles before system sleep")
    }

    private func handleSystemDidWake() async {
        guard moduleEnabled else { return }
        sleepWakeGeneration &+= 1
        let expectedGeneration = sleepWakeGeneration
        let delay = wakeRecoveryDelay

        let recovery = Task { [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await self?.completeWakeRecovery(expectedGeneration: expectedGeneration)
        }

        lifecycleBox.withLock { box in
            box.wakeRecoveryTask?.cancel()
            box.wakeRecoveryTask = recovery
        }
    }

    private func completeWakeRecovery(expectedGeneration: UInt64) async {
        // Dual guard: both Task cancellation AND monotonic sleepWakeGeneration prevent DarkWake secondary-sleep races
        guard !Task.isCancelled, moduleEnabled, sleepWakeGeneration == expectedGeneration else {
            return
        }
        isSystemSleeping = false
        sharedCacheLock.withLock { $0.isSleeping = false }

        if let modeToRestore = preSleepControlMode, currentControlMode == .systemAuto {
            var expectedRecoveryControlGen: UInt64?
            do {
                switch modeToRestore {
                case .systemAuto:
                    preSleepControlMode = nil
                case let .preset(presetIdentifier):
                    let resolvedCurve = try resolvePresetCurve(presetIdentifier)
                    expectedRecoveryControlGen = controlGeneration &+ 1
                    try await activateClosedLoopCurveControl(
                        mode: modeToRestore,
                        profile: resolvedCurve,
                        isWakeRecovery: true
                    )
                case let .customCurve(curveIdentifier):
                    let resolvedCurve = try resolveCustomCurve(curveIdentifier)
                    expectedRecoveryControlGen = controlGeneration &+ 1
                    try await activateClosedLoopCurveControl(
                        mode: modeToRestore,
                        profile: resolvedCurve,
                        isWakeRecovery: true
                    )
                case let .fixedRPM(requestedRPM):
                    expectedRecoveryControlGen = controlGeneration &+ 1
                    try await activateFixedRPMControl(
                        requestedRPM: requestedRPM,
                        isWakeRecovery: true
                    )
                }
                guard moduleEnabled, !isSystemSleeping, sleepWakeGeneration == expectedGeneration else {
                    return
                }
                FormaLogger.thermal.info(
                    "System woke cleanly; restored pre-sleep thermal mode (\(modeToRestore.displayName, privacy: .public)) with soft-start"
                )
                return
            } catch {
                // If interrupted by a DarkWake secondary sleep, preserve preSleepControlMode for the next real wake
                guard moduleEnabled, !isSystemSleeping, sleepWakeGeneration == expectedGeneration else {
                    return
                }
                // P1-2: If user explicitly changed mode or called restoreSystemAutoControl() concurrently while
                // wake recovery was suspended awaiting XPC/SMC, exit silently without clobbering UI or showing
                // a misleading fallback banner.
                if currentControlMode != .systemAuto ||
                    (expectedRecoveryControlGen != nil && controlGeneration != expectedRecoveryControlGen) {
                    return
                }
                let fallbackCheckGen = controlGeneration
                let helperStatus = await helperClient.currentHelperStatus()
                guard moduleEnabled,
                      !isSystemSleeping,
                      sleepWakeGeneration == expectedGeneration,
                      currentControlMode == .systemAuto,
                      controlGeneration == fallbackCheckGen
                else {
                    return
                }
                preSleepControlMode = nil
                lastAutoFallbackNotice = "系统唤醒后未能自动恢复原温控模式，已保持系统自动温控"
                FormaLogger.thermal.warning(
                    "Wake recovery failed to restore \(modeToRestore.displayName, privacy: .public) (\(error.localizedDescription, privacy: .public)); keeping systemAuto"
                )
                let fallbackSnapshot = ThermalSnapshot(
                    sensors: latestSnapshot.sensors,
                    fans: latestSnapshot.fans,
                    mode: .systemAuto,
                    helperStatus: helperStatus,
                    thermalPressure: latestSnapshot.thermalPressure,
                    smcConnected: latestSnapshot.smcConnected,
                    iohidSensorCount: latestSnapshot.iohidSensorCount,
                    smoothedDrivingCelsius: temperatureFilter.smoothedCelsius,
                    smoothingProfile: currentSmoothingProfile,
                    temperatureAggregation: currentTemperatureAggregation,
                    lastAutoFallbackNotice: lastAutoFallbackNotice,
                    timestamp: Date()
                )
                latestSnapshot = fallbackSnapshot
                broadcastSnapshot(fallbackSnapshot)
            }
        }

        guard moduleEnabled, !isSystemSleeping, sleepWakeGeneration == expectedGeneration else {
            return
        }

        if currentSamplingMode != .idle || currentControlMode != .systemAuto {
            FormaLogger.thermal.info(
                "System woke with active UI (\(self.currentSamplingMode.rawValue, privacy: .public)); reconnecting thermal backend"
            )
            reconcileSamplingAndHeartbeatLoops()
        } else {
            FormaLogger.thermal.debug("System woke in .idle mode; keeping thermal polling paused")
        }
    }

    private func handleProcessThermalStateChanged() {
        guard moduleEnabled, !isSystemSleeping else { return }
        let updatedPressure = SystemThermalPressure(processThermalState: ProcessInfo.processInfo.thermalState)
        guard latestSnapshot.thermalPressure != updatedPressure else { return }

        let updated = ThermalSnapshot(
            sensors: latestSnapshot.sensors,
            fans: latestSnapshot.fans,
            mode: latestSnapshot.mode,
            helperStatus: latestSnapshot.helperStatus,
            thermalPressure: updatedPressure,
            smcConnected: latestSnapshot.smcConnected,
            iohidSensorCount: latestSnapshot.iohidSensorCount,
            smoothedDrivingCelsius: temperatureFilter.smoothedCelsius,
            smoothingProfile: currentSmoothingProfile,
            temperatureAggregation: currentTemperatureAggregation,
            lastAutoFallbackNotice: lastAutoFallbackNotice,
            timestamp: Date()
        )
        latestSnapshot = updated
        broadcastSnapshot(updated)
    }

    private func ensureHeartbeatActivityHeld() {
        let alreadyHeld = lifecycleBox.withLock { $0.heartbeatActivityToken != nil }
        guard !alreadyHeld else { return }

        let token = processActivity.begin(
            [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
            "FORMA active thermal fan control heartbeat"
        )
        let redundantToken = lifecycleBox.withLock { box -> ThermalActivityTokenBox? in
            if box.heartbeatActivityToken != nil {
                return token
            }
            box.heartbeatActivityToken = token
            return nil
        }
        if let redundantToken {
            processActivity.end(redundantToken)
        }
    }

    private func releaseHeartbeatActivityIfNeeded() {
        let existing = lifecycleBox.withLock { box -> ThermalActivityTokenBox? in
            let current = box.heartbeatActivityToken
            box.heartbeatActivityToken = nil
            return current
        }
        if let existing {
            processActivity.end(existing)
        }
    }

    private func cancelSamplingTaskOnly() {
        let existing = lifecycleBox.withLock { box -> Task<Void, Never>? in
            let current = box.samplingTask
            box.samplingTask = nil
            box.samplingTaskID = nil
            box.activeSamplingInterval = nil
            return current
        }
        existing?.cancel()
    }

    private func cancelHeartbeatTaskOnly() {
        let existing = lifecycleBox.withLock { box -> Task<Void, Never>? in
            let current = box.heartbeatTask
            box.heartbeatTask = nil
            box.heartbeatTaskID = nil
            box.activeHeartbeatControlGeneration = nil
            return current
        }
        existing?.cancel()
    }

    private nonisolated func clearSamplingTaskIfCurrent(taskID: UUID) {
        lifecycleBox.withLock { box in
            guard box.samplingTaskID == taskID else { return }
            box.samplingTask = nil
            box.samplingTaskID = nil
            box.activeSamplingInterval = nil
        }
    }

    private nonisolated func clearHeartbeatTaskIfCurrent(taskID: UUID) {
        lifecycleBox.withLock { box in
            guard box.heartbeatTaskID == taskID else { return }
            box.heartbeatTask = nil
            box.heartbeatTaskID = nil
            box.activeHeartbeatControlGeneration = nil
        }
    }

    private func transitionRuntimeState(to next: ModuleRuntimeState) async {
        guard currentRuntimeState != next else { return }
        currentRuntimeState = next
        await eventBus.publish(.moduleStateChanged(.thermal, next))
    }

    private func removeStateSubscriber(id: UUID) {
        stateSubscribers.removeValue(forKey: id)
    }

    private nonisolated static func teardownNonisolatedResources(
        from box: OSAllocatedUnfairLock<ThermalModuleLifecycleBox>,
        sleepWakeCenter: NotificationCenter,
        processCenter: NotificationCenter,
        processActivity: ThermalProcessActivityAdapter,
        backend: any ThermalHardwareBackend
    ) {
        let extracted = box.withLockUnchecked { state -> ThermalModuleLifecycleBox in
            let copy = state
            state = ThermalModuleLifecycleBox()
            return copy
        }

        extracted.samplingTask?.cancel()
        extracted.heartbeatTask?.cancel()
        extracted.wakeRecoveryTask?.cancel()

        if let activityToken = extracted.heartbeatActivityToken {
            processActivity.end(activityToken)
        }

        if let sleepObs = extracted.willSleepObserver {
            sleepWakeCenter.removeObserver(sleepObs)
        }
        if let wakeObs = extracted.didWakeObserver {
            sleepWakeCenter.removeObserver(wakeObs)
        }
        if let thermalObs = extracted.thermalStateObserver {
            processCenter.removeObserver(thermalObs)
        }

        backend.close()
    }
}
