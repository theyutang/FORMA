import AppKit
import FormaAutomation
import FormaCore
import Foundation
import Testing

@Suite("AUTO-008A Event Bus Triggers, Cooldown, Lossless Revert & Zero-Leak Lifecycle")
struct EventTriggersRevertAndLifecycleTests {
    @Test("Display hotplug triggers External Desktop Ready once, enforces cooldown against bounce loops, and supports disconnect triggers")
    func displayHotplugAndCooldownAntiBounce() async throws {
        let box = IsolatedDefaultsBox()
        let clock = ControllableClock()
        let eventBus = FormaEventBus()
        let display = MockDisplayController()
        let audio = MockAudioController()
        await audio.configureMacMiniBaseline(defaultUID: "hdmi-external-4k")

        let ruleStore = SceneRuleStore(userDefaults: box.defaults)
        let disconnectScene = SmartScene(
            name: "外接屏拔出省电",
            triggers: [.displayDisconnected(nameContains: "External 4K Display")],
            actions: [.setMasterVolume(0.25)],
            cooldownSeconds: 10.0
        )
        try ruleStore.save(disconnectScene)

        let module = FormaAutomationModule(
            eventBus: eventBus,
            ruleStore: ruleStore,
            displayController: display,
            audioController: audio,
            workspaceNotificationCenter: NotificationCenter(),
            processNotificationCenter: NotificationCenter(),
            nowProvider: { clock.now() }
        )

        try await module.start()
        #expect(await module.lastExecutionReport() == nil)

        // 1. Plug in External 4K Display and emit topology event -> fires External Desktop Ready
        await display.configureExternalDisplay(id: 101, name: "External 4K Display", brightness: 0.30)
        await eventBus.publish(.displayTopologyChanged)
        try await waitForCondition {
            await module.lastExecutionReport()?.sceneID == SmartScene.externalDesktopReadyID
        }

        #expect(try await display.readState(for: 101).brightness == 0.65)
        #expect(await audio.currentSnapshot().defaultOutputDevice?.uid == "bt-studio-speaker")
        let firstReportID = try #require(await module.lastExecutionReport()?.id)

        // 2. Simulate cable flicker (disconnect + reconnect within 3s < 15s cooldown) -> External Desktop Ready MUST NOT re-fire!
        clock.advance(by: 3.0)
        await display.removeDisplay(id: 101)
        await eventBus.publish(.displayTopologyChanged)
        try await waitForCondition {
            await module.lastExecutionReport()?.sceneID == disconnectScene.id
        }
        #expect(await audio.currentSnapshot().defaultOutputDevice?.volume == 0.25)

        clock.advance(by: 2.0) // Total 5s < 15s cooldown for External Desktop Ready
        await display.configureExternalDisplay(id: 101, name: "External 4K Display", brightness: 0.40)
        await eventBus.publish(.displayTopologyChanged)
        try await Task.sleep(for: .milliseconds(50))
        // Still on disconnectScene report because External Desktop Ready is inside its 15s cooldown!
        #expect(await module.lastExecutionReport()?.sceneID == disconnectScene.id)
        #expect(try await display.readState(for: 101).brightness == 0.40)

        // 3. Advance past 15s cooldown -> next genuine unplug + replug fires External Desktop Ready cleanly!
        clock.advance(by: 20.0)
        await display.removeDisplay(id: 101)
        await eventBus.publish(.displayTopologyChanged)
        try await Task.sleep(for: .milliseconds(40))

        clock.advance(by: 1.0)
        await display.configureExternalDisplay(id: 101, name: "External 4K Display", brightness: 0.35)
        await eventBus.publish(.displayTopologyChanged)
        try await waitForCondition {
            let rep = await module.lastExecutionReport()
            return rep?.sceneID == SmartScene.externalDesktopReadyID && rep?.id != firstReportID
        }
        #expect(try await display.readState(for: 101).brightness == 0.65)

        await module.stop()
    }

    @Test("Thermal rising-edge trigger, app launch/terminate notifications, and scheduled time triggers operate without polling loops")
    func thermalAppAndScheduledTriggers() async throws {
        let box = IsolatedDefaultsBox()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!

        // 2026-12-03 22:59:59.960 +08:00 (Thursday, weekday = 5 -> .thursday), 40ms before 23:00:00
        let startComponents = DateComponents(
            calendar: calendar,
            timeZone: calendar.timeZone,
            year: 2026,
            month: 12,
            day: 3,
            hour: 22,
            minute: 59,
            second: 59,
            nanosecond: 960_000_000
        )
        let startDate = try #require(calendar.date(from: startComponents))
        let clock = ControllableClock(initial: startDate)

        let workspaceCenter = NotificationCenter()
        let processCenter = NotificationCenter()
        let eventBus = FormaEventBus()
        let thermal = MockThermalController(helperConnected: true, initialPressure: .nominal)
        let power = MockPowerController(initialMode: .inactive)
        let audio = MockAudioController()
        await audio.configureMacMiniBaseline(defaultUID: "bt-studio-speaker", bluetoothVolume: 0.70)

        let ruleStore = SceneRuleStore(userDefaults: box.defaults)
        let thermalScene = SmartScene(
            name: "高温自动强冷",
            triggers: [.thermalPressureAtLeast(.serious)],
            actions: [.setThermalMode(.preset("强效降温"))],
            cooldownSeconds: 5.0
        )
        let appScene = SmartScene(
            name: "Xcode 启动防休眠",
            triggers: [.appLaunched(bundleID: "com.apple.dt.Xcode")],
            actions: [.setSleepAssertion(.preventIdleSleep)],
            cooldownSeconds: 5.0
        )
        let appExitScene = SmartScene(
            name: "Xcode 退出恢复休眠",
            triggers: [.appTerminated(bundleID: "com.apple.dt.Xcode")],
            actions: [.setSleepAssertion(.inactive)],
            cooldownSeconds: 5.0
        )
        try ruleStore.save(thermalScene)
        try ruleStore.save(appScene)
        try ruleStore.save(appExitScene)

        let module = FormaAutomationModule(
            eventBus: eventBus,
            ruleStore: ruleStore,
            audioController: audio,
            thermalController: thermal,
            powerController: power,
            workspaceNotificationCenter: workspaceCenter,
            processNotificationCenter: processCenter,
            calendar: calendar,
            nowProvider: { clock.now() },
            sleepForSeconds: { delay in
                // Advance simulated clock on short test waits, sleep briefly for real async scheduling
                let cappedRealSleep = min(max(delay, 0.015), 0.050)
                try await Task.sleep(for: .seconds(cappedRealSleep))
                if delay <= 1.0 {
                    clock.advance(by: delay + 0.005)
                }
            }
        )

        try await module.start()
        // No scheduled scenes yet -> scheduler timer MUST be inactive!
        #expect(await module.diagnostics().isSchedulerTimerActive == false)
        #expect(await module.diagnostics().isAppLifecycleObserverInstalled == true)

        // 1. Rising thermal edge: .nominal -> .serious fires thermalScene once; .serious -> .critical does NOT re-fire!
        await thermal.emitThermalPressure(.serious)
        try await waitForCondition {
            await module.lastExecutionReport()?.sceneID == thermalScene.id
        }
        #expect(await thermal.setModeCalls == [.preset("强效降温")])

        clock.advance(by: 10.0)
        await thermal.emitThermalPressure(.critical)
        try await Task.sleep(for: .milliseconds(35))
        #expect(await thermal.setModeCalls.count == 1)

        // 2. App launch & termination via NSWorkspace notifications
        workspaceCenter.post(
            name: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            userInfo: [SceneWorkspaceNotificationKey.bundleIdentifier: "COM.APPLE.DT.XCODE"]
        )
        try await waitForCondition {
            await power.currentSleepAssertionMode() == .preventIdleSleep
        }

        workspaceCenter.post(
            name: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            userInfo: [SceneWorkspaceNotificationKey.bundleIdentifier: "com.apple.dt.Xcode"]
        )
        try await waitForCondition {
            await power.currentSleepAssertionMode() == .inactive
        }

        // 3. Dynamically add an enabled 23:00 Thursday scheduled scene -> scheduler activates & fires at 23:00!
        clock.set(startDate)
        let scheduledScene = SmartScene(
            name: "23点定时降音",
            triggers: [.scheduledTime(hour: 23, minute: 0, weekdays: [.thursday])],
            actions: [.capMasterVolume(maxLevel: 0.30)],
            cooldownSeconds: 10.0
        )
        try await module.saveScene(scheduledScene)
        #expect(await module.diagnostics().isSchedulerTimerActive == true)

        try await waitForCondition {
            await module.lastExecutionReport()?.sceneID == scheduledScene.id
        }
        #expect(await audio.currentSnapshot().defaultOutputDevice?.volume == 0.30)

        // Disabling the scheduled scene immediately stops the scheduler timer (0 background timers!)
        try await module.setSceneEnabled(false, id: scheduledScene.id)
        #expect(await module.diagnostics().isSchedulerTimerActive == false)

        await module.stop()
    }

    @Test("Pre-execution snapshot & revertLastScene() losslessly restores multi-domain state and preserves baseline across duplicate clicks")
    func preExecutionSnapshotAndLosslessRevert() async throws {
        let box = IsolatedDefaultsBox()
        let display = MockDisplayController()
        await display.configureExternalDisplay(id: 101, name: "External 4K Display", brightness: 0.82)

        let audio = MockAudioController()
        // Initial state: Bluetooth default at 55%, HDMI External 4K Display at 75%
        await audio.configureMacMiniBaseline(
            defaultUID: "bt-studio-speaker",
            bluetoothVolume: 0.55,
            hdmiVolume: 0.75
        )
        let thermal = MockThermalController(helperConnected: true)
        let power = MockPowerController(initialMode: .inactive)

        let ruleStore = SceneRuleStore(userDefaults: box.defaults)
        let cinemaScene = SmartScene(
            name: "影院联动场景",
            actions: [
                .setExternalDisplayBrightness(brightness: 0.25, displayNameContains: "External 4K Display"),
                .switchAudioOutput(nameContains: "External 4K Display", transport: .hdmi),
                .capMasterVolume(maxLevel: 0.35),
                .setSleepAssertion(.preventDisplaySleep),
                .setThermalMode(.preset("静音散热"))
            ]
        )
        try ruleStore.save(cinemaScene)

        let module = FormaAutomationModule(
            ruleStore: ruleStore,
            displayController: display,
            audioController: audio,
            thermalController: thermal,
            powerController: power,
            workspaceNotificationCenter: NotificationCenter(),
            processNotificationCenter: NotificationCenter()
        )

        let updatesStream = await module.stateUpdates()
        var streamIterator = updatesStream.makeAsyncIterator()
        let initialStreamSnap = await streamIterator.next()
        #expect(initialStreamSnap?.canRevertLastScene == false)

        // Execute scene #1
        let execReport = try await module.executeScene(id: cinemaScene.id)
        #expect(execReport.isFullySucceeded == true)
        #expect(execReport.canRevert == true)
        #expect(try await display.readState(for: 101).brightness == 0.25)
        #expect(await audio.currentSnapshot().defaultOutputDevice?.uid == "hdmi-external-4k")
        #expect(await audio.currentSnapshot().defaultOutputDevice?.volume == 0.35)
        #expect(await power.currentSleepAssertionMode() == .preventDisplaySleep)
        #expect(await thermal.currentSnapshot().mode == .preset("静音散热"))

        // Re-click the exact same active scene a second time -> must NOT overwrite pre-scene baseline!
        _ = try await module.executeScene(id: cinemaScene.id)
        #expect(await module.currentSnapshot().canRevertLastScene == true)

        // Revert -> every single domain (including External 4K Display's 75% volume AND switching default back to Studio BT Speaker at 55%) is restored!
        let revertReport = try await module.revertLastScene()
        #expect(revertReport.origin == .revert)
        #expect(revertReport.isFullySucceeded == true)
        #expect(await module.activeScene() == nil)
        #expect(await module.currentSnapshot().canRevertLastScene == false)

        #expect(try await display.readState(for: 101).brightness == 0.82)
        let revertedAudio = await audio.currentSnapshot()
        #expect(revertedAudio.defaultOutputDevice?.uid == "bt-studio-speaker")
        #expect(revertedAudio.outputDevices.first(where: { $0.uid == "bt-studio-speaker" })?.volume == 0.55)
        #expect(revertedAudio.outputDevices.first(where: { $0.uid == "hdmi-external-4k" })?.volume == 0.75)
        #expect(await power.currentSleepAssertionMode() == .inactive)
        #expect(await thermal.currentSnapshot().mode == .systemAuto)

        // Second consecutive revert throws cleanly since snapshot was consumed
        await #expect(throws: FormaError.self) {
            try await module.revertLastScene()
        }
    }

    @Test("Zero residual tasks and observers on stop(), system sleep/wake, and deinit")
    func stopSleepWakeAndDeinitZeroResidualTasks() async throws {
        let box = IsolatedDefaultsBox()
        let eventBus = FormaEventBus()
        let workspaceCenter = NotificationCenter()
        let processCenter = NotificationCenter()

        let ruleStore = SceneRuleStore(userDefaults: box.defaults)
        let scheduled = SmartScene(
            name: "测试待命定时",
            triggers: [
                .scheduledTime(hour: 4, minute: 30, weekdays: SceneWeekday.everyDay),
                .appLaunched(bundleID: "com.apple.Terminal")
            ],
            actions: [.setSleepAssertion(.preventIdleSleep)]
        )
        try ruleStore.save(scheduled)

        do {
            let module = FormaAutomationModule(
                eventBus: eventBus,
                ruleStore: ruleStore,
                workspaceNotificationCenter: workspaceCenter,
                processNotificationCenter: processCenter
            )

            try await module.start()
            let runningDiag = await module.diagnostics()
            #expect(runningDiag.isModuleEnabled == true)
            #expect(runningDiag.isEventBusSubscriptionActive == true)
            #expect(runningDiag.isSchedulerTimerActive == true)
            #expect(runningDiag.isAppLifecycleObserverInstalled == true)
            #expect(await eventBus.subscriberCount == 1)

            // System sleep pauses scheduler timer immediately
            workspaceCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
            try await waitForCondition {
                await module.diagnostics().isSystemSleeping == true
            }
            #expect(await module.diagnostics().isSchedulerTimerActive == false)

            // System wake resumes scheduler timer cleanly
            workspaceCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
            try await waitForCondition {
                await module.diagnostics().isSystemSleeping == false
            }
            #expect(await module.diagnostics().isSchedulerTimerActive == true)

            // Explicit stop() tears down 100% of tasks, streams, and observers
            let stream = await module.stateUpdates()
            await module.stop()

            let stoppedDiag = await module.diagnostics()
            #expect(stoppedDiag.isModuleEnabled == false)
            #expect(stoppedDiag.activeBackgroundTaskCount == 0)
            #expect(stoppedDiag.installedNotificationObserverCount == 0)
            #expect(await module.runtimeState == .stopped)

            var streamCount = 0
            for await _ in stream {
                streamCount += 1
            }
            #expect(streamCount <= 1)

            try await waitForCondition {
                await eventBus.subscriberCount == 0
            }
        }

        // Verify deinit WITHOUT calling stop() also cancels tasks and removes EventBus subscriber
        do {
            let transientModule = FormaAutomationModule(
                eventBus: eventBus,
                ruleStore: ruleStore,
                workspaceNotificationCenter: workspaceCenter,
                processNotificationCenter: processCenter
            )
            try await transientModule.start()
            #expect(await eventBus.subscriberCount == 1)
        }

        try await waitForCondition {
            await eventBus.subscriberCount == 0
        }
    }

    private func waitForCondition(
        timeoutMilliseconds: Int = 1200,
        condition: @escaping @Sendable () async -> Bool
    ) async throws {
        let stepMs = 10
        var elapsed = 0
        while elapsed < timeoutMilliseconds {
            if await condition() {
                return
            }
            try await Task.sleep(for: .milliseconds(stepMs))
            elapsed += stepMs
        }
        Issue.record("Timed out waiting for async condition after \(timeoutMilliseconds)ms")
    }
}
