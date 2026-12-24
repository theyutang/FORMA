import AppKit
import FormaCore
import Foundation
import os

private struct AudioModuleObserverBox: @unchecked Sendable {
    var willSleepObserver: NSObjectProtocol?
    var didWakeObserver: NSObjectProtocol?
    var displayUpdatesTask: Task<Void, Never>?
    var backendEventsTask: Task<Void, Never>?
    var tapSignalsTask: Task<Void, Never>?
    var wakeRecoveryTask: Task<Void, Never>?
    var serviceRestartTask: Task<Void, Never>?
    var streamGraceSweepTask: Task<Void, Never>?
    var deviceSettleRecheckTask: Task<Void, Never>?
}

public actor FormaAudioModule: FormaModule, AudioControlling {
    private struct DesiredAppMix: Sendable, Equatable {
        var gain: Double
        var isMuted: Bool

        var requiresTap: Bool {
            isMuted || gain < LivePerAppTapEngine.passthroughGainThreshold
        }
    }

    private struct SelfWriteKey: Hashable, Sendable {
        let deviceID: UInt32
        let direction: AudioDeviceDirection
    }

    private struct SelfWriteEchoEntry: Sendable {
        var recentWrittenVolumes: [Double]
        var latestTargetVolume: Double?
        var latestTargetMuted: Bool?
        var expiresAt: ContinuousClock.Instant

        func matchesRecentWrittenVolume(_ candidate: Double?, tolerance: Double = 0.015) -> Bool {
            guard let candidate else { return false }
            return recentWrittenVolumes.contains { abs($0 - candidate) <= tolerance }
        }
    }

    private struct DisplayAudioFingerprint: Sendable, Equatable {
        let volume: Double?
        let isMuted: Bool?
        let supportsHardwareVolume: Bool
        let supportsHardwareMuteCode: Bool

        init(snapshot: DisplayControlSnapshot) {
            self.volume = snapshot.volume
            self.isMuted = snapshot.isMuted
            self.supportsHardwareVolume = snapshot.supportsHardwareVolume
            self.supportsHardwareMuteCode = snapshot.supportsHardwareMuteCode
        }
    }

    public nonisolated let moduleID: FormaModuleID = .audio

    private let eventBus: FormaEventBus
    private let displayController: (any DisplayControlling)?
    private let backend: any AudioHardwareBackend
    private let tapEngine: any AppAudioTapControlling
    private let volumeStore: PerDeviceVolumeStore
    private let sleepWakeCenter: NotificationCenter
    private let wakeRecoveryDelay: Duration
    private let serviceRestartSettleDelay: Duration
    private let selfWriteEchoWindow: Duration
    private let streamStopGraceDuration: Duration
    private let codeSignatureID: String

    private let observerBox = OSAllocatedUnfairLock(initialState: AudioModuleObserverBox())

    private var moduleEnabled = false
    private var currentRuntimeState: ModuleRuntimeState = .stopped
    private var currentSamplingMode: SamplingMode = .idle
    private var isSystemSleeping = false
    private var isRecoveringServiceRestart = false

    private var latestSnapshot = AudioStateSnapshot()
    private var lastKnownDefaultOutputUID: String?
    private var desiredAppMixByPID: [Int32: DesiredAppMix] = [:]
    private var previouslyRunningOutputPIDs: Set<Int32> = []
    private var recentOutputHoldUntilByPID: [Int32: ContinuousClock.Instant] = [:]
    private var selfWriteEchoesByKey: [SelfWriteKey: SelfWriteEchoEntry] = [:]
    private var lastDisplayAudioFingerprintByID: [UInt32: DisplayAudioFingerprint] = [:]
    private var hasConfirmedAudioCaptureInSession = false
    private var currentPermissionState: AudioCapturePermissionState = .standbyNotRequested
    private var stateSubscribers: [UUID: AsyncStream<AudioStateSnapshot>.Continuation] = [:]

    public init(
        eventBus: FormaEventBus = FormaEventBus(),
        displayController: (any DisplayControlling)? = nil,
        userDefaults: UserDefaults = .standard,
        sleepWakeCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        wakeRecoveryDelay: Duration = .milliseconds(500),
        serviceRestartSettleDelay: Duration = .milliseconds(200),
        selfWriteEchoWindow: Duration = .milliseconds(450),
        streamStopGraceDuration: Duration = .milliseconds(1800),
        codeSignatureID: String = PerDeviceVolumeStore.readCurrentProcessCodeSignatureID(),
        backend: any AudioHardwareBackend = LiveCoreAudioBackend(),
        tapEngine: any AppAudioTapControlling = LivePerAppTapEngine()
    ) {
        self.eventBus = eventBus
        self.displayController = displayController
        let store = PerDeviceVolumeStore(userDefaults: userDefaults)
        self.volumeStore = store
        self.sleepWakeCenter = sleepWakeCenter
        self.wakeRecoveryDelay = wakeRecoveryDelay
        self.serviceRestartSettleDelay = serviceRestartSettleDelay
        self.selfWriteEchoWindow = selfWriteEchoWindow
        self.streamStopGraceDuration = streamStopGraceDuration
        self.codeSignatureID = codeSignatureID
        self.backend = backend
        self.tapEngine = tapEngine

        let alreadyConfirmed = store.isCaptureConfirmed(forSignature: codeSignatureID)
        self.hasConfirmedAudioCaptureInSession = alreadyConfirmed
        self.currentPermissionState = alreadyConfirmed ? .activeConfirmed : .standbyNotRequested
        self.latestSnapshot = AudioStateSnapshot(
            rememberedVolumesByUID: store.allRememberedVolumes(),
            isVolumeMemoryEnabled: store.isEnabled,
            capturePermissionState: self.currentPermissionState
        )
    }

    deinit {
        Self.teardownNonisolatedResources(
            from: observerBox,
            center: sleepWakeCenter,
            backend: backend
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
        let outCount = latestSnapshot.outputDevices.count
        let tapCount = latestSnapshot.activeTapCount
        let defaultName = latestSnapshot.defaultOutputDevice?.name

        let summary: String
        if !moduleEnabled {
            summary = "模块未启动"
        } else if let defaultName {
            if tapCount > 0 {
                summary = "默认：\(defaultName)（\(outCount) 输出 · \(tapCount) 路应用分流中）"
            } else {
                summary = "默认：\(defaultName)（\(outCount) 路输出在线 · 0 分流开销）"
            }
        } else {
            summary = "未检测到音频输出设备"
        }

        return FormaModuleDescriptor(
            id: .audio,
            state: currentRuntimeState,
            milestoneTag: "AUD-004",
            statusSummary: summary
        )
    }

    public func start() async throws {
        moduleEnabled = true
        isSystemSleeping = false
        isRecoveringServiceRestart = false

        // Strictly FIFO serial event consumption so rapid CoreAudio callbacks (e.g. `.serviceRestarted` -> `.processesChanged`)
        // are NEVER reordered by unstructured `Task` scheduling!
        var signalCont: AsyncStream<TapSignalEvent>.Continuation?
        let signalStream = AsyncStream<TapSignalEvent>(bufferingPolicy: .bufferingNewest(64)) { cont in
            signalCont = cont
        }
        let capturedSignalCont = signalCont
        await tapEngine.setSignalEventHandler { signalEvent in
            capturedSignalCont?.yield(signalEvent)
        }
        let sigTask = Task { [weak self] in
            for await ev in signalStream {
                guard !Task.isCancelled else { break }
                await self?.handleTapSignalEvent(ev)
            }
        }

        installSleepWakeObservers()
        startDisplayUpdatesSubscriptionIfNeeded()

        var backendCont: AsyncStream<AudioBackendEvent>.Continuation?
        let backendStream = AsyncStream<AudioBackendEvent>(bufferingPolicy: .bufferingNewest(128)) { cont in
            backendCont = cont
        }
        let capturedBackendCont = backendCont
        backend.startListening { backendEvent in
            capturedBackendCont?.yield(backendEvent)
        }
        let beTask = Task { [weak self] in
            for await ev in backendStream {
                guard !Task.isCancelled else { break }
                await self?.handleBackendEvent(ev)
            }
        }

        observerBox.withLock { state in
            state.tapSignalsTask?.cancel()
            state.backendEventsTask?.cancel()
            state.tapSignalsTask = sigTask
            state.backendEventsTask = beTask
        }

        await rebuildStateAndBroadcast(source: .hardwareEvent, reconcileTaps: true)
        await updateRuntimeState(.running)
        FormaLogger.audio.info(
            "FormaAudioModule started (outputs=\(self.latestSnapshot.outputDevices.count), inputs=\(self.latestSnapshot.inputDevices.count))"
        )
    }

    public func stop() async {
        moduleEnabled = false
        currentSamplingMode = .idle
        isSystemSleeping = false
        isRecoveringServiceRestart = false
        desiredAppMixByPID.removeAll()
        previouslyRunningOutputPIDs.removeAll()
        recentOutputHoldUntilByPID.removeAll()
        selfWriteEchoesByKey.removeAll()
        lastDisplayAudioFingerprintByID.removeAll()

        Self.teardownNonisolatedResources(
            from: observerBox,
            center: sleepWakeCenter,
            backend: backend
        )

        await tapEngine.setSignalEventHandler(nil)
        await tapEngine.teardownAllTaps()

        if !hasConfirmedAudioCaptureInSession {
            currentPermissionState = .standbyNotRequested
        }

        latestSnapshot = AudioStateSnapshot(
            outputDevices: latestSnapshot.outputDevices,
            inputDevices: latestSnapshot.inputDevices,
            appChannels: latestSnapshot.appChannels.map { channel in
                AppAudioChannel(
                    pid: channel.pid,
                    bundleID: channel.bundleID,
                    name: channel.name,
                    gain: 1.0,
                    isMuted: false,
                    appBundlePath: channel.appBundlePath,
                    isTapMounted: false,
                    isRunningOutput: channel.isRunningOutput
                )
            },
            rememberedVolumesByUID: volumeStore.allRememberedVolumes(),
            isVolumeMemoryEnabled: volumeStore.isEnabled,
            capturePermissionState: currentPermissionState,
            activeTapCount: 0,
            updateSource: .hardwareEvent,
            updatedAt: Date()
        )
        broadcastSnapshot(latestSnapshot)

        await updateRuntimeState(.stopped)
        FormaLogger.audio.info("FormaAudioModule stopped and all CoreAudio listeners / CATap sessions cleaned up")
    }

    public func setSamplingMode(_ mode: SamplingMode) async {
        let previous = currentSamplingMode
        currentSamplingMode = mode
        FormaLogger.audio.debug("Audio sampling mode -> \(mode.rawValue, privacy: .public)")

        guard moduleEnabled, !isSystemSleeping else { return }
        if mode == .popoverOpen || mode == .detailWindowOpen {
            // Opening the UI is the user's moment of truth: never let a stuck coreaudiod-restart flag or a
            // device that registered its streams late (Bluetooth A2DP) leave the output list stale.
            if isRecoveringServiceRestart {
                await completeServiceRestartRecovery()
            } else if previous == .idle || deviceSetDiffersFromSnapshot() {
                await rebuildStateAndBroadcast(source: .hardwareEvent, reconcileTaps: false)
            }
        }
    }

    /// True when the live CoreAudio device list (by UID + direction) differs from what the UI last received.
    private func deviceSetDiffersFromSnapshot() -> Bool {
        let live = backend.readDevices()
        let liveOut = Set(live.filter(\.hasOutputStreams).map(\.uid))
        let liveIn = Set(live.filter(\.hasInputStreams).map(\.uid))
        let knownOut = Set(latestSnapshot.outputDevices.map(\.uid))
        let knownIn = Set(latestSnapshot.inputDevices.map(\.uid))
        return liveOut != knownOut || liveIn != knownIn
    }

    /// Bluetooth/HDMI devices often appear in `kAudioHardwarePropertyDevices` BEFORE their streams are configured,
    /// so the first rebuild skips them and no further event ever fires. Re-check a few times after any device event.
    private func scheduleDeviceSettleRecheck() {
        observerBox.withLock { $0.deviceSettleRecheckTask?.cancel() }
        let task = Task { [weak self] in
            for delay in [Duration.milliseconds(800), .seconds(2), .seconds(5), .seconds(12)] {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled, let self else { return }
                await self.recheckDeviceSetIfNeeded()
            }
        }
        observerBox.withLock { $0.deviceSettleRecheckTask = task }
    }

    private func recheckDeviceSetIfNeeded() async {
        guard moduleEnabled, !isSystemSleeping, !isRecoveringServiceRestart else { return }
        if deviceSetDiffersFromSnapshot() {
            FormaLogger.audio.info("Audio device set changed after settle delay; rebuilding output/input lists")
            await rebuildStateAndBroadcast(source: .hardwareEvent, reconcileTaps: !isSystemSleeping)
        }
    }

    // MARK: - AudioControlling

    public func currentSnapshot() async -> AudioStateSnapshot {
        if !moduleEnabled && latestSnapshot.outputDevices.isEmpty {
            await rebuildStateAndBroadcast(source: .hardwareEvent, reconcileTaps: false)
        }
        return latestSnapshot
    }

    public func stateUpdates() async -> AsyncStream<AudioStateSnapshot> {
        let subscriberID = UUID()
        var captured: AsyncStream<AudioStateSnapshot>.Continuation?
        let stream = AsyncStream<AudioStateSnapshot>(bufferingPolicy: .bufferingNewest(32)) { continuation in
            captured = continuation
        }
        if let continuation = captured {
            stateSubscribers[subscriberID] = continuation
            continuation.yield(latestSnapshot)
            continuation.onTermination = { @Sendable [weak self] _ in
                Task {
                    await self?.removeStateSubscriber(id: subscriberID)
                }
            }
        }
        return stream
    }

    public func refreshDevices() async -> AudioStateSnapshot {
        await rebuildStateAndBroadcast(source: .hardwareEvent, reconcileTaps: !isSystemSleeping && !isRecoveringServiceRestart)
        return latestSnapshot
    }

    public func listDevices(direction: AudioDeviceDirection) async throws -> [AudioDeviceInfo] {
        let snap = await currentSnapshot()
        switch direction {
        case .output:
            return snap.outputDevices
        case .input:
            return snap.inputDevices
        }
    }

    public func setDefaultDevice(uid: String, direction: AudioDeviceDirection) async throws {
        let rawDevices = backend.readDevices()
        guard let target = rawDevices.first(where: { record in
            record.uid == uid && (direction == .output ? record.hasOutputStreams : record.hasInputStreams)
        }) else {
            throw FormaError.invalidParameter("未找到目标音频设备（UID: \(uid)）")
        }

        if direction == .output {
            try backend.setDefaultDevice(deviceID: target.id, direction: .output)
            lastKnownDefaultOutputUID = target.uid

            await applyOutputVolumeMemoryUponSwitch(to: target)

            if !isSystemSleeping && !isRecoveringServiceRestart {
                await tapEngine.rebindAllActiveTaps(to: target.uid)
            }

            await rebuildStateAndBroadcast(source: .deviceSwitch, reconcileTaps: false)
            await eventBus.publish(.defaultAudioOutputChanged(deviceUID: target.uid))
            FormaLogger.audio.info("Switched default audio output to \(target.name, privacy: .public) (\(target.uid, privacy: .public))")
        } else {
            try backend.setDefaultDevice(deviceID: target.id, direction: .input)
            await rebuildStateAndBroadcast(source: .deviceSwitch, reconcileTaps: false)
            FormaLogger.audio.info("Switched default audio input to \(target.name, privacy: .public)")
        }
    }

    // Legacy 2-parameter overload (defaults to output if available, else input)
    public func setDeviceVolume(_ volume: Double, deviceUID: String) async throws {
        let rawDevices = backend.readDevices()
        guard let target = rawDevices.first(where: { $0.uid == deviceUID }) else {
            throw FormaError.invalidParameter("未找到音频设备（UID: \(deviceUID)）")
        }
        let resolvedDirection: AudioDeviceDirection = target.hasOutputStreams ? .output : .input
        try await setDeviceVolume(volume, deviceUID: deviceUID, direction: resolvedDirection)
    }

    // P1-6: Direction-aware overload ensuring duplex USB headsets never mix up Input Mic vs Output Speaker!
    public func setDeviceVolume(
        _ volume: Double,
        deviceUID: String,
        direction: AudioDeviceDirection
    ) async throws {
        let clamped = min(max(volume, 0.0), 1.0)
        let rawDevices = backend.readDevices()
        guard let target = rawDevices.first(where: { record in
            record.uid == deviceUID && (direction == .output ? record.hasOutputStreams : record.hasInputStreams)
        }) else {
            throw FormaError.invalidParameter("未找到对应方向的音频设备（UID: \(deviceUID), 方向: \(direction.rawValue)）")
        }

        switch direction {
        case .output:
            if target.hasNativeOutputVolume {
                let willAutoUnmute = clamped > 0.001 && target.outputMuted && target.canMuteOutput
                recordSelfWriteEcho(
                    deviceID: target.id,
                    direction: .output,
                    targetVolume: clamped,
                    targetMuted: willAutoUnmute ? false : nil
                )
                try backend.setNativeVolume(clamped, deviceID: target.id, direction: .output)
                if willAutoUnmute {
                    try? backend.setNativeMuted(false, deviceID: target.id, direction: .output)
                }
                volumeStore.saveVolume(clamped, for: deviceUID)
                if applyFastNativeDeviceUpdate(
                    deviceUID: deviceUID,
                    direction: .output,
                    volume: clamped,
                    isMuted: willAutoUnmute ? false : target.outputMuted,
                    sampleRateHz: target.sampleRateHz,
                    source: .userSlider
                ) {
                    return
                }
            } else if target.isDigitalDisplayTransport {
                let resolution = await HDMIDisplayVolumeBridge.resolve(
                    audioDeviceName: target.name,
                    displayController: displayController
                )
                switch resolution.volumeControl {
                case let .hardwareDDC(displayID, _):
                    guard let displayController else {
                        throw FormaError.capabilityUnsupported("显示器硬件控制服务不可用")
                    }
                    try await displayController.setVolume(clamped, for: displayID)
                    volumeStore.saveVolume(clamped, for: deviceUID)

                case let .unsupportedFixedLevel(reason):
                    throw FormaError.capabilityUnsupported(reason)

                case .nativeCoreAudio:
                    break
                }
            } else {
                throw FormaError.capabilityUnsupported("\(target.name) 不支持输出音量调节")
            }

        case .input:
            guard target.hasNativeInputVolume else {
                throw FormaError.capabilityUnsupported("\(target.name) 不支持输入增益调节")
            }
            let willAutoUnmute = clamped > 0.001 && target.inputMuted && target.canMuteInput
            recordSelfWriteEcho(
                deviceID: target.id,
                direction: .input,
                targetVolume: clamped,
                targetMuted: willAutoUnmute ? false : nil
            )
            try backend.setNativeVolume(clamped, deviceID: target.id, direction: .input)
            if willAutoUnmute {
                try? backend.setNativeMuted(false, deviceID: target.id, direction: .input)
            }
            if applyFastNativeDeviceUpdate(
                deviceUID: deviceUID,
                direction: .input,
                volume: clamped,
                isMuted: willAutoUnmute ? false : target.inputMuted,
                sampleRateHz: target.sampleRateHz,
                source: .userSlider
            ) {
                return
            }
        }

        await rebuildStateAndBroadcast(source: .userSlider, reconcileTaps: false)
    }

    // Legacy 2-parameter overload
    public func setDeviceMuted(_ muted: Bool, deviceUID: String) async throws {
        let rawDevices = backend.readDevices()
        guard let target = rawDevices.first(where: { $0.uid == deviceUID }) else {
            throw FormaError.invalidParameter("未找到音频设备（UID: \(deviceUID)）")
        }
        let resolvedDirection: AudioDeviceDirection = target.hasOutputStreams ? .output : .input
        try await setDeviceMuted(muted, deviceUID: deviceUID, direction: resolvedDirection)
    }

    // P1-6: Direction-aware mute control
    public func setDeviceMuted(
        _ muted: Bool,
        deviceUID: String,
        direction: AudioDeviceDirection
    ) async throws {
        let rawDevices = backend.readDevices()
        guard let target = rawDevices.first(where: { record in
            record.uid == deviceUID && (direction == .output ? record.hasOutputStreams : record.hasInputStreams)
        }) else {
            throw FormaError.invalidParameter("未找到对应方向的音频设备（UID: \(deviceUID), 方向: \(direction.rawValue)）")
        }

        switch direction {
        case .output:
            if target.canMuteOutput && (target.hasNativeOutputVolume || !target.isDigitalDisplayTransport) {
                recordSelfWriteEcho(
                    deviceID: target.id,
                    direction: .output,
                    targetVolume: nil,
                    targetMuted: muted
                )
                try backend.setNativeMuted(muted, deviceID: target.id, direction: .output)
                if applyFastNativeDeviceUpdate(
                    deviceUID: deviceUID,
                    direction: .output,
                    volume: nil,
                    isMuted: muted,
                    sampleRateHz: target.sampleRateHz,
                    source: .userSlider
                ) {
                    return
                }
            } else if target.isDigitalDisplayTransport {
                let resolution = await HDMIDisplayVolumeBridge.resolve(
                    audioDeviceName: target.name,
                    displayController: displayController
                )
                switch resolution.volumeControl {
                case let .hardwareDDC(displayID, _):
                    guard let displayController else {
                        throw FormaError.capabilityUnsupported("显示器硬件控制服务不可用")
                    }
                    try await displayController.setMuted(muted, for: displayID)

                case let .unsupportedFixedLevel(reason):
                    throw FormaError.capabilityUnsupported(reason)

                case .nativeCoreAudio:
                    break
                }
            } else {
                throw FormaError.capabilityUnsupported("\(target.name) 不支持输出静音控制")
            }

        case .input:
            guard target.canMuteInput else {
                throw FormaError.capabilityUnsupported("\(target.name) 不支持输入静音控制")
            }
            recordSelfWriteEcho(
                deviceID: target.id,
                direction: .input,
                targetVolume: nil,
                targetMuted: muted
            )
            try backend.setNativeMuted(muted, deviceID: target.id, direction: .input)
            if applyFastNativeDeviceUpdate(
                deviceUID: deviceUID,
                direction: .input,
                volume: nil,
                isMuted: muted,
                sampleRateHz: target.sampleRateHz,
                source: .userSlider
            ) {
                return
            }
        }

        await rebuildStateAndBroadcast(source: .userSlider, reconcileTaps: false)
    }

    public func listAppAudioChannels() async throws -> [AppAudioChannel] {
        let snap = await currentSnapshot()
        return snap.appChannels
    }

    public func setAppAudioGain(_ gain: Double, pid: Int32) async throws {
        let rawGain = min(max(gain, 0.0), 1.0)
        let snappedGain = rawGain >= LivePerAppTapEngine.passthroughGainThreshold ? 1.0 : rawGain

        var mix = desiredAppMixByPID[pid] ?? DesiredAppMix(gain: 1.0, isMuted: false)
        mix.gain = snappedGain
        if snappedGain > 0.001 && mix.isMuted {
            mix.isMuted = false
        }

        try await applyDesiredAppMix(mix, for: pid)
        await rebuildStateAndBroadcast(source: .userSlider, reconcileTaps: false)
    }

    public func setAppAudioMuted(_ muted: Bool, pid: Int32) async throws {
        var mix = desiredAppMixByPID[pid] ?? DesiredAppMix(gain: 1.0, isMuted: false)
        mix.isMuted = muted
        if !muted && mix.gain <= 0.001 {
            mix.gain = 1.0
        }

        try await applyDesiredAppMix(mix, for: pid)
        await rebuildStateAndBroadcast(source: .userSlider, reconcileTaps: false)
    }

    public func setVolumeMemoryEnabled(_ enabled: Bool) async {
        volumeStore.setEnabled(enabled)
        await rebuildStateAndBroadcast(source: .userSlider, reconcileTaps: false)
    }

    public func removeRememberedVolume(for deviceUID: String) async {
        volumeStore.removeVolume(for: deviceUID)
        await rebuildStateAndBroadcast(source: .userSlider, reconcileTaps: false)
    }

    public func clearAllRememberedVolumes() async {
        volumeStore.clearAll()
        await rebuildStateAndBroadcast(source: .userSlider, reconcileTaps: false)
    }

    public func resetAllAppAudioChannels() async {
        desiredAppMixByPID.removeAll()
        await tapEngine.teardownAllTaps()
        if !hasConfirmedAudioCaptureInSession {
            currentPermissionState = .standbyNotRequested
        }
        await rebuildStateAndBroadcast(source: .userSlider, reconcileTaps: false)
        FormaLogger.audio.info("Reset all per-app audio channels to 100% direct passthrough")
    }

    public func clearCaptureWarningBanner() async {
        guard currentPermissionState.isWarning else { return }
        let hasActiveTaps = !(await tapEngine.activeTappedPIDs()).isEmpty
        if hasConfirmedAudioCaptureInSession {
            currentPermissionState = .activeConfirmed
        } else if hasActiveTaps {
            currentPermissionState = .activeAwaitingSignal
        } else {
            currentPermissionState = .standbyNotRequested
        }
        await rebuildStateAndBroadcast(source: .userSlider, reconcileTaps: false)
    }

    public func verifyAudioCaptureAccess() async throws {
        let rawProcesses = backend.readAudioProcesses()
        let activeProcObj = rawProcesses.first(where: \.isRunningOutput)?.processObjectID
            ?? rawProcesses.first?.processObjectID
        let defaultOutUID = latestSnapshot.defaultOutputDevice?.uid

        do {
            let sawLiveNonZeroAudio = try await tapEngine.runNonMutingPermissionProbe(
                processObjectID: activeProcObj,
                outputDeviceUID: defaultOutUID
            )
            if sawLiveNonZeroAudio {
                hasConfirmedAudioCaptureInSession = true
                volumeStore.markCaptureConfirmed(forSignature: codeSignatureID)
                currentPermissionState = .activeConfirmed
            } else if !hasConfirmedAudioCaptureInSession {
                // P1-2: Preserve explicit probe status even when `mountedPIDs.isEmpty`!
                currentPermissionState = .probeTriggeredAwaitingPlayback
            }
            await rebuildStateAndBroadcast(source: .userSlider, reconcileTaps: false)
        } catch {
            if let formaErr = error as? FormaError, formaErr == .permissionDenied(.audioCapture) {
                hasConfirmedAudioCaptureInSession = false
                volumeStore.clearCaptureConfirmation()
            }
            currentPermissionState = .deniedOrFailed(reason: error.localizedDescription)
            await rebuildStateAndBroadcast(source: .hardwareEvent, reconcileTaps: false)
            throw error
        }
    }

    // MARK: - Internal Coordination, Echo Suppression & Safeguards

    private func recordSelfWriteEcho(
        deviceID: UInt32,
        direction: AudioDeviceDirection,
        targetVolume: Double?,
        targetMuted: Bool?
    ) {
        let now = ContinuousClock.now
        let key = SelfWriteKey(deviceID: deviceID, direction: direction)
        var history: [Double] = []
        if let prev = selfWriteEchoesByKey[key], now < prev.expiresAt {
            history = prev.recentWrittenVolumes
        }
        if let targetVolume {
            history.append(targetVolume)
            if history.count > 16 {
                history.removeFirst(history.count - 16)
            }
        }
        let prev = selfWriteEchoesByKey[key]
        selfWriteEchoesByKey[key] = SelfWriteEchoEntry(
            recentWrittenVolumes: history,
            latestTargetVolume: targetVolume ?? prev?.latestTargetVolume,
            latestTargetMuted: targetMuted ?? prev?.latestTargetMuted,
            expiresAt: now.advanced(by: selfWriteEchoWindow)
        )
    }

    private func activeSelfWriteEcho(
        deviceID: UInt32,
        direction: AudioDeviceDirection,
        now: ContinuousClock.Instant = ContinuousClock.now
    ) -> SelfWriteEchoEntry? {
        let key = SelfWriteKey(deviceID: deviceID, direction: direction)
        guard let entry = selfWriteEchoesByKey[key] else { return nil }
        if now >= entry.expiresAt {
            selfWriteEchoesByKey.removeValue(forKey: key)
            return nil
        }
        return entry
    }

    private func pruneExpiredSelfWriteEchoes(now: ContinuousClock.Instant = ContinuousClock.now) {
        selfWriteEchoesByKey = selfWriteEchoesByKey.filter { now < $0.value.expiresAt }
    }

    private func applyDesiredAppMix(_ mix: DesiredAppMix, for pid: Int32) async throws {
        if !mix.requiresTap {
            desiredAppMixByPID.removeValue(forKey: pid)
            await tapEngine.teardownTap(for: pid)
            let remaining = await tapEngine.activeTappedPIDs()
            if remaining.isEmpty && !hasConfirmedAudioCaptureInSession {
                if case .probeTriggeredAwaitingPlayback = currentPermissionState {
                    // Keep explicit probe badge intact
                } else {
                    currentPermissionState = .standbyNotRequested
                }
            }
            return
        }

        let rawProcesses = backend.readAudioProcesses()
        guard let proc = rawProcesses.first(where: { $0.pid == pid }) else {
            desiredAppMixByPID.removeValue(forKey: pid)
            await tapEngine.teardownTap(for: pid)
            throw FormaError.invalidParameter("目标应用（PID \(pid)）已退出或不再输出音频")
        }

        // P1-5: If user adjusts desired mix during sleep transition, record desire without mounting hardware tap until wake.
        if isSystemSleeping || isRecoveringServiceRestart {
            desiredAppMixByPID[pid] = mix
            return
        }

        let rawDevices = backend.readDevices()
        guard let defaultOut = rawDevices.first(where: { $0.hasOutputStreams && $0.isDefaultOutput })
            ?? rawDevices.first(where: \.hasOutputStreams)
        else {
            throw FormaError.capabilityUnsupported("当前无可用音频输出设备，无法建立应用音频分流")
        }

        do {
            try await tapEngine.applyTapState(
                pid: pid,
                processObjectID: proc.processObjectID,
                outputDeviceUID: defaultOut.uid,
                gain: mix.gain,
                isMuted: mix.isMuted
            )
            desiredAppMixByPID[pid] = mix
            if !hasConfirmedAudioCaptureInSession && !currentPermissionState.isWarning {
                currentPermissionState = .activeAwaitingSignal
            }
        } catch {
            desiredAppMixByPID.removeValue(forKey: pid)
            await tapEngine.teardownTap(for: pid)
            if let formaErr = error as? FormaError, formaErr == .permissionDenied(.audioCapture) {
                hasConfirmedAudioCaptureInSession = false
                volumeStore.clearCaptureConfirmation()
            }
            currentPermissionState = .deniedOrFailed(reason: error.localizedDescription)
            await rebuildStateAndBroadcast(source: .hardwareEvent, reconcileTaps: false)
            throw error
        }
    }

    private func applyOutputVolumeMemoryUponSwitch(to target: RawAudioDeviceRecord) async {
        guard volumeStore.isEnabled,
              let remembered = volumeStore.rememberedVolume(for: target.uid)
        else {
            return
        }

        if target.hasNativeOutputVolume {
            let current = target.outputVolume ?? remembered
            if abs(current - remembered) > 0.005 {
                recordSelfWriteEcho(
                    deviceID: target.id,
                    direction: .output,
                    targetVolume: remembered,
                    targetMuted: nil
                )
                try? backend.setNativeVolume(remembered, deviceID: target.id, direction: .output)
            }
        } else if target.isDigitalDisplayTransport {
            let resolution = await HDMIDisplayVolumeBridge.resolve(
                audioDeviceName: target.name,
                displayController: displayController
            )
            if case let .hardwareDDC(displayID, _) = resolution.volumeControl,
               !resolution.isMuted,
               let currentVol = resolution.volume,
               abs(currentVol - remembered) > 0.015 {
                try? await displayController?.setVolume(remembered, for: displayID)
            }
        }
    }

    private func handleBackendEvent(_ event: AudioBackendEvent) async {
        guard moduleEnabled else { return }

        switch event {
        case .serviceRestarted:
            await handleCoreAudioServiceRestarted()

        case .defaultOutputChanged:
            guard !isRecoveringServiceRestart else { return }
            let rawDevices = backend.readDevices()
            let newDefault = rawDevices.first(where: { $0.hasOutputStreams && $0.isDefaultOutput })
            let previousUID = lastKnownDefaultOutputUID
            lastKnownDefaultOutputUID = newDefault?.uid

            if let newDefault, newDefault.uid != previousUID {
                await applyOutputVolumeMemoryUponSwitch(to: newDefault)
                if !isSystemSleeping {
                    await tapEngine.rebindAllActiveTaps(to: newDefault.uid)
                }
                await eventBus.publish(.defaultAudioOutputChanged(deviceUID: newDefault.uid))
            }
            await rebuildStateAndBroadcast(source: .hardwareEvent, reconcileTaps: !isSystemSleeping)
            scheduleDeviceSettleRecheck()

        case let .devicePropertyChanged(changedDeviceID):
            guard !isRecoveringServiceRestart else { return }
            let now = ContinuousClock.now
            let rawDevices = backend.readDevices()
            let changed = rawDevices.first(where: { $0.id == changedDeviceID })
            let existingOut = latestSnapshot.outputDevices.first(where: { $0.id == changedDeviceID })
            let existingIn = latestSnapshot.inputDevices.first(where: { $0.id == changedDeviceID })

            var isSelfEcho = false

            if let outEcho = activeSelfWriteEcho(deviceID: changedDeviceID, direction: .output, now: now) {
                let expectedMute = outEcho.latestTargetMuted ?? existingOut?.isMuted
                let muteMatches = (expectedMute == nil || changed?.outputMuted == expectedMute)
                if let hwOutVol = changed?.outputVolume, !outEcho.recentWrittenVolumes.isEmpty {
                    if outEcho.matchesRecentWrittenVolume(hwOutVol) && muteMatches {
                        isSelfEcho = true
                    } else if !outEcho.matchesRecentWrittenVolume(hwOutVol) {
                        // Genuine external volume change (value was never written by us) -> clear echo shield!
                        selfWriteEchoesByKey.removeValue(forKey: SelfWriteKey(deviceID: changedDeviceID, direction: .output))
                    }
                } else if let targetMuted = outEcho.latestTargetMuted, changed?.outputMuted == targetMuted {
                    isSelfEcho = true
                }
            }

            if let inEcho = activeSelfWriteEcho(deviceID: changedDeviceID, direction: .input, now: now) {
                let expectedMute = inEcho.latestTargetMuted ?? existingIn?.isMuted
                let muteMatches = (expectedMute == nil || changed?.inputMuted == expectedMute)
                if let hwInVol = changed?.inputVolume, !inEcho.recentWrittenVolumes.isEmpty {
                    if inEcho.matchesRecentWrittenVolume(hwInVol) && muteMatches {
                        isSelfEcho = true
                    } else if !inEcho.matchesRecentWrittenVolume(hwInVol) {
                        selfWriteEchoesByKey.removeValue(forKey: SelfWriteKey(deviceID: changedDeviceID, direction: .input))
                    }
                } else if let targetMuted = inEcho.latestTargetMuted, changed?.inputMuted == targetMuted {
                    isSelfEcho = true
                }
            }

            // Pure self-echo from our own recent `setDeviceVolume` / `setDeviceMuted` write:
            // `latestSnapshot` already reflects our target value; skip redundant process/HDMI rebuilds!
            if isSelfEcho, let changed, canFastUpdateFromRawDevice(changed, existingOut: existingOut, existingIn: existingIn, rawDevices: rawDevices) {
                return
            }

            if !isSelfEcho,
               volumeStore.isEnabled,
               let changed,
               changed.hasNativeOutputVolume,
               let vol = changed.outputVolume {
                volumeStore.saveVolume(vol, for: changed.uid)
            }

            if let changed,
               canFastUpdateFromRawDevice(changed, existingOut: existingOut, existingIn: existingIn, rawDevices: rawDevices) {
                applyFastExternalRawDeviceUpdate(changed, now: now, source: isSelfEcho ? .userSlider : .hardwareEvent)
                return
            }

            let effectiveSource: AudioUpdateSource = isSelfEcho ? .userSlider : .hardwareEvent
            await rebuildStateAndBroadcast(source: effectiveSource, reconcileTaps: false, preloadedDevices: rawDevices)

        case .devicesChanged, .defaultInputChanged, .processesChanged:
            guard !isRecoveringServiceRestart else { return }
            await rebuildStateAndBroadcast(source: .hardwareEvent, reconcileTaps: !isSystemSleeping)
            if case .devicesChanged = event {
                scheduleDeviceSettleRecheck()
            }
        }
    }

    private func handleCoreAudioServiceRestarted() async {
        observerBox.withLock { $0.serviceRestartTask?.cancel() }
        isRecoveringServiceRestart = true

        // Immediately tear down stale taps/aggregates tied to the old coreaudiod instance
        await tapEngine.teardownAllTaps()
        let settleDelay = serviceRestartSettleDelay

        let task = Task { [weak self] in
            if settleDelay > .zero {
                try? await Task.sleep(for: settleDelay)
            }
            guard !Task.isCancelled else { return }
            await self?.completeServiceRestartRecovery()
        }
        observerBox.withLock { $0.serviceRestartTask = task }
    }

    private func completeServiceRestartRecovery() async {
        guard moduleEnabled else {
            isRecoveringServiceRestart = false
            return
        }

        let rawDevices = backend.readDevices()
        let rawProcesses = backend.readAudioProcesses()

        // Force-purge stale AudioObjectID listener maps and re-register system, device, and process listeners
        backend.resetAndReregisterListeners(
            deviceIDs: Set(rawDevices.map(\.id)),
            processObjectIDs: Set(rawProcesses.map(\.processObjectID))
        )

        isRecoveringServiceRestart = false
        await rebuildStateAndBroadcast(source: .hardwareEvent, reconcileTaps: !isSystemSleeping)
        FormaLogger.audio.info("Recovered CoreAudio listeners and active CATap sessions after coreaudiod restart")
    }

    private func handleTapSignalEvent(_ event: TapSignalEvent) async {
        guard moduleEnabled else { return }

        switch event {
        case .confirmedNonZeroAudio:
            hasConfirmedAudioCaptureInSession = true
            volumeStore.markCaptureConfirmed(forSignature: codeSignatureID)
            if currentPermissionState != .activeConfirmed {
                currentPermissionState = .activeConfirmed
                await rebuildStateAndBroadcast(source: .hardwareEvent, reconcileTaps: false)
            }

        case let .suspectedZeroFramesTimeout(pid):
            guard !hasConfirmedAudioCaptureInSession,
                  let desired = desiredAppMixByPID[pid],
                  !desired.isMuted,
                  desired.gain > 0.001
            else {
                return
            }

            let rawProcesses = backend.readAudioProcesses()
            guard let proc = rawProcesses.first(where: { $0.pid == pid }),
                  proc.isRunningOutput
            else {
                return
            }

            // P1-1: Non-alarmist, accurate copy covering both paused WebAudio streams AND ungranted system audio recording
            currentPermissionState = .noSignalDetected(
                reason: "未检测到「\(proc.displayName)」的音频信号（应用暂停或网页静音属正常；若确有播放却无声，请检查系统录音权限）。"
            )
            FormaLogger.audio.info("No non-zero audio frames after 3.8s for pid=\(pid); surfaced non-intrusive signal/permission hint")
            await rebuildStateAndBroadcast(source: .hardwareEvent, reconcileTaps: false)

        case let .tapFailed(pid, reason):
            desiredAppMixByPID.removeValue(forKey: pid)
            currentPermissionState = .deniedOrFailed(reason: reason)
            await rebuildStateAndBroadcast(source: .hardwareEvent, reconcileTaps: false)
        }
    }

    /// Fast in-place snapshot update after writing native CoreAudio volume/mute; skips redundant
    /// `readDevices()`, `readAudioProcesses()`, `HDMIDisplayVolumeBridge`, and dynamic listener scans.
    @discardableResult
    private func applyFastNativeDeviceUpdate(
        deviceUID: String,
        direction: AudioDeviceDirection,
        volume: Double?,
        isMuted: Bool,
        sampleRateHz: Double?,
        source: AudioUpdateSource
    ) -> Bool {
        switch direction {
        case .output:
            guard latestSnapshot.outputDevices.contains(where: { $0.uid == deviceUID }) else {
                return false
            }
            let updatedOutputs = latestSnapshot.outputDevices.map { dev -> AudioDeviceInfo in
                guard dev.uid == deviceUID else { return dev }
                return AudioDeviceInfo(
                    id: dev.id,
                    uid: dev.uid,
                    name: dev.name,
                    direction: dev.direction,
                    transport: dev.transport,
                    volume: volume ?? dev.volume,
                    isMuted: isMuted,
                    isDefault: dev.isDefault,
                    sampleRateHz: sampleRateHz ?? dev.sampleRateHz,
                    volumeControl: dev.volumeControl,
                    canMute: dev.canMute
                )
            }
            let nextSnapshot = AudioStateSnapshot(
                outputDevices: updatedOutputs,
                inputDevices: latestSnapshot.inputDevices,
                appChannels: latestSnapshot.appChannels,
                rememberedVolumesByUID: volumeStore.allRememberedVolumes(),
                isVolumeMemoryEnabled: volumeStore.isEnabled,
                capturePermissionState: currentPermissionState,
                activeTapCount: latestSnapshot.activeTapCount,
                updateSource: source,
                updatedAt: Date()
            )
            latestSnapshot = nextSnapshot
            broadcastSnapshot(nextSnapshot)
            return true

        case .input:
            guard latestSnapshot.inputDevices.contains(where: { $0.uid == deviceUID }) else {
                return false
            }
            let updatedInputs = latestSnapshot.inputDevices.map { dev -> AudioDeviceInfo in
                guard dev.uid == deviceUID else { return dev }
                return AudioDeviceInfo(
                    id: dev.id,
                    uid: dev.uid,
                    name: dev.name,
                    direction: dev.direction,
                    transport: dev.transport,
                    volume: volume ?? dev.volume,
                    isMuted: isMuted,
                    isDefault: dev.isDefault,
                    sampleRateHz: sampleRateHz ?? dev.sampleRateHz,
                    volumeControl: dev.volumeControl,
                    canMute: dev.canMute
                )
            }
            let nextSnapshot = AudioStateSnapshot(
                outputDevices: latestSnapshot.outputDevices,
                inputDevices: updatedInputs,
                appChannels: latestSnapshot.appChannels,
                rememberedVolumesByUID: volumeStore.allRememberedVolumes(),
                isVolumeMemoryEnabled: volumeStore.isEnabled,
                capturePermissionState: currentPermissionState,
                activeTapCount: latestSnapshot.activeTapCount,
                updateSource: source,
                updatedAt: Date()
            )
            latestSnapshot = nextSnapshot
            broadcastSnapshot(nextSnapshot)
            return true
        }
    }

    private func canFastUpdateFromRawDevice(
        _ changed: RawAudioDeviceRecord,
        existingOut: AudioDeviceInfo?,
        existingIn: AudioDeviceInfo?,
        rawDevices: [RawAudioDeviceRecord]
    ) -> Bool {
        guard !changed.isDigitalDisplayTransport else { return false }

        let knownOutCount = latestSnapshot.outputDevices.count
        let knownInCount = latestSnapshot.inputDevices.count
        let liveOutCount = rawDevices.reduce(0) { $0 + ($1.hasOutputStreams ? 1 : 0) }
        let liveInCount = rawDevices.reduce(0) { $0 + ($1.hasInputStreams ? 1 : 0) }
        guard knownOutCount == liveOutCount, knownInCount == liveInCount else {
            return false
        }

        if changed.hasOutputStreams {
            guard let existingOut,
                  existingOut.uid == changed.uid,
                  existingOut.isDefault == changed.isDefaultOutput,
                  existingOut.canMute == changed.canMuteOutput,
                  (existingOut.volumeControl == .nativeCoreAudio) == changed.hasNativeOutputVolume
            else {
                return false
            }
        } else if existingOut != nil {
            return false
        }

        if changed.hasInputStreams {
            guard let existingIn,
                  existingIn.uid == changed.uid,
                  existingIn.isDefault == changed.isDefaultInput,
                  existingIn.canMute == changed.canMuteInput,
                  (existingIn.volumeControl == .nativeCoreAudio) == changed.hasNativeInputVolume
            else {
                return false
            }
        } else if existingIn != nil {
            return false
        }

        return existingOut != nil || existingIn != nil
    }

    private func applyFastExternalRawDeviceUpdate(
        _ changed: RawAudioDeviceRecord,
        now: ContinuousClock.Instant,
        source: AudioUpdateSource
    ) {
        let outEcho = activeSelfWriteEcho(deviceID: changed.id, direction: .output, now: now)
        let useOutEchoVol = outEcho?.matchesRecentWrittenVolume(changed.outputVolume) == true
        let effectiveOutVol = changed.hasNativeOutputVolume
            ? (useOutEchoVol ? (outEcho?.latestTargetVolume ?? changed.outputVolume) : changed.outputVolume)
            : nil
        let effectiveOutMuted = outEcho?.latestTargetMuted ?? changed.outputMuted

        let inEcho = activeSelfWriteEcho(deviceID: changed.id, direction: .input, now: now)
        let useInEchoVol = inEcho?.matchesRecentWrittenVolume(changed.inputVolume) == true
        let effectiveInVol = changed.hasNativeInputVolume
            ? (useInEchoVol ? (inEcho?.latestTargetVolume ?? changed.inputVolume) : changed.inputVolume)
            : nil
        let effectiveInMuted = inEcho?.latestTargetMuted ?? changed.inputMuted

        let updatedOutputs = latestSnapshot.outputDevices.map { dev -> AudioDeviceInfo in
            guard dev.id == changed.id else { return dev }
            return AudioDeviceInfo(
                id: dev.id,
                uid: dev.uid,
                name: dev.name,
                direction: dev.direction,
                transport: dev.transport,
                volume: effectiveOutVol,
                isMuted: effectiveOutMuted,
                isDefault: dev.isDefault,
                sampleRateHz: changed.sampleRateHz,
                volumeControl: dev.volumeControl,
                canMute: dev.canMute
            )
        }

        let updatedInputs = latestSnapshot.inputDevices.map { dev -> AudioDeviceInfo in
            guard dev.id == changed.id else { return dev }
            return AudioDeviceInfo(
                id: dev.id,
                uid: dev.uid,
                name: dev.name,
                direction: dev.direction,
                transport: dev.transport,
                volume: effectiveInVol,
                isMuted: effectiveInMuted,
                isDefault: dev.isDefault,
                sampleRateHz: changed.sampleRateHz,
                volumeControl: dev.volumeControl,
                canMute: dev.canMute
            )
        }

        let nextRemembered = volumeStore.allRememberedVolumes()
        guard updatedOutputs != latestSnapshot.outputDevices
            || updatedInputs != latestSnapshot.inputDevices
            || nextRemembered != latestSnapshot.rememberedVolumesByUID
        else {
            return
        }

        let nextSnapshot = AudioStateSnapshot(
            outputDevices: updatedOutputs,
            inputDevices: updatedInputs,
            appChannels: latestSnapshot.appChannels,
            rememberedVolumesByUID: nextRemembered,
            isVolumeMemoryEnabled: volumeStore.isEnabled,
            capturePermissionState: currentPermissionState,
            activeTapCount: latestSnapshot.activeTapCount,
            updateSource: source,
            updatedAt: Date()
        )
        latestSnapshot = nextSnapshot
        broadcastSnapshot(nextSnapshot)
    }

    private func rebuildStateAndBroadcast(
        source: AudioUpdateSource,
        reconcileTaps: Bool,
        preloadedDevices: [RawAudioDeviceRecord]? = nil
    ) async {
        let now = ContinuousClock.now
        pruneExpiredSelfWriteEchoes(now: now)

        let rawDevices = preloadedDevices ?? backend.readDevices()
        let rawProcesses = backend.readAudioProcesses()

        if moduleEnabled && !isRecoveringServiceRestart {
            backend.refreshDynamicListeners(
                deviceIDs: Set(rawDevices.map(\.id)),
                processObjectIDs: Set(rawProcesses.map(\.processObjectID))
            )
        }

        // Only prune exited PIDs when NOT in the middle of sleep teardown or coreaudiod restart!
        if !isSystemSleeping && !isRecoveringServiceRestart {
            let alivePIDs = Set(rawProcesses.map(\.pid))
            let staleDesiredPIDs = Set(desiredAppMixByPID.keys).subtracting(alivePIDs)
            for exitedPID in staleDesiredPIDs {
                desiredAppMixByPID.removeValue(forKey: exitedPID)
                await tapEngine.teardownTap(for: exitedPID)
            }
        }

        if reconcileTaps && moduleEnabled && !isSystemSleeping && !isRecoveringServiceRestart && !desiredAppMixByPID.isEmpty {
            if let outDev = rawDevices.first(where: { $0.hasOutputStreams && $0.isDefaultOutput })
                ?? rawDevices.first(where: \.hasOutputStreams) {
                let activePIDs = await tapEngine.activeTappedPIDs()
                for (pid, mix) in desiredAppMixByPID where mix.requiresTap && !activePIDs.contains(pid) {
                    if let proc = rawProcesses.first(where: { $0.pid == pid }) {
                        try? await tapEngine.applyTapState(
                            pid: pid,
                            processObjectID: proc.processObjectID,
                            outputDeviceUID: outDev.uid,
                            gain: mix.gain,
                            isMuted: mix.isMuted
                        )
                    }
                }
            }
        }

        var outputs: [AudioDeviceInfo] = []
        var inputs: [AudioDeviceInfo] = []
        var matchedDisplayFingerprints: [UInt32: DisplayAudioFingerprint] = [:]

        for dev in rawDevices {
            if dev.hasOutputStreams {
                if dev.hasNativeOutputVolume {
                    let outEcho = activeSelfWriteEcho(deviceID: dev.id, direction: .output, now: now)
                    let useEchoVol = outEcho?.matchesRecentWrittenVolume(dev.outputVolume) == true
                    let effectiveVol = useEchoVol ? (outEcho?.latestTargetVolume ?? dev.outputVolume) : dev.outputVolume
                    let effectiveMuted = outEcho?.latestTargetMuted ?? dev.outputMuted
                    outputs.append(
                        AudioDeviceInfo(
                            id: dev.id,
                            uid: dev.uid,
                            name: dev.name,
                            direction: .output,
                            transport: dev.transport,
                            volume: effectiveVol,
                            isMuted: effectiveMuted,
                            isDefault: dev.isDefaultOutput,
                            sampleRateHz: dev.sampleRateHz,
                            volumeControl: .nativeCoreAudio,
                            canMute: dev.canMuteOutput
                        )
                    )
                } else if dev.isDigitalDisplayTransport {
                    let resolved = await HDMIDisplayVolumeBridge.resolveWithSnapshot(
                        audioDeviceName: dev.name,
                        displayController: displayController
                    )
                    let resolution = resolved.resolution
                    if case let .hardwareDDC(displayID, _) = resolution.volumeControl,
                       let dispSnap = resolved.snapshot {
                        matchedDisplayFingerprints[displayID] = DisplayAudioFingerprint(snapshot: dispSnap)
                    }
                    outputs.append(
                        AudioDeviceInfo(
                            id: dev.id,
                            uid: dev.uid,
                            name: dev.name,
                            direction: .output,
                            transport: dev.transport,
                            volume: resolution.volume,
                            isMuted: resolution.isMuted,
                            isDefault: dev.isDefaultOutput,
                            sampleRateHz: dev.sampleRateHz,
                            volumeControl: resolution.volumeControl,
                            canMute: resolution.canMute
                        )
                    )
                } else {
                    let outEcho = activeSelfWriteEcho(deviceID: dev.id, direction: .output, now: now)
                    outputs.append(
                        AudioDeviceInfo(
                            id: dev.id,
                            uid: dev.uid,
                            name: dev.name,
                            direction: .output,
                            transport: dev.transport,
                            volume: nil,
                            isMuted: outEcho?.latestTargetMuted ?? dev.outputMuted,
                            isDefault: dev.isDefaultOutput,
                            sampleRateHz: dev.sampleRateHz,
                            volumeControl: .unsupportedFixedLevel(reason: "\(dev.name) 无可调硬件音量通道"),
                            canMute: dev.canMuteOutput
                        )
                    )
                }
            }

            if dev.hasInputStreams {
                let inEcho = activeSelfWriteEcho(deviceID: dev.id, direction: .input, now: now)
                let useInEchoVol = inEcho?.matchesRecentWrittenVolume(dev.inputVolume) == true
                let effectiveInVol = useInEchoVol ? (inEcho?.latestTargetVolume ?? dev.inputVolume) : dev.inputVolume
                let volCtrl: AudioVolumeControlCapability = dev.hasNativeInputVolume
                    ? .nativeCoreAudio
                    : .unsupportedFixedLevel(reason: "\(dev.name) 无可调输入增益")
                inputs.append(
                    AudioDeviceInfo(
                        id: dev.id,
                        uid: dev.uid,
                        name: dev.name,
                        direction: .input,
                        transport: dev.transport,
                        volume: dev.hasNativeInputVolume ? effectiveInVol : nil,
                        isMuted: inEcho?.latestTargetMuted ?? dev.inputMuted,
                        isDefault: dev.isDefaultInput,
                        sampleRateHz: dev.sampleRateHz,
                        volumeControl: volCtrl,
                        canMute: dev.canMuteInput
                    )
                )
            }
        }

        lastDisplayAudioFingerprintByID = matchedDisplayFingerprints

        // Strictly stable device ordering (transport rank -> case-insensitive name -> UID) so clicking to switch
        // default device ONLY moves the checkmark highlight without shuffling rows underneath the user's cursor!
        outputs.sort(by: Self.isOrderedBeforeStableDevice)
        inputs.sort(by: Self.isOrderedBeforeStableDevice)

        // Ensure `isDefault` is never transiently empty for a single frame during a CoreAudio output handoff
        if !outputs.isEmpty, !outputs.contains(where: \.isDefault) {
            let fallbackUID = lastKnownDefaultOutputUID.flatMap { known in
                outputs.contains(where: { $0.uid == known }) ? known : nil
            } ?? outputs[0].uid
            outputs = outputs.map { dev in
                guard dev.uid == fallbackUID else { return dev }
                return AudioDeviceInfo(
                    id: dev.id,
                    uid: dev.uid,
                    name: dev.name,
                    direction: dev.direction,
                    transport: dev.transport,
                    volume: dev.volume,
                    isMuted: dev.isMuted,
                    isDefault: true,
                    sampleRateHz: dev.sampleRateHz,
                    volumeControl: dev.volumeControl,
                    canMute: dev.canMute
                )
            }
        }

        if let currentDefaultUID = outputs.first(where: \.isDefault)?.uid {
            lastKnownDefaultOutputUID = currentDefaultUID
        }

        let mountedPIDs = await tapEngine.activeTappedPIDs()
        // P1-2: Only reset `.activeAwaitingSignal` when `mountedPIDs.isEmpty`; NEVER clobber `.probeTriggeredAwaitingPlayback`!
        if mountedPIDs.isEmpty && !hasConfirmedAudioCaptureInSession {
            if case .activeAwaitingSignal = currentPermissionState {
                currentPermissionState = .standbyNotRequested
            }
        }

        // Update 1.8s stream-stop grace window for alive processes:
        // - If a process genuinely exited (`!alivePIDs.contains(pid)`), drop immediately in 0ms!
        // - If an alive process briefly flips `isRunningOutput` 1 -> 0 while switching output devices, retain for 1.8s!
        let aliveProcessPIDs = Set(rawProcesses.map(\.pid))
        previouslyRunningOutputPIDs = previouslyRunningOutputPIDs.intersection(aliveProcessPIDs)
        recentOutputHoldUntilByPID = recentOutputHoldUntilByPID.filter { pid, deadline in
            aliveProcessPIDs.contains(pid) && now < deadline
        }

        for proc in rawProcesses {
            if proc.isRunningOutput {
                previouslyRunningOutputPIDs.insert(proc.pid)
                recentOutputHoldUntilByPID.removeValue(forKey: proc.pid)
            } else if previouslyRunningOutputPIDs.remove(proc.pid) != nil, streamStopGraceDuration > .zero {
                recentOutputHoldUntilByPID[proc.pid] = now.advanced(by: streamStopGraceDuration)
            }
        }
        scheduleNextStreamGraceSweepIfNeeded()

        var channels: [AppAudioChannel] = []
        for proc in rawProcesses {
            let desired = desiredAppMixByPID[proc.pid]
            let isMounted = mountedPIDs.contains(proc.pid)
            let isHeldByGrace = recentOutputHoldUntilByPID[proc.pid].map { now < $0 } ?? false
            guard proc.isRunningOutput || isHeldByGrace || desired != nil || isMounted else {
                continue
            }

            channels.append(
                AppAudioChannel(
                    pid: proc.pid,
                    bundleID: proc.bundleID,
                    name: proc.displayName,
                    gain: desired?.gain ?? 1.0,
                    isMuted: desired?.isMuted ?? false,
                    appBundlePath: proc.appBundlePath,
                    isTapMounted: isMounted,
                    isRunningOutput: proc.isRunningOutput
                )
            )
        }

        // Strictly stable app channel ordering (case-insensitive name -> PID) so dragging gain `< 100%` or muting
        // NEVER reorders app sliders mid-drag!
        channels.sort { lhs, rhs in
            let cmp = lhs.name.caseInsensitiveCompare(rhs.name)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.pid < rhs.pid
        }

        let nextSnapshot = AudioStateSnapshot(
            outputDevices: outputs,
            inputDevices: inputs,
            appChannels: channels,
            rememberedVolumesByUID: volumeStore.allRememberedVolumes(),
            isVolumeMemoryEnabled: volumeStore.isEnabled,
            capturePermissionState: currentPermissionState,
            activeTapCount: mountedPIDs.count,
            updateSource: source,
            updatedAt: Date()
        )

        latestSnapshot = nextSnapshot
        broadcastSnapshot(nextSnapshot)
    }

    // MARK: - Display DDC Sync & Sleep/Wake Lifecycle

    private func startDisplayUpdatesSubscriptionIfNeeded() {
        guard let displayController else { return }
        observerBox.withLock { $0.displayUpdatesTask?.cancel() }

        let task = Task { [weak self] in
            let stream = await displayController.stateUpdates()
            for await dispSnap in stream {
                guard !Task.isCancelled else { break }
                await self?.handleDisplaySnapshotUpdate(dispSnap)
            }
        }
        observerBox.withLock { $0.displayUpdatesTask = task }
    }

    private func handleDisplaySnapshotUpdate(_ displaySnap: DisplayControlSnapshot) async {
        guard moduleEnabled else { return }
        let matchesActiveHDMI = latestSnapshot.outputDevices.contains { dev in
            if case let .hardwareDDC(displayID, _) = dev.volumeControl {
                return displayID == displaySnap.displayID
            }
            return false
        }
        guard matchesActiveHDMI else {
            return
        }

        let fingerprint = DisplayAudioFingerprint(snapshot: displaySnap)
        if lastDisplayAudioFingerprintByID[displaySnap.displayID] == fingerprint {
            return
        }
        lastDisplayAudioFingerprintByID[displaySnap.displayID] = fingerprint

        // P2: Sync both `.hotkey` AND Display-page `.userSlider` volume adjustments back into per-device `volumeStore`!
        if (displaySnap.updateSource == .hotkey || displaySnap.updateSource == .userSlider),
           volumeStore.isEnabled,
           let vol = displaySnap.volume {
            for dev in latestSnapshot.outputDevices {
                if case let .hardwareDDC(displayID, _) = dev.volumeControl, displayID == displaySnap.displayID {
                    volumeStore.saveVolume(vol, for: dev.uid)
                }
            }
        }

        let mappedSource: AudioUpdateSource = (displaySnap.updateSource == .userSlider) ? .userSlider : .hardwareEvent
        await rebuildStateAndBroadcast(source: mappedSource, reconcileTaps: false)
    }

    private func installSleepWakeObservers() {
        let alreadyInstalled = observerBox.withLock {
            $0.willSleepObserver != nil || $0.didWakeObserver != nil
        }
        guard !alreadyInstalled else { return }

        let sleepObs = sleepWakeCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task {
                await self?.handleSystemWillSleep()
            }
        }

        let wakeObs = sleepWakeCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task {
                await self?.handleSystemDidWake()
            }
        }

        observerBox.withLockUnchecked { state in
            state.willSleepObserver = sleepObs
            state.didWakeObserver = wakeObs
        }
    }

    private func handleSystemWillSleep() async {
        guard moduleEnabled else { return }
        // P1-5: Raise `isSystemSleeping = true` BEFORE awaiting teardown so concurrent CoreAudio callbacks cannot re-mount taps!
        isSystemSleeping = true
        observerBox.withLock { $0.wakeRecoveryTask?.cancel() }
        await tapEngine.teardownAllTaps()
        await rebuildStateAndBroadcast(source: .hardwareEvent, reconcileTaps: false)
        FormaLogger.audio.info("Tore down active CATap sessions prior to system sleep (sleep guard active)")
    }

    private func handleSystemDidWake() async {
        guard moduleEnabled else { return }
        observerBox.withLock { $0.wakeRecoveryTask?.cancel() }
        let delay = wakeRecoveryDelay

        let task = Task { [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            guard !Task.isCancelled else { return }
            await self?.completeSystemWakeRecovery()
        }
        observerBox.withLock { $0.wakeRecoveryTask = task }
    }

    private func completeSystemWakeRecovery() async {
        guard moduleEnabled else {
            isSystemSleeping = false
            return
        }
        isSystemSleeping = false
        await rebuildStateAndBroadcast(source: .hardwareEvent, reconcileTaps: true)
        FormaLogger.audio.info("System wake recovery completed; reconciled active CATap sessions")
    }

    private nonisolated static func teardownNonisolatedResources(
        from box: OSAllocatedUnfairLock<AudioModuleObserverBox>,
        center: NotificationCenter,
        backend: any AudioHardwareBackend
    ) {
        let extracted = box.withLock { state -> AudioModuleObserverBox in
            let current = state
            state = AudioModuleObserverBox()
            return current
        }

        extracted.displayUpdatesTask?.cancel()
        extracted.backendEventsTask?.cancel()
        extracted.tapSignalsTask?.cancel()
        extracted.wakeRecoveryTask?.cancel()
        extracted.serviceRestartTask?.cancel()
        extracted.streamGraceSweepTask?.cancel()
        extracted.deviceSettleRecheckTask?.cancel()
        if let obs = extracted.willSleepObserver {
            center.removeObserver(obs)
        }
        if let obs = extracted.didWakeObserver {
            center.removeObserver(obs)
        }
        backend.stopListening()
    }

    private func scheduleNextStreamGraceSweepIfNeeded() {
        observerBox.withLock { $0.streamGraceSweepTask?.cancel() }
        guard moduleEnabled, let earliestDeadline = recentOutputHoldUntilByPID.values.min() else {
            return
        }

        let task = Task { [weak self] in
            let now = ContinuousClock.now
            if earliestDeadline > now {
                try? await Task.sleep(for: (earliestDeadline - now) + .milliseconds(15))
            }
            guard !Task.isCancelled else { return }
            await self?.expireStreamStopGraceIfNeeded()
        }
        observerBox.withLock { $0.streamGraceSweepTask = task }
    }

    private func expireStreamStopGraceIfNeeded() async {
        guard moduleEnabled, !isSystemSleeping, !isRecoveringServiceRestart else { return }
        await rebuildStateAndBroadcast(source: .hardwareEvent, reconcileTaps: false)
    }

    private static func transportSortRank(_ transport: AudioTransportKind) -> Int {
        switch transport {
        case .builtIn: return 0
        case .hdmi: return 1
        case .bluetooth: return 2
        case .usb: return 3
        case .aggregate: return 4
        case .virtual: return 5
        case .other: return 6
        }
    }

    private static func isOrderedBeforeStableDevice(_ lhs: AudioDeviceInfo, _ rhs: AudioDeviceInfo) -> Bool {
        let rankL = transportSortRank(lhs.transport)
        let rankR = transportSortRank(rhs.transport)
        if rankL != rankR { return rankL < rankR }
        let nameCmp = lhs.name.caseInsensitiveCompare(rhs.name)
        if nameCmp != .orderedSame { return nameCmp == .orderedAscending }
        return lhs.uid < rhs.uid
    }

    private func updateRuntimeState(_ next: ModuleRuntimeState) async {
        guard currentRuntimeState != next else { return }
        currentRuntimeState = next
        await eventBus.publish(.moduleStateChanged(.audio, next))
    }

    private func broadcastSnapshot(_ snapshot: AudioStateSnapshot) {
        for continuation in stateSubscribers.values {
            continuation.yield(snapshot)
        }
    }

    private func removeStateSubscriber(id: UUID) {
        stateSubscribers.removeValue(forKey: id)
    }
}
