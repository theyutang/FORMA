import FormaAutomation
import FormaCore
import Foundation
import Testing

@Suite("AUTO-008A QA Hardening & Concurrency Edge Cases")
struct QAHardeningEdgeCaseTests {
    @Test("Stale scheduled timer waking > 60s late after long sleep never misfires night scene in the morning")
    func staleScheduleAfterLongSuspendIsIgnored() async throws {
        let box = IsolatedDefaultsBox()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!

        // Start at 22:59:50 on Thursday 2026-12-03
        let initialDate = try #require(
            calendar.date(
                from: DateComponents(
                    calendar: calendar,
                    timeZone: calendar.timeZone,
                    year: 2026,
                    month: 12,
                    day: 3,
                    hour: 22,
                    minute: 59,
                    second: 50
                )
            )
        )
        let clock = ControllableClock(initial: initialDate)
        let power = MockPowerController(initialMode: .inactive)
        let ruleStore = SceneRuleStore(userDefaults: box.defaults)

        let nightSchedule = SmartScene(
            name: "23点自动防休眠关闭",
            triggers: [.scheduledTime(hour: 23, minute: 0, weekdays: [.thursday])],
            actions: [.setSleepAssertion(.preventIdleSleep)]
        )
        try ruleStore.save(nightSchedule)

        let module = FormaAutomationModule(
            ruleStore: ruleStore,
            powerController: power,
            workspaceNotificationCenter: NotificationCenter(),
            processNotificationCenter: NotificationCenter(),
            calendar: calendar,
            nowProvider: { clock.now() },
            sleepForSeconds: { _ in
                // Simulate system sleeping 9 hours past 23:00 straight to 08:00 AM next morning!
                clock.advance(by: 9 * 3600)
                try await Task.sleep(for: .milliseconds(25))
            }
        )

        try await module.start()
        try await Task.sleep(for: .milliseconds(70))

        // Must NOT retroactively fire 23:00 scene at 08:00 AM!
        #expect(await module.lastExecutionReport() == nil)
        #expect(await power.currentSleepAssertionMode() == .inactive)

        await module.stop()
    }

    @Test("Revert handles disconnected display gracefully (.skipped) without blocking audio revert, and remaps sub-zero toggle accurately")
    func partialHardwareDisconnectAndSubZeroToggleDuringRevert() async throws {
        let box = IsolatedDefaultsBox()
        let display = MockDisplayController()
        await display.configureExternalDisplay(id: 101, name: "External 4K Display", brightness: 0.80)

        let audio = MockAudioController()
        await audio.configureMacMiniBaseline(defaultUID: "builtin-mac-mini", builtInVolume: 0.50)

        let module = FormaAutomationModule(
            ruleStore: SceneRuleStore(userDefaults: box.defaults),
            displayController: display,
            audioController: audio,
            workspaceNotificationCenter: NotificationCenter(),
            processNotificationCenter: NotificationCenter()
        )

        // 1. Sub-zero toggle between execute and revert:
        // Capture at 80% pure hardware (subZeroAllowed = false) -> execute Late Night 20% -> flip subZeroAllowed = true -> revert!
        _ = try await module.executeScene(id: SmartScene.lateNightQuietID)
        #expect(try await display.readState(for: 101).brightness == 0.20)

        await display.updateHotkeyConfiguration(
            DisplayHotkeyConfiguration(allowSubZeroSoftwareDimming: true)
        )
        let subZeroRevert = try await module.revertLastScene()
        #expect(subZeroRevert.isFullySucceeded == true)
        // 0.25 + 0.75 * 0.80 = 0.85 -> exact 80% pure hardware restored in sub-zero slider space!
        let restoredSlider = try #require(try await display.readState(for: 101).brightness)
        #expect(abs(restoredSlider - 0.85) < 0.0001)
        #expect(try await display.readState(for: 101).isSubZeroDimmingActive == false)

        // 2. Partial disconnect before revert:
        // Execute External Desktop Ready -> unplug External 4K Display -> revertLastScene() skips offline display & still reverts audio!
        await display.updateHotkeyConfiguration(
            DisplayHotkeyConfiguration(allowSubZeroSoftwareDimming: false)
        )
        _ = try await module.executeScene(id: SmartScene.externalDesktopReadyID)
        #expect(await audio.currentSnapshot().defaultOutputDevice?.uid == "bt-studio-speaker")

        await display.removeDisplay(id: 101)
        let partialRevert = try await module.revertLastScene()
        #expect(partialRevert.skippedCount == 1)
        #expect(partialRevert.succeededCount == 1)
        #expect(await audio.currentSnapshot().defaultOutputDevice?.uid == "builtin-mac-mini")
    }

    @Test("Concurrent burst of manual executions, auto triggers, and reverts remains strictly serialized and race-free")
    func concurrentExecutionAndRevertSerialization() async throws {
        let box = IsolatedDefaultsBox()
        let display = MockDisplayController()
        await display.configureExternalDisplay(id: 101, name: "External 4K Display", brightness: 0.75)
        let audio = MockAudioController()
        await audio.configureMacMiniBaseline(defaultUID: "hdmi-external-4k", hdmiVolume: 0.65)
        let power = MockPowerController(initialMode: .inactive)
        let thermal = MockThermalController(helperConnected: true)

        let module = FormaAutomationModule(
            ruleStore: SceneRuleStore(userDefaults: box.defaults),
            displayController: display,
            audioController: audio,
            thermalController: thermal,
            powerController: power,
            workspaceNotificationCenter: NotificationCenter(),
            processNotificationCenter: NotificationCenter()
        )

        let sceneIDs = [
            SmartScene.highLoadDevelopmentID,
            SmartScene.lateNightQuietID,
            SmartScene.externalDesktopReadyID
        ]

        await withTaskGroup(of: Void.self) { group in
            for i in 0..<12 {
                let targetID = sceneIDs[i % sceneIDs.count]
                group.addTask {
                    _ = try? await module.executeScene(id: targetID)
                    if i.isMultiple(of: 3) {
                        _ = try? await module.revertLastScene()
                    }
                }
            }
        }

        // Final deterministic execution + revert check after concurrent storm (reset baseline first so real change occurs)
        try await power.setSleepAssertionMode(.inactive)
        try await thermal.restoreSystemAutoControl()
        let finalExec = try await module.executeScene(id: SmartScene.highLoadDevelopmentID)
        #expect(finalExec.isFullySucceeded == true)
        #expect(finalExec.canRevert == true)
        #expect(await module.activeScene()?.id == SmartScene.highLoadDevelopmentID)
        let finalRevert = try await module.revertLastScene()
        #expect(finalRevert.origin == .revert)
        #expect(await module.activeScene() == nil)
    }

    @Test("CapabilitiesUpdated event triggers displayConnected rules even when DisplayControlling is nil")
    func capabilitiesUpdatedFallbackTopologyTrigger() async throws {
        let box = IsolatedDefaultsBox()
        let eventBus = FormaEventBus()
        let power = MockPowerController(initialMode: .inactive)
        let ruleStore = SceneRuleStore(userDefaults: box.defaults)

        let customDockScene = SmartScene(
            name: "接入外接屏自动防休眠",
            triggers: [.displayConnected(nameContains: "External 4K Display")],
            actions: [.setSleepAssertion(.preventIdleSleep)]
        )
        try ruleStore.save(customDockScene)

        let module = FormaAutomationModule(
            eventBus: eventBus,
            ruleStore: ruleStore,
            displayController: nil,
            powerController: power,
            workspaceNotificationCenter: NotificationCenter(),
            processNotificationCenter: NotificationCenter()
        )

        try await module.start()

        let caps = HardwareCapabilities(
            machineModel: "DesktopMac1,1",
            chipName: "Apple M4",
            macOSVersion: "27.2.1",
            performanceCoreCount: 4,
            efficiencyCoreCount: 6,
            memoryBytes: 25_769_803_776,
            hasBattery: false,
            fanCount: 1,
            smcEndpointDetected: true,
            ddcServiceProxyDetected: true,
            audioInputAvailable: false,
            audioInputCount: 0,
            audioOutputCount: 3,
            displays: [
                DisplayCapability(
                    id: 101,
                    name: "External 4K Display",
                    isBuiltIn: false,
                    isMain: true,
                    pixelWidth: 3840,
                    pixelHeight: 2160,
                    logicalWidth: 1920,
                    logicalHeight: 1080,
                    refreshRateHz: 120.0,
                    controlMode: .hardwareDDC
                )
            ],
            helperStatus: .notInstalled,
            accessibilityGranted: true
        )

        await eventBus.publish(.capabilitiesUpdated(caps))
        for _ in 0..<80 {
            if await power.currentSleepAssertionMode() == .preventIdleSleep {
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await power.currentSleepAssertionMode() == .preventIdleSleep)

        await module.stop()
    }
}
