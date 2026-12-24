import FormaAutomation
import FormaCore
import Foundation
import Testing

@Suite("AUTO-008A Flagship Built-In Scenes, Pure Hardware Rules & Honest Degradation")
struct BuiltInScenesAndDegradationTests {
    @Test("Flagship #1 (High-Load / Dev): activates sleep assertion and honestly reports .degraded thermal when Helper is uninstalled")
    func highLoadDevSceneDegradesThermalWithoutBlockingSleepAssertion() async throws {
        let box = IsolatedDefaultsBox()
        let power = MockPowerController(initialMode: .inactive)
        let thermal = MockThermalController(helperConnected: false)

        let module = FormaAutomationModule(
            ruleStore: SceneRuleStore(userDefaults: box.defaults),
            thermalController: thermal,
            powerController: power
        )

        let report = try await module.executeScene(id: SmartScene.highLoadDevelopmentID)
        #expect(report.actionResults.count == 2)
        #expect(report.actionResults[0].outcome == .succeeded)
        #expect(report.actionResults[1].outcome.isDegraded == true)
        #expect((report.actionResults[1].outcome.reason ?? "").isEmpty == false)
        #expect(report.succeededCount == 1)
        #expect(report.degradedCount == 1)
        #expect(report.hasFailures == false)
        #expect(await power.currentSleepAssertionMode() == .preventIdleSleep)
        #expect(await module.activeScene()?.id == SmartScene.highLoadDevelopmentID)

        // Once privileged Helper is connected, both actions succeed cleanly
        await thermal.setHelperConnected(true)
        let reportWithHelper = try await module.executeScene(id: SmartScene.highLoadDevelopmentID)
        #expect(reportWithHelper.isFullySucceeded == true)
        #expect(await thermal.currentSnapshot().mode == .preset(ThermalPresetID.activeCooling))
    }

    @Test("Flagship #2 (Late-Night Quiet): enforces pure hardware 20% brightness (never sub-zero) and caps volume at 30% only when above")
    func lateNightQuietScenePureHardwareAndVolumeCapBehavior() async throws {
        let box = IsolatedDefaultsBox()
        let display = MockDisplayController()
        await display.configureBuiltInDisplay(id: 1)
        await display.configureExternalDisplay(id: 101, name: "External 4K Display", brightness: 0.85)

        let audio = MockAudioController()
        await audio.configureMacMiniBaseline(defaultUID: "bt-studio-speaker", bluetoothVolume: 0.65)

        let module = FormaAutomationModule(
            ruleStore: SceneRuleStore(userDefaults: box.defaults),
            displayController: display,
            audioController: audio
        )

        // Case A: Sub-zero disabled (default) + volume 65% (> 30%) -> writes 0.20 pure hardware & caps volume to 0.30
        let report1 = try await module.executeScene(id: SmartScene.lateNightQuietID)
        #expect(report1.isFullySucceeded == true)
        let write1 = try #require(await display.brightnessWriteCalls.last)
        #expect(abs(write1.sliderValue - 0.20) < 0.0001)
        #expect(try await display.readState(for: 101).isSubZeroDimmingActive == false)
        #expect(await audio.currentSnapshot().defaultOutputDevice?.volume == 0.30)
        #expect(await audio.volumeWriteCalls.count == 1)

        // Case B: Volume is lowered manually to 18% (<= 30%) AND user turned on allowSubZeroSoftwareDimming in settings
        try await audio.setDeviceVolume(0.18, deviceUID: "bt-studio-speaker")
        await display.updateHotkeyConfiguration(
            DisplayHotkeyConfiguration(allowSubZeroSoftwareDimming: true)
        )
        let writesBeforeCaseB = await audio.volumeWriteCalls.count

        let report2 = try await module.executeScene(id: SmartScene.lateNightQuietID)
        // Display must map 20% pure hardware onto [0.25, 1.0] slider band (0.25 + 0.75 * 0.20 = 0.40) so sub-zero NEVER activates!
        let write2 = try #require(await display.brightnessWriteCalls.last)
        #expect(abs(write2.sliderValue - 0.40) < 0.0001)
        #expect(try await display.readState(for: 101).isSubZeroDimmingActive == false)
        #expect(await display.hotkeyConfiguration().allowSubZeroSoftwareDimming == true)

        // Audio volume 18% <= 30% -> MUST NOT touch hardware volume and honestly reports .skipped
        #expect(await audio.volumeWriteCalls.count == writesBeforeCaseB)
        #expect(await audio.currentSnapshot().defaultOutputDevice?.volume == 0.18)
        #expect(report2.actionResults[0].outcome == .succeeded)
        #expect(report2.actionResults[1].outcome.isSkipped == true)
    }

    @Test("Flagship #3 (External Desktop Ready): restores 65% pure hardware brightness and switches preferred Bluetooth audio without redundant churn")
    func externalDesktopReadySceneAndIdempotentAudioSwitch() async throws {
        let box = IsolatedDefaultsBox()
        let display = MockDisplayController()
        await display.configureExternalDisplay(id: 101, name: "External 4K Display", brightness: 0.20)

        let audio = MockAudioController()
        // Simulate HDMI hotplug having hijacked default output to External 4K Display
        await audio.configureMacMiniBaseline(defaultUID: "hdmi-external-4k", bluetoothVolume: 0.55)

        let module = FormaAutomationModule(
            ruleStore: SceneRuleStore(userDefaults: box.defaults),
            displayController: display,
            audioController: audio
        )

        let report1 = try await module.executeScene(id: SmartScene.externalDesktopReadyID)
        #expect(report1.isFullySucceeded == true)
        #expect(try await display.readState(for: 101).brightness == 0.65)
        #expect(await audio.currentSnapshot().defaultOutputDevice?.uid == "bt-studio-speaker")
        #expect(await audio.setDefaultCalls == ["bt-studio-speaker"])

        // Running again while Studio BT Speaker is already default must NOT issue a redundant CoreAudio switch
        let report2 = try await module.executeScene(id: SmartScene.externalDesktopReadyID)
        #expect(report2.isFullySucceeded == true)
        #expect(await audio.setDefaultCalls == ["bt-studio-speaker"])
    }

    @Test("Pure hardware policy refuses softwareGammaOverlay displays and reports honest .degraded / .skipped for unsupported capabilities")
    func softwareOverlayRefusalAndMissingControllerHonesty() async throws {
        let box = IsolatedDefaultsBox()
        let display = MockDisplayController()
        // External monitor without DDC support (softwareGammaOverlay fallback mode)
        await display.configureExternalDisplay(
            id: 202,
            name: "Legacy-NonDDC",
            controlMode: .softwareGammaOverlay,
            supportsBrightnessVCP: false,
            brightness: 0.90
        )

        let audio = MockAudioController()
        await audio.setCustomOutputDevices([
            AudioDeviceInfo(
                id: 88,
                uid: "spdif-fixed",
                name: "Optical S/PDIF",
                direction: .output,
                transport: .other,
                volume: nil,
                isMuted: false,
                isDefault: true,
                volumeControl: .unsupportedFixedLevel(reason: "光纤数字输出为固定电平")
            )
        ])

        let module = FormaAutomationModule(
            ruleStore: SceneRuleStore(userDefaults: box.defaults),
            displayController: display,
            audioController: audio,
            thermalController: nil,
            powerController: nil
        )

        let nightReport = try await module.executeScene(id: SmartScene.lateNightQuietID)
        // Must NOT call setBrightness on softwareGammaOverlay display!
        #expect(await display.brightnessWriteCalls.isEmpty == true)
        #expect(nightReport.actionResults[0].outcome.isDegraded == true)
        #expect(nightReport.actionResults[1].outcome.isDegraded == true)
        #expect(nightReport.canRevert == false)

        // All controllers nil -> honest .skipped without crashing
        let bareModule = FormaAutomationModule(ruleStore: SceneRuleStore(userDefaults: box.defaults))
        let bareReport = try await bareModule.executeScene(id: SmartScene.highLoadDevelopmentID)
        #expect(bareReport.skippedCount == 2)
        #expect(bareReport.canRevert == false)
    }
}
