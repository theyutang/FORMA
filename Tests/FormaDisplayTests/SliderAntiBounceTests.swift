import FormaCore
import FormaUI
import Foundation
import Testing

private actor DelayedMockDisplayController: DisplayControlling {
    private let display: DisplayCapability
    private var currentSnapshot: DisplayControlSnapshot
    private var continuation: AsyncStream<DisplayControlSnapshot>.Continuation?
    private(set) var receivedBrightnessSequence: [Double] = []

    init(display: DisplayCapability, initialBrightness: Double = 0.80) {
        self.display = display
        self.currentSnapshot = DisplayControlSnapshot(
            displayID: display.id,
            controlMode: .hardwareDDC,
            brightness: initialBrightness,
            volume: 0.50,
            updateSource: .hardwareProbe
        )
    }

    func listDisplays() async -> [DisplayCapability] {
        [display]
    }

    func readState(for displayID: UInt32) async throws -> DisplayControlSnapshot {
        currentSnapshot
    }

    func setBrightness(_ value: Double, for displayID: UInt32) async throws {
        receivedBrightnessSequence.append(value)
        try? await Task.sleep(for: .milliseconds(25))
        currentSnapshot = DisplayControlSnapshot(
            displayID: displayID,
            controlMode: .hardwareDDC,
            brightness: value,
            volume: currentSnapshot.volume,
            updateSource: .userSlider
        )
        continuation?.yield(currentSnapshot)
    }

    func setContrast(_ value: Double, for displayID: UInt32) async throws {}
    func setVolume(_ value: Double, for displayID: UInt32) async throws {}
    func setInputSource(_ inputCode: UInt16, for displayID: UInt32) async throws {}

    func stateUpdates() async -> AsyncStream<DisplayControlSnapshot> {
        AsyncStream { cont in
            self.continuation = cont
        }
    }

    func emitSnapshot(brightness: Double, source: DisplayUpdateSource) {
        let next = DisplayControlSnapshot(
            displayID: display.id,
            controlMode: .hardwareDDC,
            brightness: brightness,
            volume: currentSnapshot.volume,
            updateSource: source
        )
        currentSnapshot = next
        continuation?.yield(next)
    }
}

@Suite("UI Slider Sequential Coalescing & Source-Aware Stale Echo Shield")
struct SliderAntiBounceTests {
    @Test("SliderSendCoordinator coalesces rapid back-and-forth drags in strict order with exact final value")
    @MainActor
    func sequentialLatestValueCoalescing() async throws {
        var sentValues: [Double] = []
        let key = SliderSlotKey(displayID: 1, field: .brightness)

        let coordinator = SliderSendCoordinator(settleDuration: .milliseconds(50)) { _, val in
            sentValues.append(val)
            try? await Task.sleep(for: .milliseconds(15))
        }

        coordinator.setEditing(true, for: key)
        let burst: [Double] = [0.92, 0.70, 0.30, 0.12, 0.85, 0.45, 0.22, 0.68]
        for (idx, v) in burst.enumerated() {
            coordinator.submit(v, for: key)
            if idx == 0 {
                await Task.yield()
            }
        }
        coordinator.setEditing(false, for: key)

        #expect(coordinator.isShielded(key) == true)

        try await Task.sleep(for: .milliseconds(220))

        #expect(sentValues.count == 2)
        #expect(sentValues.first == 0.92)
        #expect(abs((sentValues.last ?? 0) - 0.68) < 0.0001)
        #expect(coordinator.isShielded(key) == false)
    }

    @Test("Blocks stale .userSlider echoes during drag and 350ms cooldown, while allowing immediate .hotkey updates post-release")
    @MainActor
    func blocksStaleUserSliderEchoesButAcceptsImmediateHotkeyAfterRelease() async throws {
        let qsn = DisplayCapability(
            id: 1,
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
        let mockController = DelayedMockDisplayController(display: qsn, initialBrightness: 0.80)
        let fastDataSource = CapabilityProbeDataSource(
            readMachineModel: { "DesktopMac1,1" },
            readChipName: { "Apple M4" },
            readMacOSVersion: { "macOS 27.2.1" },
            readCoreTopology: { .init(performanceCoreCount: 4, efficiencyCoreCount: 6) },
            readMemoryBytes: { 25_769_803_776 },
            readHasBattery: { false },
            readFanCount: { 1 },
            readSMCEndpointDetected: { true },
            readDDCServiceProxyDetected: { true },
            readAudioSummary: { .init(inputCount: 0, outputCount: 3) },
            readDisplays: { [qsn] },
            readHelperStatus: { .notInstalled },
            readAccessibilityGranted: { false }
        )

        let appState = FormaAppState(
            probe: SystemCapabilityProbe(dataSource: fastDataSource),
            eventBus: FormaEventBus(),
            registeredModules: [],
            displayController: mockController,
            sliderSettleDuration: .milliseconds(350)
        )

        appState.refreshCapabilities()
        try await Task.sleep(for: .milliseconds(30))
        #expect(appState.snapshot(for: 1)?.brightness == 0.80)

        // 1. Rapid drag ending at 0.33: stale .userSlider echo (0.95) MUST be blocked
        appState.setSliderEditing(true, field: .brightness, for: 1)
        appState.setDisplayBrightness(0.95, for: 1)
        appState.setDisplayBrightness(0.15, for: 1)
        appState.setDisplayBrightness(0.33, for: 1)

        await mockController.emitSnapshot(brightness: 0.95, source: .userSlider)
        try await Task.sleep(for: .milliseconds(15))
        #expect(abs((appState.snapshot(for: 1)?.brightness ?? 0) - 0.33) < 0.0001)

        // 2. Release finger (inside 350ms settle cooldown): stale .userSlider echo (0.60) is STILL blocked!
        appState.setSliderEditing(false, field: .brightness, for: 1)
        try await Task.sleep(for: .milliseconds(60)) // Let sequential drain finish
        await mockController.emitSnapshot(brightness: 0.60, source: .userSlider)
        try await Task.sleep(for: .milliseconds(15))
        #expect(abs((appState.snapshot(for: 1)?.brightness ?? 0) - 0.33) < 0.0001)

        // 3. Still well inside 350ms settle window (< 100ms elapsed!), press physical Brightness hotkey (0.50):
        //    Because source == .hotkey, UI MUST update immediately without waiting 350ms!
        await mockController.emitSnapshot(brightness: 0.50, source: .hotkey)
        try await Task.sleep(for: .milliseconds(15))
        #expect(abs((appState.snapshot(for: 1)?.brightness ?? 0) - 0.50) < 0.0001)
    }

    @Test("SliderSendCoordinator paces Bluetooth AVRCP writes, dedupes identical 7-bit steps, and delivers exact final release value")
    @MainActor
    func bluetoothAVRCPPacingAndQuantization() async throws {
        var sentValues: [Double] = []
        var sendTimestamps: [ContinuousClock.Instant] = []
        let btKey = SliderSlotKey.audioDevice(uid: "AA-BB-CC-DD-EE-01:output", direction: .output)

        let coordinator = SliderSendCoordinator(
            settleDuration: .milliseconds(80),
            minIntervalProvider: { key in
                key == btKey ? .milliseconds(60) : .zero
            },
            dedupeQuantumProvider: { key in
                key == btKey ? (1.0 / 127.0) : 0.0
            }
        ) { _, val in
            sentValues.append(val)
            sendTimestamps.append(.now)
        }

        // 1. Rapid burst starting with several micro-drags in the same 7-bit AVRCP bucket, ending at 1.0
        coordinator.setEditing(true, for: btKey)
        let sameStepNoise: [Double] = [0.200, 0.201, 0.202, 0.203]
        for (idx, val) in sameStepNoise.enumerated() {
            coordinator.submit(val, for: btKey)
            if idx == 0 {
                await Task.yield()
            }
        }
        try await Task.sleep(for: .milliseconds(80))
        // All 4 floats quantize to 25/127 or 26/127 — must NEVER fire 4 redundant AVRCP packets!
        #expect(sentValues.count <= 2)

        // Rapid sweep up to 1.0 + release
        for step in stride(from: 0.30, through: 1.0, by: 0.05) {
            coordinator.submit(step, for: btKey)
        }
        coordinator.setEditing(false, for: btKey)
        coordinator.submit(1.0, for: btKey)

        try await Task.sleep(for: .milliseconds(180))

        // Final release value 1.0 MUST be delivered, and consecutive writes must respect pacing window
        #expect(abs((sentValues.last ?? 0.0) - 1.0) < 0.0001)
        #expect(sentValues.count <= 4)
        for i in 1..<sendTimestamps.count {
            let gap = sendTimestamps[i - 1].duration(to: sendTimestamps[i])
            #expect(gap >= .milliseconds(50))
        }

        // 2. Starting a brand-new click at the same value (1.0) MUST still send immediately (dedupe resets between drags)
        let countBeforeReclick = sentValues.count
        coordinator.setEditing(true, for: btKey)
        coordinator.submit(1.0, for: btKey)
        coordinator.setEditing(false, for: btKey)
        try await Task.sleep(for: .milliseconds(100))
        #expect(sentValues.count == countBeforeReclick + 1)
    }
}
