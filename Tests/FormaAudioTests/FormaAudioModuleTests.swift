import AppKit
import CoreAudio
@testable import FormaAudio
import FormaCore
import FormaUI
import Foundation
import os
import Testing

// MARK: - Deterministic Audio & Display Test Doubles

private final class MockAudioHardwareBackend: AudioHardwareBackend, @unchecked Sendable {
    private struct State {
        var devices: [RawAudioDeviceRecord]
        var processes: [RawAudioProcessRecord]
        var handler: (@Sendable (AudioBackendEvent) -> Void)?
        var isListening = false
        var setDefaultOutputHistory: [UInt32] = []
        var setDefaultInputHistory: [UInt32] = []
        var setVolumeHistory: [(deviceID: UInt32, direction: AudioDeviceDirection, volume: Double)] = []
        var setMuteHistory: [(deviceID: UInt32, direction: AudioDeviceDirection, muted: Bool)] = []
        var stopListeningCount = 0
    }

    private let lock: OSAllocatedUnfairLock<State>

    init(
        devices: [RawAudioDeviceRecord],
        processes: [RawAudioProcessRecord] = []
    ) {
        self.lock = OSAllocatedUnfairLock(initialState: State(devices: devices, processes: processes))
    }

    var setDefaultOutputHistory: [UInt32] {
        lock.withLock { $0.setDefaultOutputHistory }
    }

    var setDefaultInputHistory: [UInt32] {
        lock.withLock { $0.setDefaultInputHistory }
    }

    var setVolumeHistory: [(deviceID: UInt32, direction: AudioDeviceDirection, volume: Double)] {
        lock.withLock { $0.setVolumeHistory }
    }

    var setMuteHistory: [(deviceID: UInt32, direction: AudioDeviceDirection, muted: Bool)] {
        lock.withLock { $0.setMuteHistory }
    }

    var isListening: Bool {
        lock.withLock { $0.isListening }
    }

    var stopListeningCount: Int {
        lock.withLock { $0.stopListeningCount }
    }

    func updateProcesses(_ next: [RawAudioProcessRecord]) {
        let cb = lock.withLock { state -> (@Sendable (AudioBackendEvent) -> Void)? in
            state.processes = next
            return state.isListening ? state.handler : nil
        }
        cb?(.processesChanged)
    }

    func simulateExternalOutputVolumeChange(deviceID: UInt32, newVolume: Double) {
        let cb = lock.withLock { state -> (@Sendable (AudioBackendEvent) -> Void)? in
            state.devices = state.devices.map { dev in
                guard dev.id == deviceID else { return dev }
                return RawAudioDeviceRecord(
                    id: dev.id,
                    uid: dev.uid,
                    name: dev.name,
                    rawTransportType: dev.rawTransportType,
                    transport: dev.transport,
                    hasOutputStreams: dev.hasOutputStreams,
                    hasInputStreams: dev.hasInputStreams,
                    sampleRateHz: dev.sampleRateHz,
                    outputVolume: newVolume,
                    hasNativeOutputVolume: dev.hasNativeOutputVolume,
                    outputMuted: dev.outputMuted,
                    canMuteOutput: dev.canMuteOutput,
                    inputVolume: dev.inputVolume,
                    hasNativeInputVolume: dev.hasNativeInputVolume,
                    inputMuted: dev.inputMuted,
                    canMuteInput: dev.canMuteInput,
                    isDefaultOutput: dev.isDefaultOutput,
                    isDefaultInput: dev.isDefaultInput
                )
            }
            return state.isListening ? state.handler : nil
        }
        cb?(.devicePropertyChanged(deviceID: deviceID))
    }

    func readDevices() -> [RawAudioDeviceRecord] {
        lock.withLock { $0.devices }
    }

    func readAudioProcesses() -> [RawAudioProcessRecord] {
        lock.withLock { $0.processes }
    }

    func setDefaultDevice(deviceID: UInt32, direction: AudioDeviceDirection) throws {
        lock.withLock { state in
            switch direction {
            case .output:
                state.setDefaultOutputHistory.append(deviceID)
                state.devices = state.devices.map { dev in
                    RawAudioDeviceRecord(
                        id: dev.id,
                        uid: dev.uid,
                        name: dev.name,
                        rawTransportType: dev.rawTransportType,
                        transport: dev.transport,
                        hasOutputStreams: dev.hasOutputStreams,
                        hasInputStreams: dev.hasInputStreams,
                        sampleRateHz: dev.sampleRateHz,
                        outputVolume: dev.outputVolume,
                        hasNativeOutputVolume: dev.hasNativeOutputVolume,
                        outputMuted: dev.outputMuted,
                        canMuteOutput: dev.canMuteOutput,
                        inputVolume: dev.inputVolume,
                        hasNativeInputVolume: dev.hasNativeInputVolume,
                        inputMuted: dev.inputMuted,
                        canMuteInput: dev.canMuteInput,
                        isDefaultOutput: dev.id == deviceID,
                        isDefaultInput: dev.isDefaultInput
                    )
                }
            case .input:
                state.setDefaultInputHistory.append(deviceID)
                state.devices = state.devices.map { dev in
                    RawAudioDeviceRecord(
                        id: dev.id,
                        uid: dev.uid,
                        name: dev.name,
                        rawTransportType: dev.rawTransportType,
                        transport: dev.transport,
                        hasOutputStreams: dev.hasOutputStreams,
                        hasInputStreams: dev.hasInputStreams,
                        sampleRateHz: dev.sampleRateHz,
                        outputVolume: dev.outputVolume,
                        hasNativeOutputVolume: dev.hasNativeOutputVolume,
                        outputMuted: dev.outputMuted,
                        canMuteOutput: dev.canMuteOutput,
                        inputVolume: dev.inputVolume,
                        hasNativeInputVolume: dev.hasNativeInputVolume,
                        inputMuted: dev.inputMuted,
                        canMuteInput: dev.canMuteInput,
                        isDefaultOutput: dev.isDefaultOutput,
                        isDefaultInput: dev.id == deviceID
                    )
                }
            }
        }
    }

    func setNativeVolume(_ volume: Double, deviceID: UInt32, direction: AudioDeviceDirection) throws {
        lock.withLock { state in
            state.setVolumeHistory.append((deviceID, direction, volume))
            state.devices = state.devices.map { dev in
                guard dev.id == deviceID else { return dev }
                return RawAudioDeviceRecord(
                    id: dev.id,
                    uid: dev.uid,
                    name: dev.name,
                    rawTransportType: dev.rawTransportType,
                    transport: dev.transport,
                    hasOutputStreams: dev.hasOutputStreams,
                    hasInputStreams: dev.hasInputStreams,
                    sampleRateHz: dev.sampleRateHz,
                    outputVolume: direction == .output ? volume : dev.outputVolume,
                    hasNativeOutputVolume: dev.hasNativeOutputVolume,
                    outputMuted: dev.outputMuted,
                    canMuteOutput: dev.canMuteOutput,
                    inputVolume: direction == .input ? volume : dev.inputVolume,
                    hasNativeInputVolume: dev.hasNativeInputVolume,
                    inputMuted: dev.inputMuted,
                    canMuteInput: dev.canMuteInput,
                    isDefaultOutput: dev.isDefaultOutput,
                    isDefaultInput: dev.isDefaultInput
                )
            }
        }
    }

    func setNativeMuted(_ muted: Bool, deviceID: UInt32, direction: AudioDeviceDirection) throws {
        lock.withLock { state in
            state.setMuteHistory.append((deviceID, direction, muted))
            state.devices = state.devices.map { dev in
                guard dev.id == deviceID else { return dev }
                return RawAudioDeviceRecord(
                    id: dev.id,
                    uid: dev.uid,
                    name: dev.name,
                    rawTransportType: dev.rawTransportType,
                    transport: dev.transport,
                    hasOutputStreams: dev.hasOutputStreams,
                    hasInputStreams: dev.hasInputStreams,
                    sampleRateHz: dev.sampleRateHz,
                    outputVolume: dev.outputVolume,
                    hasNativeOutputVolume: dev.hasNativeOutputVolume,
                    outputMuted: direction == .output ? muted : dev.outputMuted,
                    canMuteOutput: dev.canMuteOutput,
                    inputVolume: dev.inputVolume,
                    hasNativeInputVolume: dev.hasNativeInputVolume,
                    inputMuted: direction == .input ? muted : dev.inputMuted,
                    canMuteInput: dev.canMuteInput,
                    isDefaultOutput: dev.isDefaultOutput,
                    isDefaultInput: dev.isDefaultInput
                )
            }
        }
    }

    func startListening(_ handler: @escaping @Sendable (AudioBackendEvent) -> Void) {
        lock.withLock { state in
            state.isListening = true
            state.handler = handler
        }
    }

    func refreshDynamicListeners(deviceIDs: Set<UInt32>, processObjectIDs: Set<UInt32>) {}

    func stopListening() {
        lock.withLock { state in
            state.isListening = false
            state.handler = nil
            state.stopListeningCount += 1
        }
    }
}

private actor MockTapEngine: AppAudioTapControlling {
    struct TapEntry: Sendable, Equatable {
        var pid: Int32
        var processObjectID: UInt32
        var outputDeviceUID: String
        var gain: Double
        var isMuted: Bool
    }

    private(set) var activeByPID: [Int32: TapEntry] = [:]
    private(set) var mountCount = 0
    private(set) var inPlaceGainUpdateCount = 0
    private(set) var teardownAllCallCount = 0
    private(set) var rebindHistory: [String] = []
    var shouldThrowPermissionDenied = false
    private var signalHandler: (@Sendable (TapSignalEvent) -> Void)?

    func setShouldThrowPermissionDenied(_ flag: Bool) {
        shouldThrowPermissionDenied = flag
    }

    func setSignalEventHandler(_ handler: (@Sendable (TapSignalEvent) -> Void)?) {
        signalHandler = handler
    }

    func emitSignal(_ event: TapSignalEvent) {
        signalHandler?(event)
    }

    func activeTappedPIDs() -> Set<Int32> {
        Set(activeByPID.keys)
    }

    func tapEntry(for pid: Int32) -> TapEntry? {
        activeByPID[pid]
    }

    func applyTapState(
        pid: Int32,
        processObjectID: UInt32,
        outputDeviceUID: String,
        gain: Double,
        isMuted: Bool
    ) async throws {
        if !isMuted && gain >= LivePerAppTapEngine.passthroughGainThreshold {
            activeByPID.removeValue(forKey: pid)
            return
        }

        if shouldThrowPermissionDenied {
            throw FormaError.permissionDenied(.audioCapture)
        }

        if var existing = activeByPID[pid],
           existing.outputDeviceUID == outputDeviceUID,
           existing.processObjectID == processObjectID {
            existing.gain = gain
            existing.isMuted = isMuted
            activeByPID[pid] = existing
            inPlaceGainUpdateCount += 1
            return
        }

        mountCount += 1
        activeByPID[pid] = TapEntry(
            pid: pid,
            processObjectID: processObjectID,
            outputDeviceUID: outputDeviceUID,
            gain: gain,
            isMuted: isMuted
        )
    }

    func teardownTap(for pid: Int32) {
        activeByPID.removeValue(forKey: pid)
    }

    func rebindAllActiveTaps(to outputDeviceUID: String) {
        rebindHistory.append(outputDeviceUID)
        for pid in Array(activeByPID.keys) {
            if var entry = activeByPID[pid] {
                entry.outputDeviceUID = outputDeviceUID
                activeByPID[pid] = entry
            }
        }
    }

    func teardownAllTaps() {
        teardownAllCallCount += 1
        activeByPID.removeAll()
    }

    func runNonMutingPermissionProbe(processObjectID: UInt32?, outputDeviceUID: String?) async throws -> Bool {
        if shouldThrowPermissionDenied {
            throw FormaError.permissionDenied(.audioCapture)
        }
        return false
    }
}

private actor MockAudioDisplayController: DisplayControlling {
    let display: DisplayCapability
    var supportsVolume: Bool
    var supportsMuteCode: Bool
    var brightness: Double
    var contrast: Double?
    var inputSource: UInt16?
    var volume: Double
    var isMuted: Bool
    private(set) var setVolumeCalls: [(displayID: UInt32, value: Double)] = []
    private(set) var setMutedCalls: [(displayID: UInt32, muted: Bool)] = []
    private var continuation: AsyncStream<DisplayControlSnapshot>.Continuation?

    init(
        displayName: String = "External 4K Display",
        supportsVolume: Bool = true,
        supportsMuteCode: Bool = true,
        initialBrightness: Double = 0.75,
        initialVolume: Double = 0.45,
        initialMuted: Bool = false
    ) {
        self.display = DisplayCapability(
            id: 101,
            name: displayName,
            isBuiltIn: false,
            isMain: true,
            pixelWidth: 3840,
            pixelHeight: 2160,
            logicalWidth: 1920,
            logicalHeight: 1080,
            refreshRateHz: 120.0,
            controlMode: .hardwareDDC
        )
        self.supportsVolume = supportsVolume
        self.supportsMuteCode = supportsMuteCode
        self.brightness = initialBrightness
        self.volume = initialVolume
        self.isMuted = initialMuted
    }

    func listDisplays() async -> [DisplayCapability] {
        [display]
    }

    func readState(for displayID: UInt32) async throws -> DisplayControlSnapshot {
        currentSnapshot(source: .hardwareProbe)
    }

    func setBrightness(_ value: Double, for displayID: UInt32) async throws {}
    func setContrast(_ value: Double, for displayID: UInt32) async throws {}

    func setVolume(_ value: Double, for displayID: UInt32) async throws {
        setVolumeCalls.append((displayID, value))
        volume = value
        if value > 0.001 {
            isMuted = false
        }
        continuation?.yield(currentSnapshot(source: .userSlider))
    }

    func setMuted(_ muted: Bool, for displayID: UInt32) async throws {
        setMutedCalls.append((displayID, muted))
        isMuted = muted
        continuation?.yield(currentSnapshot(source: .userSlider))
    }

    func setInputSource(_ inputCode: UInt16, for displayID: UInt32) async throws {}

    func stateUpdates() async -> AsyncStream<DisplayControlSnapshot> {
        AsyncStream { cont in
            self.continuation = cont
        }
    }

    func waitForStateUpdatesSubscriber() async {
        for _ in 0..<200 where continuation == nil {
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    func setHardwareState(volume: Double, muted: Bool) {
        self.volume = volume
        self.isMuted = muted
    }

    func emitSnapshot(
        brightness: Double? = nil,
        contrast: Double? = nil,
        inputSource: UInt16? = nil,
        volume: Double? = nil,
        muted: Bool? = nil,
        supportsVolume: Bool? = nil,
        supportsMuteCode: Bool? = nil,
        source: DisplayUpdateSource = .userSlider
    ) {
        if let brightness { self.brightness = brightness }
        if let contrast { self.contrast = contrast }
        if let inputSource { self.inputSource = inputSource }
        if let volume { self.volume = volume }
        if let muted { self.isMuted = muted }
        if let supportsVolume { self.supportsVolume = supportsVolume }
        if let supportsMuteCode { self.supportsMuteCode = supportsMuteCode }
        continuation?.yield(currentSnapshot(source: source))
    }

    func simulatePhysicalHotkeyVolume(_ nextVolume: Double, muted: Bool = false) {
        self.volume = nextVolume
        self.isMuted = muted
        continuation?.yield(currentSnapshot(source: .hotkey))
    }

    private func currentSnapshot(source: DisplayUpdateSource) -> DisplayControlSnapshot {
        let vcp: [VCPProbeEntry] = [
            VCPProbeEntry(code: .brightness, isSupported: true, currentRaw: UInt16((brightness * 100).rounded()), maxRaw: 100),
            VCPProbeEntry(
                code: .speakerVolume,
                isSupported: supportsVolume,
                currentRaw: supportsVolume ? UInt16((volume * 100).rounded()) : nil,
                maxRaw: supportsVolume ? 100 : nil
            ),
            VCPProbeEntry(
                code: .audioMute,
                isSupported: supportsVolume && supportsMuteCode,
                currentRaw: (supportsVolume && supportsMuteCode) ? (isMuted ? 1 : 2) : nil,
                maxRaw: (supportsVolume && supportsMuteCode) ? 2 : nil
            )
        ]

        return DisplayControlSnapshot(
            displayID: display.id,
            controlMode: .hardwareDDC,
            brightness: brightness,
            contrast: contrast,
            volume: supportsVolume ? volume : nil,
            inputSource: inputSource,
            isMuted: isMuted,
            vcpCapabilities: vcp,
            ddcServiceMatched: true,
            updateSource: source
        )
    }
}

private enum MacMiniBaselineFixtures {
    static func makeThreeOutputZeroInputDevices(
        btVolume: Double = 0.35,
        builtInVolume: Double = 0.65,
        defaultID: UInt32 = 10
    ) -> [RawAudioDeviceRecord] {
        [
            RawAudioDeviceRecord(
                id: 10,
                uid: "bt-studio-speaker",
                name: "Studio BT Speaker",
                rawTransportType: kAudioDeviceTransportTypeBluetooth,
                transport: .bluetooth,
                hasOutputStreams: true,
                hasInputStreams: false,
                sampleRateHz: 44_100,
                outputVolume: btVolume,
                hasNativeOutputVolume: true,
                outputMuted: false,
                canMuteOutput: true,
                inputVolume: nil,
                hasNativeInputVolume: false,
                inputMuted: false,
                canMuteInput: false,
                isDefaultOutput: defaultID == 10,
                isDefaultInput: false
            ),
            RawAudioDeviceRecord(
                id: 20,
                uid: "hdmi-external-4k",
                name: "External 4K Display",
                rawTransportType: kAudioDeviceTransportTypeHDMI,
                transport: .hdmi,
                hasOutputStreams: true,
                hasInputStreams: false,
                sampleRateHz: 48_000,
                outputVolume: nil,
                hasNativeOutputVolume: false,
                outputMuted: false,
                canMuteOutput: false,
                inputVolume: nil,
                hasNativeInputVolume: false,
                inputMuted: false,
                canMuteInput: false,
                isDefaultOutput: defaultID == 20,
                isDefaultInput: false
            ),
            RawAudioDeviceRecord(
                id: 30,
                uid: "builtin-mac-mini-speaker",
                name: "Mac mini扬声器",
                rawTransportType: kAudioDeviceTransportTypeBuiltIn,
                transport: .builtIn,
                hasOutputStreams: true,
                hasInputStreams: false,
                sampleRateHz: 48_000,
                outputVolume: builtInVolume,
                hasNativeOutputVolume: true,
                outputMuted: false,
                canMuteOutput: true,
                inputVolume: nil,
                hasNativeInputVolume: false,
                inputMuted: false,
                canMuteInput: false,
                isDefaultOutput: defaultID == 30,
                isDefaultInput: false
            )
        ]
    }
}

// MARK: - AUD-004 Unit Test Suites

@Suite("AUD-004 CoreAudio, HDMI DDC Unification & CATap Per-App Mixer")
struct FormaAudioModuleTests {

    @Test("Maps desktop 3 outputs + 0 inputs baseline and bridges External HDMI to DDC 0x62/0x8D")
    func baselineMappingAndHDMIDDCUnification() async throws {
        let suiteName = "com.forma.tests.aud.baseline.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let backend = MockAudioHardwareBackend(devices: MacMiniBaselineFixtures.makeThreeOutputZeroInputDevices())
        let displayMock = MockAudioDisplayController(displayName: "External 4K Display", supportsVolume: true, initialVolume: 0.42)
        let tapMock = MockTapEngine()

        let module = FormaAudioModule(
            displayController: displayMock,
            userDefaults: UserDefaults(suiteName: suiteName)!,
            codeSignatureID: "test-sig-baseline",
            backend: backend,
            tapEngine: tapMock
        )

        try await module.start()

        let outputs = try await module.listDevices(direction: .output)
        let inputs = try await module.listDevices(direction: .input)

        #expect(outputs.count == 3)
        #expect(inputs.isEmpty == true)
        #expect(outputs.first(where: \.isDefault)?.uid == "bt-studio-speaker")
        #expect(outputs.first(where: { $0.uid == "bt-studio-speaker" })?.formattedSampleRate == "44.1 kHz")

        let hdmiAudio = try #require(outputs.first(where: { $0.uid == "hdmi-external-4k" }))
        #expect(hdmiAudio.volumeControl == .hardwareDDC(displayID: 101, displayName: "External 4K Display"))
        #expect(abs((hdmiAudio.volume ?? 0) - 0.42) < 0.0001)
        #expect(hdmiAudio.formattedSampleRate == "48 kHz")

        // Adjusting External 4K Display volume & mute from AudioControlling forwards cleanly to DisplayControlling DDC
        try await module.setDeviceVolume(0.68, deviceUID: "hdmi-external-4k")
        try await module.setDeviceMuted(true, deviceUID: "hdmi-external-4k")

        let ddcVolCalls = await displayMock.setVolumeCalls
        let ddcMuteCalls = await displayMock.setMutedCalls
        #expect(ddcVolCalls.count == 1)
        #expect(abs((ddcVolCalls.first?.value ?? 0) - 0.68) < 0.0001)
        #expect(ddcMuteCalls.last?.muted == true)

        // Physical keyboard volume hotkey on External 4K Display syncs back into FormaAudioModule snapshot automatically
        await displayMock.simulatePhysicalHotkeyVolume(0.55, muted: false)
        try await Task.sleep(for: .milliseconds(25))

        let syncedHDMI = try #require(await module.currentSnapshot().outputDevices.first(where: { $0.uid == "hdmi-external-4k" }))
        #expect(abs((syncedHDMI.volume ?? 0) - 0.55) < 0.0001)
        #expect(syncedHDMI.isMuted == false)

        await module.stop()
        #expect(backend.isListening == false)
        #expect(backend.stopListeningCount >= 1)
    }

    @Test("Degrades honestly to unsupportedFixedLevel when HDMI display lacks DDC 0x62 without fake sliders")
    func unsupportedHDMIDisplayDegradesHonestly() async throws {
        let suiteName = "com.forma.tests.aud.fixed.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let backend = MockAudioHardwareBackend(devices: MacMiniBaselineFixtures.makeThreeOutputZeroInputDevices(defaultID: 20))
        let noVolDisplay = MockAudioDisplayController(displayName: "External 4K Display", supportsVolume: false)

        let module = FormaAudioModule(
            displayController: noVolDisplay,
            userDefaults: UserDefaults(suiteName: suiteName)!,
            codeSignatureID: "test-sig-fixed",
            backend: backend,
            tapEngine: MockTapEngine()
        )

        try await module.start()

        let hdmiOut = try #require(await module.currentSnapshot().defaultOutputDevice)
        #expect(hdmiOut.volume == nil)
        #expect(hdmiOut.volumeControl.isControllable == false)
        #expect(hdmiOut.canMute == false)

        await #expect(throws: FormaError.self) {
            try await module.setDeviceVolume(0.5, deviceUID: "hdmi-external-4k")
        }

        await module.stop()
    }

    @Test("Safeguard #2 & Per-Device Memory: Switching into unstored HDMI performs strictly read-only sync with ZERO DDC writes")
    func hdmiReadOnlySwitchDisciplineAndPerDeviceVolumeMemory() async throws {
        let suiteName = "com.forma.tests.aud.memory.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let backend = MockAudioHardwareBackend(
            devices: MacMiniBaselineFixtures.makeThreeOutputZeroInputDevices(btVolume: 0.30, builtInVolume: 0.60, defaultID: 10)
        )
        let displayMock = MockAudioDisplayController(displayName: "External 4K Display", supportsVolume: true, initialVolume: 0.48, initialMuted: true)

        let module = FormaAudioModule(
            displayController: displayMock,
            userDefaults: UserDefaults(suiteName: suiteName)!,
            codeSignatureID: "test-sig-memory",
            backend: backend,
            tapEngine: MockTapEngine()
        )

        try await module.start()

        // 1. Switch from Bluetooth -> External 4K Display when NO memory value has ever been saved:
        //    Must NOT touch input devices, must NOT touch mute register, and must make ZERO DDC volume/mute writes!
        try await module.setDefaultDevice(uid: "hdmi-external-4k", direction: .output)

        #expect(backend.setDefaultInputHistory.isEmpty == true)
        #expect(backend.setMuteHistory.isEmpty == true)
        #expect((await displayMock.setVolumeCalls).isEmpty == true)
        #expect((await displayMock.setMutedCalls).isEmpty == true)

        // Read-only mute state (true) and volume (0.48) from External 4K Display are accurately reflected
        let hdmiSnap = try #require(await module.currentSnapshot().defaultOutputDevice)
        #expect(hdmiSnap.uid == "hdmi-external-4k")
        #expect(hdmiSnap.isMuted == true)
        #expect(abs((hdmiSnap.volume ?? 0) - 0.48) < 0.0001)

        // 2. Save distinct remembered volumes for Bluetooth (0.25) and Built-in (0.72), simulate Bluetooth waking at 0.90,
        //    then switch back to Bluetooth -> automatically restores 0.25!
        try await module.setDeviceVolume(0.25, deviceUID: "bt-studio-speaker")
        try await module.setDeviceVolume(0.72, deviceUID: "builtin-mac-mini-speaker")
        try backend.setNativeVolume(0.90, deviceID: 10, direction: .output) // Simulate external reset on reconnect

        try await module.setDefaultDevice(uid: "bt-studio-speaker", direction: .output)
        let restoredBT = try #require(await module.currentSnapshot().defaultOutputDevice)
        #expect(abs((restoredBT.volume ?? 0) - 0.25) < 0.0001)

        // 3. Even if External 4K Display later has a saved memory entry, turning OFF volumeMemoryEnabled ensures ZERO DDC writes on switch!
        try await displayMock.setMuted(false, for: 101)
        try await module.setDeviceVolume(0.80, deviceUID: "hdmi-external-4k")
        let writesBeforeDisable = (await displayMock.setVolumeCalls).count

        await displayMock.simulatePhysicalHotkeyVolume(0.35, muted: false)
        await module.setVolumeMemoryEnabled(false)
        try await module.setDefaultDevice(uid: "hdmi-external-4k", direction: .output)

        #expect((await displayMock.setVolumeCalls).count == writesBeforeDisable)

        await module.stop()
    }

    @Test("A1.1: 20 brightness-only display snapshots trigger zero audio broadcasts while volume and mute changes sync exactly")
    func brightnessOnlyDisplayUpdatesDoNotBroadcastAudioSnapshots() async throws {
        let suiteName = "com.forma.tests.aud.ddccache.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let backend = MockAudioHardwareBackend(devices: MacMiniBaselineFixtures.makeThreeOutputZeroInputDevices(defaultID: 20))
        let displayMock = MockAudioDisplayController(
            displayName: "External 4K Display",
            supportsVolume: true,
            initialBrightness: 0.50,
            initialVolume: 0.42,
            initialMuted: false
        )

        let module = FormaAudioModule(
            displayController: displayMock,
            userDefaults: UserDefaults(suiteName: suiteName)!,
            codeSignatureID: "test-sig-ddccache",
            backend: backend,
            tapEngine: MockTapEngine()
        )

        try await module.start()
        await displayMock.waitForStateUpdatesSubscriber()

        let receivedBox = OSAllocatedUnfairLock(initialState: [AudioStateSnapshot]())
        let gotInitialBox = OSAllocatedUnfairLock(initialState: false)
        let stream = await module.stateUpdates()
        let collectorTask = Task {
            var skippedInitial = false
            for await snap in stream {
                if !skippedInitial {
                    skippedInitial = true
                    gotInitialBox.withLock { $0 = true }
                    continue
                }
                receivedBox.withLock { $0.append(snap) }
            }
        }
        defer { collectorTask.cancel() }

        for _ in 0..<200 where !gotInitialBox.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(gotInitialBox.withLock({ $0 }) == true)

        // Push 20 brightness-only updates plus contrast & input-source updates with unchanged audio fingerprint
        for step in 1...20 {
            await displayMock.emitSnapshot(brightness: Double(step) * 0.05, source: .userSlider)
        }
        await displayMock.emitSnapshot(contrast: 0.65, source: .userSlider)
        await displayMock.emitSnapshot(inputSource: 0x11, source: .userSlider)

        try await Task.sleep(for: .milliseconds(50))
        #expect(receivedBox.withLock({ $0.count }) == 0)

        // FIFO sentinel: changing volume right after the 20 brightness snapshots proves all prior updates were ignored
        await displayMock.emitSnapshot(volume: 0.58, muted: false, source: .hotkey)
        for _ in 0..<200 where receivedBox.withLock({ $0.count }) < 1 {
            try await Task.sleep(for: .milliseconds(5))
        }

        let afterVolume = receivedBox.withLock { $0 }
        #expect(afterVolume.count == 1)
        let syncedVolHDMI = try #require(afterVolume.first?.outputDevices.first(where: { $0.uid == "hdmi-external-4k" }))
        #expect(abs((syncedVolHDMI.volume ?? 0) - 0.58) < 0.0001)
        #expect(syncedVolHDMI.isMuted == false)
        #expect(abs((afterVolume.first?.rememberedVolumesByUID["hdmi-external-4k"] ?? 0) - 0.58) < 0.0001)

        // Changing mute state syncs accurately with exactly one additional broadcast
        await displayMock.emitSnapshot(volume: 0.58, muted: true, source: .hotkey)
        for _ in 0..<200 where receivedBox.withLock({ $0.count }) < 2 {
            try await Task.sleep(for: .milliseconds(5))
        }

        let afterMute = receivedBox.withLock { $0 }
        #expect(afterMute.count == 2)
        let syncedMuteHDMI = try #require(afterMute.last?.outputDevices.first(where: { $0.uid == "hdmi-external-4k" }))
        #expect(syncedMuteHDMI.isMuted == true)
        #expect(abs((syncedMuteHDMI.volume ?? 0) - 0.58) < 0.0001)

        // Subsequent brightness-only change after audio updates still produces zero broadcasts
        await displayMock.emitSnapshot(brightness: 0.30, source: .userSlider)
        try await Task.sleep(for: .milliseconds(30))
        #expect(receivedBox.withLock({ $0.count }) == 2)

        await module.stop()
    }

    @Test("A1.1: Unmatched fixed-level HDMI display updates do not trigger audio rebuild broadcasts")
    func fixedLevelHDMIIgnoresDisplaySnapshotUpdates() async throws {
        let suiteName = "com.forma.tests.aud.fixedhdmi.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let backend = MockAudioHardwareBackend(devices: MacMiniBaselineFixtures.makeThreeOutputZeroInputDevices(defaultID: 20))
        let noVolDisplay = MockAudioDisplayController(displayName: "External 4K Display", supportsVolume: false)

        let module = FormaAudioModule(
            displayController: noVolDisplay,
            userDefaults: UserDefaults(suiteName: suiteName)!,
            codeSignatureID: "test-sig-fixedhdmi",
            backend: backend,
            tapEngine: MockTapEngine()
        )

        try await module.start()
        await noVolDisplay.waitForStateUpdatesSubscriber()

        let receivedBox = OSAllocatedUnfairLock(initialState: [AudioStateSnapshot]())
        let gotInitialBox = OSAllocatedUnfairLock(initialState: false)
        let stream = await module.stateUpdates()
        let collectorTask = Task {
            var skippedInitial = false
            for await snap in stream {
                if !skippedInitial {
                    skippedInitial = true
                    gotInitialBox.withLock { $0 = true }
                    continue
                }
                receivedBox.withLock { $0.append(snap) }
            }
        }
        defer { collectorTask.cancel() }

        for _ in 0..<200 where !gotInitialBox.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(gotInitialBox.withLock({ $0 }) == true)

        await noVolDisplay.emitSnapshot(brightness: 0.25, source: .userSlider)
        await noVolDisplay.emitSnapshot(volume: 0.60, muted: true, source: .hotkey)
        try await Task.sleep(for: .milliseconds(40))
        #expect(receivedBox.withLock({ $0.count }) == 0)

        await module.stop()
    }

    @Test("A1.8: Switching into remembered HDMI restores 0x62 only when unmuted and outside deadzone, and performs zero DDC writes when muted")
    func hdmiSwitchVolumeMemoryUnmutedDeadzoneAndMutedSkip() async throws {
        let suiteName = "com.forma.tests.aud.a18.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let defaults = UserDefaults(suiteName: suiteName)!
        let seededStore = PerDeviceVolumeStore(userDefaults: defaults)
        seededStore.setEnabled(true)
        seededStore.saveVolume(0.70, for: "hdmi-external-4k")

        let backend = MockAudioHardwareBackend(
            devices: MacMiniBaselineFixtures.makeThreeOutputZeroInputDevices(btVolume: 0.30, builtInVolume: 0.60, defaultID: 10)
        )
        let displayMock = MockAudioDisplayController(
            displayName: "External 4K Display",
            supportsVolume: true,
            initialVolume: 0.69,
            initialMuted: false
        )

        let module = FormaAudioModule(
            displayController: displayMock,
            userDefaults: defaults,
            codeSignatureID: "test-sig-a18",
            backend: backend,
            tapEngine: MockTapEngine()
        )

        try await module.start()

        // 1. Unmuted + remembered (0.70) + within 0.015 deadzone (current 0.69, delta 0.01) -> ZERO DDC writes
        try await module.setDefaultDevice(uid: "hdmi-external-4k", direction: .output)
        #expect((await displayMock.setVolumeCalls).isEmpty == true)
        #expect((await displayMock.setMutedCalls).isEmpty == true)
        #expect(backend.setDefaultInputHistory.isEmpty == true)
        #expect(backend.setMuteHistory.isEmpty == true)

        // 2. Unmuted + remembered (0.70) + outside 0.015 deadzone (current 0.50, delta 0.20) -> restores 0x62 once, ZERO 0x8D writes
        try await module.setDefaultDevice(uid: "bt-studio-speaker", direction: .output)
        await displayMock.setHardwareState(volume: 0.50, muted: false)

        try await module.setDefaultDevice(uid: "hdmi-external-4k", direction: .output)
        let volCallsAfterRestore = await displayMock.setVolumeCalls
        #expect(volCallsAfterRestore.count == 1)
        #expect(volCallsAfterRestore.first?.displayID == 101)
        #expect(abs((volCallsAfterRestore.first?.value ?? 0) - 0.70) < 0.0001)
        #expect((await displayMock.setMutedCalls).isEmpty == true)
        #expect(backend.setDefaultInputHistory.isEmpty == true)
        #expect(backend.setMuteHistory.isEmpty == true)
        let restoredHDMI = try #require(await module.currentSnapshot().defaultOutputDevice)
        #expect(abs((restoredHDMI.volume ?? 0) - 0.70) < 0.0001)
        #expect(restoredHDMI.isMuted == false)

        // 3. Muted + remembered (0.70) + large delta (current 0.30, delta 0.40) -> ZERO DDC writes (no 0x62, no 0x8D)
        try await module.setDefaultDevice(uid: "bt-studio-speaker", direction: .output)
        await displayMock.setHardwareState(volume: 0.30, muted: true)

        try await module.setDefaultDevice(uid: "hdmi-external-4k", direction: .output)
        #expect((await displayMock.setVolumeCalls).count == 1)
        #expect((await displayMock.setMutedCalls).isEmpty == true)
        #expect(backend.setDefaultInputHistory.isEmpty == true)
        #expect(backend.setMuteHistory.isEmpty == true)
        let mutedHDMI = try #require(await module.currentSnapshot().defaultOutputDevice)
        #expect(mutedHDMI.isMuted == true)
        #expect(abs((mutedHDMI.volume ?? 0) - 0.30) < 0.0001)

        await module.stop()
    }

    @Test("CATap lazy mounting state machine: 0 overhead at 100%, in-place updates, output switch migration, sleep & exit cleanup")
    func perAppCATapLazyLifecycleAndMigration() async throws {
        let suiteName = "com.forma.tests.aud.catap.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let wakeCenter = NotificationCenter()
        let chromeProc = RawAudioProcessRecord(
            processObjectID: 501,
            pid: 4321,
            bundleID: "com.google.Chrome",
            displayName: "Google Chrome",
            appBundlePath: "/Applications/Google Chrome.app",
            isRunningOutput: true
        )
        let musicProc = RawAudioProcessRecord(
            processObjectID: 502,
            pid: 8765,
            bundleID: "com.netease.163music",
            displayName: "网易云音乐",
            appBundlePath: "/Applications/NeteaseMusic.app",
            isRunningOutput: true
        )

        let backend = MockAudioHardwareBackend(
            devices: MacMiniBaselineFixtures.makeThreeOutputZeroInputDevices(),
            processes: [chromeProc, musicProc]
        )
        let tapMock = MockTapEngine()

        let module = FormaAudioModule(
            displayController: MockAudioDisplayController(),
            userDefaults: UserDefaults(suiteName: suiteName)!,
            sleepWakeCenter: wakeCenter,
            wakeRecoveryDelay: .milliseconds(20),
            codeSignatureID: "test-sig-catap",
            backend: backend,
            tapEngine: tapMock
        )

        try await module.start()

        // 1. Both apps at 100% unmuted -> ZERO taps mounted!
        let initialChannels = try await module.listAppAudioChannels()
        #expect(initialChannels.count == 2)
        #expect(await module.currentSnapshot().activeTapCount == 0)
        #expect(await tapMock.mountCount == 0)

        // 2. Attenuate Chrome to 40%, then drag 40% -> 25% -> 55%: mounts ONCE, updates gain in-place twice!
        try await module.setAppAudioGain(0.40, pid: 4321)
        try await module.setAppAudioGain(0.25, pid: 4321)
        try await module.setAppAudioGain(0.55, pid: 4321)

        #expect(await module.currentSnapshot().activeTapCount == 1)
        #expect(await tapMock.mountCount == 1)
        #expect(await tapMock.inPlaceGainUpdateCount == 2)
        #expect(await tapMock.tapEntry(for: 4321)?.outputDeviceUID == "bt-studio-speaker")

        // 3. Switch default output to External 4K HDMI -> active Chrome tap seamlessly migrates to `hdmi-external-4k`!
        try await module.setDefaultDevice(uid: "hdmi-external-4k", direction: .output)
        #expect(await tapMock.tapEntry(for: 4321)?.outputDeviceUID == "hdmi-external-4k")

        // 4. Mute NetEase Cloud Music -> mounts 2nd tap; then NetEase process exits -> auto-tears down NetEase tap!
        try await module.setAppAudioMuted(true, pid: 8765)
        #expect(await module.currentSnapshot().activeTapCount == 2)

        backend.updateProcesses([chromeProc])
        try await Task.sleep(for: .milliseconds(25))
        #expect(await module.currentSnapshot().activeTapCount == 1)
        #expect(await tapMock.tapEntry(for: 8765) == nil)

        // 5. System Will Sleep tears down all taps; Did Wake restores Chrome's 55% tap automatically!
        wakeCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        try await Task.sleep(for: .milliseconds(25))
        #expect(await module.currentSnapshot().activeTapCount == 0)

        wakeCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        try await Task.sleep(for: .milliseconds(60))
        #expect(await module.currentSnapshot().activeTapCount == 1)
        #expect(abs((await tapMock.tapEntry(for: 4321)?.gain ?? 0) - 0.55) < 0.0001)

        // 6. Drag Chrome back to 100% -> tears down tap completely (0 overhead)!
        try await module.setAppAudioGain(1.0, pid: 4321)
        #expect(await module.currentSnapshot().activeTapCount == 0)

        // 7. Mute Chrome again and call module.stop() (FORMA exit) -> 100% torn down!
        try await module.setAppAudioMuted(true, pid: 4321)
        #expect(await module.currentSnapshot().activeTapCount == 1)
        await module.stop()
        #expect(await tapMock.activeTappedPIDs().isEmpty == true)
    }

    @Test("Safeguard #1: 3.8s all-zero silent frames triggers non-alarmist signal warning, and 1-click reset unmounts & restores passthrough")
    func zeroFrameSilentPermissionSafeguardAndOneClickRecovery() async throws {
        let suiteName = "com.forma.tests.aud.safeguard1.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let chromeProc = RawAudioProcessRecord(
            processObjectID: 601,
            pid: 9001,
            bundleID: "com.google.Chrome",
            displayName: "Google Chrome",
            appBundlePath: "/Applications/Google Chrome.app",
            isRunningOutput: true
        )
        let backend = MockAudioHardwareBackend(
            devices: MacMiniBaselineFixtures.makeThreeOutputZeroInputDevices(),
            processes: [chromeProc]
        )
        let tapMock = MockTapEngine()

        let module = FormaAudioModule(
            userDefaults: UserDefaults(suiteName: suiteName)!,
            codeSignatureID: "test-sig-safeguard1",
            backend: backend,
            tapEngine: tapMock
        )

        try await module.start()
        try await module.setAppAudioGain(0.50, pid: 9001)

        // Simulate 1.5s of all-zero frames while `gain > 0` and `isRunningOutput == true`
        await tapMock.emitSignal(.suspectedZeroFramesTimeout(pid: 9001))
        try await Task.sleep(for: .milliseconds(25))

        let warnSnap = await module.currentSnapshot()
        #expect(warnSnap.capturePermissionState.isWarning == true)

        // User clicks 1-click "卸载分流恢复原声" -> tears down all taps and clears warning back to standby
        await module.resetAllAppAudioChannels()
        let recoveredSnap = await module.currentSnapshot()
        #expect(recoveredSnap.activeTapCount == 0)
        #expect(recoveredSnap.capturePermissionState == .standbyNotRequested)
        #expect(recoveredSnap.appChannels.first?.gain == 1.0)

        // Once user grants permission and non-zero audio arrives, state locks to `.activeConfirmed`
        try await module.setAppAudioGain(0.60, pid: 9001)
        await tapMock.emitSignal(.confirmedNonZeroAudio(pid: 9001))
        try await Task.sleep(for: .milliseconds(25))
        #expect(await module.currentSnapshot().capturePermissionState == .activeConfirmed)

        await module.stop()
    }

    @Test("Resolves nested Helper .app executable paths back to outermost parent .app bundle and shields rapid UI slider drags")
    @MainActor
    func helperBundlePathResolutionAndUIAudioSliderAntiBounce() async throws {
        // 1. Nested helper path resolution
        let nestedChromeHelper = "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/132.0/Helpers/Google Chrome Helper (Audio).app/Contents/MacOS/Google Chrome Helper (Audio)"
        #expect(AudioProcessMetadataResolver.extractOutermostAppBundlePath(from: nestedChromeHelper) == "/Applications/Google Chrome.app")

        // 2. FormaAppState rapid audio slider anti-bounce
        let suiteName = "com.forma.tests.aud.uislider.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let backend = MockAudioHardwareBackend(devices: MacMiniBaselineFixtures.makeThreeOutputZeroInputDevices(btVolume: 0.50))
        let audioModule = FormaAudioModule(
            userDefaults: UserDefaults(suiteName: suiteName)!,
            codeSignatureID: "test-sig-uislider",
            backend: backend,
            tapEngine: MockTapEngine()
        )
        try await audioModule.start()

        let appState = FormaAppState(
            eventBus: FormaEventBus(),
            registeredModules: [audioModule],
            audioController: audioModule,
            sliderSettleDuration: .milliseconds(200)
        )
        try await Task.sleep(for: .milliseconds(25))

        appState.setAudioDeviceSliderEditing(true, deviceUID: "bt-studio-speaker")
        appState.setAudioDeviceVolume(0.90, deviceUID: "bt-studio-speaker")
        appState.setAudioDeviceVolume(0.20, deviceUID: "bt-studio-speaker")
        appState.setAudioDeviceVolume(0.44, deviceUID: "bt-studio-speaker")
        appState.setAudioDeviceSliderEditing(false, deviceUID: "bt-studio-speaker")

        try await Task.sleep(for: .milliseconds(50))
        let currentBT = try #require(appState.audioSnapshot.defaultOutputDevice)
        #expect(abs((currentBT.volume ?? 0) - 0.44) < 0.0001)

        // External hardware volume button press right after release breaks through immediately!
        backend.simulateExternalOutputVolumeChange(deviceID: 10, newVolume: 0.77)
        try await Task.sleep(for: .milliseconds(35))
        let postExternalBT = try #require(appState.audioSnapshot.defaultOutputDevice)
        #expect(abs((postExternalBT.volume ?? 0) - 0.77) < 0.0001)

        appState.prepareForSystemTermination()
        await audioModule.stop()
    }

    @Test("Concurrent multi-task device volume, memory, and per-app gain operations remain race-free")
    func concurrentAccessStressSafety() async throws {
        let suiteName = "com.forma.tests.aud.concurrent.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let proc = RawAudioProcessRecord(
            processObjectID: 701,
            pid: 7788,
            bundleID: "com.apple.Music",
            displayName: "Music",
            appBundlePath: "/System/Applications/Music.app",
            isRunningOutput: true
        )
        let backend = MockAudioHardwareBackend(
            devices: MacMiniBaselineFixtures.makeThreeOutputZeroInputDevices(),
            processes: [proc]
        )
        let module = FormaAudioModule(
            displayController: MockAudioDisplayController(),
            userDefaults: UserDefaults(suiteName: suiteName)!,
            codeSignatureID: "test-sig-concurrent",
            backend: backend,
            tapEngine: MockTapEngine()
        )
        try await module.start()

        await withTaskGroup(of: Void.self) { group in
            for step in 1...12 {
                let val = Double(step) / 15.0
                group.addTask {
                    try? await module.setDeviceVolume(val, deviceUID: "bt-studio-speaker")
                }
                group.addTask {
                    try? await module.setAppAudioGain(val, pid: 7788)
                }
                group.addTask {
                    _ = await module.currentSnapshot()
                }
            }
        }

        let snap = await module.currentSnapshot()
        #expect(snap.outputDevices.count == 3)
        #expect(snap.activeTapCount == 1)

        await module.stop()
        #expect(await module.currentSnapshot().activeTapCount == 0)
    }

    @Test("LiveCoreAudioBackend read-only probe enumerates real host audio topology without triggering prompts")
    func liveHostReadOnlyEnumeration() {
        let liveBackend = LiveCoreAudioBackend()
        let devices = liveBackend.readDevices()
        let processes = liveBackend.readAudioProcesses()

        // Host must never expose internal hidden/catap devices or FORMA's own PID
        #expect(devices.allSatisfy { !$0.uid.hasPrefix(LiveCoreAudioBackend.internalAggregateUIDPrefix) })
        let selfPID = ProcessInfo.processInfo.processIdentifier
        #expect(processes.allSatisfy { $0.pid != selfPID })
    }
}
