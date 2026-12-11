import AppKit
import FormaCore
import Foundation
import os

private struct SystemModuleLifecycleBox: @unchecked Sendable {
    var samplingTask: Task<Void, Never>?
    var wakeRecoveryTask: Task<Void, Never>?
    var assertionExpiryTask: Task<Void, Never>?
    var workspaceObservers: [NSObjectProtocol] = []
}

public actor FormaSystemModule: FormaModule, PowerAndSystemControlling {
    public nonisolated let moduleID: FormaModuleID = .system

    private let eventBus: FormaEventBus
    private let backend: any SystemHardwareBackend
    private let assertionDriver: SleepAssertionDriver
    private nonisolated let assertionGuard: ActiveAssertionHandleGuard
    private let ruleStore: AppSleepRuleStore
    private let workspaceCenter: NotificationCenter

    private let popoverSamplingInterval: Duration
    private let detailWindowSamplingInterval: Duration
    private let menuBarSamplingInterval: Duration
    private let warmUpDeltaDelay: Duration
    private let oneShotDeltaDelay: Duration
    private let wakeRecoveryDelay: Duration
    private let maxDeltaAgeSeconds: TimeInterval

    private let lifecycleBox = OSAllocatedUnfairLock(initialState: SystemModuleLifecycleBox())

    private var moduleEnabled = false
    private var currentRuntimeState: ModuleRuntimeState = .stopped
    private var currentSamplingMode: SamplingMode = .idle
    private var menuBarSystemMetricMask: MenuBarSystemMetricMask = [.network]
    private var isSystemSleeping = false
    private var sleepWakeGeneration: UInt64 = 0
    private var expiryTimerGeneration: UInt64 = 0

    private var hasInternalBattery: Bool?
    private var previousRawSample: RawSystemHardwareSample?
    private var previousCPUTicksSample: (ticks: [CoreTickSample], kinds: [CPUCoreKind], timestamp: Date)?
    private var previousNetworkSample: NetworkCounterSample?
    private var previousDiskSample: (counters: [UInt64: DiskDriverCounters], timestamp: Date)?
    private var sampleTickCounter: UInt64 = 0

    private var manualSleepMode: SleepAssertionMode = .inactive
    private var manualDurationPreset: SleepAssertionDurationPreset = .indefinite
    private var manualExpiresAt: Date?
    private var latestSleepState: SleepAssertionState = .inactive
    private var latestMetrics: SystemMetricsSnapshot = .empty
    private var latestVolumes: [ExternalVolumeInfo] = []
    private var latestBluetoothPeripherals: [BluetoothPeripheralBatteryInfo] = []

    private var stateSubscribers: [UUID: AsyncStream<SystemStateSnapshot>.Continuation] = [:]

    public init(
        eventBus: FormaEventBus = FormaEventBus(),
        backend: any SystemHardwareBackend = LiveSystemHardwareBackend(),
        assertionDriver: SleepAssertionDriver = .live,
        ruleStore: AppSleepRuleStore = AppSleepRuleStore(),
        workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        popoverSamplingInterval: Duration = .milliseconds(2000),
        detailWindowSamplingInterval: Duration = .milliseconds(1500),
        menuBarSamplingInterval: Duration = .milliseconds(1800),
        warmUpDeltaDelay: Duration = .milliseconds(250),
        oneShotDeltaDelay: Duration = .milliseconds(180),
        wakeRecoveryDelay: Duration = .milliseconds(400),
        maxDeltaAgeSeconds: TimeInterval = 10.0
    ) {
        self.eventBus = eventBus
        self.backend = backend
        self.assertionDriver = assertionDriver
        self.assertionGuard = ActiveAssertionHandleGuard(driver: assertionDriver)
        self.ruleStore = ruleStore
        self.workspaceCenter = workspaceCenter
        self.popoverSamplingInterval = popoverSamplingInterval
        self.detailWindowSamplingInterval = detailWindowSamplingInterval
        self.menuBarSamplingInterval = menuBarSamplingInterval
        self.warmUpDeltaDelay = warmUpDeltaDelay
        self.oneShotDeltaDelay = oneShotDeltaDelay
        self.wakeRecoveryDelay = wakeRecoveryDelay
        self.maxDeltaAgeSeconds = maxDeltaAgeSeconds
        self.latestSleepState = SleepAssertionState(appRules: ruleStore.allRules())
    }

    deinit {
        Self.teardownNonisolatedResources(
            from: lifecycleBox,
            workspaceCenter: workspaceCenter,
            assertionGuard: assertionGuard,
            markTerminated: true
        )
    }

    /// Synchronous emergency assertion release safe to invoke directly from `NSApplicationDelegate.applicationWillTerminate`.
    public nonisolated func releaseAllAssertionsImmediately() {
        assertionGuard.releaseImmediately(markTerminated: true)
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
            let sleepPart = latestSleepState.effectiveMode.isPreventingSleep
                ? "防休眠：\(latestSleepState.effectiveMode.shortLabel)"
                : "原生休眠"
            let memPart = latestMetrics.memoryTotalBytes > 0
                ? "内存 \(SystemDataFormatter.formatBytes(latestMetrics.memoryUsedBytes))"
                : "看板就绪"
            let cadencePart = (activeSamplingInterval == nil) ? "空闲 0 轮询" : "按需采样中"
            summary = "\(sleepPart) · \(memPart) · \(cadencePart)"
        }

        return FormaModuleDescriptor(
            id: .system,
            state: currentRuntimeState,
            milestoneTag: "EXT-006",
            statusSummary: summary
        )
    }

    public func start() async throws {
        moduleEnabled = true
        sleepWakeGeneration &+= 1
        isSystemSleeping = false
        assertionGuard.resumeAcceptingAssertions()

        if hasInternalBattery == nil {
            hasInternalBattery = backend.detectHasInternalBattery()
        }

        installWorkspaceObserversIfNeeded()
        await transitionRuntimeState(to: .running)

        // Evaluate app-based sleep rules once at launch (event-driven thereafter)
        try? await reconcileSleepAssertionState(publishIfChanged: true)

        // Seed baseline metrics, external volumes & Bluetooth peripherals once without blocking
        latestVolumes = await backend.listExternalVolumesAsync()
        latestBluetoothPeripherals = await backend.readBluetoothPeripheralsAsync()
        _ = await performHardwareSample(allowWhenIdle: true, refreshPeripherals: false)

        reconcileSamplingLoop()
    }

    public func stop() async {
        let wasPreventingSleep = latestSleepState.effectiveMode.isPreventingSleep
            || assertionGuard.hasActiveHandle

        moduleEnabled = false
        sleepWakeGeneration &+= 1
        expiryTimerGeneration &+= 1
        isSystemSleeping = false
        currentSamplingMode = .idle
        previousRawSample = nil
        previousCPUTicksSample = nil
        previousNetworkSample = nil
        previousDiskSample = nil

        manualSleepMode = .inactive
        manualDurationPreset = .indefinite
        manualExpiresAt = nil

        Self.teardownNonisolatedResources(
            from: lifecycleBox,
            workspaceCenter: workspaceCenter,
            assertionGuard: assertionGuard,
            markTerminated: false
        )

        latestSleepState = SleepAssertionState(
            effectiveMode: .inactive,
            manualMode: .inactive,
            durationPreset: .indefinite,
            expiresAt: nil,
            activeRuleMatchedApps: [],
            appRules: ruleStore.allRules(),
            hasActiveAssertionHandle: false
        )

        if wasPreventingSleep {
            await eventBus.publish(.powerAssertionChanged(isPreventingSleep: false))
        }

        let continuations = Array(stateSubscribers.values)
        stateSubscribers.removeAll()
        for continuation in continuations {
            continuation.finish()
        }

        await transitionRuntimeState(to: .stopped)
    }

    public func setSamplingMode(_ mode: SamplingMode) async {
        guard currentSamplingMode != mode else { return }
        currentSamplingMode = mode
        FormaLogger.system.debug("System sampling mode updated to \(mode.rawValue, privacy: .public)")

        guard moduleEnabled else {
            cancelSamplingTaskOnly()
            return
        }

        reconcileSamplingLoop()
    }

    public func setMenuBarSystemMetricMask(_ mask: MenuBarSystemMetricMask) async {
        guard menuBarSystemMetricMask != mask else { return }
        menuBarSystemMetricMask = mask
        FormaLogger.system.debug("System menu bar metric mask updated to raw=\(mask.rawValue, privacy: .public)")

        guard moduleEnabled else {
            cancelSamplingTaskOnly()
            return
        }

        if currentSamplingMode == .menuBarVisible {
            reconcileSamplingLoop()
        }
    }

    // MARK: - PowerAndSystemControlling

    public func currentStateSnapshot() async -> SystemStateSnapshot {
        buildStateSnapshot()
    }

    public func stateUpdates() async -> AsyncStream<SystemStateSnapshot> {
        let subscriberID = UUID()
        var capturedContinuation: AsyncStream<SystemStateSnapshot>.Continuation?
        let stream = AsyncStream<SystemStateSnapshot>(bufferingPolicy: .bufferingNewest(16)) { continuation in
            capturedContinuation = continuation
        }
        if let continuation = capturedContinuation {
            stateSubscribers[subscriberID] = continuation
            continuation.onTermination = { @Sendable [weak self] _ in
                Task {
                    await self?.removeStateSubscriber(id: subscriberID)
                }
            }
        }
        return stream
    }

    public func readMetricsSnapshot() async throws -> SystemMetricsSnapshot {
        if isSystemSleeping {
            return latestMetrics
        }
        if hasInternalBattery == nil {
            hasInternalBattery = backend.detectHasInternalBattery()
        }

        let includeBattery = (hasInternalBattery == true)
        let firstRaw = await backend.sampleRawMetricsAsync(includeBattery: includeBattery)

        if let prev = previousRawSample {
            let age = firstRaw.timestamp.timeIntervalSince(prev.timestamp)
            if age >= 0.02 && age <= maxDeltaAgeSeconds {
                let computed = buildMetrics(from: firstRaw, previous: prev)
                recordFullSampleBaselines(from: firstRaw)
                latestMetrics = computed
                broadcastCurrentSnapshot()
                return computed
            }
        }

        // Cold or stale baseline: take a short second sample so one-shot callers get real delta rates (never boot averages)
        recordFullSampleBaselines(from: firstRaw)
        do {
            try await Task.sleep(for: oneShotDeltaDelay)
        } catch {
            let baselineOnly = buildMetrics(from: firstRaw, previous: nil)
            latestMetrics = baselineOnly
            return baselineOnly
        }

        guard !isSystemSleeping else {
            return latestMetrics
        }

        let secondRaw = await backend.sampleRawMetricsAsync(includeBattery: includeBattery)
        let computed = buildMetrics(from: secondRaw, previous: firstRaw)
        recordFullSampleBaselines(from: secondRaw)
        latestMetrics = computed
        broadcastCurrentSnapshot()
        return computed
    }

    public func currentSleepAssertionMode() async -> SleepAssertionMode {
        latestSleepState.effectiveMode
    }

    public func sleepAssertionState() async -> SleepAssertionState {
        latestSleepState
    }

    public func setSleepAssertionMode(_ mode: SleepAssertionMode) async throws {
        try await setSleepAssertion(mode: mode, duration: .indefinite)
    }

    public func setSleepAssertion(
        mode: SleepAssertionMode,
        duration: SleepAssertionDurationPreset
    ) async throws {
        // P0-3: Never re-unlock assertionGuard outside start(); block new assertions once stopped/terminated
        if assertionGuard.isTerminated || !moduleEnabled {
            if !mode.isPreventingSleep {
                manualSleepMode = .inactive
                manualDurationPreset = .indefinite
                manualExpiresAt = nil
                cancelAssertionExpiryTaskOnly()
                return
            }
            throw FormaError.moduleUnavailable(
                .system,
                reason: "系统模块未启动或正在退出，拒绝创建新的防休眠断言"
            )
        }

        let previousMode = manualSleepMode
        let previousDuration = manualDurationPreset
        let previousExpiresAt = manualExpiresAt

        let now = assertionDriver.now()
        manualSleepMode = mode
        if mode.isPreventingSleep {
            manualDurationPreset = duration
            manualExpiresAt = duration.seconds.map { now.addingTimeInterval($0) }
        } else {
            manualDurationPreset = .indefinite
            manualExpiresAt = nil
        }

        do {
            try await reconcileSleepAssertionState(publishIfChanged: true)
            scheduleOrCancelExpiryTimer(now: now)
        } catch {
            // P1-3: Roll back manual state and expiry timer if hardware assertion creation fails
            manualSleepMode = previousMode
            manualDurationPreset = previousDuration
            manualExpiresAt = previousExpiresAt
            scheduleOrCancelExpiryTimer(now: assertionDriver.now())
            throw error
        }
    }

    public func upsertAppSleepRule(_ rule: AppSleepRule) async {
        let updatedRules = ruleStore.upsert(rule)
        guard moduleEnabled, !assertionGuard.isTerminated else {
            latestSleepState = SleepAssertionState(appRules: updatedRules)
            broadcastCurrentSnapshot()
            return
        }
        try? await reconcileSleepAssertionState(publishIfChanged: true)
    }

    public func removeAppSleepRule(bundleID: String) async {
        let updatedRules = ruleStore.remove(bundleID: bundleID)
        guard moduleEnabled, !assertionGuard.isTerminated else {
            latestSleepState = SleepAssertionState(appRules: updatedRules)
            broadcastCurrentSnapshot()
            return
        }
        try? await reconcileSleepAssertionState(publishIfChanged: true)
    }

    public func setAppSleepRuleEnabled(_ enabled: Bool, bundleID: String) async {
        let updatedRules = ruleStore.setEnabled(enabled, bundleID: bundleID)
        guard moduleEnabled, !assertionGuard.isTerminated else {
            latestSleepState = SleepAssertionState(appRules: updatedRules)
            broadcastCurrentSnapshot()
            return
        }
        try? await reconcileSleepAssertionState(publishIfChanged: true)
    }

    public func listExternalVolumes() async throws -> [ExternalVolumeInfo] {
        let volumes = await backend.listExternalVolumesAsync()
        latestVolumes = volumes
        broadcastCurrentSnapshot()
        return volumes
    }

    public func ejectVolume(mountPath: String) async throws {
        try await backend.ejectVolumeAsync(mountPath: mountPath)
        latestVolumes = await backend.listExternalVolumesAsync()
        broadcastCurrentSnapshot()
    }

    public func listBluetoothPeripherals() async -> [BluetoothPeripheralBatteryInfo] {
        let peripherals = await backend.readBluetoothPeripheralsAsync()
        latestBluetoothPeripherals = peripherals
        broadcastCurrentSnapshot()
        return peripherals
    }

    public func scanListeningPorts() async -> [ListeningPortEntry] {
        await backend.scanListeningPortsAsync()
    }

    public func terminatePortProcess(pid: Int32, expectedProcessName: String?) async throws {
        try await backend.terminatePortProcessAsync(pid: pid, expectedProcessName: expectedProcessName)
    }

    // MARK: - Internal Sampling Loop (Zero Polling in .idle)

    private var effectiveMenuBarMetricMask: MenuBarSystemMetricMask {
        if hasInternalBattery == false {
            return menuBarSystemMetricMask.subtracting(.battery)
        }
        return menuBarSystemMetricMask
    }

    private var activeSamplingInterval: Duration? {
        switch currentSamplingMode {
        case .idle:
            return nil
        case .popoverOpen:
            return popoverSamplingInterval
        case .detailWindowOpen:
            return detailWindowSamplingInterval
        case .menuBarVisible:
            return effectiveMenuBarMetricMask.isEmpty ? nil : menuBarSamplingInterval
        }
    }

    private func reconcileSamplingLoop() {
        cancelSamplingTaskOnly()

        guard moduleEnabled, !isSystemSleeping, let interval = activeSamplingInterval else {
            // Strictly ZERO background tasks / timers when .idle, sleeping, or stopped
            return
        }

        let warmDelay = warmUpDeltaDelay
        let task = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }

            let neededWarmup = await self.sampleOnLoopTick(forceRefreshPeripherals: true)
            if neededWarmup, !Task.isCancelled {
                do {
                    try await Task.sleep(for: warmDelay)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                _ = await self.sampleOnLoopTick(forceRefreshPeripherals: false)
            }

            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: interval)
                } catch {
                    break
                }
                guard !Task.isCancelled else { break }
                _ = await self.sampleOnLoopTick(forceRefreshPeripherals: false)
            }
        }

        lifecycleBox.withLock { $0.samplingTask = task }
    }

    /// Returns `true` if this tick only established a fresh baseline (no recent previous sample) and needs a quick warm-up delta sample.
    private func sampleOnLoopTick(forceRefreshPeripherals: Bool) async -> Bool {
        guard !Task.isCancelled, moduleEnabled, !isSystemSleeping, currentSamplingMode != .idle else {
            return false
        }
        if currentSamplingMode == .menuBarVisible {
            // Strictly bitmask-selective sampling in .menuBarVisible: ZERO Bluetooth, volume, root capacity, or port scans
            return await performSelectiveMenuBarSample()
        }
        sampleTickCounter &+= 1
        let refreshPeripherals = forceRefreshPeripherals || (sampleTickCounter % 4 == 0)
        return await performHardwareSample(allowWhenIdle: false, refreshPeripherals: refreshPeripherals)
    }

    @discardableResult
    private func performSelectiveMenuBarSample() async -> Bool {
        guard moduleEnabled, !isSystemSleeping, !Task.isCancelled, currentSamplingMode == .menuBarVisible else {
            return false
        }

        if menuBarSystemMetricMask.contains(.battery), hasInternalBattery == nil {
            hasInternalBattery = backend.detectHasInternalBattery()
        }

        let requestedMask = effectiveMenuBarMetricMask
        guard !requestedMask.isEmpty else {
            return false
        }

        let expectedGeneration = sleepWakeGeneration
        let selective = await backend.sampleSelectiveMetricsAsync(mask: requestedMask)

        guard moduleEnabled,
              !isSystemSleeping,
              sleepWakeGeneration == expectedGeneration,
              !Task.isCancelled,
              currentSamplingMode == .menuBarVisible
        else {
            return false
        }

        var establishedNewBaseline = false

        // Preserve cached values for all unsampled fields so toggling/mixing metrics never zeroes unrelated data.
        var nextPerfCPU = latestMetrics.performanceCoreUsage
        var nextEffCPU = latestMetrics.efficiencyCoreUsage
        var nextTotalCPU = latestMetrics.totalCPUUsage
        var nextGPU = latestMetrics.gpuUsage
        var nextMemUsed = latestMetrics.memoryUsedBytes
        var nextMemTotal = latestMetrics.memoryTotalBytes
        var nextMemCompressed = latestMetrics.memoryCompressedBytes
        var nextSwapUsed = latestMetrics.swapUsedBytes
        var nextSwapTotal = latestMetrics.swapTotalBytes
        var nextMemPressure = latestMetrics.memoryPressure
        var nextNetDown = latestMetrics.networkDownloadBytesPerSec
        var nextNetUp = latestMetrics.networkUploadBytesPerSec
        var nextDiskRead = latestMetrics.diskReadBytesPerSec
        var nextDiskWrite = latestMetrics.diskWriteBytesPerSec
        var nextBattery = latestMetrics.battery

        if requestedMask.contains(.cpu), let ticks = selective.coreTicks, let kinds = selective.coreKinds {
            let validPrev: (ticks: [CoreTickSample], kinds: [CPUCoreKind], timestamp: Date)?
            if let prev = previousCPUTicksSample {
                let age = selective.timestamp.timeIntervalSince(prev.timestamp)
                validPrev = (age >= 0.02 && age <= maxDeltaAgeSeconds) ? prev : nil
            } else {
                validPrev = nil
            }
            if validPrev == nil {
                establishedNewBaseline = true
            }
            let cpuLoad = CPULoadDeltaCalculator.calculate(
                previous: validPrev?.ticks,
                current: ticks,
                coreKinds: kinds
            )
            previousCPUTicksSample = (ticks: ticks, kinds: kinds, timestamp: selective.timestamp)
            if validPrev != nil {
                nextPerfCPU = cpuLoad.performanceCoreUsage
                nextEffCPU = cpuLoad.efficiencyCoreUsage
                nextTotalCPU = cpuLoad.totalUsage
            }
        }

        if requestedMask.contains(.gpu) {
            nextGPU = selective.gpuUsage
        }

        if requestedMask.contains(.memory), let mem = selective.memory {
            nextMemUsed = mem.usedBytes
            nextMemTotal = mem.totalBytes
            nextMemCompressed = mem.compressedBytes
            nextSwapUsed = mem.swapUsedBytes
            nextSwapTotal = mem.swapTotalBytes
            nextMemPressure = mem.pressure
        }

        if requestedMask.contains(.network), let counters = selective.networkCounters {
            let validPrev: NetworkCounterSample?
            if let prev = previousNetworkSample {
                let age = selective.timestamp.timeIntervalSince(prev.timestamp)
                validPrev = (age >= 0.02 && age <= maxDeltaAgeSeconds) ? prev : nil
            } else {
                validPrev = nil
            }
            if validPrev == nil {
                establishedNewBaseline = true
            }
            let elapsed = validPrev.map { selective.timestamp.timeIntervalSince($0.timestamp) } ?? 0
            let netRates = NetworkCounterDeltaCalculator.calculate(
                previous: validPrev?.counters,
                current: counters,
                elapsedSeconds: elapsed
            )
            previousNetworkSample = NetworkCounterSample(counters: counters, timestamp: selective.timestamp)
            if validPrev != nil {
                nextNetDown = netRates.downloadBytesPerSec
                nextNetUp = netRates.uploadBytesPerSec
            }
        }

        if requestedMask.contains(.diskIO), let diskCounters = selective.diskCounters {
            let validPrev: (counters: [UInt64: DiskDriverCounters], timestamp: Date)?
            if let prev = previousDiskSample {
                let age = selective.timestamp.timeIntervalSince(prev.timestamp)
                validPrev = (age >= 0.02 && age <= maxDeltaAgeSeconds) ? prev : nil
            } else {
                validPrev = nil
            }
            if validPrev == nil {
                establishedNewBaseline = true
            }
            let elapsed = validPrev.map { selective.timestamp.timeIntervalSince($0.timestamp) } ?? 0
            let diskRates = DiskCounterDeltaCalculator.calculate(
                previous: validPrev?.counters,
                current: diskCounters,
                elapsedSeconds: elapsed
            )
            previousDiskSample = (counters: diskCounters, timestamp: selective.timestamp)
            if validPrev != nil {
                nextDiskRead = diskRates.readBytesPerSec
                nextDiskWrite = diskRates.writeBytesPerSec
            }
        }

        if requestedMask.contains(.battery) {
            nextBattery = (hasInternalBattery == true) ? selective.battery : nil
        }

        latestMetrics = SystemMetricsSnapshot(
            performanceCoreUsage: nextPerfCPU,
            efficiencyCoreUsage: nextEffCPU,
            memoryUsedBytes: nextMemUsed,
            memoryTotalBytes: nextMemTotal,
            battery: nextBattery,
            timestamp: selective.timestamp,
            totalCPUUsage: nextTotalCPU,
            gpuUsage: nextGPU,
            memoryCompressedBytes: nextMemCompressed,
            swapUsedBytes: nextSwapUsed,
            swapTotalBytes: nextSwapTotal,
            memoryPressure: nextMemPressure,
            networkDownloadBytesPerSec: nextNetDown,
            networkUploadBytesPerSec: nextNetUp,
            diskReadBytesPerSec: nextDiskRead,
            diskWriteBytesPerSec: nextDiskWrite,
            rootVolumeAvailableBytes: latestMetrics.rootVolumeAvailableBytes,
            rootVolumeTotalBytes: latestMetrics.rootVolumeTotalBytes
        )

        broadcastCurrentSnapshot()
        return establishedNewBaseline
    }

    private func recordFullSampleBaselines(from raw: RawSystemHardwareSample) {
        previousRawSample = raw
        previousCPUTicksSample = (ticks: raw.coreTicks, kinds: raw.coreKinds, timestamp: raw.timestamp)
        previousNetworkSample = NetworkCounterSample(counters: raw.networkCounters, timestamp: raw.timestamp)
        previousDiskSample = (counters: raw.diskCounters, timestamp: raw.timestamp)
    }

    @discardableResult
    private func performHardwareSample(allowWhenIdle: Bool, refreshPeripherals: Bool) async -> Bool {
        guard moduleEnabled, !isSystemSleeping else {
            return false
        }
        if !allowWhenIdle && (Task.isCancelled || currentSamplingMode == .idle) {
            return false
        }

        if hasInternalBattery == nil {
            hasInternalBattery = backend.detectHasInternalBattery()
        }

        let expectedGeneration = sleepWakeGeneration
        let includeBattery = (hasInternalBattery == true)
        let raw = await backend.sampleRawMetricsAsync(includeBattery: includeBattery)

        let freshBluetooth: [BluetoothPeripheralBatteryInfo]?
        if refreshPeripherals {
            freshBluetooth = await backend.readBluetoothPeripheralsAsync()
        } else {
            freshBluetooth = nil
        }

        guard moduleEnabled, !isSystemSleeping, sleepWakeGeneration == expectedGeneration else {
            return false
        }
        if !allowWhenIdle && (Task.isCancelled || currentSamplingMode == .idle) {
            return false
        }

        let validPrevious: RawSystemHardwareSample?
        if let prev = previousRawSample {
            let age = raw.timestamp.timeIntervalSince(prev.timestamp)
            validPrevious = (age >= 0.02 && age <= maxDeltaAgeSeconds) ? prev : nil
        } else {
            validPrevious = nil
        }

        let establishedNewBaseline = (validPrevious == nil)
        let metrics = buildMetrics(from: raw, previous: validPrevious)
        recordFullSampleBaselines(from: raw)
        latestMetrics = metrics
        if let freshBluetooth {
            latestBluetoothPeripherals = freshBluetooth
        }

        broadcastCurrentSnapshot()
        return establishedNewBaseline
    }

    private func buildMetrics(
        from current: RawSystemHardwareSample,
        previous: RawSystemHardwareSample?
    ) -> SystemMetricsSnapshot {
        let elapsed = previous.map { current.timestamp.timeIntervalSince($0.timestamp) } ?? 0
        let cpuLoad = CPULoadDeltaCalculator.calculate(
            previous: previous?.coreTicks,
            current: current.coreTicks,
            coreKinds: current.coreKinds
        )
        let netRates: (downloadBytesPerSec: Double?, uploadBytesPerSec: Double?)
        if let previous {
            netRates = NetworkCounterDeltaCalculator.calculate(
                previous: previous.networkCounters,
                current: current.networkCounters,
                elapsedSeconds: elapsed
            )
        } else if let prevNet = previousNetworkSample {
            let netElapsed = current.timestamp.timeIntervalSince(prevNet.timestamp)
            if netElapsed >= 0.02 && netElapsed <= maxDeltaAgeSeconds {
                netRates = NetworkCounterDeltaCalculator.calculate(
                    previous: prevNet.counters,
                    current: current.networkCounters,
                    elapsedSeconds: netElapsed
                )
            } else {
                netRates = (nil, nil)
            }
        } else {
            netRates = (nil, nil)
        }
        let diskRates = DiskCounterDeltaCalculator.calculate(
            previous: previous?.diskCounters,
            current: current.diskCounters,
            elapsedSeconds: elapsed
        )

        return SystemMetricsSnapshot(
            performanceCoreUsage: cpuLoad.performanceCoreUsage,
            efficiencyCoreUsage: cpuLoad.efficiencyCoreUsage,
            memoryUsedBytes: current.memoryUsedBytes,
            memoryTotalBytes: current.memoryTotalBytes,
            battery: (hasInternalBattery == true) ? current.battery : nil,
            timestamp: current.timestamp,
            totalCPUUsage: cpuLoad.totalUsage,
            gpuUsage: current.gpuUsage,
            memoryCompressedBytes: current.memoryCompressedBytes,
            swapUsedBytes: current.swapUsedBytes,
            swapTotalBytes: current.swapTotalBytes,
            memoryPressure: current.memoryPressure,
            networkDownloadBytesPerSec: netRates.downloadBytesPerSec,
            networkUploadBytesPerSec: netRates.uploadBytesPerSec,
            diskReadBytesPerSec: diskRates.readBytesPerSec,
            diskWriteBytesPerSec: diskRates.writeBytesPerSec,
            rootVolumeAvailableBytes: current.rootVolumeAvailableBytes,
            rootVolumeTotalBytes: current.rootVolumeTotalBytes
        )
    }

    // MARK: - Sleep Assertion State & One-Shot Expiry Timer

    private func reconcileSleepAssertionState(publishIfChanged: Bool) async throws {
        let now = assertionDriver.now()
        let rules = ruleStore.allRules()
        let runningApps = assertionDriver.readRunningApplications()

        let eval = SleepAssertionEvaluator.evaluate(
            manualMode: manualSleepMode,
            durationPreset: manualDurationPreset,
            expiresAt: manualExpiresAt,
            rules: rules,
            runningApps: runningApps,
            now: now
        )

        manualSleepMode = eval.manualMode
        manualDurationPreset = eval.durationPreset
        manualExpiresAt = eval.expiresAt
        if manualExpiresAt == nil {
            cancelAssertionExpiryTaskOnly()
        }

        let previousEffectivePreventing = latestSleepState.effectiveMode.isPreventingSleep
        _ = try assertionGuard.transition(to: eval.effectiveMode, reason: eval.reasonText)

        let nextState = SleepAssertionState(
            effectiveMode: eval.effectiveMode,
            manualMode: eval.manualMode,
            durationPreset: eval.durationPreset,
            expiresAt: eval.expiresAt,
            activeRuleMatchedApps: eval.activeRuleMatchedApps,
            activeRuleMatchedBundleIDs: eval.activeRuleMatchedBundleIDs,
            appRules: rules,
            hasActiveAssertionHandle: assertionGuard.hasActiveHandle
        )
        latestSleepState = nextState

        let currentPreventing = nextState.effectiveMode.isPreventingSleep
        if publishIfChanged && previousEffectivePreventing != currentPreventing {
            await eventBus.publish(.powerAssertionChanged(isPreventingSleep: currentPreventing))
        }

        broadcastCurrentSnapshot()
    }

    private func scheduleOrCancelExpiryTimer(now: Date) {
        cancelAssertionExpiryTaskOnly()
        expiryTimerGeneration &+= 1

        guard manualSleepMode.isPreventingSleep, let expiresAt = manualExpiresAt else {
            return
        }

        let remaining = max(0.001, expiresAt.timeIntervalSince(now))
        let expectedGen = expiryTimerGeneration

        let timerTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(Int((remaining * 1000.0).rounded(.up))))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await self?.handleAssertionTimerExpired(expectedGeneration: expectedGen)
        }

        lifecycleBox.withLock { $0.assertionExpiryTask = timerTask }
    }

    private func handleAssertionTimerExpired(expectedGeneration: UInt64) async {
        guard expiryTimerGeneration == expectedGeneration, manualSleepMode.isPreventingSleep else {
            return
        }
        manualSleepMode = .inactive
        manualDurationPreset = .indefinite
        manualExpiresAt = nil
        FormaLogger.system.info("Timed IOPMAssertion expired; restoring sleep policy")
        try? await reconcileSleepAssertionState(publishIfChanged: true)
    }

    // MARK: - Pure Event-Driven Workspace Observers

    private func installWorkspaceObserversIfNeeded() {
        let alreadyInstalled = lifecycleBox.withLock { !$0.workspaceObservers.isEmpty }
        guard !alreadyInstalled else { return }

        var observers: [NSObjectProtocol] = []

        let sleepObs = workspaceCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { await self?.handleSystemWillSleep() }
        }
        observers.append(sleepObs)

        let wakeObs = workspaceCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { await self?.handleSystemDidWake() }
        }
        observers.append(wakeObs)

        let appLaunchObs = workspaceCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { await self?.handleRunningApplicationsChanged() }
        }
        observers.append(appLaunchObs)

        let appTerminateObs = workspaceCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { await self?.handleRunningApplicationsChanged() }
        }
        observers.append(appTerminateObs)

        let volumeNotificationNames: [Notification.Name] = [
            NSWorkspace.didMountNotification,
            NSWorkspace.didUnmountNotification,
            NSWorkspace.didRenameVolumeNotification
        ]
        for notifName in volumeNotificationNames {
            let obs = workspaceCenter.addObserver(
                forName: notifName,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                Task { await self?.handleMountedVolumesChanged() }
            }
            observers.append(obs)
        }

        lifecycleBox.withLockUnchecked { $0.workspaceObservers = observers }
    }

    private func handleSystemWillSleep() async {
        sleepWakeGeneration &+= 1
        isSystemSleeping = true
        previousRawSample = nil
        previousCPUTicksSample = nil
        previousNetworkSample = nil
        previousDiskSample = nil

        lifecycleBox.withLock { box in
            box.wakeRecoveryTask?.cancel()
            box.wakeRecoveryTask = nil
            box.samplingTask?.cancel()
            box.samplingTask = nil
        }
        FormaLogger.system.info("Paused system metrics sampling prior to system sleep")
    }

    private func handleSystemDidWake() async {
        guard moduleEnabled, !assertionGuard.isTerminated else { return }
        sleepWakeGeneration &+= 1
        let expectedGen = sleepWakeGeneration
        let delay = wakeRecoveryDelay

        // Reconcile timed assertion immediately if deadline elapsed during manual sleep,
        // or re-align wall-clock expiry Task.sleep if deadline is still in the future
        try? await reconcileSleepAssertionState(publishIfChanged: true)
        if manualSleepMode.isPreventingSleep, manualExpiresAt != nil {
            scheduleOrCancelExpiryTimer(now: assertionDriver.now())
        }

        let recovery = Task { [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await self?.completeWakeRecovery(expectedGeneration: expectedGen)
        }

        lifecycleBox.withLock { box in
            box.wakeRecoveryTask?.cancel()
            box.wakeRecoveryTask = recovery
        }
    }

    private func completeWakeRecovery(expectedGeneration: UInt64) async {
        guard !Task.isCancelled, moduleEnabled, sleepWakeGeneration == expectedGeneration else {
            return
        }
        let volumes = await backend.listExternalVolumesAsync()

        // Secondary generation & lifecycle check after async I/O suspension (guards against DarkWake secondary sleep / stop)
        guard !Task.isCancelled, moduleEnabled, sleepWakeGeneration == expectedGeneration else {
            return
        }
        isSystemSleeping = false
        latestVolumes = volumes

        if currentSamplingMode != .idle {
            reconcileSamplingLoop()
        } else {
            broadcastCurrentSnapshot()
            FormaLogger.system.debug("System woke in .idle mode; keeping system metrics polling paused")
        }
    }

    private func handleRunningApplicationsChanged() async {
        guard moduleEnabled, !assertionGuard.isTerminated else { return }
        // Skip work completely if user has no enabled app sleep rules
        let hasActiveRules = ruleStore.allRules().contains(where: \.isEnabled)
        guard hasActiveRules || !latestSleepState.activeRuleMatchedApps.isEmpty else {
            return
        }
        try? await reconcileSleepAssertionState(publishIfChanged: true)
    }

    private func handleMountedVolumesChanged() async {
        guard moduleEnabled, !isSystemSleeping else { return }
        let expectedGen = sleepWakeGeneration
        let volumes = await backend.listExternalVolumesAsync()
        guard moduleEnabled, !isSystemSleeping, sleepWakeGeneration == expectedGen else { return }
        latestVolumes = volumes
        broadcastCurrentSnapshot()
    }

    // MARK: - Snapshot & Lifecycle Helpers

    private func buildStateSnapshot() -> SystemStateSnapshot {
        let updatedTimestamp = max(latestMetrics.timestamp, assertionDriver.now())
        return SystemStateSnapshot(
            metrics: latestMetrics,
            sleepAssertion: latestSleepState,
            externalVolumes: latestVolumes,
            bluetoothPeripherals: latestBluetoothPeripherals,
            updatedAt: updatedTimestamp
        )
    }

    private func broadcastCurrentSnapshot() {
        guard !stateSubscribers.isEmpty else { return }
        let snapshot = buildStateSnapshot()
        for continuation in stateSubscribers.values {
            continuation.yield(snapshot)
        }
    }

    private func cancelSamplingTaskOnly() {
        let existing = lifecycleBox.withLock { box -> Task<Void, Never>? in
            let current = box.samplingTask
            box.samplingTask = nil
            return current
        }
        existing?.cancel()
    }

    private func cancelAssertionExpiryTaskOnly() {
        let existing = lifecycleBox.withLock { box -> Task<Void, Never>? in
            let current = box.assertionExpiryTask
            box.assertionExpiryTask = nil
            return current
        }
        existing?.cancel()
    }

    private func transitionRuntimeState(to next: ModuleRuntimeState) async {
        guard currentRuntimeState != next else { return }
        currentRuntimeState = next
        await eventBus.publish(.moduleStateChanged(.system, next))
    }

    private func removeStateSubscriber(id: UUID) {
        stateSubscribers.removeValue(forKey: id)
    }

    private nonisolated static func teardownNonisolatedResources(
        from box: OSAllocatedUnfairLock<SystemModuleLifecycleBox>,
        workspaceCenter: NotificationCenter,
        assertionGuard: ActiveAssertionHandleGuard,
        markTerminated: Bool
    ) {
        let extracted = box.withLockUnchecked { state -> SystemModuleLifecycleBox in
            let copy = state
            state = SystemModuleLifecycleBox()
            return copy
        }

        extracted.samplingTask?.cancel()
        extracted.wakeRecoveryTask?.cancel()
        extracted.assertionExpiryTask?.cancel()

        for obs in extracted.workspaceObservers {
            workspaceCenter.removeObserver(obs)
        }

        assertionGuard.releaseImmediately(markTerminated: markTerminated)
    }
}
