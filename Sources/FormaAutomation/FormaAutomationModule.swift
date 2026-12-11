import AppKit
import FormaCore
import Foundation
import os

public enum SceneWorkspaceNotificationKey {
    /// Optional String key for synthetic `NSWorkspace` app launch/termination notifications in tests.
    public static let bundleIdentifier = "forma.automation.bundleIdentifier"
}

public struct SceneEngineDiagnostics: Sendable, Equatable {
    public let isModuleEnabled: Bool
    public let isSystemSleeping: Bool
    public let isEventBusSubscriptionActive: Bool
    public let isThermalStreamActive: Bool
    public let isSchedulerTimerActive: Bool
    public let isAppLifecycleObserverInstalled: Bool
    public let installedNotificationObserverCount: Int
    public let activeBackgroundTaskCount: Int

    public init(
        isModuleEnabled: Bool,
        isSystemSleeping: Bool,
        isEventBusSubscriptionActive: Bool,
        isThermalStreamActive: Bool,
        isSchedulerTimerActive: Bool,
        isAppLifecycleObserverInstalled: Bool,
        installedNotificationObserverCount: Int,
        activeBackgroundTaskCount: Int
    ) {
        self.isModuleEnabled = isModuleEnabled
        self.isSystemSleeping = isSystemSleeping
        self.isEventBusSubscriptionActive = isEventBusSubscriptionActive
        self.isThermalStreamActive = isThermalStreamActive
        self.isSchedulerTimerActive = isSchedulerTimerActive
        self.isAppLifecycleObserverInstalled = isAppLifecycleObserverInstalled
        self.installedNotificationObserverCount = installedNotificationObserverCount
        self.activeBackgroundTaskCount = activeBackgroundTaskCount
    }
}

private struct AutomationLifecycleBox: @unchecked Sendable {
    var eventBusTask: Task<Void, Never>?
    var thermalStreamTask: Task<Void, Never>?
    var schedulerTask: Task<Void, Never>?
    var willSleepObserver: NSObjectProtocol?
    var didWakeObserver: NSObjectProtocol?
    var thermalNotificationObserver: NSObjectProtocol?
    var clockDidChangeObserver: NSObjectProtocol?
    var timeZoneDidChangeObserver: NSObjectProtocol?
    var appLaunchedObserver: NSObjectProtocol?
    var appTerminatedObserver: NSObjectProtocol?

    var installedObserverCount: Int {
        var count = 0
        if willSleepObserver != nil { count += 1 }
        if didWakeObserver != nil { count += 1 }
        if thermalNotificationObserver != nil { count += 1 }
        if clockDidChangeObserver != nil { count += 1 }
        if timeZoneDidChangeObserver != nil { count += 1 }
        if appLaunchedObserver != nil { count += 1 }
        if appTerminatedObserver != nil { count += 1 }
        return count
    }

    var activeTaskCount: Int {
        var count = 0
        if eventBusTask != nil { count += 1 }
        if thermalStreamTask != nil { count += 1 }
        if schedulerTask != nil { count += 1 }
        return count
    }
}

private struct ScheduleDedupeKey: Sendable, Hashable {
    let sceneID: UUID
    let trigger: SceneTrigger
}

private enum ScheduleWakeupDisposition: Sendable, Equatable {
    case fired
    case tooEarly(remaining: TimeInterval)
    case staleSkipped
    case cancelledOrInactive
}

public actor FormaAutomationModule: FormaModule, SceneControlling {
    public nonisolated let moduleID: FormaModuleID = .automation

    private static let maxEarlyWakeupRetries = 32
    private static let minRetrySleepFloorSeconds: TimeInterval = 0.010

    private let eventBus: FormaEventBus
    private let ruleStore: SceneRuleStore
    private let displayController: (any DisplayControlling)?
    private let audioController: (any AudioControlling)?
    private let thermalController: (any ThermalControlling)?
    private let powerController: (any PowerAndSystemControlling)?
    private let workspaceNotificationCenter: NotificationCenter
    private let processNotificationCenter: NotificationCenter
    private let calendar: Calendar
    private let nowProvider: @Sendable () -> Date
    private let readProcessThermalPressure: @Sendable () -> SystemThermalPressure
    private let sleepForSeconds: @Sendable (TimeInterval) async throws -> Void

    private let lifecycleBox = OSAllocatedUnfairLock(initialState: AutomationLifecycleBox())

    private var moduleEnabled = false
    private var lifecycleGeneration: UInt64 = 0
    private var currentRuntimeState: ModuleRuntimeState = .stopped
    private var currentSamplingMode: SamplingMode = .idle
    private var isSystemSleeping = false
    private var schedulerGeneration: UInt64 = 0

    private var knownExternalDisplayNamesByID: [UInt32: String] = [:]
    private var lastKnownThermalPressure: SystemThermalPressure = .nominal
    private var lastAutoTriggeredAtBySceneID: [UUID: Date] = [:]
    private var firedScheduleMinuteByKey: [ScheduleDedupeKey: ScheduledMinuteStamp] = [:]

    private var currentActiveSceneID: UUID?
    private var latestReport: SceneExecutionReport?
    private var lastRevertSnapshot: SceneRevertSnapshot?

    private var tailExecutionTask: Task<Void, Never>?
    private var tailExecutionID: UInt64 = 0
    private var activeOperationCancellers: [UInt64: @Sendable () -> Void] = [:]

    private var stateSubscribers: [UUID: AsyncStream<SceneStateSnapshot>.Continuation] = [:]

    public init(
        eventBus: FormaEventBus = FormaEventBus(),
        ruleStore: SceneRuleStore = SceneRuleStore(),
        displayController: (any DisplayControlling)? = nil,
        audioController: (any AudioControlling)? = nil,
        thermalController: (any ThermalControlling)? = nil,
        powerController: (any PowerAndSystemControlling)? = nil,
        workspaceNotificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        processNotificationCenter: NotificationCenter = .default,
        calendar: Calendar = .autoupdatingCurrent,
        nowProvider: @escaping @Sendable () -> Date = { Date() },
        readProcessThermalPressure: @escaping @Sendable () -> SystemThermalPressure = {
            SystemThermalPressure(processThermalState: ProcessInfo.processInfo.thermalState)
        },
        sleepForSeconds: @escaping @Sendable (TimeInterval) async throws -> Void = { seconds in
            try await Task.sleep(for: .seconds(max(seconds, 0.001)))
        }
    ) {
        self.eventBus = eventBus
        self.ruleStore = ruleStore
        self.displayController = displayController
        self.audioController = audioController
        self.thermalController = thermalController
        self.powerController = powerController
        self.workspaceNotificationCenter = workspaceNotificationCenter
        self.processNotificationCenter = processNotificationCenter
        self.calendar = calendar
        self.nowProvider = nowProvider
        self.readProcessThermalPressure = readProcessThermalPressure
        self.sleepForSeconds = sleepForSeconds
    }

    deinit {
        Self.teardownNonisolatedResources(
            from: lifecycleBox,
            workspaceCenter: workspaceNotificationCenter,
            processCenter: processNotificationCenter
        )
    }

    // MARK: - FormaModule

    public var isEnabled: Bool {
        moduleEnabled
    }

    public var runtimeState: ModuleRuntimeState {
        currentRuntimeState
    }

    public var descriptor: FormaModuleDescriptor {
        let scenes = ruleStore.allScenes()
        let enabledCount = scenes.filter(\.isEnabled).count
        let summary: String

        if !moduleEnabled {
            summary = "模块未启动（已配置 \(scenes.count) 个场景）"
        } else {
            let hasSchedule = SceneScheduleCalculator.hasActiveScheduledTrigger(in: scenes)
            let cadenceNote = hasSchedule ? "按需定时待命" : "纯事件驱动 · 0 轮询"
            if let active = scenes.first(where: { $0.id == currentActiveSceneID }) {
                summary = "激活：\(active.name) · \(enabledCount)/\(scenes.count) 启用 · \(cadenceNote)"
            } else {
                summary = "已启用 \(enabledCount)/\(scenes.count) 个场景 · \(cadenceNote)"
            }
        }

        return FormaModuleDescriptor(
            id: .automation,
            state: currentRuntimeState,
            milestoneTag: "AUTO-008",
            statusSummary: summary
        )
    }

    public func start() async throws {
        lifecycleGeneration &+= 1
        let token = lifecycleGeneration

        Self.teardownNonisolatedResources(
            from: lifecycleBox,
            workspaceCenter: workspaceNotificationCenter,
            processCenter: processNotificationCenter
        )

        moduleEnabled = true
        isSystemSleeping = false
        schedulerGeneration &+= 1

        guard await initializeHardwareBaselines(expectedLifecycleToken: token) else {
            return
        }
        guard await installCoreObserversAndStreams(expectedLifecycleToken: token) else {
            return
        }
        guard moduleEnabled, lifecycleGeneration == token else {
            Self.teardownNonisolatedResources(
                from: lifecycleBox,
                workspaceCenter: workspaceNotificationCenter,
                processCenter: processNotificationCenter
            )
            return
        }

        reconcileDynamicMonitors()
        await transitionRuntimeState(to: .running, expectedLifecycleToken: token)

        guard moduleEnabled, lifecycleGeneration == token else {
            return
        }
        broadcastStateSnapshot()
        FormaLogger.automation.info("FormaAutomationModule started in pure event-driven mode")
    }

    public func stop() async {
        lifecycleGeneration &+= 1
        let token = lifecycleGeneration
        moduleEnabled = false
        isSystemSleeping = false
        currentSamplingMode = .idle
        schedulerGeneration &+= 1

        Self.teardownNonisolatedResources(
            from: lifecycleBox,
            workspaceCenter: workspaceNotificationCenter,
            processCenter: processNotificationCenter
        )

        // Cancel in-flight inner execution tasks WITHOUT breaking tailExecutionTask serial chain!
        let cancellers = Array(activeOperationCancellers.values)
        for cancel in cancellers {
            cancel()
        }

        let continuations = Array(stateSubscribers.values)
        stateSubscribers.removeAll()
        for continuation in continuations {
            continuation.finish()
        }

        await transitionRuntimeState(to: .stopped, expectedLifecycleToken: token)
        FormaLogger.automation.info("FormaAutomationModule stopped; all tasks and observers torn down")
    }

    public func setSamplingMode(_ mode: SamplingMode) async {
        currentSamplingMode = mode
        FormaLogger.automation.debug(
            "Automation sampling mode updated to \(mode.rawValue, privacy: .public) (event-driven, zero hardware polling)"
        )
    }

    public func diagnostics() -> SceneEngineDiagnostics {
        lifecycleBox.withLockUnchecked { box in
            SceneEngineDiagnostics(
                isModuleEnabled: moduleEnabled,
                isSystemSleeping: isSystemSleeping,
                isEventBusSubscriptionActive: box.eventBusTask != nil,
                isThermalStreamActive: box.thermalStreamTask != nil,
                isSchedulerTimerActive: box.schedulerTask != nil,
                isAppLifecycleObserverInstalled: box.appLaunchedObserver != nil || box.appTerminatedObserver != nil,
                installedNotificationObserverCount: box.installedObserverCount,
                activeBackgroundTaskCount: box.activeTaskCount
            )
        }
    }

    // MARK: - SceneControlling

    public func listScenes() async -> [SmartScene] {
        ruleStore.allScenes()
    }

    @discardableResult
    public func saveScene(_ scene: SmartScene) async throws -> SmartScene {
        let saved = try ruleStore.save(scene)
        reconcileDynamicMonitors()
        broadcastStateSnapshot()
        return saved
    }

    public func deleteScene(id: UUID) async throws {
        try ruleStore.delete(id: id)
        lastAutoTriggeredAtBySceneID.removeValue(forKey: id)
        firedScheduleMinuteByKey = firedScheduleMinuteByKey.filter { $0.key.sceneID != id }
        if currentActiveSceneID == id {
            currentActiveSceneID = nil
        }
        reconcileDynamicMonitors()
        broadcastStateSnapshot()
    }

    @discardableResult
    public func setSceneEnabled(_ enabled: Bool, id: UUID) async throws -> SmartScene {
        let updated = try ruleStore.setEnabled(enabled, for: id)
        if !enabled {
            firedScheduleMinuteByKey = firedScheduleMinuteByKey.filter { $0.key.sceneID != id }
        }
        reconcileDynamicMonitors()
        broadcastStateSnapshot()
        return updated
    }

    @discardableResult
    public func resetBuiltInScenes() async -> [SmartScene] {
        let reset = ruleStore.resetBuiltInScenes()
        reconcileDynamicMonitors()
        broadcastStateSnapshot()
        return reset
    }

    @discardableResult
    public func executeScene(id: UUID) async throws -> SceneExecutionReport {
        guard ruleStore.scene(for: id) != nil else {
            throw FormaError.invalidParameter("未找到指定的场景（ID: \(id.uuidString)）")
        }

        return try await runSerialized { [self] in
            guard let latestScene = await self.lookupScene(id: id) else {
                throw FormaError.invalidParameter("未找到指定的场景（ID: \(id.uuidString)）")
            }
            return await self.performSceneExecution(scene: latestScene, origin: .manual)
        }
    }

    @discardableResult
    public func revertLastScene() async throws -> SceneExecutionReport {
        return try await runSerialized { [self] in
            try await self.performRevertLastScene()
        }
    }

    public func activeScene() async -> SmartScene? {
        guard let currentActiveSceneID else { return nil }
        return ruleStore.scene(for: currentActiveSceneID)
    }

    public func lastExecutionReport() async -> SceneExecutionReport? {
        latestReport
    }

    public func currentSnapshot() async -> SceneStateSnapshot {
        makeCurrentSnapshot()
    }

    public func stateUpdates() async -> AsyncStream<SceneStateSnapshot> {
        let subscriberID = UUID()
        var capturedContinuation: AsyncStream<SceneStateSnapshot>.Continuation?
        let stream = AsyncStream<SceneStateSnapshot>(bufferingPolicy: .bufferingNewest(16)) { continuation in
            capturedContinuation = continuation
        }
        if let continuation = capturedContinuation {
            stateSubscribers[subscriberID] = continuation
            continuation.yield(makeCurrentSnapshot())
            continuation.onTermination = { @Sendable [weak self] _ in
                Task {
                    await self?.removeStateSubscriber(id: subscriberID)
                }
            }
        }
        return stream
    }

    // MARK: - Serialized Scene Execution & Revert Core

    private func runSerialized<T: Sendable>(
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        tailExecutionID &+= 1
        let opID = tailExecutionID
        let predecessor = tailExecutionTask

        let workTask = Task<T, any Error> {
            await predecessor?.value
            try Task.checkCancellation()
            return try await operation()
        }

        activeOperationCancellers[opID] = {
            workTask.cancel()
        }

        let gateTask = Task<Void, Never> { [weak self] in
            _ = try? await workTask.value
            await self?.completeSerializedOperation(id: opID)
        }
        tailExecutionTask = gateTask

        return try await withTaskCancellationHandler {
            try await workTask.value
        } onCancel: {
            workTask.cancel()
        }
    }

    private func completeSerializedOperation(id: UInt64) {
        activeOperationCancellers.removeValue(forKey: id)
        if tailExecutionID == id {
            tailExecutionTask = nil
        }
    }

    private func lookupScene(id: UUID) -> SmartScene? {
        ruleStore.scene(for: id)
    }

    private func performSceneExecution(
        scene: SmartScene,
        origin: SceneExecutionOrigin
    ) async -> SceneExecutionReport {
        let startAt = nowProvider()

        // Guard against self-induced hardware echoes while hardware I/O is in flight
        lastAutoTriggeredAtBySceneID[scene.id] = startAt

        let output = await SceneActionExecutor.execute(
            scene: scene,
            origin: origin,
            executedAt: startAt,
            displayController: displayController,
            audioController: audioController,
            thermalController: thermalController,
            powerController: powerController
        )

        // Refresh cooldown timestamp AFTER hardware I/O completes so lagging hardware echo events are covered
        let completedAt = nowProvider()
        lastAutoTriggeredAtBySceneID[scene.id] = completedAt

        // Commit revert snapshot & activeSceneID ONLY when this execution produced genuine hardware mutations:
        // - `output.report.canRevert` strictly reflects whether THIS execution mutated state (`hasAnyRestorableChange`).
        // - 0-change executions never clobber a prior valid `lastRevertSnapshot` or misattribute `currentActiveSceneID`.
        if output.capturedRevertSnapshot.hasAnyRestorableChange {
            if currentActiveSceneID == scene.id,
               let existingSnapshot = lastRevertSnapshot,
               existingSnapshot.sourceSceneID == scene.id {
                lastRevertSnapshot = existingSnapshot.mergedPreservingOriginalBaseline(
                    with: output.capturedRevertSnapshot
                )
            } else {
                lastRevertSnapshot = output.capturedRevertSnapshot
            }
            currentActiveSceneID = scene.id
        }

        latestReport = output.report
        broadcastStateSnapshot()

        FormaLogger.automation.info(
            "Executed scene '\(scene.name, privacy: .public)' (\(origin.displayName, privacy: .public)) -> \(output.report.summaryText, privacy: .public)"
        )
        return output.report
    }

    private func performRevertLastScene() async throws -> SceneExecutionReport {
        guard let snapshot = lastRevertSnapshot else {
            throw FormaError.invalidParameter("当前没有可撤销还原的场景前态记录")
        }

        let startAt = nowProvider()
        lastAutoTriggeredAtBySceneID[snapshot.sourceSceneID] = startAt

        let report = await SceneActionExecutor.revert(
            snapshot: snapshot,
            executedAt: startAt,
            displayController: displayController,
            audioController: audioController,
            thermalController: thermalController,
            powerController: powerController
        )

        // Refresh cooldown timestamp AFTER revert I/O completes so revert writes do not immediately re-trigger scenes
        let completedAt = nowProvider()
        lastAutoTriggeredAtBySceneID[snapshot.sourceSceneID] = completedAt

        lastRevertSnapshot = nil
        currentActiveSceneID = nil
        latestReport = report
        broadcastStateSnapshot()

        FormaLogger.automation.info(
            "Reverted scene '\(snapshot.sourceSceneName, privacy: .public)' -> \(report.summaryText, privacy: .public)"
        )
        return report
    }

    // MARK: - Event-Driven Triggers & Anti-Loop Cooldown

    private func initializeHardwareBaselines(expectedLifecycleToken: UInt64) async -> Bool {
        guard moduleEnabled, lifecycleGeneration == expectedLifecycleToken else {
            return false
        }

        if let displayController {
            let external = (await displayController.listDisplays()).filter { !$0.isBuiltIn }
            guard moduleEnabled, lifecycleGeneration == expectedLifecycleToken else {
                return false
            }
            knownExternalDisplayNamesByID = Dictionary(
                external.map { ($0.id, $0.name) },
                uniquingKeysWith: { _, latest in latest }
            )
        } else {
            knownExternalDisplayNamesByID = [:]
        }

        if let thermalController {
            let snap = await thermalController.currentSnapshot()
            guard moduleEnabled, lifecycleGeneration == expectedLifecycleToken else {
                return false
            }
            if snap.timestamp.timeIntervalSince1970 > 0 {
                lastKnownThermalPressure = snap.thermalPressure
            } else {
                lastKnownThermalPressure = readProcessThermalPressure()
            }
        } else {
            lastKnownThermalPressure = readProcessThermalPressure()
        }

        return true
    }

    private func installCoreObserversAndStreams(expectedLifecycleToken: UInt64) async -> Bool {
        guard moduleEnabled, lifecycleGeneration == expectedLifecycleToken else {
            return false
        }

        let eventStream = await eventBus.subscribe()
        guard moduleEnabled, lifecycleGeneration == expectedLifecycleToken else {
            Self.cancelUnusedStream(eventStream)
            return false
        }

        var subscribedThermalStream: AsyncStream<ThermalSnapshot>?
        if let thermalController {
            let thermalStream = await thermalController.stateUpdates()
            guard moduleEnabled, lifecycleGeneration == expectedLifecycleToken else {
                Self.cancelUnusedStream(eventStream)
                Self.cancelUnusedStream(thermalStream)
                return false
            }
            subscribedThermalStream = thermalStream
        }

        let streamTask = Task { [weak self] in
            for await event in eventStream {
                guard !Task.isCancelled else { break }
                await self?.handleFormaEvent(event, expectedLifecycleToken: expectedLifecycleToken)
            }
        }

        var thermalTask: Task<Void, Never>?
        if let thermalStream = subscribedThermalStream {
            thermalTask = Task { [weak self] in
                for await snapshot in thermalStream {
                    guard !Task.isCancelled else { break }
                    await self?.handleObservedThermalPressure(
                        snapshot.thermalPressure,
                        expectedLifecycleToken: expectedLifecycleToken
                    )
                }
            }
        }

        let sleepObs = workspaceNotificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task {
                await self?.handleSystemWillSleep(expectedLifecycleToken: expectedLifecycleToken)
            }
        }

        let wakeObs = workspaceNotificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task {
                await self?.handleSystemDidWake(expectedLifecycleToken: expectedLifecycleToken)
            }
        }

        let readPressure = readProcessThermalPressure
        let thermalObs = processNotificationCenter.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            let currentPressure = readPressure()
            Task {
                await self?.handleObservedThermalPressure(
                    currentPressure,
                    expectedLifecycleToken: expectedLifecycleToken
                )
            }
        }

        let clockObs = processNotificationCenter.addObserver(
            forName: .NSSystemClockDidChange,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task {
                await self?.handleSystemClockOrTimeZoneChanged(expectedLifecycleToken: expectedLifecycleToken)
            }
        }

        let timeZoneObs = processNotificationCenter.addObserver(
            forName: .NSSystemTimeZoneDidChange,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task {
                await self?.handleSystemClockOrTimeZoneChanged(expectedLifecycleToken: expectedLifecycleToken)
            }
        }

        let displaced = lifecycleBox.withLockUnchecked { box -> AutomationLifecycleBox in
            var old = AutomationLifecycleBox()
            old.eventBusTask = box.eventBusTask
            old.thermalStreamTask = box.thermalStreamTask
            old.willSleepObserver = box.willSleepObserver
            old.didWakeObserver = box.didWakeObserver
            old.thermalNotificationObserver = box.thermalNotificationObserver
            old.clockDidChangeObserver = box.clockDidChangeObserver
            old.timeZoneDidChangeObserver = box.timeZoneDidChangeObserver

            box.eventBusTask = streamTask
            box.thermalStreamTask = thermalTask
            box.willSleepObserver = sleepObs
            box.didWakeObserver = wakeObs
            box.thermalNotificationObserver = thermalObs
            box.clockDidChangeObserver = clockObs
            box.timeZoneDidChangeObserver = timeZoneObs
            return old
        }

        Self.disposeExtractedResources(
            displaced,
            workspaceCenter: workspaceNotificationCenter,
            processCenter: processNotificationCenter
        )
        return true
    }

    private func reconcileDynamicMonitors() {
        let scenes = ruleStore.allScenes()
        reconcileAppLifecycleObservers(for: scenes)
        reconcileScheduleTimer(for: scenes)
    }

    private func reconcileAppLifecycleObservers(for scenes: [SmartScene]) {
        let shouldObserveApps = moduleEnabled
            && SceneScheduleCalculator.hasActiveAppLifecycleTrigger(in: scenes)

        if shouldObserveApps {
            let alreadyInstalled = lifecycleBox.withLockUnchecked {
                $0.appLaunchedObserver != nil && $0.appTerminatedObserver != nil
            }
            guard !alreadyInstalled else { return }

            let expectedToken = lifecycleGeneration
            let launchObs = workspaceNotificationCenter.addObserver(
                forName: NSWorkspace.didLaunchApplicationNotification,
                object: nil,
                queue: nil
            ) { [weak self] notification in
                let bundleID = Self.extractBundleIdentifier(from: notification)
                Task {
                    await self?.handleApplicationEvent(
                        bundleID: bundleID,
                        isLaunch: true,
                        expectedLifecycleToken: expectedToken
                    )
                }
            }

            let termObs = workspaceNotificationCenter.addObserver(
                forName: NSWorkspace.didTerminateApplicationNotification,
                object: nil,
                queue: nil
            ) { [weak self] notification in
                let bundleID = Self.extractBundleIdentifier(from: notification)
                Task {
                    await self?.handleApplicationEvent(
                        bundleID: bundleID,
                        isLaunch: false,
                        expectedLifecycleToken: expectedToken
                    )
                }
            }

            let (oldLaunch, oldTerm) = lifecycleBox.withLockUnchecked { box -> (NSObjectProtocol?, NSObjectProtocol?) in
                let previousLaunch = box.appLaunchedObserver
                let previousTerm = box.appTerminatedObserver
                box.appLaunchedObserver = launchObs
                box.appTerminatedObserver = termObs
                return (previousLaunch, previousTerm)
            }
            if let oldLaunch {
                workspaceNotificationCenter.removeObserver(oldLaunch)
            }
            if let oldTerm {
                workspaceNotificationCenter.removeObserver(oldTerm)
            }
        } else {
            let (launchObs, termObs) = lifecycleBox.withLockUnchecked { box -> (NSObjectProtocol?, NSObjectProtocol?) in
                let l = box.appLaunchedObserver
                let t = box.appTerminatedObserver
                box.appLaunchedObserver = nil
                box.appTerminatedObserver = nil
                return (l, t)
            }
            if let launchObs {
                workspaceNotificationCenter.removeObserver(launchObs)
            }
            if let termObs {
                workspaceNotificationCenter.removeObserver(termObs)
            }
        }
    }

    private func reconcileScheduleTimer(for scenes: [SmartScene]) {
        schedulerGeneration &+= 1
        let existingTask = lifecycleBox.withLockUnchecked { box -> Task<Void, Never>? in
            let current = box.schedulerTask
            box.schedulerTask = nil
            return current
        }
        existingTask?.cancel()

        // Hard Zero-Polling Guarantee: strictly NO timer task when stopped, sleeping, or without scheduled triggers!
        guard moduleEnabled,
              !isSystemSleeping,
              SceneScheduleCalculator.hasActiveScheduledTrigger(in: scenes)
        else {
            return
        }

        let expectedGen = schedulerGeneration
        let expectedToken = lifecycleGeneration
        let sleepFn = sleepForSeconds
        let nowFn = nowProvider
        let maxRetries = Self.maxEarlyWakeupRetries
        let minFloor = Self.minRetrySleepFloorSeconds

        let task = Task { [weak self] in
            var lastFiredTarget: Date?
            while !Task.isCancelled {
                guard let nextFireDate = await self?.computeNextScheduleTargetDate(
                    expectedGeneration: expectedGen,
                    expectedLifecycleToken: expectedToken,
                    minimumReferenceDate: lastFiredTarget
                ) else {
                    break
                }

                var earlyRetryCount = 0
                while !Task.isCancelled {
                    let now = nowFn()
                    let rawRemaining = nextFireDate.timeIntervalSince(now)
                    if rawRemaining > 0.002 {
                        let sleepDuration = max(rawRemaining, minFloor)
                        do {
                            try await sleepFn(sleepDuration)
                        } catch {
                            return
                        }
                        guard !Task.isCancelled else { return }
                    }

                    guard let self else { return }
                    let disposition = await self.evaluateScheduledTriggersAtWakeup(
                        targetDate: nextFireDate,
                        expectedGeneration: expectedGen,
                        expectedLifecycleToken: expectedToken
                    )

                    switch disposition {
                    case .fired, .staleSkipped:
                        lastFiredTarget = nextFireDate
                    case .tooEarly:
                        earlyRetryCount += 1
                        if earlyRetryCount > maxRetries {
                            FormaLogger.automation.warning(
                                "Scheduler reached early-wakeup retry cap (\(maxRetries, privacy: .public)); advancing target to prevent spin"
                            )
                            lastFiredTarget = nextFireDate
                            break
                        }
                        continue
                    case .cancelledOrInactive:
                        return
                    }
                    break
                }
            }
        }

        let displacedScheduler = lifecycleBox.withLockUnchecked { box -> Task<Void, Never>? in
            let previous = box.schedulerTask
            box.schedulerTask = task
            return previous
        }
        displacedScheduler?.cancel()
    }

    private func computeNextScheduleTargetDate(
        expectedGeneration: UInt64,
        expectedLifecycleToken: UInt64,
        minimumReferenceDate: Date?
    ) -> Date? {
        guard moduleEnabled,
              !isSystemSleeping,
              schedulerGeneration == expectedGeneration,
              lifecycleGeneration == expectedLifecycleToken
        else {
            return nil
        }
        let scenes = ruleStore.allScenes()
        guard SceneScheduleCalculator.hasActiveScheduledTrigger(in: scenes) else {
            let oldTask = lifecycleBox.withLockUnchecked { box -> Task<Void, Never>? in
                let prev = box.schedulerTask
                box.schedulerTask = nil
                return prev
            }
            oldTask?.cancel()
            return nil
        }
        let now = nowProvider()
        let effectiveReference: Date
        if let minimumReferenceDate, minimumReferenceDate > now {
            effectiveReference = minimumReferenceDate
        } else {
            effectiveReference = now
        }
        return SceneScheduleCalculator.nextFireDate(
            for: scenes,
            after: effectiveReference,
            calendar: calendar
        )
    }

    private func evaluateScheduledTriggersAtWakeup(
        targetDate: Date,
        expectedGeneration: UInt64,
        expectedLifecycleToken: UInt64
    ) async -> ScheduleWakeupDisposition {
        guard moduleEnabled,
              !isSystemSleeping,
              schedulerGeneration == expectedGeneration,
              lifecycleGeneration == expectedLifecycleToken
        else {
            return .cancelledOrInactive
        }

        let now = nowProvider()
        let remaining = targetDate.timeIntervalSince(now)
        if remaining > 0.002 {
            return .tooEarly(remaining: remaining)
        }

        // Ignore stale wakeups if system suspended across minutes (>= 59.5s past targetDate)
        let lateness = now.timeIntervalSince(targetDate)
        guard lateness < 59.5 else {
            return .staleSkipped
        }

        let evaluationDate = now >= targetDate ? now : targetDate
        guard let currentStamp = SceneScheduleCalculator.minuteStamp(for: evaluationDate, calendar: calendar) else {
            return .staleSkipped
        }

        let scenes = ruleStore.allScenes()
        for scene in scenes where scene.isEnabled {
            triggerLoop: for trigger in scene.triggers {
                guard case let .scheduledTime(hour, minute, weekdays) = trigger,
                      SceneScheduleCalculator.matchesScheduledTrigger(
                          hour: hour,
                          minute: minute,
                          weekdays: weekdays,
                          at: evaluationDate,
                          calendar: calendar
                      )
                else {
                    continue
                }

                let dedupeKey = ScheduleDedupeKey(sceneID: scene.id, trigger: trigger)
                guard firedScheduleMinuteByKey[dedupeKey] != currentStamp else {
                    continue
                }
                firedScheduleMinuteByKey[dedupeKey] = currentStamp
                await triggerSceneAutomatically(scene: scene, trigger: trigger)
                break triggerLoop
            }
        }

        return .fired
    }

    private func handleFormaEvent(_ event: FormaEvent, expectedLifecycleToken: UInt64) async {
        guard moduleEnabled, lifecycleGeneration == expectedLifecycleToken else { return }

        switch event {
        case .systemWillSleep:
            handleSystemWillSleep(expectedLifecycleToken: expectedLifecycleToken)
        case .systemDidWake:
            await handleSystemDidWake(expectedLifecycleToken: expectedLifecycleToken)
        case .displayTopologyChanged:
            guard !isSystemSleeping else { return }
            if let displayController {
                let currentExternal = (await displayController.listDisplays()).filter { !$0.isBuiltIn }
                guard moduleEnabled, lifecycleGeneration == expectedLifecycleToken, !isSystemSleeping else {
                    return
                }
                await evaluateDisplayTopologyTransition(currentExternalDisplays: currentExternal)
            }
        case let .capabilitiesUpdated(capabilities):
            guard !isSystemSleeping else { return }
            if displayController == nil {
                await evaluateDisplayTopologyTransition(currentExternalDisplays: capabilities.externalDisplays)
            }
        case .thermalStateChanged:
            guard !isSystemSleeping, let thermalController else { return }
            let snap = await thermalController.currentSnapshot()
            guard moduleEnabled, lifecycleGeneration == expectedLifecycleToken, !isSystemSleeping else {
                return
            }
            if snap.timestamp.timeIntervalSince1970 > 0 {
                await handleObservedThermalPressure(
                    snap.thermalPressure,
                    expectedLifecycleToken: expectedLifecycleToken
                )
            }
        case .defaultAudioOutputChanged, .powerAssertionChanged, .moduleStateChanged:
            break
        }
    }

    private func evaluateDisplayTopologyTransition(currentExternalDisplays: [DisplayCapability]) async {
        guard moduleEnabled, !isSystemSleeping else { return }

        let currentByID = Dictionary(
            currentExternalDisplays.map { ($0.id, $0.name) },
            uniquingKeysWith: { _, latest in latest }
        )

        let newlyConnected = currentExternalDisplays.filter {
            knownExternalDisplayNamesByID[$0.id] == nil
        }
        let newlyDisconnectedNames: [String] = knownExternalDisplayNamesByID.compactMap { id, previousName in
            currentByID[id] == nil ? previousName : nil
        }

        knownExternalDisplayNamesByID = currentByID

        guard !newlyConnected.isEmpty || !newlyDisconnectedNames.isEmpty else {
            return
        }

        let scenes = ruleStore.allScenes()
        for scene in scenes where scene.isEnabled {
            triggerLoop: for trigger in scene.triggers {
                switch trigger {
                case let .displayConnected(nameContains):
                    guard !newlyConnected.isEmpty else { continue }
                    if Self.matchesDisplayNames(newlyConnected.map(\.name), filter: nameContains) {
                        await triggerSceneAutomatically(scene: scene, trigger: trigger)
                        break triggerLoop
                    }
                case let .displayDisconnected(nameContains):
                    guard !newlyDisconnectedNames.isEmpty else { continue }
                    if Self.matchesDisplayNames(newlyDisconnectedNames, filter: nameContains) {
                        await triggerSceneAutomatically(scene: scene, trigger: trigger)
                        break triggerLoop
                    }
                default:
                    continue
                }
            }
        }
    }

    private func handleObservedThermalPressure(
        _ updatedPressure: SystemThermalPressure,
        expectedLifecycleToken: UInt64
    ) async {
        guard moduleEnabled, !isSystemSleeping, lifecycleGeneration == expectedLifecycleToken else {
            return
        }
        let previousPressure = lastKnownThermalPressure
        guard updatedPressure != previousPressure else { return }
        lastKnownThermalPressure = updatedPressure

        // Rising-edge detection only: prevents repeated loops while thermal pressure remains elevated
        guard updatedPressure.severityLevel > previousPressure.severityLevel else {
            return
        }

        let scenes = ruleStore.allScenes()
        for scene in scenes where scene.isEnabled {
            if let matchedTrigger = scene.triggers.first(where: { trigger in
                guard case let .thermalPressureAtLeast(threshold) = trigger else { return false }
                return !previousPressure.isAtLeast(threshold) && updatedPressure.isAtLeast(threshold)
            }) {
                await triggerSceneAutomatically(scene: scene, trigger: matchedTrigger)
            }
        }
    }

    private func handleApplicationEvent(
        bundleID: String?,
        isLaunch: Bool,
        expectedLifecycleToken: UInt64
    ) async {
        guard moduleEnabled, !isSystemSleeping, lifecycleGeneration == expectedLifecycleToken else {
            return
        }
        guard let trimmed = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return
        }

        let scenes = ruleStore.allScenes()
        for scene in scenes where scene.isEnabled {
            if let matchedTrigger = scene.triggers.first(where: { trigger in
                switch trigger {
                case let .appLaunched(targetBundleID) where isLaunch:
                    return targetBundleID.caseInsensitiveCompare(trimmed) == .orderedSame
                case let .appTerminated(targetBundleID) where !isLaunch:
                    return targetBundleID.caseInsensitiveCompare(trimmed) == .orderedSame
                default:
                    return false
                }
            }) {
                await triggerSceneAutomatically(scene: scene, trigger: matchedTrigger)
            }
        }
    }

    private func triggerSceneAutomatically(scene: SmartScene, trigger: SceneTrigger) async {
        guard moduleEnabled, !isSystemSleeping, scene.isEnabled else { return }

        let now = nowProvider()
        if isInAutomaticCooldown(scene: scene, now: now) {
            FormaLogger.automation.debug(
                "Skipped scene '\(scene.name, privacy: .public)' due to cooldown (\(scene.cooldownSeconds, privacy: .public)s)"
            )
            return
        }

        // Stamp entry cooldown immediately to coalesce rapid hardware bounces before serialization
        lastAutoTriggeredAtBySceneID[scene.id] = now

        _ = try? await runSerialized { [self] in
            guard await self.canProceedWithQueuedAutoTrigger(sceneID: scene.id) else {
                throw CancellationError()
            }
            guard let latestScene = await self.lookupScene(id: scene.id), latestScene.isEnabled else {
                throw CancellationError()
            }
            return await self.performSceneExecution(scene: latestScene, origin: .automatic(trigger))
        }
    }

    private func canProceedWithQueuedAutoTrigger(sceneID: UUID) -> Bool {
        moduleEnabled && !isSystemSleeping && (ruleStore.scene(for: sceneID)?.isEnabled == true)
    }

    private func isInAutomaticCooldown(scene: SmartScene, now: Date) -> Bool {
        guard scene.cooldownSeconds > 0,
              let lastTriggeredAt = lastAutoTriggeredAtBySceneID[scene.id]
        else {
            return false
        }
        let elapsed = now.timeIntervalSince(lastTriggeredAt)
        if elapsed < 0 {
            return false
        }
        return elapsed < scene.cooldownSeconds
    }

    // MARK: - Sleep / Wake & System Clock Lifecycle

    private func handleSystemWillSleep(expectedLifecycleToken: UInt64) {
        guard moduleEnabled, lifecycleGeneration == expectedLifecycleToken, !isSystemSleeping else {
            return
        }
        isSystemSleeping = true
        schedulerGeneration &+= 1

        let existingScheduler = lifecycleBox.withLockUnchecked { box -> Task<Void, Never>? in
            let current = box.schedulerTask
            box.schedulerTask = nil
            return current
        }
        existingScheduler?.cancel()
        FormaLogger.automation.debug("Paused Smart Scenes scheduler before system sleep")
    }

    private func handleSystemDidWake(expectedLifecycleToken: UInt64) async {
        guard moduleEnabled, lifecycleGeneration == expectedLifecycleToken, isSystemSleeping else {
            return
        }
        isSystemSleeping = false
        reconcileScheduleTimer(for: ruleStore.allScenes())
        FormaLogger.automation.debug("Resumed Smart Scenes monitoring after system wake")
    }

    private func handleSystemClockOrTimeZoneChanged(expectedLifecycleToken: UInt64) {
        guard moduleEnabled, !isSystemSleeping, lifecycleGeneration == expectedLifecycleToken else {
            return
        }
        let currentStamp = SceneScheduleCalculator.minuteStamp(for: nowProvider(), calendar: calendar)
        if let currentStamp {
            firedScheduleMinuteByKey = firedScheduleMinuteByKey.filter { $0.value == currentStamp }
        } else {
            firedScheduleMinuteByKey.removeAll()
        }
        reconcileScheduleTimer(for: ruleStore.allScenes())
        FormaLogger.automation.debug("Recalculated Smart Scenes schedule timer after system clock/time-zone change")
    }

    // MARK: - State Snapshot & Teardown

    private func makeCurrentSnapshot() -> SceneStateSnapshot {
        SceneStateSnapshot(
            scenes: ruleStore.allScenes(),
            activeSceneID: currentActiveSceneID,
            lastExecutionReport: latestReport,
            canRevertLastScene: lastRevertSnapshot != nil,
            revertTargetSceneName: lastRevertSnapshot?.sourceSceneName,
            updatedAt: nowProvider()
        )
    }

    private func broadcastStateSnapshot() {
        guard !stateSubscribers.isEmpty else { return }
        let snapshot = makeCurrentSnapshot()
        for continuation in stateSubscribers.values {
            continuation.yield(snapshot)
        }
    }

    private func transitionRuntimeState(to next: ModuleRuntimeState, expectedLifecycleToken: UInt64) async {
        guard lifecycleGeneration == expectedLifecycleToken, currentRuntimeState != next else {
            return
        }
        currentRuntimeState = next
        await eventBus.publish(.moduleStateChanged(.automation, next))
    }

    private func removeStateSubscriber(id: UUID) {
        stateSubscribers.removeValue(forKey: id)
    }

    private nonisolated static func matchesDisplayNames(_ names: [String], filter: String?) -> Bool {
        guard let trimmed = filter?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return !names.isEmpty
        }
        return names.contains { $0.localizedCaseInsensitiveContains(trimmed) }
    }

    private nonisolated static func extractBundleIdentifier(from notification: Notification) -> String? {
        if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
           let id = app.bundleIdentifier {
            return id
        }
        if let synthetic = notification.userInfo?[SceneWorkspaceNotificationKey.bundleIdentifier] as? String {
            return synthetic
        }
        if let cfBundle = notification.userInfo?["CFBundleIdentifier"] as? String {
            return cfBundle
        }
        return nil
    }

    private nonisolated static func cancelUnusedStream<Element: Sendable>(_ stream: AsyncStream<Element>) {
        let task = Task {
            for await _ in stream {
                break
            }
        }
        task.cancel()
    }

    private nonisolated static func teardownNonisolatedResources(
        from box: OSAllocatedUnfairLock<AutomationLifecycleBox>,
        workspaceCenter: NotificationCenter,
        processCenter: NotificationCenter
    ) {
        let extracted = box.withLockUnchecked { state -> AutomationLifecycleBox in
            let copy = state
            state = AutomationLifecycleBox()
            return copy
        }
        disposeExtractedResources(
            extracted,
            workspaceCenter: workspaceCenter,
            processCenter: processCenter
        )
    }

    private nonisolated static func disposeExtractedResources(
        _ extracted: AutomationLifecycleBox,
        workspaceCenter: NotificationCenter,
        processCenter: NotificationCenter
    ) {
        extracted.eventBusTask?.cancel()
        extracted.thermalStreamTask?.cancel()
        extracted.schedulerTask?.cancel()

        if let sleepObs = extracted.willSleepObserver {
            workspaceCenter.removeObserver(sleepObs)
        }
        if let wakeObs = extracted.didWakeObserver {
            workspaceCenter.removeObserver(wakeObs)
        }
        if let thermalObs = extracted.thermalNotificationObserver {
            processCenter.removeObserver(thermalObs)
        }
        if let clockObs = extracted.clockDidChangeObserver {
            processCenter.removeObserver(clockObs)
        }
        if let tzObs = extracted.timeZoneDidChangeObserver {
            processCenter.removeObserver(tzObs)
        }
        if let launchObs = extracted.appLaunchedObserver {
            workspaceCenter.removeObserver(launchObs)
        }
        if let termObs = extracted.appTerminatedObserver {
            workspaceCenter.removeObserver(termObs)
        }
    }
}
