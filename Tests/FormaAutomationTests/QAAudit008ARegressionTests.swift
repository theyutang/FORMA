import AppKit
import FormaAutomation
import FormaCore
import Foundation
import os
import Testing

@Suite("QA-008A P0, P1 & P2 Full Regression Suite")
struct QAAudit008ARegressionTests {
    // MARK: - Category 1: Muted Device Volume Cap Protection & Mute Restoration on Revert

    @Test("Regression #1: capMasterVolume never unmutes a muted output device, and setMasterVolume restores prior mute state on revert")
    func mutedDeviceVolumeCapProtectionAndSetVolumeMuteRevert() async throws {
        let box = IsolatedDefaultsBox()
        let display = MockDisplayController()
        await display.configureExternalDisplay(id: 101, name: "External 4K Display", brightness: 0.75)

        let audio = MockAudioController()
        await audio.configureMacMiniBaseline(defaultUID: "bt-studio-speaker", bluetoothVolume: 0.65)
        // Mute speaker while its underlying scalar remains 65% (> 30% cap!)
        try await audio.setDeviceMuted(true, deviceUID: "bt-studio-speaker")
        #expect(await audio.currentSnapshot().defaultOutputDevice?.isMuted == true)

        let ruleStore = SceneRuleStore(userDefaults: box.defaults)
        let explicitVolumeScene = SmartScene(
            name: "显式设音唤醒音箱",
            actions: [.setMasterVolume(0.45)]
        )
        try ruleStore.save(explicitVolumeScene)

        let module = FormaAutomationModule(
            ruleStore: ruleStore,
            displayController: display,
            audioController: audio,
            workspaceNotificationCenter: NotificationCenter(),
            processNotificationCenter: NotificationCenter()
        )

        // Part A: Late-Night Quiet (.capMasterVolume(0.30)) on a muted 65% speaker MUST NOT write volume or unmute!
        let nightReport = try await module.executeScene(id: SmartScene.lateNightQuietID)
        #expect(nightReport.actionResults[0].outcome == .succeeded)
        #expect(nightReport.actionResults[1].outcome.isSkipped == true)
        #expect((nightReport.actionResults[1].outcome.reason ?? "").contains("已静音"))
        #expect(await audio.volumeWriteCalls.isEmpty == true)
        #expect(await audio.currentSnapshot().defaultOutputDevice?.isMuted == true)
        #expect(await audio.currentSnapshot().defaultOutputDevice?.volume == 0.65)

        // Revert Late-Night Quiet only restores display brightness and leaves muted audio untouched
        _ = try await module.revertLastScene()
        #expect(try await display.readState(for: 101).brightness == 0.75)
        #expect(await audio.currentSnapshot().defaultOutputDevice?.isMuted == true)

        // Part B: Explicit .setMasterVolume(0.45) writes 45% (auto-unmuting on real/mock hardware),
        // and revertLastScene() restores BOTH 65% volume AND isMuted == true!
        let setVolReport = try await module.executeScene(id: explicitVolumeScene.id)
        #expect(setVolReport.isFullySucceeded == true)
        #expect(setVolReport.canRevert == true)
        #expect(await audio.currentSnapshot().defaultOutputDevice?.volume == 0.45)
        #expect(await audio.currentSnapshot().defaultOutputDevice?.isMuted == false)

        let revertReport = try await module.revertLastScene()
        #expect(revertReport.isFullySucceeded == true)
        let postRevertDevice = try #require(await audio.currentSnapshot().defaultOutputDevice)
        #expect(postRevertDevice.volume == 0.65)
        #expect(postRevertDevice.isMuted == true)
    }

    // MARK: - Category 2: Concurrent start()/stop() Lifecycle Races, Duplicate start(), and Serial Lock Integrity

    @Test("Regression #2: Concurrent start()/stop() storm, repeated start(), and stop() mid-execution leak zero tasks/observers and preserve serial lock")
    func lifecycleStartStopRaceAndSerialLockPreservation() async throws {
        let box = IsolatedDefaultsBox()
        let eventBus = FormaEventBus()
        let workspaceCenter = NotificationCenter()
        let processCenter = NotificationCenter()
        let display = MockDisplayController()
        await display.configureExternalDisplay(id: 101, name: "External 4K Display", brightness: 0.90)
        // Force suspension window inside initializeHardwareBaselines() so start() races with stop()
        await display.setListDisplaysDelay(.milliseconds(12))

        let thermal = MockThermalController(helperConnected: true)
        let ruleStore = SceneRuleStore(userDefaults: box.defaults)
        let appAndSchedScene = SmartScene(
            name: "并发压力规则",
            triggers: [
                .scheduledTime(hour: 5, minute: 0, weekdays: SceneWeekday.everyDay),
                .appLaunched(bundleID: "com.apple.dt.Xcode")
            ],
            actions: [
                .setExternalDisplayBrightness(brightness: 0.30),
                .setThermalMode(.preset("积极散热"))
            ],
            cooldownSeconds: 5.0
        )
        try ruleStore.save(appAndSchedScene)

        let module = FormaAutomationModule(
            eventBus: eventBus,
            ruleStore: ruleStore,
            displayController: display,
            thermalController: thermal,
            workspaceNotificationCenter: workspaceCenter,
            processNotificationCenter: processCenter
        )

        // 1. Concurrent start()/stop() storm across suspension points
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<18 {
                group.addTask {
                    if i.isMultiple(of: 2) {
                        try? await module.start()
                    } else {
                        await module.stop()
                    }
                }
            }
        }
        await module.stop()

        let afterStormDiag = await module.diagnostics()
        #expect(afterStormDiag.isModuleEnabled == false)
        #expect(afterStormDiag.activeBackgroundTaskCount == 0)
        #expect(afterStormDiag.installedNotificationObserverCount == 0)
        #expect(await module.runtimeState == .stopped)
        try await waitForCondition {
            await eventBus.subscriberCount == 0
        }

        // 2. Repeated consecutive start() calls must never leak duplicate EventBus subscribers or double-fire
        await display.setListDisplaysDelay(nil)
        try await module.start()
        try await module.start()
        try await module.start()
        try await waitForCondition {
            await eventBus.subscriberCount == 1
        }
        let tripleStartDiag = await module.diagnostics()
        #expect(tripleStartDiag.isModuleEnabled == true)
        #expect(tripleStartDiag.installedNotificationObserverCount == 7) // sleep, wake, thermal, clock, tz, appLaunch, appTerm

        workspaceCenter.post(
            name: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            userInfo: [SceneWorkspaceNotificationKey.bundleIdentifier: "com.apple.dt.Xcode"]
        )
        try await waitForCondition {
            await thermal.setModeCalls.count == 1
        }
        try await Task.sleep(for: .milliseconds(35))
        #expect(await thermal.setModeCalls.count == 1) // Strictly single execution, zero duplicate observers!

        // 3. stop() during slow in-flight execution cancels remaining actions AND preserves serial execution lock!
        await display.setBrightnessWriteDelay(.milliseconds(60))
        await display.configureExternalDisplay(id: 101, name: "External 4K Display", brightness: 0.95)
        try await thermal.restoreSystemAutoControl()

        let inFlightTask = Task {
            try await module.executeScene(id: appAndSchedScene.id)
        }
        try await Task.sleep(for: .milliseconds(15))
        await module.stop()

        // Immediately launch a second execution right after stop() while inFlightTask is still finishing its 60ms DDC write
        let followUpScene = SmartScene(
            name: "后续串行场景",
            actions: [.setExternalDisplayBrightness(brightness: 0.50)]
        )
        try await module.saveScene(followUpScene)
        let secondReport = try await module.executeScene(id: followUpScene.id)
        let firstOutcome = try? await inFlightTask.value

        #expect(await display.maxConcurrentBrightnessWrites == 1) // Serial chain NEVER overlapped!
        #expect(secondReport.isFullySucceeded == true)
        if let firstOutcome {
            // Second action in appAndSchedScene was skipped due to cancellation!
            #expect(firstOutcome.actionResults[1].outcome.isSkipped == true)
        }
        try await waitForCondition {
            await eventBus.subscriberCount == 0
        }
    }

    // MARK: - Category 3: Scheduler Early Wakeups (10ms & >250ms), Cross-Midnight/Week & Invalid Bounds

    @Test("Regression #3: Scheduler handles 10ms and 400ms (>250ms) early wakeups without spinning or skipping, plus cross-midnight/week & clock changes")
    func schedulerEarlyWakeupsCrossMidnightWeekAndBounds() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!

        // 3A & 3B: Test BOTH 400ms (> 250ms) early wakeup AND 10ms early wakeup on the same target minute without skipping!
        // Start at 22:59:59.000 Thursday 2026-12-03, target 23:00:00.000
        let baseDate = try #require(
            calendar.date(
                from: DateComponents(
                    calendar: calendar,
                    timeZone: calendar.timeZone,
                    year: 2026,
                    month: 12,
                    day: 3,
                    hour: 22,
                    minute: 59,
                    second: 59,
                    nanosecond: 0
                )
            )
        )
        let clock = ControllableClock(initial: baseDate)
        let sleepCallCounter = OSAllocatedUnfairLock(initialState: 0)
        let power = MockPowerController(initialMode: .inactive)
        let processCenter = NotificationCenter()
        let box = IsolatedDefaultsBox()
        let ruleStore = SceneRuleStore(userDefaults: box.defaults)

        let thursdayNightScene = SmartScene(
            name: "周四23点防休眠",
            triggers: [.scheduledTime(hour: 23, minute: 0, weekdays: [.thursday])],
            actions: [.setSleepAssertion(.preventIdleSleep)]
        )
        try ruleStore.save(thursdayNightScene)

        let module = FormaAutomationModule(
            ruleStore: ruleStore,
            powerController: power,
            workspaceNotificationCenter: NotificationCenter(),
            processNotificationCenter: processCenter,
            calendar: calendar,
            nowProvider: { clock.now() },
            sleepForSeconds: { requestedDelay in
                let step = sleepCallCounter.withLock { count -> Int in
                    count += 1
                    return count
                }
                try await Task.sleep(for: .milliseconds(10))
                switch step {
                case 1:
                    // Step 1: Requested 1.0s, wake up 400ms EARLY (at 22:59:59.600 -> >250ms early!)
                    clock.advance(by: 0.600)
                case 2:
                    // Step 2: Requested 0.400s, wake up 10ms EARLY (at 22:59:59.990 -> 10ms early!)
                    clock.advance(by: 0.390)
                case 3:
                    // Step 3: Requested >=10ms floor, arrive cleanly past 23:00:00.000!
                    clock.advance(by: 0.025)
                default:
                    // Next week's schedule (~7 days away): suspend quietly until test stops
                    try await Task.sleep(for: .seconds(min(requestedDelay, 5.0)))
                }
            }
        )

        try await module.start()
        try await waitForCondition {
            await power.currentSleepAssertionMode() == .preventIdleSleep
        }
        // Exactly 3 controlled sleeps (initial -> 400ms early retry -> 10ms early retry -> fired) + 4th waiting for next week: zero spin!
        let recordedSleeps = sleepCallCounter.withLock { $0 }
        #expect(recordedSleeps >= 3 && recordedSleeps <= 4)

        // Roll clock back via NSSystemClockDidChange to 22:59:59.980 of NEXT Thursday (2026-12-10) and verify re-calculation!
        try await power.setSleepAssertionMode(.inactive)
        let nextThursday = try #require(
            calendar.date(
                from: DateComponents(
                    calendar: calendar,
                    timeZone: calendar.timeZone,
                    year: 2026,
                    month: 12,
                    day: 10,
                    hour: 22,
                    minute: 59,
                    second: 59,
                    nanosecond: 980_000_000
                )
            )
        )
        sleepCallCounter.withLock { $0 = 2 } // Next sleep advances +15ms across 23:00:00!
        clock.set(nextThursday)
        processCenter.post(name: .NSSystemClockDidChange, object: nil)

        try await waitForCondition {
            await power.currentSleepAssertionMode() == .preventIdleSleep
        }
        await module.stop()

        // 3C: Pure calculator verification for cross-midnight, cross-week, and invalid hour/minute bounds
        let fridayLate = try #require(
            calendar.date(
                from: DateComponents(
                    calendar: calendar,
                    timeZone: calendar.timeZone,
                    year: 2026,
                    month: 12,
                    day: 4, // Friday
                    hour: 23,
                    minute: 50,
                    second: 0
                )
            )
        )
        let crossMidnightScene = SmartScene(
            name: "跨午夜00:15",
            triggers: [.scheduledTime(hour: 0, minute: 15, weekdays: SceneWeekday.everyDay)],
            actions: [.setSleepAssertion(.inactive)]
        )
        let nextMidnightFire = try #require(
            SceneScheduleCalculator.nextFireDate(for: [crossMidnightScene], after: fridayLate, calendar: calendar)
        )
        let midnightComps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: nextMidnightFire)
        #expect(midnightComps.day == 5)
        #expect(midnightComps.hour == 0)
        #expect(midnightComps.minute == 15)

        let mondayMorningScene = SmartScene(
            name: "跨周末周一09:00",
            triggers: [.scheduledTime(hour: 9, minute: 0, weekdays: [.monday])],
            actions: [.setSleepAssertion(.preventIdleSleep)]
        )
        let nextMondayFire = try #require(
            SceneScheduleCalculator.nextFireDate(for: [mondayMorningScene], after: fridayLate, calendar: calendar)
        )
        let mondayComps = calendar.dateComponents([.year, .month, .day, .weekday, .hour, .minute], from: nextMondayFire)
        #expect(mondayComps.day == 7) // Monday Dec 7, 2026
        #expect(mondayComps.weekday == SceneWeekday.monday.rawValue)
        #expect(mondayComps.hour == 9)

        #expect(SceneScheduleCalculator.isValid(hour: -1, minute: 0, weekdays: SceneWeekday.everyDay) == false)
        #expect(SceneScheduleCalculator.isValid(hour: 24, minute: 0, weekdays: SceneWeekday.everyDay) == false)
        #expect(SceneScheduleCalculator.isValid(hour: 12, minute: -1, weekdays: SceneWeekday.everyDay) == false)
        #expect(SceneScheduleCalculator.isValid(hour: 12, minute: 60, weekdays: SceneWeekday.everyDay) == false)
        #expect(SceneScheduleCalculator.isValid(hour: 12, minute: 30, weekdays: []) == false)
    }

    // MARK: - Category 4: NaN/Inf/Extreme Negative SIGILL Immunity & SceneRuleStore Atomic Persistence

    @Test("Regression #4: summaryText & executor survive NaN/Inf/extreme negatives without SIGILL, and SceneRuleStore rejects negative cooldowns & serializes concurrent writes")
    func nanImmunityNegativeCooldownRejectionAndConcurrentStoreConsistency() async throws {
        // 1. Non-finite & extreme negative Double values in SceneAction.summaryText must NEVER trap with SIGILL
        let adversarialActions: [SceneAction] = [
            .setExternalDisplayBrightness(brightness: .nan, displayNameContains: "External 4K Display"),
            .setExternalDisplayBrightness(brightness: .infinity, displayNameContains: nil),
            .setExternalDisplayBrightness(brightness: -.infinity, displayNameContains: nil),
            .setExternalDisplayBrightness(brightness: -1e300, displayNameContains: nil),
            .setExternalDisplayBrightness(brightness: 1e300, displayNameContains: nil),
            .setMasterVolume(.nan),
            .setMasterVolume(.infinity),
            .setMasterVolume(-1e300),
            .capMasterVolume(maxLevel: .nan),
            .capMasterVolume(maxLevel: -.infinity),
            .capMasterVolume(maxLevel: 1e300)
        ]
        for action in adversarialActions {
            #expect(action.summaryText.isEmpty == false)
        }

        // Also test mock audio returning NaN volume during capMasterVolume -> degrades cleanly with 0 crash
        let nanBox = IsolatedDefaultsBox()
        let nanAudio = MockAudioController()
        await nanAudio.setCustomOutputDevices([
            AudioDeviceInfo(
                id: 77,
                uid: "buggy-driver",
                name: "Buggy USB DAC",
                direction: .output,
                transport: .usb,
                volume: .nan,
                isMuted: false,
                isDefault: true
            )
        ])
        let nanModule = FormaAutomationModule(
            ruleStore: SceneRuleStore(userDefaults: nanBox.defaults),
            audioController: nanAudio
        )
        let nanReport = try await nanModule.executeScene(id: SmartScene.lateNightQuietID)
        #expect(nanReport.actionResults[1].outcome.isDegraded == true)

        // 2. Negative / NaN / Infinite cooldownSeconds and blank thermal preset/curve names must throw invalidParameter
        let box = IsolatedDefaultsBox()
        let store = SceneRuleStore(userDefaults: box.defaults)
        let beforeCount = store.allScenes().count

        for badCooldown in [-0.001, -15.0, Double.nan, Double.infinity, -Double.infinity] {
            let candidate = SmartScene(
                name: "非法冷却",
                actions: [.setSleepAssertion(.inactive)],
                cooldownSeconds: badCooldown
            )
            #expect(throws: FormaError.self) {
                try store.save(candidate)
            }
        }
        #expect(throws: FormaError.self) {
            try store.save(SmartScene(name: "空预设名", actions: [.setThermalMode(.preset("   "))]))
        }
        #expect(throws: FormaError.self) {
            try store.save(SmartScene(name: "空曲线名", actions: [.setThermalMode(.customCurve(""))]))
        }
        // Failed validations must NEVER dirty in-memory store
        #expect(store.allScenes().count == beforeCount)

        // 3. Concurrent multi-thread writes to SceneRuleStore remain strictly atomic between memory and UserDefaults
        await withTaskGroup(of: Void.self) { group in
            for idx in 0..<24 {
                group.addTask {
                    let custom = SmartScene(
                        name: "并发场景-\(idx)",
                        actions: [.setMasterVolume(Double(idx % 10) / 10.0)],
                        cooldownSeconds: Double(idx)
                    )
                    if let saved = try? store.save(custom), idx.isMultiple(of: 2) {
                        _ = try? store.setEnabled(false, for: saved.id)
                    }
                }
            }
        }

        let inMemoryScenes = store.allScenes()
        #expect(inMemoryScenes.count == 3 + 24)

        let reloadedStore = SceneRuleStore(userDefaults: box.defaults)
        #expect(reloadedStore.allScenes() == inMemoryScenes)
    }

    // MARK: - Category 5: Scene A -> 0-Change Scene B -> Revert Integrity & Post-I/O Cooldown Echo Guard

    @Test("Regression #5: Scene A -> 0-change Scene B preserves Scene A revert snapshot/activeScene, and post-I/O cooldown blocks lagging hardware echoes")
    func zeroChangeScenePreservesPriorRevertAndPostIOCooldownBlocksEchoes() async throws {
        let box = IsolatedDefaultsBox()
        let clock = ControllableClock()
        let eventBus = FormaEventBus()
        let display = MockDisplayController()
        await display.configureExternalDisplay(id: 101, name: "External 4K Display", brightness: 0.80)

        let audio = MockAudioController()
        await audio.configureMacMiniBaseline(defaultUID: "bt-studio-speaker", bluetoothVolume: 0.20)
        let power = MockPowerController(initialMode: .inactive)

        let ruleStore = SceneRuleStore(userDefaults: box.defaults)
        // Scene B targets already-active audio output ("Studio BT Speaker") and caps volume at 30% (already 20% <= 30%) -> 0 changes!
        let zeroChangeSceneB = SmartScene(
            name: "零变更检查场景B",
            actions: [
                .switchAudioOutput(nameContains: "Studio BT Speaker", transport: .bluetooth),
                .capMasterVolume(maxLevel: 0.30)
            ]
        )
        try ruleStore.save(zeroChangeSceneB)

        let module = FormaAutomationModule(
            eventBus: eventBus,
            ruleStore: ruleStore,
            displayController: display,
            audioController: audio,
            powerController: power,
            workspaceNotificationCenter: NotificationCenter(),
            processNotificationCenter: NotificationCenter(),
            nowProvider: { clock.now() }
        )

        // 1. Execute Scene A (High-Load Dev -> mutates sleepAssertion .inactive -> .preventIdleSleep)
        let reportA = try await module.executeScene(id: SmartScene.highLoadDevelopmentID)
        #expect(reportA.canRevert == true)
        #expect(await module.activeScene()?.id == SmartScene.highLoadDevelopmentID)
        #expect(await module.currentSnapshot().canRevertLastScene == true)

        // 2. Execute 0-change Scene B -> reportB.canRevert MUST be false, while global snapshot STILL holds Scene A!
        let reportB = try await module.executeScene(id: zeroChangeSceneB.id)
        #expect(reportB.canRevert == false)
        #expect(reportB.succeededCount == 1)
        #expect(reportB.skippedCount == 1)

        let snapAfterB = await module.currentSnapshot()
        #expect(snapAfterB.canRevertLastScene == true)
        #expect(snapAfterB.activeSceneID == SmartScene.highLoadDevelopmentID)
        #expect(snapAfterB.revertTargetSceneName == "高负载 / 开发模式")

        // 3. Revert restores Scene A's sleepAssertion back to .inactive cleanly!
        let revertReport = try await module.revertLastScene()
        #expect(revertReport.sceneID == SmartScene.highLoadDevelopmentID)
        #expect(await power.currentSleepAssertionMode() == .inactive)
        #expect(await module.activeScene() == nil)
        #expect(await module.currentSnapshot().canRevertLastScene == false)

        // 4. Post-I/O Cooldown Refresh + Duplicate Display ID Resilience:
        // Configure a scene with 1.0s cooldown where DDC write takes 1.2s of simulated clock advance!
        let slowHotplugScene = SmartScene(
            name: "慢速DDC热插拔场景",
            triggers: [.displayConnected(nameContains: "Studio")],
            actions: [.setExternalDisplayBrightness(brightness: 0.50, displayNameContains: "Studio")],
            cooldownSeconds: 1.0
        )
        try await module.saveScene(slowHotplugScene)
        try await module.start()

        let studioCap = DisplayCapability(
            id: 303,
            name: "Studio Display",
            isBuiltIn: false,
            isMain: false,
            pixelWidth: 5120,
            pixelHeight: 2880,
            logicalWidth: 2560,
            logicalHeight: 1440,
            refreshRateHz: 60.0,
            controlMode: .hardwareDDC
        )
        await display.configureExternalDisplay(id: 303, name: "Studio Display", brightness: 0.90)
        // Also inject duplicate display IDs in listDisplays() to prove Dictionary(uniquingKeysWith:) never traps!
        await display.setDuplicateCapabilitiesOverride([studioCap, studioCap])

        // Advance simulated clock by 1.2s (> 1.0s cooldown) DURING DDC write!
        await display.setBrightnessWriteDelay(.milliseconds(30))
        await eventBus.publish(.displayTopologyChanged)
        try await Task.sleep(for: .milliseconds(10))
        clock.advance(by: 1.2) // Simulated I/O took 1.2s; post-I/O completion stamp must refresh cooldown at t+1.2s!

        try await waitForCondition {
            await module.lastExecutionReport()?.sceneID == slowHotplugScene.id
        }
        let writesAfterFirst = await display.brightnessWriteCalls.count

        // Emit disconnect + immediate reconnect echo 0.4s AFTER I/O finished (t+1.6s: >1.0s after start, <1.0s after completion!)
        await display.setDuplicateCapabilitiesOverride(nil)
        await display.removeDisplay(id: 303)
        await eventBus.publish(.displayTopologyChanged)
        try await Task.sleep(for: .milliseconds(20))

        clock.advance(by: 0.4)
        await display.configureExternalDisplay(id: 303, name: "Studio Display", brightness: 0.90)
        await eventBus.publish(.displayTopologyChanged)
        try await Task.sleep(for: .milliseconds(50))

        // Post-I/O refreshed cooldown MUST block the lagging echo!
        #expect(await display.brightnessWriteCalls.count == writesAfterFirst)

        await module.stop()

        // 5. Multi-display reason merging: non-DDC display (.degraded) + DDC I/O error (.failed) preserves BOTH display reasons!
        let dualDisplay = MockDisplayController()
        await dualDisplay.configureExternalDisplay(
            id: 401,
            name: "NonDDC-Side",
            controlMode: .softwareGammaOverlay,
            supportsBrightnessVCP: false,
            brightness: 0.80
        )
        await dualDisplay.configureExternalDisplay(
            id: 402,
            name: "External 4K Display",
            controlMode: .hardwareDDC,
            supportsBrightnessVCP: true,
            brightness: 0.80
        )
        await dualDisplay.setInjectedWriteError(.hardwareIOFailed(component: "DDC", code: -536870212, message: "I2C NAK"))

        let dualModule = FormaAutomationModule(
            ruleStore: SceneRuleStore(userDefaults: IsolatedDefaultsBox().defaults),
            displayController: dualDisplay
        )
        let dualReport = try await dualModule.executeScene(id: SmartScene.lateNightQuietID)
        let dispOutcome = dualReport.actionResults[0].outcome
        #expect(dispOutcome.isFailed == true)
        #expect((dispOutcome.reason ?? "").contains("NonDDC-Side"))
        #expect((dispOutcome.reason ?? "").contains("External 4K Display"))
    }

    private func waitForCondition(
        timeoutMilliseconds: Int = 1500,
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
