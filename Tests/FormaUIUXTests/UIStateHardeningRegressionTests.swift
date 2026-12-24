import FormaCore
@testable import FormaUI
import Foundation
import Testing

// MARK: - Deterministic Concurrency Test Doubles

private final class AsyncGateBox: @unchecked Sendable {
    private let lock = NSLock()
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var released = false

    func wait() async {
        await withCheckedContinuation { continuation in
            let shouldResumeImmediately: Bool = lock.withLock {
                if released {
                    return true
                }
                waiters.append(continuation)
                return false
            }
            if shouldResumeImmediately {
                continuation.resume()
            }
        }
    }

    func open() {
        let toResume: [CheckedContinuation<Void, Never>] = lock.withLock {
            released = true
            let current = waiters
            waiters.removeAll()
            return current
        }
        for waiter in toResume {
            waiter.resume()
        }
    }

    func reset() {
        lock.withLock {
            released = false
        }
    }
}

private actor ControllableDisplayController: DisplayControlling {
    var capability = DisplayCapability(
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
    var brightness: Double = 0.30
    var contrast: Double = 0.50
    var volume: Double = 0.40
    var isMuted = false
    var inputSource: UInt16 = 0x11
    var readUpdateSource: DisplayUpdateSource = .hardwareProbe
    var staleReadBrightnessOverride: Double?

    var refreshPermissionsCallCount = 0
    var refreshPermissionsGate: AsyncGateBox?
    var refreshPermissionsEnteredGate: AsyncGateBox?

    var refreshDisplaysCallCount = 0
    var refreshDisplaysGate: AsyncGateBox?
    var refreshDisplaysEnteredGate: AsyncGateBox?

    var setMutedGatesByCallIndex: [Int: AsyncGateBox] = [:]
    var setMutedEnteredGatesByCallIndex: [Int: AsyncGateBox] = [:]
    var setMutedThrowOnCallIndex: Set<Int> = []
    var setMutedResultSnapshotByCallIndex: [Int: DisplayControlSnapshot] = [:]
    private var setMutedCallCount = 0
    private var lastSetMutedCallIndex = 0

    var readStateOverride: DisplayControlSnapshot?

    func setProbeConfig(brightness: Double, source: DisplayUpdateSource = .hardwareProbe) {
        self.brightness = brightness
        self.readUpdateSource = source
    }

    func setStaleReadBrightnessOverride(_ value: Double?) {
        self.staleReadBrightnessOverride = value
    }

    func setRefreshPermissionsHooks(waitGate: AsyncGateBox?, enteredGate: AsyncGateBox?) {
        self.refreshPermissionsGate = waitGate
        self.refreshPermissionsEnteredGate = enteredGate
    }

    func setRefreshDisplaysHooks(waitGate: AsyncGateBox?, enteredGate: AsyncGateBox?) {
        self.refreshDisplaysGate = waitGate
        self.refreshDisplaysEnteredGate = enteredGate
    }

    func configureSetMutedCall(
        index: Int,
        waitGate: AsyncGateBox?,
        enteredGate: AsyncGateBox?,
        shouldThrow: Bool = false,
        snapshotAfterCall: DisplayControlSnapshot? = nil
    ) {
        setMutedGatesByCallIndex[index] = waitGate
        setMutedEnteredGatesByCallIndex[index] = enteredGate
        if shouldThrow {
            setMutedThrowOnCallIndex.insert(index)
        } else {
            setMutedThrowOnCallIndex.remove(index)
        }
        setMutedResultSnapshotByCallIndex[index] = snapshotAfterCall
    }

    func listDisplays() async -> [DisplayCapability] {
        [capability]
    }

    func refreshDisplays(forceProbe: Bool) async -> [DisplayCapability] {
        refreshDisplaysCallCount += 1
        let entered = refreshDisplaysEnteredGate
        let gate = refreshDisplaysGate
        entered?.open()
        if let gate {
            await gate.wait()
        }
        return [capability]
    }

    func refreshPermissionsAndHooks() async {
        refreshPermissionsCallCount += 1
        let entered = refreshPermissionsEnteredGate
        let gate = refreshPermissionsGate
        entered?.open()
        if let gate {
            await gate.wait()
        }
    }

    func readState(for displayID: UInt32) async throws -> DisplayControlSnapshot {
        if let override = readStateOverride {
            return override
        }
        if let callSnap = setMutedResultSnapshotByCallIndex[lastSetMutedCallIndex] {
            return callSnap
        }
        return DisplayControlSnapshot(
            displayID: displayID,
            controlMode: .hardwareDDC,
            brightness: staleReadBrightnessOverride ?? brightness,
            contrast: contrast,
            volume: volume,
            inputSource: inputSource,
            isMuted: isMuted,
            vcpCapabilities: [VCPProbeEntry(code: .brightness, isSupported: true, currentRaw: 50, maxRaw: 100)],
            ddcServiceMatched: true,
            updateSource: readUpdateSource
        )
    }

    func setBrightness(_ value: Double, for displayID: UInt32) async throws {
        brightness = value
    }

    func setContrast(_ value: Double, for displayID: UInt32) async throws {
        contrast = value
    }

    func setVolume(_ value: Double, for displayID: UInt32) async throws {
        volume = value
    }

    func setMuted(_ muted: Bool, for displayID: UInt32) async throws {
        setMutedCallCount += 1
        let callIndex = setMutedCallCount
        lastSetMutedCallIndex = callIndex
        let entered = setMutedEnteredGatesByCallIndex[callIndex]
        let gate = setMutedGatesByCallIndex[callIndex]
        entered?.open()
        if let gate {
            await gate.wait()
        }
        if setMutedThrowOnCallIndex.contains(callIndex) {
            throw FormaError.hardwareIOFailed(component: "display", code: -1, message: "模拟显示器静音失败 #\(callIndex)")
        }
        isMuted = muted
    }

    func setInputSource(_ inputCode: UInt16, for displayID: UInt32) async throws {
        inputSource = inputCode
    }
}

private actor ControllableAudioController: AudioControlling {
    var snapshot: AudioStateSnapshot
    var staleVolumeForCurrentSnapshot: Double?
    var staleAppGainForCurrentSnapshot: Double?
    var currentSnapshotUpdateSource: AudioUpdateSource = .hardwareEvent

    var refreshDevicesGate: AsyncGateBox?
    var refreshDevicesEnteredGate: AsyncGateBox?
    var refreshDevicesResult: AudioStateSnapshot?

    private var setDefaultOutputCallCount = 0
    private var setDefaultInputCallCount = 0
    private var setDeviceMutedCallCount = 0
    private var setAppMutedCallCount = 0

    var defaultOutputGates: [String: AsyncGateBox] = [:]
    var defaultOutputEnteredGates: [String: AsyncGateBox] = [:]
    var defaultOutputThrowUIDs: Set<String> = []
    var defaultOutputSnapshotOverrides: [String: AudioStateSnapshot] = [:]

    var defaultInputGates: [String: AsyncGateBox] = [:]
    var defaultInputEnteredGates: [String: AsyncGateBox] = [:]
    var defaultInputThrowUIDs: Set<String> = []
    var defaultInputSnapshotOverrides: [String: AudioStateSnapshot] = [:]

    var deviceMuteGates: [Int: AsyncGateBox] = [:]
    var deviceMuteEnteredGates: [Int: AsyncGateBox] = [:]
    var deviceMuteThrowCalls: Set<Int> = []
    var deviceMuteSnapshotOverrides: [Int: AudioStateSnapshot] = [:]
    private var activeMuteSnapshot: AudioStateSnapshot?

    var appMuteGates: [Int: AsyncGateBox] = [:]
    var appMuteEnteredGates: [Int: AsyncGateBox] = [:]
    var appMuteThrowCalls: Set<Int> = []
    var appMuteSnapshotOverrides: [Int: AudioStateSnapshot] = [:]

    var pendingSnapshotAfterDefault: AudioStateSnapshot?

    init(initial: AudioStateSnapshot) {
        self.snapshot = initial
    }

    func setRefreshDevicesHooks(
        waitGate: AsyncGateBox?,
        enteredGate: AsyncGateBox?,
        result: AudioStateSnapshot?
    ) {
        self.refreshDevicesGate = waitGate
        self.refreshDevicesEnteredGate = enteredGate
        self.refreshDevicesResult = result
    }

    func setStaleOverrides(volume: Double?, appGain: Double?, source: AudioUpdateSource = .hardwareEvent) {
        self.staleVolumeForCurrentSnapshot = volume
        self.staleAppGainForCurrentSnapshot = appGain
        self.currentSnapshotUpdateSource = source
    }

    func configureDefaultOutput(
        uid: String,
        waitGate: AsyncGateBox?,
        enteredGate: AsyncGateBox?,
        shouldThrow: Bool = false,
        snapshotOverride: AudioStateSnapshot? = nil
    ) {
        defaultOutputGates[uid] = waitGate
        defaultOutputEnteredGates[uid] = enteredGate
        if shouldThrow { defaultOutputThrowUIDs.insert(uid) } else { defaultOutputThrowUIDs.remove(uid) }
        defaultOutputSnapshotOverrides[uid] = snapshotOverride
    }

    func configureDefaultInput(
        uid: String,
        waitGate: AsyncGateBox?,
        enteredGate: AsyncGateBox?,
        shouldThrow: Bool = false,
        snapshotOverride: AudioStateSnapshot? = nil
    ) {
        defaultInputGates[uid] = waitGate
        defaultInputEnteredGates[uid] = enteredGate
        if shouldThrow { defaultInputThrowUIDs.insert(uid) } else { defaultInputThrowUIDs.remove(uid) }
        defaultInputSnapshotOverrides[uid] = snapshotOverride
    }

    func configureDeviceMuteCall(
        index: Int,
        waitGate: AsyncGateBox?,
        enteredGate: AsyncGateBox?,
        shouldThrow: Bool = false,
        snapshotOverride: AudioStateSnapshot? = nil
    ) {
        deviceMuteGates[index] = waitGate
        deviceMuteEnteredGates[index] = enteredGate
        if shouldThrow { deviceMuteThrowCalls.insert(index) } else { deviceMuteThrowCalls.remove(index) }
        deviceMuteSnapshotOverrides[index] = snapshotOverride
    }

    func configureAppMuteCall(
        index: Int,
        waitGate: AsyncGateBox?,
        enteredGate: AsyncGateBox?,
        shouldThrow: Bool = false,
        snapshotOverride: AudioStateSnapshot? = nil
    ) {
        appMuteGates[index] = waitGate
        appMuteEnteredGates[index] = enteredGate
        if shouldThrow { appMuteThrowCalls.insert(index) } else { appMuteThrowCalls.remove(index) }
        appMuteSnapshotOverrides[index] = snapshotOverride
    }

    func currentSnapshot() async -> AudioStateSnapshot {
        if let pending = pendingSnapshotAfterDefault {
            return pending
        }
        if let override = activeMuteSnapshot {
            return override
        }
        let outputs = snapshot.outputDevices.map { dev in
            AudioDeviceInfo(
                id: dev.id,
                uid: dev.uid,
                name: dev.name,
                direction: dev.direction,
                transport: dev.transport,
                volume: staleVolumeForCurrentSnapshot ?? dev.volume,
                isMuted: dev.isMuted,
                isDefault: dev.isDefault,
                sampleRateHz: dev.sampleRateHz,
                volumeControl: dev.volumeControl,
                canMute: dev.canMute
            )
        }
        let apps = snapshot.appChannels.map { app in
            AppAudioChannel(
                pid: app.pid,
                bundleID: app.bundleID,
                name: app.name,
                gain: staleAppGainForCurrentSnapshot ?? app.gain,
                isMuted: app.isMuted,
                appBundlePath: app.appBundlePath,
                isTapMounted: app.isTapMounted,
                isRunningOutput: app.isRunningOutput
            )
        }
        return AudioStateSnapshot(
            outputDevices: outputs,
            inputDevices: snapshot.inputDevices,
            appChannels: apps,
            rememberedVolumesByUID: snapshot.rememberedVolumesByUID,
            isVolumeMemoryEnabled: snapshot.isVolumeMemoryEnabled,
            capturePermissionState: snapshot.capturePermissionState,
            activeTapCount: snapshot.activeTapCount,
            updateSource: currentSnapshotUpdateSource,
            updatedAt: Date()
        )
    }

    func refreshDevices() async -> AudioStateSnapshot {
        let entered = refreshDevicesEnteredGate
        let gate = refreshDevicesGate
        entered?.open()
        if let gate {
            await gate.wait()
        }
        if let refreshDevicesResult {
            return refreshDevicesResult
        }
        return await currentSnapshot()
    }

    func listDevices(direction: AudioDeviceDirection) async throws -> [AudioDeviceInfo] {
        direction == .output ? snapshot.outputDevices : snapshot.inputDevices
    }

    func setDefaultDevice(uid: String, direction: AudioDeviceDirection) async throws {
        if direction == .output {
            setDefaultOutputCallCount += 1
            let entered = defaultOutputEnteredGates[uid]
            let gate = defaultOutputGates[uid]
            entered?.open()
            if let gate {
                await gate.wait()
            }
            if defaultOutputThrowUIDs.contains(uid) {
                if let snap = defaultOutputSnapshotOverrides[uid] {
                    pendingSnapshotAfterDefault = snap
                }
                throw FormaError.hardwareIOFailed(component: "audio", code: -1, message: "模拟输出设备切换失败: \(uid)")
            }
            if let snap = defaultOutputSnapshotOverrides[uid] {
                snapshot = snap
                pendingSnapshotAfterDefault = snap
            }
        } else {
            setDefaultInputCallCount += 1
            let entered = defaultInputEnteredGates[uid]
            let gate = defaultInputGates[uid]
            entered?.open()
            if let gate {
                await gate.wait()
            }
            if defaultInputThrowUIDs.contains(uid) {
                if let snap = defaultInputSnapshotOverrides[uid] {
                    pendingSnapshotAfterDefault = snap
                }
                throw FormaError.hardwareIOFailed(component: "audio", code: -1, message: "模拟输入设备切换失败: \(uid)")
            }
            if let snap = defaultInputSnapshotOverrides[uid] {
                snapshot = snap
                pendingSnapshotAfterDefault = snap
            }
        }
    }

    func setDeviceVolume(_ volume: Double, deviceUID: String) async throws {
        let outputs = snapshot.outputDevices.map { dev in
            guard dev.uid == deviceUID else { return dev }
            return AudioDeviceInfo(
                id: dev.id,
                uid: dev.uid,
                name: dev.name,
                direction: dev.direction,
                transport: dev.transport,
                volume: volume,
                isMuted: dev.isMuted,
                isDefault: dev.isDefault,
                sampleRateHz: dev.sampleRateHz,
                volumeControl: dev.volumeControl,
                canMute: dev.canMute
            )
        }
        snapshot = AudioStateSnapshot(
            outputDevices: outputs,
            inputDevices: snapshot.inputDevices,
            appChannels: snapshot.appChannels,
            rememberedVolumesByUID: snapshot.rememberedVolumesByUID,
            isVolumeMemoryEnabled: snapshot.isVolumeMemoryEnabled,
            capturePermissionState: snapshot.capturePermissionState,
            activeTapCount: snapshot.activeTapCount,
            updateSource: .userSlider
        )
    }

    func setDeviceMuted(_ muted: Bool, deviceUID: String) async throws {
        try await setDeviceMuted(muted, deviceUID: deviceUID, direction: .output)
    }

    func setDeviceMuted(_ muted: Bool, deviceUID: String, direction: AudioDeviceDirection) async throws {
        setDeviceMutedCallCount += 1
        let idx = setDeviceMutedCallCount
        let entered = deviceMuteEnteredGates[idx]
        let gate = deviceMuteGates[idx]
        entered?.open()
        if let gate {
            await gate.wait()
        }
        if deviceMuteThrowCalls.contains(idx) {
            throw FormaError.hardwareIOFailed(component: "audio", code: -1, message: "模拟设备静音失败 #\(idx)")
        }
        if let override = deviceMuteSnapshotOverrides[idx] {
            pendingSnapshotAfterDefault = nil
            activeMuteSnapshot = override
            snapshot = override
            return
        }
        let outputs = snapshot.outputDevices.map { dev in
            guard direction == .output, dev.uid == deviceUID else { return dev }
            return AudioDeviceInfo(
                id: dev.id,
                uid: dev.uid,
                name: dev.name,
                direction: dev.direction,
                transport: dev.transport,
                volume: staleVolumeForCurrentSnapshot ?? dev.volume,
                isMuted: muted,
                isDefault: dev.isDefault,
                sampleRateHz: dev.sampleRateHz,
                volumeControl: dev.volumeControl,
                canMute: dev.canMute
            )
        }
        snapshot = AudioStateSnapshot(
            outputDevices: outputs,
            inputDevices: snapshot.inputDevices,
            appChannels: snapshot.appChannels,
            rememberedVolumesByUID: snapshot.rememberedVolumesByUID,
            isVolumeMemoryEnabled: snapshot.isVolumeMemoryEnabled,
            capturePermissionState: snapshot.capturePermissionState,
            activeTapCount: snapshot.activeTapCount,
            updateSource: currentSnapshotUpdateSource
        )
    }

    func listAppAudioChannels() async throws -> [AppAudioChannel] {
        snapshot.appChannels
    }

    func setAppAudioGain(_ gain: Double, pid: Int32) async throws {
        let apps = snapshot.appChannels.map { app in
            guard app.pid == pid else { return app }
            return AppAudioChannel(
                pid: app.pid,
                bundleID: app.bundleID,
                name: app.name,
                gain: gain,
                isMuted: app.isMuted,
                appBundlePath: app.appBundlePath,
                isTapMounted: app.isTapMounted,
                isRunningOutput: app.isRunningOutput
            )
        }
        snapshot = AudioStateSnapshot(
            outputDevices: snapshot.outputDevices,
            inputDevices: snapshot.inputDevices,
            appChannels: apps,
            rememberedVolumesByUID: snapshot.rememberedVolumesByUID,
            isVolumeMemoryEnabled: snapshot.isVolumeMemoryEnabled,
            capturePermissionState: snapshot.capturePermissionState,
            activeTapCount: snapshot.activeTapCount,
            updateSource: .userSlider
        )
    }

    func setAppAudioMuted(_ muted: Bool, pid: Int32) async throws {
        setAppMutedCallCount += 1
        let idx = setAppMutedCallCount
        let entered = appMuteEnteredGates[idx]
        let gate = appMuteGates[idx]
        entered?.open()
        if let gate {
            await gate.wait()
        }
        if appMuteThrowCalls.contains(idx) {
            throw FormaError.hardwareIOFailed(component: "audio", code: -1, message: "模拟应用静音失败 #\(idx)")
        }
        if let override = appMuteSnapshotOverrides[idx] {
            pendingSnapshotAfterDefault = nil
            activeMuteSnapshot = override
            snapshot = override
            return
        }
        let apps = snapshot.appChannels.map { app in
            guard app.pid == pid else { return app }
            return AppAudioChannel(
                pid: app.pid,
                bundleID: app.bundleID,
                name: app.name,
                gain: staleAppGainForCurrentSnapshot ?? app.gain,
                isMuted: muted,
                appBundlePath: app.appBundlePath,
                isTapMounted: app.isTapMounted,
                isRunningOutput: app.isRunningOutput
            )
        }
        snapshot = AudioStateSnapshot(
            outputDevices: snapshot.outputDevices,
            inputDevices: snapshot.inputDevices,
            appChannels: apps,
            rememberedVolumesByUID: snapshot.rememberedVolumesByUID,
            isVolumeMemoryEnabled: snapshot.isVolumeMemoryEnabled,
            capturePermissionState: snapshot.capturePermissionState,
            activeTapCount: snapshot.activeTapCount,
            updateSource: currentSnapshotUpdateSource
        )
    }

    func setVolumeMemoryEnabled(_ enabled: Bool) async {
        snapshot = AudioStateSnapshot(
            outputDevices: snapshot.outputDevices,
            inputDevices: snapshot.inputDevices,
            appChannels: snapshot.appChannels,
            rememberedVolumesByUID: snapshot.rememberedVolumesByUID,
            isVolumeMemoryEnabled: enabled,
            capturePermissionState: snapshot.capturePermissionState,
            activeTapCount: snapshot.activeTapCount,
            updateSource: currentSnapshotUpdateSource
        )
    }
}

private actor ControllableThermalController: ThermalControlling {
    var mode: ThermalControlMode = .systemAuto
    var helper: HelperStatus
    var fans: [FanReading]
    var setModeGatesByCall: [Int: AsyncGateBox] = [:]
    var setModeEnteredByCall: [Int: AsyncGateBox] = [:]
    private var setModeCalls = 0
    private(set) var recordedModes: [ThermalControlMode] = []

    init(helper: HelperStatus = .connected, fans: [FanReading]) {
        self.helper = helper
        self.fans = fans
    }

    func configureSetModeCall(index: Int, waitGate: AsyncGateBox?, enteredGate: AsyncGateBox?) {
        setModeGatesByCall[index] = waitGate
        setModeEnteredByCall[index] = enteredGate
    }

    func readSnapshot() async throws -> ThermalSnapshot {
        await currentSnapshot()
    }

    func currentSnapshot() async -> ThermalSnapshot {
        ThermalSnapshot(
            sensors: [ThermalSensorReading(id: "Tp01", label: "CPU P1", celsius: 55.0, category: .cpu, source: .smc)],
            fans: fans,
            mode: mode,
            helperStatus: helper,
            smcConnected: true
        )
    }

    func setMode(_ mode: ThermalControlMode) async throws {
        setModeCalls += 1
        let idx = setModeCalls
        recordedModes.append(mode)
        let entered = setModeEnteredByCall[idx]
        let gate = setModeGatesByCall[idx]
        entered?.open()
        if let gate {
            await gate.wait()
        }
        self.mode = mode
    }

    func restoreSystemAutoControl() async throws {
        recordedModes.append(.systemAuto)
        self.mode = .systemAuto
    }
}

// MARK: - Helpers

private func makeIsolatedDefaults(_ label: String) -> (UserDefaults, String) {
    let suite = "com.forma.tests.uiux010.\(label).\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    return (defaults, suite)
}

private func makeStubProbe(model: String, fanCount: Int? = 1) -> SystemCapabilityProbe {
    var source = CapabilityProbeDataSource.live
    source.readMachineModel = { model }
    source.readChipName = { "Apple M4" }
    source.readMacOSVersion = { "26.0" }
    source.readCoreTopology = { .init(performanceCoreCount: 4, efficiencyCoreCount: 6) }
    source.readMemoryBytes = { 25_769_803_776 }
    source.readHasBattery = { false }
    source.readFanCount = { fanCount }
    source.readDisplays = {
        [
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
        ]
    }
    source.readAudioSummary = { .init(inputCount: 1, outputCount: 2) }
    source.readSMCEndpointDetected = { true }
    source.readDDCServiceProxyDetected = { true }
    source.readAccessibilityGranted = { true }
    source.readHelperStatus = { .connected }
    return SystemCapabilityProbe(dataSource: source)
}

private func makeAudioSnapshot(
    defaultOutputUID: String = "dev-a",
    outputVolume: Double = 0.40,
    outputMuted: Bool = false,
    defaultInputUID: String = "mic-a",
    appGain: Double = 0.40,
    appMuted: Bool = false,
    source: AudioUpdateSource = .hardwareEvent
) -> AudioStateSnapshot {
    AudioStateSnapshot(
        outputDevices: [
            AudioDeviceInfo(id: 1, uid: "dev-a", name: "Speaker A", direction: .output, transport: .builtIn, volume: outputVolume, isMuted: outputMuted, isDefault: defaultOutputUID == "dev-a"),
            AudioDeviceInfo(id: 2, uid: "dev-b", name: "Speaker B", direction: .output, transport: .bluetooth, volume: outputVolume, isMuted: outputMuted, isDefault: defaultOutputUID == "dev-b"),
            AudioDeviceInfo(id: 3, uid: "dev-c", name: "Speaker C", direction: .output, transport: .usb, volume: outputVolume, isMuted: outputMuted, isDefault: defaultOutputUID == "dev-c")
        ],
        inputDevices: [
            AudioDeviceInfo(id: 11, uid: "mic-a", name: "Mic A", direction: .input, transport: .builtIn, volume: 0.5, isMuted: false, isDefault: defaultInputUID == "mic-a"),
            AudioDeviceInfo(id: 12, uid: "mic-b", name: "Mic B", direction: .input, transport: .usb, volume: 0.5, isMuted: false, isDefault: defaultInputUID == "mic-b"),
            AudioDeviceInfo(id: 13, uid: "mic-c", name: "Mic C", direction: .input, transport: .bluetooth, volume: 0.5, isMuted: false, isDefault: defaultInputUID == "mic-c")
        ],
        appChannels: [
            AppAudioChannel(pid: 999, bundleID: "com.example.player", name: "Player", gain: appGain, isMuted: appMuted, isTapMounted: true, isRunningOutput: true)
        ],
        updateSource: source
    )
}

private func waitUntil(
    timeout: Duration = .seconds(2),
    _ condition: @MainActor @escaping () -> Bool
) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while ContinuousClock.now < deadline {
        if await condition() {
            return true
        }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await condition()
}

// MARK: - UIUX-010 Regression Suite

@Suite("UIUX-010 Slider Shields, Probe Cancellation, Thermal Micro-Fixes & Preset ID Migration")
struct UIStateHardeningRegressionTests {
    @Test("A1.4: refreshCapabilities cancelled mid-flight or superseded by reprobeDisplays leaves zero dirty writes")
    @MainActor
    func probeCancellationAndReprobeSupersedeZeroDirtyWrites() async {
        // Case A: Cancelled mid-flight by prepareForSystemTermination()
        let (defaultsA, suiteA) = makeIsolatedDefaults("probe-cancel")
        defer { defaultsA.removePersistentDomain(forName: suiteA) }

        let displayA = ControllableDisplayController()
        let audioA = ControllableAudioController(initial: makeAudioSnapshot(outputVolume: 0.11))
        let refreshEntered = AsyncGateBox()
        let refreshWait = AsyncGateBox()
        await audioA.setRefreshDevicesHooks(
            waitGate: refreshWait,
            enteredGate: refreshEntered,
            result: makeAudioSnapshot(outputVolume: 0.99)
        )

        let appStateA = FormaAppState(
            probe: makeStubProbe(model: "StaleMac"),
            displayController: displayA,
            audioController: audioA,
            userDefaults: defaultsA
        )
        try? await Task.sleep(for: .milliseconds(25))
        appStateA.refreshCapabilities()
        await refreshEntered.wait()

        // Cancel in-flight refresh before refreshDevices returns
        appStateA.prepareForSystemTermination()
        refreshWait.open()
        try? await Task.sleep(for: .milliseconds(35))

        #expect(appStateA.capabilities == nil)
        #expect(appStateA.lastProbedAt == nil)
        #expect(appStateA.audioSnapshot.defaultOutputDevice?.volume == 0.11)

        // Case B: refreshCapabilities superseded by reprobeDisplays -> stale gen 1 cannot overwrite gen 2
        let (defaultsB, suiteB) = makeIsolatedDefaults("probe-supersede")
        defer { defaultsB.removePersistentDomain(forName: suiteB) }

        let displayB = ControllableDisplayController()
        let audioB = ControllableAudioController(initial: makeAudioSnapshot(outputVolume: 0.22))
        let permEntered = AsyncGateBox()
        let permWait = AsyncGateBox()
        await displayB.setProbeConfig(brightness: 0.15)
        await displayB.setRefreshPermissionsHooks(waitGate: permWait, enteredGate: permEntered)

        let appStateB = FormaAppState(
            probe: makeStubProbe(model: "SupersededMac"),
            displayController: displayB,
            audioController: audioB,
            userDefaults: defaultsB
        )
        try? await Task.sleep(for: .milliseconds(25))
        appStateB.refreshCapabilities()
        await permEntered.wait()

        // Clear hooks for gen 2 reprobeDisplays so gen 2 finishes first with newer state
        await displayB.setRefreshPermissionsHooks(waitGate: nil, enteredGate: nil)
        await displayB.setProbeConfig(brightness: 0.77)
        await audioB.setRefreshDevicesHooks(
            waitGate: nil,
            enteredGate: nil,
            result: makeAudioSnapshot(outputVolume: 0.77)
        )
        appStateB.reprobeDisplays()

        let gen2Finished = await waitUntil {
            appStateB.isReprobingDisplays == false && appStateB.capabilities != nil
        }
        #expect(gen2Finished == true)
        #expect(appStateB.displaySnapshots[101]?.brightness == 0.77)
        #expect(appStateB.audioSnapshot.defaultOutputDevice?.volume == 0.77)

        // Now let stale gen 1 finish; it MUST drop all writes
        await audioB.setRefreshDevicesHooks(
            waitGate: nil,
            enteredGate: nil,
            result: makeAudioSnapshot(outputVolume: 0.12)
        )
        await displayB.setProbeConfig(brightness: 0.12)
        permWait.open()
        try? await Task.sleep(for: .milliseconds(45))

        #expect(appStateB.displaySnapshots[101]?.brightness == 0.77)
        #expect(appStateB.audioSnapshot.defaultOutputDevice?.volume == 0.77)
        #expect(appStateB.isProbing == false)
        #expect(appStateB.isReprobingDisplays == false)

        // Case C: reprobeDisplays superseded by refreshCapabilities -> gen 1 cannot overwrite gen 2 or leave isReprobingDisplays stuck
        let dispEntered = AsyncGateBox()
        let dispWait = AsyncGateBox()
        await displayB.setRefreshDisplaysHooks(waitGate: dispWait, enteredGate: dispEntered)
        await displayB.setProbeConfig(brightness: 0.19)
        await audioB.setRefreshDevicesHooks(
            waitGate: nil,
            enteredGate: nil,
            result: makeAudioSnapshot(outputVolume: 0.19)
        )
        appStateB.reprobeDisplays()
        await dispEntered.wait()
        #expect(appStateB.isReprobingDisplays == true)

        await displayB.setRefreshDisplaysHooks(waitGate: nil, enteredGate: nil)
        await displayB.setProbeConfig(brightness: 0.84)
        await audioB.setRefreshDevicesHooks(
            waitGate: nil,
            enteredGate: nil,
            result: makeAudioSnapshot(outputVolume: 0.84)
        )
        appStateB.refreshCapabilities()
        let genCFinished = await waitUntil {
            appStateB.isProbing == false && appStateB.displaySnapshots[101]?.brightness == 0.84
        }
        #expect(genCFinished == true)
        #expect(appStateB.isReprobingDisplays == false)

        // Release stale reprobeDisplays
        await displayB.setProbeConfig(brightness: 0.19)
        await audioB.setRefreshDevicesHooks(
            waitGate: nil,
            enteredGate: nil,
            result: makeAudioSnapshot(outputVolume: 0.19)
        )
        dispWait.open()
        try? await Task.sleep(for: .milliseconds(45))

        #expect(appStateB.displaySnapshots[101]?.brightness == 0.84)
        #expect(appStateB.audioSnapshot.defaultOutputDevice?.volume == 0.84)
        #expect(appStateB.isReprobingDisplays == false)

        appStateB.prepareForSystemTermination()
    }

    @Test("A1.3: Active drag and cooldown sliders do not bounce back during mute or snapshot refresh callbacks")
    @MainActor
    func sliderShieldsProtectDisplayAndAudioAgainstAsyncCallbacks() async {
        let (defaults, suite) = makeIsolatedDefaults("slider-shields")
        defer { defaults.removePersistentDomain(forName: suite) }

        let display = ControllableDisplayController()
        let audio = ControllableAudioController(initial: makeAudioSnapshot(defaultOutputUID: "dev-a", outputVolume: 0.40, appGain: 0.40))
        let appState = FormaAppState(
            probe: makeStubProbe(model: "ShieldMac"),
            displayController: display,
            audioController: audio,
            userDefaults: defaults,
            sliderSettleDuration: .milliseconds(450)
        )
        appState.refreshCapabilities()
        let ready = await waitUntil {
            appState.displaySnapshots[101] != nil && appState.audioSnapshot.defaultOutputDevice != nil
        }
        #expect(ready == true)

        // 1. Display brightness actively dragging + toggleDisplayMute returning stale .hardwareProbe brightness
        await display.setStaleReadBrightnessOverride(0.25)
        appState.setSliderEditing(true, field: .brightness, for: 101)
        appState.setDisplayBrightness(0.88, for: 101)
        appState.toggleDisplayMute(for: 101)
        try? await Task.sleep(for: .milliseconds(35))
        #expect(appState.displaySnapshots[101]?.brightness == 0.88)
        #expect(appState.displaySnapshots[101]?.isMuted == true)

        // 2. Display brightness released (still inside 450ms cooldown) + confirmSwitchInputSource returning stale .hardwareProbe
        appState.setSliderEditing(false, field: .brightness, for: 101)
        appState.setInputSourceDraft(0x0F, for: 101)
        appState.confirmSwitchInputSource(for: 101)
        try? await Task.sleep(for: .milliseconds(35))
        #expect(appState.displaySnapshots[101]?.brightness == 0.88)

        // 3. Audio output & app channel actively dragging + toggleAudioDeviceMute & setAudioVolumeMemoryEnabled returning stale .hardwareEvent
        await audio.setStaleOverrides(volume: 0.31, appGain: 0.29, source: .hardwareEvent)
        appState.setAudioDeviceSliderEditing(true, deviceUID: "dev-a", direction: .output)
        appState.setAudioDeviceVolume(0.82, deviceUID: "dev-a", direction: .output)
        appState.setAppChannelSliderEditing(true, pid: 999)
        appState.setAppChannelGain(0.73, pid: 999)

        appState.toggleAudioDeviceMute(deviceUID: "dev-a", direction: .output)
        try? await Task.sleep(for: .milliseconds(35))
        #expect(appState.audioSnapshot.defaultOutputDevice?.volume == 0.82)
        #expect(appState.audioSnapshot.appChannels.first?.gain == 0.73)

        // Release both into cooldown and trigger pull callback returning stale .hardwareEvent values
        appState.setAudioDeviceSliderEditing(false, deviceUID: "dev-a", direction: .output)
        appState.setAppChannelSliderEditing(false, pid: 999)
        appState.setAudioVolumeMemoryEnabled(false)
        try? await Task.sleep(for: .milliseconds(35))
        #expect(appState.audioSnapshot.defaultOutputDevice?.volume == 0.82)
        #expect(appState.audioSnapshot.appChannels.first?.gain == 0.73)

        // 4. Explicit single-app reset clears that PID's shield while preserving output slider cooldown shield
        await audio.setStaleOverrides(volume: 0.21, appGain: nil, source: .hardwareEvent)
        appState.resetSingleAppChannel(pid: 999)
        try? await Task.sleep(for: .milliseconds(35))
        #expect(appState.audioSnapshot.appChannels.first?.gain == 1.0)
        #expect(appState.audioSnapshot.defaultOutputDevice?.volume == 0.82)

        appState.prepareForSystemTermination()
    }

    @Test("A1.3: Consecutive device switches and mute toggles discard stale out-of-order responses and errors")
    @MainActor
    func outOfOrderDeviceSwitchesAndMuteTogglesAreDropped() async {
        let (defaults, suite) = makeIsolatedDefaults("gen-guards")
        defer { defaults.removePersistentDomain(forName: suite) }

        let display = ControllableDisplayController()
        let audio = ControllableAudioController(initial: makeAudioSnapshot(defaultOutputUID: "dev-a", defaultInputUID: "mic-a"))
        let appState = FormaAppState(
            probe: makeStubProbe(model: "GenMac"),
            displayController: display,
            audioController: audio,
            userDefaults: defaults
        )
        appState.refreshCapabilities()
        let ready = await waitUntil {
            appState.displaySnapshots[101] != nil && appState.audioSnapshot.defaultOutputDevice != nil
        }
        #expect(ready == true)

        // 1. Default output device: dev-b (slow + error/stale) vs dev-c (fast + succeeds)
        let outBEntered = AsyncGateBox()
        let outBWait = AsyncGateBox()
        await audio.configureDefaultOutput(
            uid: "dev-b",
            waitGate: outBWait,
            enteredGate: outBEntered,
            shouldThrow: true,
            snapshotOverride: makeAudioSnapshot(defaultOutputUID: "dev-b", outputVolume: 0.11)
        )
        await audio.configureDefaultOutput(
            uid: "dev-c",
            waitGate: nil,
            enteredGate: nil,
            snapshotOverride: makeAudioSnapshot(defaultOutputUID: "dev-c", outputVolume: 0.66)
        )

        appState.selectDefaultOutputDevice(uid: "dev-b")
        await outBEntered.wait()
        appState.selectDefaultOutputDevice(uid: "dev-c")

        let outCSwitched = await waitUntil {
            appState.audioSnapshot.defaultOutputDevice?.uid == "dev-c"
                && appState.audioSnapshot.defaultOutputDevice?.volume == 0.66
        }
        #expect(outCSwitched == true)

        outBWait.open()
        try? await Task.sleep(for: .milliseconds(35))
        #expect(appState.audioSnapshot.defaultOutputDevice?.uid == "dev-c")
        #expect(appState.audioErrorMessage == nil)

        // 2. Default input device: mic-b (slow + stale) vs mic-c (fast + succeeds)
        let inBEntered = AsyncGateBox()
        let inBWait = AsyncGateBox()
        await audio.configureDefaultInput(
            uid: "mic-b",
            waitGate: inBWait,
            enteredGate: inBEntered,
            shouldThrow: true,
            snapshotOverride: makeAudioSnapshot(defaultOutputUID: "dev-c", outputVolume: 0.66, defaultInputUID: "mic-b")
        )
        await audio.configureDefaultInput(
            uid: "mic-c",
            waitGate: nil,
            enteredGate: nil,
            snapshotOverride: makeAudioSnapshot(defaultOutputUID: "dev-c", outputVolume: 0.66, defaultInputUID: "mic-c")
        )

        appState.selectDefaultInputDevice(uid: "mic-b")
        await inBEntered.wait()
        appState.selectDefaultInputDevice(uid: "mic-c")

        let inCSwitched = await waitUntil {
            appState.audioSnapshot.defaultInputDevice?.uid == "mic-c"
        }
        #expect(inCSwitched == true)

        inBWait.open()
        try? await Task.sleep(for: .milliseconds(35))
        #expect(appState.audioSnapshot.defaultInputDevice?.uid == "mic-c")
        #expect(appState.audioErrorMessage == nil)

        // 3. Display mute: call 1 (slow, stale muted=true) vs call 2 (fast, muted=false)
        let dispMute1Entered = AsyncGateBox()
        let dispMute1Wait = AsyncGateBox()
        await display.configureSetMutedCall(
            index: 1,
            waitGate: dispMute1Wait,
            enteredGate: dispMute1Entered,
            shouldThrow: true,
            snapshotAfterCall: DisplayControlSnapshot(displayID: 101, controlMode: .hardwareDDC, brightness: 0.5, isMuted: true)
        )
        await display.configureSetMutedCall(
            index: 2,
            waitGate: nil,
            enteredGate: nil,
            snapshotAfterCall: DisplayControlSnapshot(displayID: 101, controlMode: .hardwareDDC, brightness: 0.5, isMuted: false)
        )

        appState.toggleDisplayMute(for: 101)
        await dispMute1Entered.wait()
        appState.toggleDisplayMute(for: 101)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(appState.displaySnapshots[101]?.isMuted == false)

        dispMute1Wait.open()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(appState.displaySnapshots[101]?.isMuted == false)
        #expect(appState.displayErrorMessage == nil)

        // 4. Audio device mute: call 1 (slow, stale muted=true) vs call 2 (fast, muted=false)
        let audMute1Entered = AsyncGateBox()
        let audMute1Wait = AsyncGateBox()
        await audio.configureDeviceMuteCall(
            index: 1,
            waitGate: audMute1Wait,
            enteredGate: audMute1Entered,
            shouldThrow: true,
            snapshotOverride: makeAudioSnapshot(defaultOutputUID: "dev-c", outputVolume: 0.66, outputMuted: true, defaultInputUID: "mic-c")
        )
        await audio.configureDeviceMuteCall(
            index: 2,
            waitGate: nil,
            enteredGate: nil,
            snapshotOverride: makeAudioSnapshot(defaultOutputUID: "dev-c", outputVolume: 0.66, outputMuted: false, defaultInputUID: "mic-c")
        )
        appState.toggleAudioDeviceMute(deviceUID: "dev-c", direction: .output)
        await audMute1Entered.wait()
        appState.toggleAudioDeviceMute(deviceUID: "dev-c", direction: .output)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(appState.audioSnapshot.defaultOutputDevice?.isMuted == false)

        audMute1Wait.open()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(appState.audioSnapshot.defaultOutputDevice?.isMuted == false)
        #expect(appState.audioErrorMessage == nil)

        // 5. App channel mute: call 1 (slow, stale error/muted=true) vs call 2 (fast, muted=false)
        let appMute1Entered = AsyncGateBox()
        let appMute1Wait = AsyncGateBox()
        await audio.configureAppMuteCall(
            index: 1,
            waitGate: appMute1Wait,
            enteredGate: appMute1Entered,
            shouldThrow: true,
            snapshotOverride: makeAudioSnapshot(defaultOutputUID: "dev-c", outputVolume: 0.66, outputMuted: false, defaultInputUID: "mic-c", appGain: 0.40, appMuted: true)
        )
        await audio.configureAppMuteCall(
            index: 2,
            waitGate: nil,
            enteredGate: nil,
            snapshotOverride: makeAudioSnapshot(defaultOutputUID: "dev-c", outputVolume: 0.66, outputMuted: false, defaultInputUID: "mic-c", appGain: 0.40, appMuted: false)
        )
        appState.toggleAppChannelMute(pid: 999)
        await appMute1Entered.wait()
        appState.toggleAppChannelMute(pid: 999)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(appState.audioSnapshot.appChannels.first?.isMuted == false)

        appMute1Wait.open()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(appState.audioSnapshot.appChannels.first?.isMuted == false)
        #expect(appState.audioErrorMessage == nil)

        appState.prepareForSystemTermination()
    }

    @Test("A1.9: Queued thermal mode switches skip intermediate tab/notice flash and queueing .systemAuto clears stale alerts immediately")
    @MainActor
    func queuedThermalModeSkipsIntermediateStateAndAutoClearsAlerts() async {
        let (defaults, suite) = makeIsolatedDefaults("thermal-queue")
        defer { defaults.removePersistentDomain(forName: suite) }

        let fan = FanReading(index: 0, currentRPM: 1500, minimumSafeRPM: 1000, maximumSafeRPM: 4900, targetRPM: 1500)
        let thermal = ControllableThermalController(helper: .connected, fans: [fan])
        let call1Entered = AsyncGateBox()
        let call1Wait = AsyncGateBox()
        await thermal.configureSetModeCall(index: 1, waitGate: call1Wait, enteredGate: call1Entered)

        let appState = FormaAppState(thermalController: thermal, userDefaults: defaults)
        try? await Task.sleep(for: .milliseconds(25))
        appState.thermalCurveEditor.selectedPanelTab = .systemAuto

        // Seed stale fallback notice and start fixedRPM(2400)
        appState.applyIncomingThermalSnapshot(
            ThermalSnapshot(
                sensors: [],
                fans: [fan],
                mode: .systemAuto,
                helperStatus: .connected,
                lastAutoFallbackNotice: "旧回退告警"
            )
        )
        #expect(appState.thermalAutoFallbackNotice == "旧回退告警")

        appState.applyThermalControlMode(.fixedRPM(2400))
        await call1Entered.wait()

        // While fixedRPM(2400) is still in-flight, queue .systemAuto -> stale alert must clear synchronously!
        appState.applyThermalControlMode(.systemAuto)
        #expect(appState.thermalAutoFallbackNotice == nil)
        #expect(appState.thermalErrorMessage == nil)

        // Now let fixedRPM(2400) return -> queued .systemAuto runs, intermediate .fixedRPM tab/notice must not stick
        call1Wait.open()
        let settled = await waitUntil {
            appState.isApplyingThermalMode == false && appState.thermalSnapshot.mode == .systemAuto
        }
        #expect(settled == true)
        #expect(appState.thermalCurveEditor.selectedPanelTab == .systemAuto)
        #expect(appState.thermalStatusNotice == "温控模式已切换为：系统自动温控")

        // Also test fixedRPM -> queued maxPerformance preset (tab must land on .smartCurve, notice must say 中文)
        let call2Entered = AsyncGateBox()
        let call2Wait = AsyncGateBox()
        await thermal.configureSetModeCall(index: 2, waitGate: call2Wait, enteredGate: call2Entered)
        let initialRPM = appState.fixedFanTargetRPM
        appState.applyThermalControlMode(.fixedRPM(2600))
        await call2Entered.wait()
        appState.applyThermalControlMode(.preset(ThermalPresetID.maxPerformance))
        call2Wait.open()

        let settled2 = await waitUntil {
            appState.isApplyingThermalMode == false
                && appState.thermalSnapshot.mode == .preset(ThermalPresetID.maxPerformance)
        }
        #expect(settled2 == true)
        #expect(appState.thermalCurveEditor.selectedPanelTab == .smartCurve)
        #expect(appState.fixedFanTargetRPM == initialRPM)
        #expect(appState.thermalStatusNotice == "温控模式已切换为：预设：高负载开发")

        appState.prepareForSystemTermination()
    }

    @Test("A1.11 & A2.1: Unprobed/fanless machines do not report missing thermal helper; multi-fan fixed RPM intersects safe bounds")
    @MainActor
    func fanlessPermissionReadinessAndMultiFanRangeAggregation() async {
        // 1. Unprobed (capabilities == nil, fans empty, helper .notInstalled) -> no false warning
        let (defaults1, suite1) = makeIsolatedDefaults("fanless-unprobed")
        defer { defaults1.removePersistentDomain(forName: suite1) }
        let unprobedThermal = ControllableThermalController(helper: .notInstalled, fans: [])
        let unprobedState = FormaAppState(thermalController: unprobedThermal, userDefaults: defaults1)
        #expect(unprobedState.isThermalHelperPermissionReady == true)

        // 2. Probed fanless (fanCount == 0, fans empty, helper .notInstalled) -> no false warning
        let (defaults2, suite2) = makeIsolatedDefaults("fanless-probed")
        defer { defaults2.removePersistentDomain(forName: suite2) }
        let fanlessState = FormaAppState(
            probe: makeStubProbe(model: "MacBookAir", fanCount: 0),
            thermalController: unprobedThermal,
            userDefaults: defaults2
        )
        fanlessState.refreshCapabilities()
        let fanlessReady = await waitUntil { fanlessState.capabilities != nil }
        #expect(fanlessReady == true)
        #expect(fanlessState.isThermalHelperPermissionReady == true)

        // 3. Probed 1-fan machine without helper -> accurately reports NOT ready
        let (defaults3, suite3) = makeIsolatedDefaults("single-fan-missing")
        defer { defaults3.removePersistentDomain(forName: suite3) }
        let fanState = FormaAppState(
            probe: makeStubProbe(model: "MacBookPro", fanCount: 1),
            thermalController: unprobedThermal,
            userDefaults: defaults3
        )
        fanState.refreshCapabilities()
        let fanReady = await waitUntil { fanState.capabilities != nil }
        #expect(fanReady == true)
        #expect(fanState.isThermalHelperPermissionReady == false)

        // 4. Multi-fan safe intersection in setFixedFanTargetRPMDraft
        let dualFans = [
            FanReading(index: 0, currentRPM: 1800, minimumSafeRPM: 1000, maximumSafeRPM: 4900),
            FanReading(index: 1, currentRPM: 1800, minimumSafeRPM: 1350, maximumSafeRPM: 4300)
        ]
        fanState.applyIncomingThermalSnapshot(
            ThermalSnapshot(sensors: [], fans: dualFans, mode: .systemAuto, helperStatus: .connected)
        )
        fanState.setFixedFanTargetRPMDraft(900)
        #expect(fanState.fixedFanTargetRPM == 1350)
        fanState.setFixedFanTargetRPMDraft(4800)
        #expect(fanState.fixedFanTargetRPM == 4300)
        fanState.setFixedFanTargetRPMDraft(2510)
        #expect(fanState.fixedFanTargetRPM == 2500)

        // Disjoint fan bounds never crash and clamp cleanly to max(minSafe)
        let disjointFans = [
            FanReading(index: 0, currentRPM: 1100, minimumSafeRPM: 1000, maximumSafeRPM: 1200),
            FanReading(index: 1, currentRPM: 2000, minimumSafeRPM: 1500, maximumSafeRPM: 4000)
        ]
        fanState.applyIncomingThermalSnapshot(
            ThermalSnapshot(sensors: [], fans: disjointFans, mode: .systemAuto, helperStatus: .connected)
        )
        fanState.setFixedFanTargetRPMDraft(2000)
        #expect(fanState.fixedFanTargetRPM == 1500)

        unprobedState.prepareForSystemTermination()
        fanlessState.prepareForSystemTermination()
        fanState.prepareForSystemTermination()
    }

    @Test("A3.3: UI preset IDs default to ThermalPresetID, normalize legacy SceneEditorState values, and never leak raw IDs")
    @MainActor
    func uiThermalPresetIDMigrationAndDisplayNames() {
        let (defaults, suite) = makeIsolatedDefaults("preset-id-ui")
        defer { defaults.removePersistentDomain(forName: suite) }

        let editor = SceneEditorState()
        #expect(editor.actionThermalModeSelection == "preset:\(ThermalPresetID.activeCooling)")

        // Legacy Chinese selection and actions normalize cleanly on startEditing
        editor.actionThermalModeSelection = "preset:积极散热"
        let legacyScene = SmartScene(
            name: "旧场景",
            actions: [
                .setThermalMode(.preset("积极散热")),
                .setThermalMode(.preset("高负载开发")),
                .setThermalMode(.preset("静音均衡"))
            ]
        )
        editor.startEditing(legacyScene)
        #expect(editor.actionThermalModeSelection == "preset:\(ThermalPresetID.activeCooling)")
        #expect(editor.actionsDraft == [
            .setThermalMode(.preset(ThermalPresetID.activeCooling)),
            .setThermalMode(.preset(ThermalPresetID.maxPerformance)),
            .setThermalMode(.systemAuto)
        ])

        // Even with empty builtInPresets, displayTitle(for:) must resolve to Chinese display names
        let appState = FormaAppState(userDefaults: defaults)
        appState.thermalCurveEditor.builtInPresets = []
        #expect(appState.displayTitle(for: .preset(ThermalPresetID.activeCooling)) == "预设：积极散热")
        #expect(appState.displayTitle(for: .preset(ThermalPresetID.maxPerformance)) == "预设：高负载开发")
        #expect(appState.displayTitle(for: .preset(ThermalPresetID.legacySilentBalanced)) == "预设：静音均衡")
        #expect(appState.displayTitle(for: .preset(ThermalPresetID.activeCooling)).contains("preset.") == false)

        // Built-in fallback descriptors use canonical ThermalPresetID keys
        let fallbackIDs = ThermalCurveDescriptor.builtInPresetsFallback.map(\.id)
        #expect(fallbackIDs == [ThermalPresetID.activeCooling, ThermalPresetID.maxPerformance])

        appState.prepareForSystemTermination()
    }

    @Test("FIX-010: ThermalControlAndCurveSectionView.isPresetModeActive normalizes legacy Chinese names, whitespace, and English IDs")
    @MainActor
    func curveEditorPresetActiveMatchingNormalizesIDsAndNames() {
        let (defaults, suite) = makeIsolatedDefaults("preset-active-match")
        defer { defaults.removePersistentDomain(forName: suite) }

        let appState = FormaAppState(userDefaults: defaults)
        defer { appState.prepareForSystemTermination() }

        let view = ThermalControlAndCurveSectionView(appState: appState, isConfirmedFanless: false)
        let activeCoolPreset = ThermalCurveDescriptor.builtInPresetsFallback[0]
        let maxPerfPreset = ThermalCurveDescriptor.builtInPresetsFallback[1]
        let legacyIDPreset = ThermalCurveDescriptor(
            id: "积极散热",
            name: "积极散热",
            isBuiltInPreset: true,
            points: activeCoolPreset.points
        )

        func setMode(_ mode: ThermalControlMode) {
            appState.applyIncomingThermalSnapshot(
                ThermalSnapshot(sensors: [], fans: [], mode: mode, helperStatus: .connected)
            )
        }

        for matchingActiveKey in [
            ThermalPresetID.activeCooling,
            "积极散热",
            "  积极散热  ",
            "  \(ThermalPresetID.activeCooling)\n"
        ] {
            setMode(.preset(matchingActiveKey))
            #expect(view.isPresetModeActive(activeCoolPreset) == true)
            #expect(view.isPresetModeActive(legacyIDPreset) == true)
            #expect(view.isPresetModeActive(maxPerfPreset) == false)
        }

        for matchingMaxKey in [
            ThermalPresetID.maxPerformance,
            "高负载开发",
            "\t高负载开发  "
        ] {
            setMode(.preset(matchingMaxKey))
            #expect(view.isPresetModeActive(maxPerfPreset) == true)
            #expect(view.isPresetModeActive(activeCoolPreset) == false)
        }

        for nonMatchingMode in [
            ThermalControlMode.preset("静音均衡"),
            ThermalControlMode.preset(ThermalPresetID.legacySilentBalanced),
            ThermalControlMode.systemAuto,
            ThermalControlMode.customCurve(ThermalPresetID.activeCooling),
            ThermalControlMode.fixedRPM(2000)
        ] {
            setMode(nonMatchingMode)
            #expect(view.isPresetModeActive(activeCoolPreset) == false)
            #expect(view.isPresetModeActive(maxPerfPreset) == false)
        }
    }
}
