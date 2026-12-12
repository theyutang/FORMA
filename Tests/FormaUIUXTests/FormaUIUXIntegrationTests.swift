import AppKit
import FormaAutomation
import FormaCore
import FormaSystem
import FormaThermal
import FormaUI
import Foundation
import os
import SwiftUI
import Testing

// MARK: - Test Doubles

private final class NetworkOnlyAuditBackend: SystemHardwareBackend, Sendable {
    struct State: Sendable {
        var fullSampleCalls = 0
        var networkOnlySampleCalls = 0
        var bluetoothCalls = 0
        var volumeCalls = 0
        var portScanCalls = 0
        var currentTime = Date(timeIntervalSince1970: 1_710_000_000)
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func snapshot() -> State {
        lock.withLock { $0 }
    }

    func detectHasInternalBattery() -> Bool {
        false
    }

    func sampleRawMetricsAsync(includeBattery: Bool) async -> RawSystemHardwareSample {
        lock.withLock { state in
            state.fullSampleCalls += 1
            state.currentTime = state.currentTime.addingTimeInterval(1.0)
            let step = UInt32(state.fullSampleCalls + state.networkOnlySampleCalls)
            return RawSystemHardwareSample(
                coreTicks: [CoreTickSample(user: 100 + step * 10, system: 50, nice: 0, idle: 850 + step * 90)],
                coreKinds: [.performance],
                gpuUsage: 0.12,
                memoryUsedBytes: 12_000_000_000,
                memoryTotalBytes: 25_769_803_776,
                memoryCompressedBytes: 0,
                swapUsedBytes: 0,
                swapTotalBytes: 0,
                memoryPressure: .normal,
                networkCounters: ["en0": NetworkInterfaceCounters(rxBytes: step * 100_000, txBytes: step * 20_000)],
                diskCounters: [:],
                rootVolumeAvailableBytes: 250_000_000_000,
                rootVolumeTotalBytes: 500_000_000_000,
                battery: nil,
                timestamp: state.currentTime
            )
        }
    }

    func sampleNetworkCountersOnlyAsync() async -> NetworkCounterSample {
        lock.withLock { state in
            state.networkOnlySampleCalls += 1
            state.currentTime = state.currentTime.addingTimeInterval(2.0)
            let step = UInt32(state.fullSampleCalls + state.networkOnlySampleCalls)
            return NetworkCounterSample(
                counters: ["en0": NetworkInterfaceCounters(rxBytes: step * 100_000, txBytes: step * 20_000)],
                timestamp: state.currentTime
            )
        }
    }

    func readBluetoothPeripheralsAsync() async -> [BluetoothPeripheralBatteryInfo] {
        lock.withLock { state in
            state.bluetoothCalls += 1
            return []
        }
    }

    func listExternalVolumesAsync() async -> [ExternalVolumeInfo] {
        lock.withLock { state in
            state.volumeCalls += 1
            return []
        }
    }

    func ejectVolumeAsync(mountPath: String) async throws {}

    func scanListeningPortsAsync() async -> [ListeningPortEntry] {
        lock.withLock { state in
            state.portScanCalls += 1
            return []
        }
    }

    func terminatePortProcessAsync(pid: Int32, expectedProcessName: String?) async throws {}
}

private actor ModeRecordingSpyModule: FormaModule {
    nonisolated let moduleID: FormaModuleID
    private(set) var recordedModes: [SamplingMode] = []

    init(id: FormaModuleID) {
        self.moduleID = id
    }

    var isEnabled: Bool { true }
    var runtimeState: ModuleRuntimeState { .running }
    var descriptor: FormaModuleDescriptor {
        FormaModuleDescriptor(id: moduleID, state: .running, milestoneTag: "TEST", statusSummary: "OK")
    }

    func start() async throws {}
    func stop() async {}

    func setSamplingMode(_ mode: SamplingMode) async {
        recordedModes.append(mode)
    }
}

private actor MockSceneDisplayController: DisplayControlling {
    private var brightness: Double = 0.85
    private let display = DisplayCapability(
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

    func listDisplays() async -> [DisplayCapability] {
        [display]
    }

    func readState(for displayID: UInt32) async throws -> DisplayControlSnapshot {
        DisplayControlSnapshot(
            displayID: displayID,
            controlMode: .hardwareDDC,
            brightness: brightness,
            vcpCapabilities: [VCPProbeEntry(code: .brightness, isSupported: true, currentRaw: 85, maxRaw: 100)],
            ddcServiceMatched: true
        )
    }

    func setBrightness(_ value: Double, for displayID: UInt32) async throws {
        brightness = value
    }

    func setContrast(_ value: Double, for displayID: UInt32) async throws {}
    func setVolume(_ value: Double, for displayID: UInt32) async throws {}
    func setInputSource(_ inputCode: UInt16, for displayID: UInt32) async throws {}
}

private actor MockSceneAudioController: AudioControlling {
    private var volume: Double = 0.70

    func listDevices(direction: AudioDeviceDirection) async throws -> [AudioDeviceInfo] {
        guard direction == .output else { return [] }
        return [
            AudioDeviceInfo(
                id: 1,
                uid: "bt-onyx",
                name: "Studio BT Speaker",
                direction: .output,
                transport: .bluetooth,
                volume: volume,
                isMuted: false,
                isDefault: true
            )
        ]
    }

    func setDefaultDevice(uid: String, direction: AudioDeviceDirection) async throws {}

    func setDeviceVolume(_ volume: Double, deviceUID: String) async throws {
        self.volume = volume
    }

    func setDeviceMuted(_ muted: Bool, deviceUID: String) async throws {}
    func listAppAudioChannels() async throws -> [AppAudioChannel] { [] }
    func setAppAudioGain(_ gain: Double, pid: Int32) async throws {}
    func setAppAudioMuted(_ muted: Bool, pid: Int32) async throws {}
}

private actor MockGatedThermalController: ThermalControlling {
    var currentStatus: HelperStatus
    var currentMode: ThermalControlMode = .systemAuto
    var registerCalls = 0
    var setModeCalls: [ThermalControlMode] = []

    init(status: HelperStatus) {
        self.currentStatus = status
    }

    func readSnapshot() async throws -> ThermalSnapshot {
        await currentSnapshot()
    }

    func currentSnapshot() async -> ThermalSnapshot {
        ThermalSnapshot(
            sensors: [
                ThermalSensorReading(id: "Tp01", label: "CPU P1", celsius: 58.0, category: .cpu, source: .smc)
            ],
            fans: [
                FanReading(index: 0, currentRPM: 1850, minimumSafeRPM: 1000, maximumSafeRPM: 4900, targetRPM: 1850)
            ],
            mode: currentMode,
            helperStatus: currentStatus,
            smcConnected: true
        )
    }

    func helperStatus() async -> HelperStatus {
        currentStatus
    }

    func registerPrivilegedHelper() async throws -> HelperStatus {
        registerCalls += 1
        currentStatus = .requiresApproval
        return currentStatus
    }

    func setHelperConnected() {
        currentStatus = .registeredDisconnected
    }

    func setMode(_ mode: ThermalControlMode) async throws {
        setModeCalls.append(mode)
        currentMode = mode
    }

    func restoreSystemAutoControl() async throws {
        currentMode = .systemAuto
    }
}

// MARK: - UIUX-002 / UIUX-007 / AUTO-008B / THRM-005C Regression Suite

@Suite("UIUX-002 Full UI Integration, Zero-Polling & Safety Regression Tests")
struct FormaUIUXIntegrationTests {
    @Test("A2 MenuBar icon locks exact anti-jitter widths and dynamically inverts labelColor in colorful + speed mode")
    @MainActor
    func menuBarA2LogoAndDynamicAppearanceInversion() {
        let monoIcon = MenuBarBrandIconRenderer.renderStatusItemImage(
            iconStyle: .monochromeTemplate,
            showNetworkSpeed: false,
            speedStyle: .compactTwoLine,
            uploadBytesPerSec: nil,
            downloadBytesPerSec: nil
        )
        #expect(monoIcon.isTemplate == true)
        #expect(monoIcon.size == NSSize(width: 18, height: 18))

        let colorIcon = MenuBarBrandIconRenderer.renderStatusItemImage(
            iconStyle: .colorfulThumbnail,
            showNetworkSpeed: false,
            speedStyle: .compactTwoLine,
            uploadBytesPerSec: nil,
            downloadBytesPerSec: nil
        )
        #expect(colorIcon.isTemplate == false)
        #expect(colorIcon.size == NSSize(width: 18, height: 18))

        // Width lock across extreme network rates (0 B/s vs 888 MB/s) -> 0px jitter!
        let twoLineIdle = MenuBarBrandIconRenderer.renderStatusItemImage(
            iconStyle: .monochromeTemplate,
            showNetworkSpeed: true,
            speedStyle: .compactTwoLine,
            uploadBytesPerSec: 0,
            downloadBytesPerSec: 0
        )
        let twoLineBurst = MenuBarBrandIconRenderer.renderStatusItemImage(
            iconStyle: .monochromeTemplate,
            showNetworkSpeed: true,
            speedStyle: .compactTwoLine,
            uploadBytesPerSec: 95_000_000,
            downloadBytesPerSec: 888_000_000
        )
        #expect(twoLineIdle.size.width == MenuBarBrandIconRenderer.twoLineBadgeWidth)
        #expect(twoLineBurst.size.width == twoLineIdle.size.width)

        let singleLineIdle = MenuBarBrandIconRenderer.renderStatusItemImage(
            iconStyle: .colorfulThumbnail,
            showNetworkSpeed: true,
            speedStyle: .singleLineHorizontal,
            uploadBytesPerSec: 0,
            downloadBytesPerSec: 0
        )
        let singleLineBurst = MenuBarBrandIconRenderer.renderStatusItemImage(
            iconStyle: .colorfulThumbnail,
            showNetworkSpeed: true,
            speedStyle: .singleLineHorizontal,
            uploadBytesPerSec: 42_000_000,
            downloadBytesPerSec: 512_000_000
        )
        #expect(singleLineIdle.size.width == MenuBarBrandIconRenderer.singleLineBadgeWidth)
        #expect(singleLineBurst.size.width == singleLineIdle.size.width)

        // Verify colorfulThumbnail + network speed dynamically adapts text luminance across darkAqua vs aqua!
        let compositeColorBadge = MenuBarBrandIconRenderer.renderStatusItemImage(
            iconStyle: .colorfulThumbnail,
            showNetworkSpeed: true,
            speedStyle: .compactTwoLine,
            uploadBytesPerSec: 1_500_000,
            downloadBytesPerSec: 12_800_000
        )
        #expect(compositeColorBadge.isTemplate == false)

        if let darkApp = NSAppearance(named: .darkAqua),
           let lightApp = NSAppearance(named: .aqua) {
            let darkRightLuma = averageTextRegionLuminance(of: compositeColorBadge, appearance: darkApp)
            let lightRightLuma = averageTextRegionLuminance(of: compositeColorBadge, appearance: lightApp)
            // On dark menu bar, drawn text pixels are bright white (> 0.65); on light menu bar, dark black (< 0.35)
            #expect(darkRightLuma > lightRightLuma + 0.30)
        }
    }

    @Test("FormaSystemModule .menuBarVisible runs pure network counter sampling (0 Bluetooth/Volume/Port/Full scans) and halts on .idle")
    func systemMenuBarVisibleLightweightNetworkOnlySampling() async throws {
        let suiteName = "com.forma.tests.uiux.netonly.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let backend = NetworkOnlyAuditBackend()
        let module = FormaSystemModule(
            backend: backend,
            ruleStore: AppSleepRuleStore(defaults: defaults),
            workspaceCenter: NotificationCenter(),
            menuBarSamplingInterval: .milliseconds(45),
            warmUpDeltaDelay: .milliseconds(15)
        )

        try await module.start()
        let afterStart = backend.snapshot()
        #expect(afterStart.fullSampleCalls == 1)
        #expect(afterStart.bluetoothCalls == 1)
        #expect(afterStart.volumeCalls == 1)
        #expect(afterStart.networkOnlySampleCalls == 0)

        // Switch to .menuBarVisible -> ONLY sampleNetworkCountersOnlyAsync runs!
        await module.setSamplingMode(.menuBarVisible)
        try await Task.sleep(for: .milliseconds(130))

        let duringMenuBar = backend.snapshot()
        #expect(duringMenuBar.networkOnlySampleCalls >= 2)
        #expect(duringMenuBar.fullSampleCalls == afterStart.fullSampleCalls)
        #expect(duringMenuBar.bluetoothCalls == afterStart.bluetoothCalls)
        #expect(duringMenuBar.volumeCalls == afterStart.volumeCalls)
        #expect(duringMenuBar.portScanCalls == 0)

        let liveSnap = await module.currentStateSnapshot()
        // 100_000 bytes / 2.0s = 50_000 B/s; 20_000 bytes / 2.0s = 10_000 B/s
        #expect(liveSnap.metrics.networkDownloadBytesPerSec == 50_000.0)
        #expect(liveSnap.metrics.networkUploadBytesPerSec == 10_000.0)

        // Switch back to .idle -> strictly 0 additional network or full samples!
        await module.setSamplingMode(.idle)
        try await Task.sleep(for: .milliseconds(25))
        let settled = backend.snapshot()
        try await Task.sleep(for: .milliseconds(110))
        let afterIdleWait = backend.snapshot()
        #expect(afterIdleWait.networkOnlySampleCalls == settled.networkOnlySampleCalls)
        #expect(afterIdleWait.fullSampleCalls == settled.fullSampleCalls)

        await module.stop()
    }

    @Test("FormaAppState routes per-module SamplingMode accurately for top-bar network speed and hidden popover cards")
    @MainActor
    func perModuleSamplingRoutingAndCardPersistence() async throws {
        let suiteName = "com.forma.tests.uiux.routing.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let dispSpy = ModeRecordingSpyModule(id: .display)
        let thrmSpy = ModeRecordingSpyModule(id: .thermal)
        let sysModule = FormaSystemModule(
            backend: NetworkOnlyAuditBackend(),
            ruleStore: AppSleepRuleStore(defaults: defaults),
            workspaceCenter: NotificationCenter(),
            menuBarSamplingInterval: .milliseconds(80)
        )
        try await sysModule.start()

        let appState = FormaAppState(
            registeredModules: [dispSpy, thrmSpy, sysModule],
            systemController: sysModule,
            userDefaults: defaults
        )

        // Default: popoverOnly -> when closed, overall mode is .idle
        #expect(appState.samplingMode == .idle)
        #expect(appState.showsNetworkSpeedInMenuBar == false)

        // 1. Enable top-bar live network speed -> ONLY .system gets .menuBarVisible; .thermal & .display stay .idle!
        appState.networkSpeedDisplayLocation = .menuBarOnly
        try await Task.sleep(for: .milliseconds(35))
        #expect(appState.samplingMode == .menuBarVisible)
        #expect(appState.effectiveSamplingMode(for: .system) == .menuBarVisible)
        #expect(appState.effectiveSamplingMode(for: .thermal) == .idle)
        #expect(await thrmSpy.recordedModes.last == .idle)

        // 2. Disable top-bar network speed master switch -> immediately falls back to .idle!
        appState.isNetworkSpeedEnabled = false
        try await Task.sleep(for: .milliseconds(35))
        #expect(appState.samplingMode == .idle)
        #expect(appState.effectiveSamplingMode(for: .system) == .idle)

        // 3. Hide Thermal card and reorder Scenes above Display -> persists & keeps .thermal at .idle in popover!
        appState.setPopoverCardEnabled(false, for: .thermal)
        appState.movePopoverCardUp(.scenes)
        appState.movePopoverCardUp(.scenes)
        #expect(appState.visiblePopoverCards.contains(.thermal) == false)
        #expect(appState.popoverCardOrder.first == .scenes)

        appState.setPopoverOpen(true)
        try await Task.sleep(for: .milliseconds(35))
        #expect(await dispSpy.recordedModes.last == .popoverOpen)
        #expect(await thrmSpy.recordedModes.last == .idle) // Hidden card -> ZERO thermal polling!

        appState.setPopoverOpen(false)
        try await Task.sleep(for: .milliseconds(35))

        // Verify UserDefaults reload persistence + reset
        let reloaded = FormaAppState(userDefaults: defaults)
        #expect(reloaded.isPopoverCardEnabled(.thermal) == false)
        #expect(reloaded.popoverCardOrder.first == .scenes)
        reloaded.resetPopoverCardsConfiguration()
        #expect(reloaded.isPopoverCardEnabled(.thermal) == true)
        #expect(reloaded.popoverCardOrder == PopoverCardID.defaultOrder)

        reloaded.prepareForSystemTermination()
        appState.prepareForSystemTermination()
        await sysModule.stop()
    }

    @Test("FormaLiquidSlider math, drag tracker edges, and PopoverScrollIndicatorState clamp cleanly")
    @MainActor
    func liquidSliderMathAndMicroScrollbarGeometry() {
        #expect(FormaLiquidSliderMath.normalizedProgress(for: 0.25, in: 0.0...1.0) == 0.25)
        #expect(FormaLiquidSliderMath.normalizedProgress(for: -5.0, in: 0.0...1.0) == 0.0)
        #expect(FormaLiquidSliderMath.normalizedProgress(for: 9.0, in: 0.0...1.0) == 1.0)
        #expect(FormaLiquidSliderMath.normalizedProgress(for: .nan, in: 0.0...1.0) == 0.0)

        let mappedSubZero = FormaLiquidSliderMath.value(
            forLocationX: 100,
            trackWidth: 200,
            in: 0.15...0.60
        )
        #expect(abs(mappedSubZero - 0.375) < 0.0001)
        #expect(FormaLiquidSliderMath.value(forLocationX: -40, trackWidth: 200, in: 0.15...0.60) == 0.15)
        #expect(FormaLiquidSliderMath.value(forLocationX: 999, trackWidth: 200, in: 0.15...0.60) == 0.60)

        let tracker = SliderInteractionTracker()
        #expect(tracker.beginIfNeeded("vol") == true)
        #expect(tracker.beginIfNeeded("vol") == false) // Idempotent while dragging
        #expect(tracker.isDragging("vol") == true)
        #expect(tracker.endIfNeeded("vol") == true)
        #expect(tracker.endIfNeeded("vol") == false)

        let scrollState = PopoverScrollIndicatorState()
        scrollState.update(metrics: PopoverScrollMetrics(contentHeight: 400, viewportHeight: 500, offsetY: 0))
        #expect(scrollState.hasOverflow == false)
        #expect(scrollState.isIndicatorVisible == false)

        scrollState.update(metrics: PopoverScrollMetrics(contentHeight: 900, viewportHeight: 480, offsetY: 210))
        #expect(scrollState.hasOverflow == true)
        #expect(scrollState.isIndicatorVisible == true)
        let (thumbH, thumbY) = scrollState.thumbGeometry(in: 472)
        #expect(thumbH >= 22 && thumbH <= 48)
        #expect(thumbY > 0)
    }

    @Test("Smart Scenes UI executes built-in scene, exposes transparent report, reverts prior state, and edits custom scenes")
    @MainActor
    func smartScenesUIFlowAndRevert() async throws {
        let suiteName = "com.forma.tests.uiux.scenes.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let eventBus = FormaEventBus()
        let disp = MockSceneDisplayController()
        let aud = MockSceneAudioController()
        let ruleStore = SceneRuleStore(userDefaults: defaults)
        let automation = FormaAutomationModule(
            eventBus: eventBus,
            ruleStore: ruleStore,
            displayController: disp,
            audioController: aud
        )
        try await automation.start()

        let appState = FormaAppState(
            eventBus: eventBus,
            registeredModules: [automation],
            displayController: disp,
            audioController: aud,
            sceneController: automation,
            userDefaults: defaults
        )
        try await Task.sleep(for: .milliseconds(35))
        #expect(appState.sceneSnapshot.scenes.count == 3)

        // 1. Execute Late Night Quiet (brightness 0.85 -> 0.20, volume 0.70 -> capped at 0.30)
        appState.executeScene(id: SmartScene.lateNightQuietID)
        try await Task.sleep(for: .milliseconds(60))

        #expect(appState.sceneSnapshot.activeSceneID == SmartScene.lateNightQuietID)
        #expect(appState.sceneSnapshot.canRevertLastScene == true)
        #expect(appState.sceneSnapshot.lastExecutionReport?.succeededCount == 2)
        let afterExecBri = try await disp.readState(for: 101).brightness
        let afterExecVol = try await aud.listDevices(direction: .output).first?.volume
        #expect(abs((afterExecBri ?? 0) - 0.20) < 0.001)
        #expect(abs((afterExecVol ?? 0) - 0.30) < 0.001)

        // 2. Revert restores exact pre-scene hardware state (0.85 brightness & 0.70 volume)
        appState.revertLastScene()
        try await Task.sleep(for: .milliseconds(60))

        #expect(appState.sceneSnapshot.activeSceneID == nil)
        #expect(appState.sceneSnapshot.canRevertLastScene == false)
        let revertedBri = try await disp.readState(for: 101).brightness
        let revertedVol = try await aud.listDevices(direction: .output).first?.volume
        #expect(abs((revertedBri ?? 0) - 0.85) < 0.001)
        #expect(abs((revertedVol ?? 0) - 0.70) < 0.001)

        // 3. Create & delete custom scene via SceneEditorState
        appState.sceneEditor.startCreatingNew()
        appState.sceneEditor.nameDraft = "观影暗光联动"
        appState.saveSceneFromEditor()
        try await Task.sleep(for: .milliseconds(40))
        #expect(appState.sceneSnapshot.scenes.count == 4)

        if let created = appState.sceneSnapshot.scenes.first(where: { !$0.isBuiltIn }) {
            appState.confirmDeleteScene(id: created.id)
            try await Task.sleep(for: .milliseconds(40))
            #expect(appState.sceneSnapshot.scenes.count == 3)
        }

        appState.prepareForSystemTermination()
        await automation.stop()
    }

    @Test("Thermal curve editor locks [F0Mn, F0Mx] with zero 0-RPM risk, enforces 105°C redline, and gates Helper 3-state honestly")
    @MainActor
    func thermalCurveSafetyBoundsAndHelperGating() async throws {
        let suiteName = "com.forma.tests.uiux.thermal.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // 1. Hard RPM clamp: 0.0 ratio == F0Mn (1000 RPM), NEVER 0 RPM!
        #expect(ThermalCurveDescriptor.clampedTargetRPM(forSpeedRatio: 0.0, minimumSafeRPM: 1000, maximumSafeRPM: 4900) == 1000)
        #expect(ThermalCurveDescriptor.clampedTargetRPM(forSpeedRatio: -99.0, minimumSafeRPM: 1000, maximumSafeRPM: 4900) == 1000)
        #expect(ThermalCurveDescriptor.clampedTargetRPM(forSpeedRatio: 0.0, minimumSafeRPM: 0, maximumSafeRPM: 4900) == 500)
        #expect(ThermalCurveDescriptor.clampedTargetRPM(forSpeedRatio: 1.0, minimumSafeRPM: 1000, maximumSafeRPM: 4900) == 4900)
        #expect(ThermalCurveDescriptor.clampedTargetRPM(forSpeedRatio: .nan, minimumSafeRPM: 1000, maximumSafeRPM: 4900) == 4900)

        let editor = ThermalCurveEditorState()
        #expect(editor.draftEmergencyCelsius == 105.0)
        // Dragging point #1 above point #2 automatically lifts trailing points monotonically
        editor.updatePoint(at: 1, celsius: 62.0, speedRatio: 0.85)
        #expect(editor.draftPoints[2].speedRatio >= 0.85)
        #expect(editor.draftPoints[3].speedRatio >= editor.draftPoints[2].speedRatio)

        let descriptor = editor.currentDescriptorPreview
        // At 105°C redline -> forced 100% F0Mx (4900 RPM)
        let redlineEval = descriptor.evaluateTargetRPM(forCelsius: 105.0, minimumSafeRPM: 1000, maximumSafeRPM: 4900)
        #expect(redlineEval.isEmergencyRedline == true)
        #expect(redlineEval.rpm == 4900)

        // Cooling hysteresis deadband holds previous temp when cooling < hysteresisCelsius (2.0°C)
        #expect(descriptor.evaluateCoolingHysteresisTemp(currentCelsius: 68.8, previousEffectiveCelsius: 70.0) == 70.0)
        #expect(descriptor.evaluateCoolingHysteresisTemp(currentCelsius: 67.5, previousEffectiveCelsius: 70.0) == 67.5)

        // 2. Honest Helper 3-state gating in FormaAppState
        let gatedThermal = MockGatedThermalController(status: .notInstalled)
        let appState = FormaAppState(
            thermalController: gatedThermal,
            userDefaults: defaults
        )
        try await Task.sleep(for: .milliseconds(35))
        #expect(appState.canActivateActiveFanControl == false)

        // Attempting to apply preset while .notInstalled MUST be blocked honestly without calling setMode!
        appState.applyThermalControlMode(.preset("积极散热"))
        try await Task.sleep(for: .milliseconds(25))
        #expect(await gatedThermal.setModeCalls.isEmpty)
        #expect(appState.thermalErrorMessage != nil)

        // Register Helper -> transitions to .requiresApproval (still honestly read-only until user approves!)
        appState.registerThermalPrivilegedHelper()
        try await Task.sleep(for: .milliseconds(35))
        #expect(appState.thermalSnapshot.helperStatus == .requiresApproval)
        #expect(appState.canActivateActiveFanControl == false)

        // Simulate user approving Helper -> .registeredDisconnected -> active mode switch now succeeds!
        await gatedThermal.setHelperConnected()
        appState.refreshThermalHelperStatus()
        try await Task.sleep(for: .milliseconds(35))
        #expect(appState.canActivateActiveFanControl == true)

        appState.applyThermalControlMode(.preset("积极散热"))
        try await Task.sleep(for: .milliseconds(35))
        #expect(appState.thermalSnapshot.mode == .preset("积极散热"))

        appState.prepareForSystemTermination()
    }

    @Test("QA-002 P1-1..P1-5 & P2 Regression: Rate carry/slot bounds, preview strip inversion, slider release pairing, NaN & validation")
    @MainActor
    func qa002RegressionSuite() async throws {
        let suiteName = "com.forma.tests.qa002.regression.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // 1. P1-1: NetworkRateFormatter carry promotions, >=10M integer format, extreme cap, and live macOS font slot bounds
        #expect(NetworkRateFormatter.formatMenuBarCompact(nil) == "—")
        #expect(NetworkRateFormatter.formatMenuBarCompact(.nan) == "—")
        #expect(NetworkRateFormatter.formatMenuBarCompact(.infinity) == "—")
        #expect(NetworkRateFormatter.formatMenuBarCompact(-.infinity) == "—")
        #expect(NetworkRateFormatter.formatMenuBarCompact(-0.5) == "—")
        #expect(NetworkRateFormatter.formatMenuBarCompact(0) == "0.0K/s")
        #expect(NetworkRateFormatter.formatMenuBarCompact(1_024.0) == "1.0K/s")
        #expect(NetworkRateFormatter.formatMenuBarCompact(9.94 * 1_024.0) == "9.9K/s")
        #expect(NetworkRateFormatter.formatMenuBarCompact(9.96 * 1_024.0) == "10K/s")
        #expect(NetworkRateFormatter.formatMenuBarCompact(999.0 * 1_024.0) == "999K/s")
        #expect(NetworkRateFormatter.formatMenuBarCompact(999.6 * 1_024.0) == "1.0M/s")
        #expect(NetworkRateFormatter.formatMenuBarCompact(1_023.9 * 1_024.0) == "1.0M/s")
        #expect(NetworkRateFormatter.formatMenuBarCompact(9.94 * 1_048_576.0) == "9.9M/s")
        #expect(NetworkRateFormatter.formatMenuBarCompact(9.96 * 1_048_576.0) == "10M/s")
        #expect(NetworkRateFormatter.formatMenuBarCompact(12.8 * 1_048_576.0) == "13M/s")
        #expect(NetworkRateFormatter.formatMenuBarCompact(100.0 * 1_048_576.0) == "100M/s")
        #expect(NetworkRateFormatter.formatMenuBarCompact(999.6 * 1_048_576.0) == "1.0G/s")
        #expect(NetworkRateFormatter.formatMenuBarCompact(9.96 * 1_073_741_824.0) == "10G/s")
        #expect(NetworkRateFormatter.formatMenuBarCompact(999.6 * 1_073_741_824.0) == "999G+")
        #expect(NetworkRateFormatter.formatMenuBarCompact(Double.greatestFiniteMagnitude) == "999G+")

        let widestCandidates = ["—", "0K/s", "999K/s", "9.9M/s", "888M/s", "999M/s", "9.9G/s", "999G/s", "999G+"]
        for style in MenuBarNetworkSpeedStyle.allCases {
            let slotWidth = MenuBarBrandIconRenderer.availableRateSlotWidth(for: style)
            for candidate in widestCandidates {
                let measured = MenuBarBrandIconRenderer.measuredRateTextWidth(candidate, style: style)
                #expect(measured < slotWidth, "'\(candidate)' width \(measured)pt must fit inside \(slotWidth)pt slot (\(style.rawValue))")
            }
        }

        // 2. P1-2: Simulated Console Menu Bar Preview Strip deterministic dark/light inversion (independent of NSApp appearance)
        let darkPreview = MenuBarBrandIconRenderer.renderSimulatedPreviewImage(
            iconStyle: .colorfulThumbnail,
            showNetworkSpeed: true,
            speedStyle: .compactTwoLine,
            uploadBytesPerSec: 12_800_000,
            downloadBytesPerSec: 88_000_000,
            isDarkMenuBar: true
        )
        let lightPreview = MenuBarBrandIconRenderer.renderSimulatedPreviewImage(
            iconStyle: .colorfulThumbnail,
            showNetworkSpeed: true,
            speedStyle: .compactTwoLine,
            uploadBytesPerSec: 12_800_000,
            downloadBytesPerSec: 88_000_000,
            isDarkMenuBar: false
        )
        let darkSnapLuma = bitmapRightRegionLuminance(of: darkPreview)
        let lightSnapLuma = bitmapRightRegionLuminance(of: lightPreview)
        #expect(darkSnapLuma > 0.65)
        #expect(lightSnapLuma < 0.35)

        // 3. P1-3: SliderInteractionTracker paired release across ID switch, disable, and NSApplication.didResignActiveNotification
        let isolatedNC = NotificationCenter()
        let tracker = SliderInteractionTracker(notificationCenter: isolatedNC)
        var releasedOldDeviceCount = 0
        var releasedNewDeviceCount = 0

        #expect(tracker.beginIfNeeded("master-bt", onRelease: { releasedOldDeviceCount += 1 }) == true)
        #expect(tracker.beginIfNeeded("master-hdmi", onRelease: { releasedNewDeviceCount += 1 }) == true)

        // Switching device ID releases ONLY the old ID's callback once
        #expect(tracker.endIfNeeded("master-bt") == true)
        #expect(releasedOldDeviceCount == 1)
        #expect(releasedNewDeviceCount == 0)
        #expect(tracker.endIfNeeded("master-bt") == false)

        // App losing focus (didResignActiveNotification) automatically pair-releases remaining active drag
        isolatedNC.post(name: NSApplication.didResignActiveNotification, object: nil)
        #expect(tracker.isDragging("master-hdmi") == false)
        #expect(releasedNewDeviceCount == 1)

        // Degenerate non-finite scroll metrics ignored cleanly
        let scrollState = PopoverScrollIndicatorState()
        scrollState.update(metrics: PopoverScrollMetrics(contentHeight: 800, viewportHeight: 450, offsetY: 100))
        #expect(scrollState.offsetY == 100)
        scrollState.update(metrics: PopoverScrollMetrics(contentHeight: .nan, viewportHeight: 450, offsetY: .infinity))
        #expect(scrollState.offsetY == 100)

        // 4. P1-4 & P2-3: Thermal curve NaN guards, preset auto-promote on rename/sensor change, and readable displayTitle
        let curveEditor = ThermalCurveEditorState()
        let initialPreset = curveEditor.builtInPresets[1] // 积极散热 ("preset.active_cooling")
        curveEditor.loadDescriptor(initialPreset)
        #expect(curveEditor.isViewingBuiltInPreset == true)

        let baselineFirstTemp = curveEditor.draftPoints[0].celsius
        curveEditor.updatePoint(at: 0, celsius: .nan, speedRatio: 0.5)
        curveEditor.updatePoint(at: 0, celsius: 50.0, speedRatio: .infinity)
        curveEditor.setHysteresis(.nan)
        curveEditor.setEmergencyRedline(.infinity)
        #expect(curveEditor.draftPoints[0].celsius == baselineFirstTemp)
        #expect(curveEditor.isViewingBuiltInPreset == true) // NaN rejected before promoting!

        // Modifying sensor category while viewing preset promotes cleanly to custom copy
        curveEditor.setDraftSensorCategory(.gpu)
        #expect(curveEditor.isViewingBuiltInPreset == false)
        #expect(curveEditor.draftID.hasPrefix("custom."))

        let disp = MockSceneDisplayController()
        let aud = MockSceneAudioController()
        let appState = FormaAppState(
            displayController: disp,
            audioController: aud,
            userDefaults: defaults
        )
        appState.refreshCapabilities()
        try await Task.sleep(for: .milliseconds(30))

        // NaN inputs into FormaAppState slider entry points are safely ignored
        appState.setDisplayBrightness(.nan, for: 101)
        appState.setDisplayVolume(.infinity, for: 101)
        appState.setAudioDeviceVolume(.nan, deviceUID: "bt-onyx", direction: .output)
        appState.setAppChannelGain(.nan, pid: 999)
        appState.setSubZeroMinimumVisibility(.nan)
        #expect(appState.hotkeyConfiguration.subZeroMinimumVisibility.isFinite)

        // Readable mode title never leaks raw "preset.*" or "custom.*" IDs
        let customDesc = ThermalCurveDescriptor(
            id: "custom.a1b2c3d4",
            name: "剪辑满载静音",
            points: [ThermalCurvePointItem(celsius: 45, speedRatio: 0.2), ThermalCurvePointItem(celsius: 85, speedRatio: 1.0)]
        )
        appState.thermalCurveEditor.customCurves = [customDesc]
        #expect(appState.displayTitle(for: .preset("preset.active_cooling")) == "预设：积极散热")
        #expect(appState.displayTitle(for: .customCurve("custom.a1b2c3d4")) == "自定义曲线：剪辑满载静音")

        // 5. P1-5 & P2-1: SceneEditorState strict validation & audio transport filter auto-reset
        let sceneEd = SceneEditorState()
        sceneEd.startCreatingNew()

        // Negative / NaN / Inf cooldown rejected
        for badCooldown in [-5.0, Double.nan, Double.infinity] {
            sceneEd.cooldownSecondsDraft = badCooldown
            #expect(throws: FormaError.self) {
                _ = try sceneEd.buildValidatedScene()
            }
        }
        sceneEd.cooldownSecondsDraft = 15.0

        // Out-of-bounds hour/minute & nominal thermal threshold rejected in appendConstructedTrigger
        sceneEd.selectedTriggerKind = .scheduledTime
        sceneEd.triggerHour = 25
        sceneEd.appendConstructedTrigger()
        #expect(sceneEd.validationError != nil)

        sceneEd.triggerHour = 22
        sceneEd.triggerMinute = 60
        sceneEd.appendConstructedTrigger()
        #expect(sceneEd.validationError != nil)

        sceneEd.selectedTriggerKind = .thermalPressure
        sceneEd.triggerThermalThreshold = .nominal
        sceneEd.appendConstructedTrigger()
        #expect(sceneEd.validationError != nil)

        // Empty weekday set in triggersDraft caught by secondary validation in buildValidatedScene()
        sceneEd.triggersDraft = [.scheduledTime(hour: 9, minute: 0, weekdays: [])]
        #expect(throws: FormaError.self) {
            _ = try sceneEd.buildValidatedScene()
        }
        sceneEd.triggersDraft = [.manual]

        // Out-of-range / NaN brightness & volume rejected in appendConstructedAction & buildValidatedScene()
        sceneEd.selectedActionKind = .externalBrightness
        sceneEd.actionBrightnessRatio = .nan
        sceneEd.appendConstructedAction()
        #expect(sceneEd.validationError != nil)

        sceneEd.actionBrightnessRatio = 1.4
        sceneEd.appendConstructedAction()
        #expect(sceneEd.validationError != nil)

        sceneEd.actionsDraft = [.setMasterVolume(.nan)]
        #expect(throws: FormaError.self) {
            _ = try sceneEd.buildValidatedScene()
        }

        // P2-1: Appending .switchAudioOutput resets actionAudioTransportFilter so next manual entry doesn't inherit stale transport
        sceneEd.actionsDraft = []
        sceneEd.selectedActionKind = .switchAudioOutput
        sceneEd.actionAudioNameKeyword = "Studio BT Speaker"
        sceneEd.actionAudioTransportFilter = .bluetooth
        sceneEd.appendConstructedAction()
        #expect(sceneEd.actionAudioTransportFilter == nil)

        sceneEd.actionAudioNameKeyword = "External 4K Display"
        sceneEd.appendConstructedAction()
        #expect(sceneEd.actionsDraft.count == 2)
        #expect(sceneEd.actionsDraft[0] == .switchAudioOutput(nameContains: "Studio BT Speaker", transport: .bluetooth))
        #expect(sceneEd.actionsDraft[1] == .switchAudioOutput(nameContains: "External 4K Display", transport: nil))

        let validBuilt = try sceneEd.buildValidatedScene()
        #expect(validBuilt.actions.count == 2)

        appState.prepareForSystemTermination()
    }

    @Test("Fixed RPM controls, 3-tier smoothing profile, core average aggregation, guided builder & quick popover toggle persist cleanly")
    @MainActor
    func fixedRPMGuidedCurveSmoothingAndPopoverQuickToggle() async throws {
        let suiteName = "com.forma.tests.uiux.thermal.v2.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // 1. Fixed RPM 5 quick presets strictly stay within [F0Mn, F0Mx]
        let presets = FixedRPMPresetSlot.presets(minimumSafeRPM: 1000, maximumSafeRPM: 4900)
        #expect(presets.count == 5)
        #expect(presets.first?.rpm == 1000)
        #expect(presets.last?.rpm == 4900)
        for idx in 1..<presets.count {
            #expect(presets[idx].rpm > presets[idx - 1].rpm)
        }

        let gatedThermal = MockGatedThermalController(status: .connected)
        let appState = FormaAppState(
            thermalController: gatedThermal,
            userDefaults: defaults
        )
        appState.refreshThermalHelperStatus()
        try await Task.sleep(for: .milliseconds(60))

        // 2. Defaults: Core Average + Balanced smoothing + Quick Fan Popover Toggle ON
        #expect(appState.thermalTemperatureAggregation == .average)
        #expect(appState.thermalSmoothingProfile == .balanced)
        #expect(appState.showsQuickFanControlsInPopover == true)

        // 3. Apply Fixed RPM (clamped + snapped to 50 RPM)
        appState.applyFixedFanRPM(2410)
        try await Task.sleep(for: .milliseconds(60))
        #expect(appState.fixedFanTargetRPM == 2400)
        #expect(appState.thermalSnapshot.mode == .fixedRPM(2400))
        #expect(appState.displayTitle(for: .fixedRPM(2400)) == "固定转速：2400 RPM")
        #expect(appState.thermalCurveEditor.selectedPanelTab == .fixedRPM)

        // 4. Switch smoothing, aggregation, and optional quick popover toggle -> verify persistence across reload
        appState.setThermalSmoothingProfile(.gentle)
        appState.setThermalTemperatureAggregation(.peak)
        appState.showsQuickFanControlsInPopover = false
        try await Task.sleep(for: .milliseconds(40))

        let reloaded = FormaAppState(thermalController: gatedThermal, userDefaults: defaults)
        #expect(reloaded.thermalSmoothingProfile == .gentle)
        #expect(reloaded.thermalTemperatureAggregation == .peak)
        #expect(reloaded.fixedFanTargetRPM == 2400)
        #expect(reloaded.showsQuickFanControlsInPopover == false)

        // 5. Guided range builder updates monotonic 4-point draft cleanly
        let ed = appState.thermalCurveEditor
        ed.setGuidedRange(startCelsius: 54.0, fullSpeedCelsius: 86.0, baseSpeedRatio: 0.15)
        #expect(ed.draftPoints.count == 4)
        #expect(ed.draftPoints.first?.celsius == 54.0)
        #expect(ed.draftPoints.last?.celsius == 86.0)
        #expect(ed.draftPoints.last?.speedRatio == 1.0)

        reloaded.prepareForSystemTermination()
        appState.prepareForSystemTermination()
    }

    // MARK: - Pixel Inspection Helper

    @MainActor
    private func averageTextRegionLuminance(of image: NSImage, appearance: NSAppearance) -> Double {
        let widthPx = Int(image.size.width * 2)
        let heightPx = Int(image.size.height * 2)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: widthPx,
            pixelsHigh: heightPx,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return 0.5
        }
        rep.size = image.size

        appearance.performAsCurrentDrawingAppearance {
            NSGraphicsContext.saveGraphicsState()
            if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
                NSGraphicsContext.current = ctx
                image.draw(in: NSRect(origin: .zero, size: image.size))
                ctx.flushGraphics()
            }
            NSGraphicsContext.restoreGraphicsState()
        }

        // Inspect only the right-side network rate region (x > 20pt => pixelX >= 42) with non-zero alpha
        var weightedSum = 0.0
        var alphaTotal = 0.0
        for py in 0..<heightPx {
            for px in 42..<widthPx {
                guard let color = rep.colorAt(x: px, y: py) else { continue }
                let alpha = Double(color.alphaComponent)
                guard alpha > 0.15 else { continue }
                let luma = 0.2126 * Double(color.redComponent)
                    + 0.7152 * Double(color.greenComponent)
                    + 0.0722 * Double(color.blueComponent)
                weightedSum += luma * alpha
                alphaTotal += alpha
            }
        }
        guard alphaTotal > 0 else { return 0.5 }
        return weightedSum / alphaTotal
    }

    @MainActor
    private func bitmapRightRegionLuminance(of snapshotImage: NSImage) -> Double {
        guard let rep = snapshotImage.representations.compactMap({ $0 as? NSBitmapImageRep }).first else {
            return 0.5
        }
        let widthPx = rep.pixelsWide
        let heightPx = rep.pixelsHigh
        var weightedSum = 0.0
        var alphaTotal = 0.0
        for py in 0..<heightPx {
            for px in 42..<widthPx {
                guard let color = rep.colorAt(x: px, y: py)?.usingColorSpace(.deviceRGB) else { continue }
                let alpha = Double(color.alphaComponent)
                guard alpha > 0.15 else { continue }
                let luma = 0.2126 * Double(color.redComponent)
                    + 0.7152 * Double(color.greenComponent)
                    + 0.0722 * Double(color.blueComponent)
                weightedSum += luma * alpha
                alphaTotal += alpha
            }
        }
        guard alphaTotal > 0 else { return 0.5 }
        return weightedSum / alphaTotal
    }

    @Test("AppKit FormaScrollViewScrollerHider suppresses legacy mouse-mode vertical/horizontal scrollers")
    @MainActor
    func scrollerHiderSuppressesLegacyMouseScrollers() {
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 320, height: 480))
        scrollView.scrollerStyle = .legacy
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true

        let docView = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 1200))
        let hider = FormaScrollViewScrollerHider.ScrollerHidingAnchorView(frame: .zero)
        docView.addSubview(hider)
        scrollView.documentView = docView

        hider.enforceHiddenScrollers()

        #expect(scrollView.hasVerticalScroller == false)
        #expect(scrollView.hasHorizontalScroller == false)
        #expect(scrollView.scrollerStyle == .overlay)
        #expect(hider.hitTest(NSPoint(x: 0, y: 0)) == nil)
    }

    @Test("FormaAppState native login item toggle tracks register, unregister, approval, and errors")
    @MainActor
    func loginItemToggleStateMachine() {
        let suiteName = "com.forma.tests.loginitem.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        final class MockLoginItemController: LoginItemControlling, @unchecked Sendable {
            var status: LoginItemStatus = .notRegistered
            var inApplications = true
            var shouldThrow = false
            var openSettingsCount = 0

            func currentStatus() -> LoginItemStatus { status }
            func setEnabled(_ enabled: Bool) throws -> LoginItemStatus {
                if shouldThrow {
                    throw FormaError.capabilityUnsupported("模拟注册受限")
                }
                status = enabled ? .enabled : .notRegistered
                return status
            }
            func openSystemSettingsLoginItems() {
                openSettingsCount += 1
            }
            func isRunningFromApplicationsFolder() -> Bool { inApplications }
        }

        let mock = MockLoginItemController()
        let appState = FormaAppState(
            loginItemController: mock,
            userDefaults: defaults
        )

        #expect(appState.loginItemStatus == .notRegistered)
        #expect(appState.isLoginItemEnabled == false)
        #expect(appState.isRunningFromApplications == true)

        appState.setLoginItemEnabled(true)
        #expect(appState.loginItemStatus == .enabled)
        #expect(appState.isLoginItemEnabled == true)
        #expect(appState.loginItemErrorMessage == nil)

        appState.setLoginItemEnabled(false)
        #expect(appState.loginItemStatus == .notRegistered)
        #expect(appState.isLoginItemEnabled == false)

        mock.shouldThrow = true
        appState.setLoginItemEnabled(true)
        #expect(appState.loginItemErrorMessage != nil)
        #expect(appState.isLoginItemEnabled == false)

        mock.shouldThrow = false
        mock.status = .requiresApproval
        appState.refreshLoginItemStatus()
        #expect(appState.loginItemStatus == .requiresApproval)
        appState.openSystemLoginItemsSettings()
        #expect(mock.openSettingsCount == 1)
    }

    @Test("UIUX-007B: defaultEnabledCards excludes .scenes, one-time migration hides legacy .scenes once, and re-enabling persists permanently with zero polling when hidden")
    @MainActor
    func defaultEnabledCardsAndOneTimeScenesMigration() async throws {
        // 1. Fresh install excludes .scenes by default and keeps .automation at .idle when popover opens
        let freshSuite = "com.forma.tests.uiux007b.fresh.\(UUID().uuidString)"
        let freshDefaults = UserDefaults(suiteName: freshSuite)!
        defer { freshDefaults.removePersistentDomain(forName: freshSuite) }

        #expect(PopoverCardID.defaultEnabledCards.contains(.scenes) == false)
        #expect(PopoverCardID.defaultEnabledCards == [.display, .audio, .thermal, .system])

        let autoSpy = ModeRecordingSpyModule(id: .automation)
        let freshState = FormaAppState(registeredModules: [autoSpy], userDefaults: freshDefaults)
        #expect(freshState.isPopoverCardEnabled(.scenes) == false)
        #expect(freshState.visiblePopoverCards.contains(.scenes) == false)

        freshState.setPopoverOpen(true)
        try await Task.sleep(for: .milliseconds(35))
        #expect(freshState.effectiveSamplingMode(for: .automation) == .idle)
        #expect(await autoSpy.recordedModes.last == .idle)
        freshState.setPopoverOpen(false)
        freshState.prepareForSystemTermination()

        // 2. Legacy upgrade: previously saved enabledCards including .scenes (without migrationVersion)
        let legacySuite = "com.forma.tests.uiux007b.legacy.\(UUID().uuidString)"
        let legacyDefaults = UserDefaults(suiteName: legacySuite)!
        defer { legacyDefaults.removePersistentDomain(forName: legacySuite) }

        legacyDefaults.set(
            ["display", "audio", "scenes", "thermal", "system"],
            forKey: "forma.menuBar.enabledCards"
        )

        let migratedState = FormaAppState(userDefaults: legacyDefaults)
        #expect(migratedState.isPopoverCardEnabled(.scenes) == false)
        #expect(migratedState.isPopoverCardEnabled(.display) == true)

        // 3. User re-enables .scenes in Settings -> subsequent reload MUST NOT overwrite it!
        migratedState.setPopoverCardEnabled(true, for: .scenes)
        #expect(migratedState.isPopoverCardEnabled(.scenes) == true)
        migratedState.prepareForSystemTermination()

        let reloadedState = FormaAppState(userDefaults: legacyDefaults)
        #expect(reloadedState.isPopoverCardEnabled(.scenes) == true)

        // 4. Resetting cards returns to defaultEnabledCards (without .scenes)
        reloadedState.resetPopoverCardsConfiguration()
        #expect(reloadedState.isPopoverCardEnabled(.scenes) == false)
        #expect(reloadedState.enabledPopoverCards == PopoverCardID.defaultEnabledCards)
        reloadedState.prepareForSystemTermination()
    }

    @Test("UIUX-007B: FormaPopoverVisualStyle and top switcher visibility persist cleanly across launches")
    @MainActor
    func popoverVisualStylePersistence() {
        let suiteName = "com.forma.tests.uiux007b.visual.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let state1 = FormaAppState(userDefaults: defaults)
        #expect(state1.popoverVisualStyle == .translucentTint)
        #expect(state1.showVisualStyleSwitcherInPopover == false)

        state1.popoverVisualStyle = .softTintedGlass
        state1.showVisualStyleSwitcherInPopover = true
        state1.prepareForSystemTermination()

        let state2 = FormaAppState(userDefaults: defaults)
        #expect(state2.popoverVisualStyle == .softTintedGlass)
        #expect(state2.showVisualStyleSwitcherInPopover == true)

        state2.popoverVisualStyle = .seamlessControlCenter
        state2.showVisualStyleSwitcherInPopover = false
        state2.prepareForSystemTermination()

        let state3 = FormaAppState(userDefaults: defaults)
        #expect(state3.popoverVisualStyle == .seamlessControlCenter)
        #expect(state3.showVisualStyleSwitcherInPopover == false)
        state3.prepareForSystemTermination()
    }

    @Test("UIUX-007B: Audio output device list defaults to compact collapsed state and toggles cleanly")
    @MainActor
    func audioOutputListCollapseState() {
        let suiteName = "com.forma.tests.uiux007b.audiolist.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let appState = FormaAppState(userDefaults: defaults)
        #expect(appState.isAudioOutputListExpanded == false)

        appState.isAudioOutputListExpanded.toggle()
        #expect(appState.isAudioOutputListExpanded == true)

        appState.isAudioOutputListExpanded = false
        #expect(appState.isAudioOutputListExpanded == false)
        appState.prepareForSystemTermination()
    }

    @Test("UIUX-007B: Window activation refreshCapabilities enforces 3-second cooldown throttle")
    @MainActor
    func appActivationRefreshCooldownThrottle() {
        let suiteName = "com.forma.tests.uiux007b.throttle.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let appState = FormaAppState(
            userDefaults: defaults,
            activationRefreshCooldown: 3.0
        )

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        // First activation always triggers refresh
        #expect(appState.handleAppDidBecomeActive(now: t0) == true)
        // Within 3.0s -> throttled
        #expect(appState.handleAppDidBecomeActive(now: t0.addingTimeInterval(0.5)) == false)
        #expect(appState.handleAppDidBecomeActive(now: t0.addingTimeInterval(2.99)) == false)
        // At >= 3.0s -> allowed again
        #expect(appState.handleAppDidBecomeActive(now: t0.addingTimeInterval(3.0)) == true)
        // Immediately after second trigger -> throttled again
        #expect(appState.handleAppDidBecomeActive(now: t0.addingTimeInterval(4.5)) == false)

        appState.prepareForSystemTermination()
    }

    @Test("UIUX-007B: Thermal popover fallback banner displays on unexpected manual->auto fallback, ignores user-initiated auto, and dismisses cleanly")
    @MainActor
    func thermalFallbackBannerDisplayAndDismissal() {
        let suiteName = "com.forma.tests.uiux007b.thermalbanner.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let appState = FormaAppState(userDefaults: defaults)
        #expect(appState.activeThermalPopoverBannerMessage == nil)

        let manualSnap = ThermalSnapshot(
            sensors: [],
            fans: [],
            mode: .fixedRPM(2400),
            helperStatus: .connected,
            thermalPressure: .nominal,
            smcConnected: true
        )
        let autoSnap = ThermalSnapshot(
            sensors: [],
            fans: [],
            mode: .systemAuto,
            helperStatus: .connected,
            thermalPressure: .nominal,
            smcConnected: true
        )

        // 1. Entering manual mode shows no fallback banner
        appState.applyIncomingThermalSnapshot(manualSnap)
        #expect(appState.activeThermalPopoverBannerMessage == nil)

        // 2. Unexpected (non-user-initiated) manual -> .systemAuto triggers fallback notice
        appState.applyIncomingThermalSnapshot(autoSnap, userInitiated: false)
        #expect(appState.thermalAutoFallbackNotice != nil)
        #expect(appState.activeThermalPopoverBannerMessage?.contains("已自动回退至系统原生温控") == true)

        // 3. One-click dismiss clears banner back to nil (0 height)
        appState.dismissThermalPopoverBanner()
        #expect(appState.thermalAutoFallbackNotice == nil)
        #expect(appState.activeThermalPopoverBannerMessage == nil)

        // 4. User-initiated manual -> .systemAuto must NOT trigger a false fallback warning
        appState.applyIncomingThermalSnapshot(manualSnap)
        appState.applyIncomingThermalSnapshot(autoSnap, userInitiated: true)
        #expect(appState.thermalAutoFallbackNotice == nil)
        #expect(appState.activeThermalPopoverBannerMessage == nil)

        // 5. Backend lastAutoFallbackNotice surfaces exact reason and stays dismissed on repeated snapshots
        let backendNotice = "特权助手连接中断，已安全切回系统自动温控"
        let backendFallbackSnap = ThermalSnapshot(
            sensors: [],
            fans: [],
            mode: .systemAuto,
            helperStatus: .connected,
            thermalPressure: .nominal,
            smcConnected: true,
            lastAutoFallbackNotice: backendNotice
        )
        appState.applyIncomingThermalSnapshot(backendFallbackSnap)
        #expect(appState.activeThermalPopoverBannerMessage == backendNotice)

        appState.dismissThermalPopoverBanner()
        #expect(appState.activeThermalPopoverBannerMessage == nil)

        // Repeating the same snapshot notice must not re-open the dismissed banner
        appState.applyIncomingThermalSnapshot(backendFallbackSnap)
        #expect(appState.activeThermalPopoverBannerMessage == nil)

        // Returning to manual mode clears notice cleanly
        appState.applyIncomingThermalSnapshot(manualSnap)
        #expect(appState.activeThermalPopoverBannerMessage == nil)

        appState.prepareForSystemTermination()
    }

    @Test("UIUX-009: MenuBarLayoutConsoleView stays within detail pane width and MainConsoleView settles without layout loop")
    @MainActor
    func consoleViewsStayWithinViewportWidthAndSettleLayout() async {
        let suiteName = "com.forma.tests.uiux009.consolelayout.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var probeSource = CapabilityProbeDataSource.live
        probeSource.readMachineModel = { "DesktopMac1,1" }
        probeSource.readChipName = { "Apple M4" }
        probeSource.readMacOSVersion = { "27.2.1" }
        probeSource.readCoreTopology = { .init(performanceCoreCount: 4, efficiencyCoreCount: 6) }
        probeSource.readMemoryBytes = { 25_769_803_776 }
        probeSource.readHasBattery = { false }
        probeSource.readFanCount = { 1 }
        probeSource.readDisplays = { [] }
        probeSource.readAudioSummary = { .init(inputCount: 0, outputCount: 2) }
        probeSource.readSMCEndpointDetected = { true }
        probeSource.readDDCServiceProxyDetected = { true }
        probeSource.readAccessibilityGranted = { true }
        probeSource.readHelperStatus = { .connected }
        let probe = SystemCapabilityProbe(dataSource: probeSource)
        let appState = FormaAppState(probe: probe, userDefaults: defaults)
        appState.refreshCapabilities()
        try? await Task.sleep(for: .milliseconds(80))

        // Exercise widest layout combinations on MenuBarLayoutConsoleView
        appState.applyMenuBarMetricsPreset(.proDeveloper)
        appState.isMenuBarLabOptionsExpanded = true
        let menuBarHosting = NSHostingView(
            rootView: MenuBarLayoutConsoleView(appState: appState)
                .frame(width: 610, alignment: .topLeading)
        )
        menuBarHosting.frame = NSRect(x: 0, y: 0, width: 610, height: 900)
        menuBarHosting.layoutSubtreeIfNeeded()
        #expect(menuBarHosting.fittingSize.width <= 610.5)

        // Verify MainConsoleView settles cleanly over .overview and .menuBarAndLayout
        appState.selectedConsoleSection = .overview
        let consoleHosting = NSHostingView(rootView: MainConsoleView(appState: appState))
        consoleHosting.frame = NSRect(x: 0, y: 0, width: 860, height: 640)
        consoleHosting.layoutSubtreeIfNeeded()
        #expect(consoleHosting.needsLayout == false)

        appState.selectedConsoleSection = .menuBarAndLayout
        consoleHosting.layoutSubtreeIfNeeded()
        #expect(consoleHosting.needsLayout == false)

        appState.prepareForSystemTermination()
    }
}
