import AppKit
import CoreAudio
import Darwin
@testable import FormaAudio
import FormaCore
import FormaUI
import Foundation
import os
import Testing

// MARK: - Helper Buffer List Builder for Real-Time DSP Verification

private func withAllocatedAudioBufferList<R>(
    specs: [(channels: UInt32, samples: [Float])],
    body: (UnsafeMutablePointer<AudioBufferList>, [UnsafeMutableBufferPointer<Float>]) throws -> R
) rethrows -> R {
    let count = specs.count
    let headerSize = MemoryLayout<AudioBufferList>.offset(of: \.mBuffers)!
    let totalBytes = headerSize + max(count, 1) * MemoryLayout<AudioBuffer>.stride

    let rawABL = UnsafeMutableRawPointer.allocate(
        byteCount: totalBytes,
        alignment: MemoryLayout<AudioBufferList>.alignment
    )
    rawABL.initializeMemory(as: UInt8.self, repeating: 0, count: totalBytes)
    let ablPtr = rawABL.assumingMemoryBound(to: AudioBufferList.self)
    ablPtr.pointee.mNumberBuffers = UInt32(count)

    var sampleStorages: [UnsafeMutableBufferPointer<Float>] = []
    sampleStorages.reserveCapacity(count)

    let buffersPtr = UnsafeMutableAudioBufferListPointer(ablPtr)
    for (idx, spec) in specs.enumerated() {
        let storage = UnsafeMutableBufferPointer<Float>.allocate(capacity: max(spec.samples.count, 1))
        for (sIdx, val) in spec.samples.enumerated() {
            storage[sIdx] = val
        }
        sampleStorages.append(storage)
        buffersPtr[idx] = AudioBuffer(
            mNumberChannels: spec.channels,
            mDataByteSize: UInt32(spec.samples.count * MemoryLayout<Float>.size),
            mData: spec.samples.isEmpty ? nil : UnsafeMutableRawPointer(storage.baseAddress)
        )
    }

    defer {
        for storage in sampleStorages {
            storage.deallocate()
        }
        rawABL.deallocate()
    }

    return try body(ablPtr, sampleStorages)
}

// MARK: - Echo-Simulating & Restartable Backend Doubles

private final class EchoingAndRestartableBackend: AudioHardwareBackend, @unchecked Sendable {
    private struct State {
        var devices: [RawAudioDeviceRecord]
        var processes: [RawAudioProcessRecord]
        var handler: (@Sendable (AudioBackendEvent) -> Void)?
        var isListening = false
        var resetAndReregisterCount = 0
        var lastResetDeviceIDs: Set<UInt32> = []
        var lastResetProcessIDs: Set<UInt32> = []
        var echoDelay: Duration
        var setVolumeLog: [(deviceID: UInt32, direction: AudioDeviceDirection, volume: Double)] = []
        var setMuteLog: [(deviceID: UInt32, direction: AudioDeviceDirection, muted: Bool)] = []
        var readDevicesCount = 0
        var readProcessesCount = 0
    }

    private let lock: OSAllocatedUnfairLock<State>

    init(
        devices: [RawAudioDeviceRecord],
        processes: [RawAudioProcessRecord] = [],
        echoDelay: Duration = .milliseconds(15)
    ) {
        self.lock = OSAllocatedUnfairLock(
            initialState: State(devices: devices, processes: processes, echoDelay: echoDelay)
        )
    }

    var resetAndReregisterCount: Int {
        lock.withLock { $0.resetAndReregisterCount }
    }

    var lastResetProcessIDs: Set<UInt32> {
        lock.withLock { $0.lastResetProcessIDs }
    }

    var setVolumeLog: [(deviceID: UInt32, direction: AudioDeviceDirection, volume: Double)] {
        lock.withLock { $0.setVolumeLog }
    }

    var setMuteLog: [(deviceID: UInt32, direction: AudioDeviceDirection, muted: Bool)] {
        lock.withLock { $0.setMuteLog }
    }

    var readDevicesCount: Int {
        lock.withLock { $0.readDevicesCount }
    }

    var readProcessesCount: Int {
        lock.withLock { $0.readProcessesCount }
    }

    func resetReadCounters() {
        lock.withLock {
            $0.readDevicesCount = 0
            $0.readProcessesCount = 0
        }
    }

    func setProcesses(_ procs: [RawAudioProcessRecord]) {
        lock.withLock { $0.processes = procs }
    }

    func emitEvent(_ event: AudioBackendEvent) {
        let cb = lock.withLock { $0.isListening ? $0.handler : nil }
        cb?(event)
    }

    func simulateDelayedStaleHardwareVolumeRead(deviceID: UInt32, staleVolume: Double) {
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
                    outputVolume: staleVolume,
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
        lock.withLock { state in
            state.readDevicesCount += 1
            return state.devices
        }
    }

    func readAudioProcesses() -> [RawAudioProcessRecord] {
        lock.withLock { state in
            state.readProcessesCount += 1
            return state.processes
        }
    }

    func setDefaultDevice(deviceID: UInt32, direction: AudioDeviceDirection) throws {
        lock.withLock { state in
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
                    isDefaultOutput: direction == .output ? (dev.id == deviceID) : dev.isDefaultOutput,
                    isDefaultInput: direction == .input ? (dev.id == deviceID) : dev.isDefaultInput
                )
            }
        }
    }

    func setNativeVolume(_ volume: Double, deviceID: UInt32, direction: AudioDeviceDirection) throws {
        let (delay, handler) = lock.withLock { state -> (Duration, (@Sendable (AudioBackendEvent) -> Void)?) in
            state.setVolumeLog.append((deviceID, direction, volume))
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
            return (state.echoDelay, state.isListening ? state.handler : nil)
        }

        if let handler {
            Task {
                if delay > .zero {
                    try? await Task.sleep(for: delay)
                }
                handler(.devicePropertyChanged(deviceID: deviceID))
            }
        }
    }

    func setNativeMuted(_ muted: Bool, deviceID: UInt32, direction: AudioDeviceDirection) throws {
        lock.withLock { state in
            state.setMuteLog.append((deviceID, direction, muted))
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

    func resetAndReregisterListeners(deviceIDs: Set<UInt32>, processObjectIDs: Set<UInt32>) {
        lock.withLock { state in
            state.resetAndReregisterCount += 1
            state.lastResetDeviceIDs = deviceIDs
            state.lastResetProcessIDs = processObjectIDs
        }
    }

    func stopListening() {
        lock.withLock { state in
            state.isListening = false
            state.handler = nil
        }
    }
}

private actor InspectableTapEngine: AppAudioTapControlling {
    private(set) var activeByPID: [Int32: (procObj: UInt32, outUID: String, gain: Double, muted: Bool)] = [:]
    private(set) var teardownAllCount = 0
    var probeSawNonZero = false
    var shouldDenyPermission = false

    func setShouldDenyPermission(_ deny: Bool) {
        shouldDenyPermission = deny
    }

    func setSignalEventHandler(_ handler: (@Sendable (TapSignalEvent) -> Void)?) {}

    func activeTappedPIDs() -> Set<Int32> {
        Set(activeByPID.keys)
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
        if shouldDenyPermission {
            throw FormaError.permissionDenied(.audioCapture)
        }
        activeByPID[pid] = (processObjectID, outputDeviceUID, gain, isMuted)
    }

    func teardownTap(for pid: Int32) {
        activeByPID.removeValue(forKey: pid)
    }

    func rebindAllActiveTaps(to outputDeviceUID: String) {
        for pid in Array(activeByPID.keys) {
            if var item = activeByPID[pid] {
                item.outUID = outputDeviceUID
                activeByPID[pid] = item
            }
        }
    }

    func teardownAllTaps() {
        teardownAllCount += 1
        activeByPID.removeAll()
    }

    func runNonMutingPermissionProbe(processObjectID: UInt32?, outputDeviceUID: String?) async throws -> Bool {
        if shouldDenyPermission {
            throw FormaError.permissionDenied(.audioCapture)
        }
        return probeSawNonZero
    }
}

// MARK: - QA-004 P0 & P1 Regression Suites

@Suite("QA-004 P0, P1 & P2 Regression Suites")
struct QAAudit004RegressionTests {

    // ① Pure POD Real-Time IOProc DSP, Duplex Input Offset, Planar Validation, Multichannel Zeroing & Format Safety
    @Test("Group 1: Pure POD realtime DSP handles duplex buffer offset, strict planar vs interleaved, 7.1 zeroing, pipe signal & non-Float32 rejection")
    func realtimePODDSPAndStreamSafety() throws {
        let validInterleavedFloat32 = AudioStreamBasicDescription(
            mSampleRate: 48_000,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8,
            mFramesPerPacket: 1,
            mBytesPerFrame: 8,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        let validPlanarFloat32 = AudioStreamBasicDescription(
            mSampleRate: 44_100,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        try PerAppTapDSP.validateFloat32LPCM(validInterleavedFloat32, streamLabel: "Interleaved")
        try PerAppTapDSP.validateFloat32LPCM(validPlanarFloat32, streamLabel: "Planar")

        let int16PCM = AudioStreamBasicDescription(
            mSampleRate: 48_000,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 16,
            mReserved: 0
        )
        #expect(throws: FormaError.self) {
            try PerAppTapDSP.validateFloat32LPCM(int16PCM, streamLabel: "Int16")
        }

        let ac3Compressed = AudioStreamBasicDescription(
            mSampleRate: 48_000,
            mFormatID: kAudioFormatAC3,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: 1536,
            mBytesPerFrame: 0,
            mChannelsPerFrame: 6,
            mBitsPerChannel: 0,
            mReserved: 0
        )
        #expect(throws: FormaError.self) {
            try PerAppTapDSP.validateFloat32LPCM(ac3Compressed, streamLabel: "AC3")
        }

        #expect(LiveCoreAudioBackend.shouldHideDevice(isHiddenProperty: nil, uid: "com.thirdparty.usb-dac") == false)
        #expect(LiveCoreAudioBackend.shouldHideDevice(isHiddenProperty: 0, uid: "BuiltInSpeakerDevice") == false)
        #expect(LiveCoreAudioBackend.shouldHideDevice(isHiddenProperty: 1, uid: "HiddenSystemDevice") == true)
        #expect(LiveCoreAudioBackend.shouldHideDevice(isHiddenProperty: nil, uid: "com.forma.app.catap.123") == true)

        let offset = try PerAppTapDSP.computeTapInputBufferOffset(
            outputSubDeviceInputBufferCount: 1,
            aggregateInputBufferCount: 3
        )
        #expect(offset == 1)

        var pipeFDs: [Int32] = [-1, -1]
        #expect(Darwin.pipe(&pipeFDs) == 0)
        _ = fcntl(pipeFDs[0], F_SETFL, O_NONBLOCK)
        _ = fcntl(pipeFDs[1], F_SETFL, O_NONBLOCK)
        defer {
            _ = Darwin.close(pipeFDs[0])
            _ = Darwin.close(pipeFDs[1])
        }

        let podPtr = UnsafeMutablePointer<RealtimeTapPOD>.allocate(capacity: 1)
        podPtr.initialize(
            to: RealtimeTapPOD(
                initialGain: 0.50,
                tapBufferOffset: offset,
                silenceThresholdFrames: 8,
                signalWriteFD: pipeFDs[1]
            )
        )
        defer {
            podPtr.deinitialize(count: 1)
            podPtr.deallocate()
        }

        withAllocatedAudioBufferList(
            specs: [
                (channels: 1, samples: [0.95, 0.95, 0.95, 0.95]),
                (channels: 1, samples: [0.40, 0.40, 0.40, 0.40]),
                (channels: 1, samples: [-0.60, -0.60, -0.60, -0.60])
            ]
        ) { inABL, _ in
            withAllocatedAudioBufferList(
                specs: [
                    (channels: 8, samples: [Float](repeating: 99.0, count: 6 * 8)),
                    (channels: 2, samples: [Float](repeating: 99.0, count: 8))
                ]
            ) { outABL, outStorages in
                PerAppTapDSP.processRealtimeBuffers(
                    inInputData: inABL,
                    outOutputData: outABL,
                    podPtr: podPtr
                )

                let main71 = outStorages[0]
                let auxStream = outStorages[1]

                for frame in 0..<4 {
                    let base = frame * 8
                    #expect(abs(main71[base + 0] - 0.20) < 0.0001)
                    #expect(abs(main71[base + 1] - (-0.30)) < 0.0001)
                    for ch in 2..<8 {
                        #expect(main71[base + ch] == 0.0)
                    }
                }
                for idx in (4 * 8)..<(6 * 8) {
                    #expect(main71[idx] == 0.0)
                }
                #expect(auxStream.allSatisfy { $0 == 0.0 })
            }
        }

        var signalByte: UInt8 = 0
        let readRes = Darwin.read(pipeFDs[0], &signalByte, 1)
        #expect(readRes == 1)
        #expect(signalByte == TapSignalWireByte.confirmedNonZero)
    }

    // ② Native CoreAudio Asynchronous `devicePropertyChanged` Echo Shield & Duplex Direction Isolation
    @Test("Group 2: Shields slider & memory from lagging native devicePropertyChanged echoes and isolates duplex USB input vs output")
    @MainActor
    func nativeEchoAntiBounceAndDuplexDirectionIsolation() async throws {
        let suiteName = "com.forma.tests.qa004.echo.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let duplexUSBHeadset = RawAudioDeviceRecord(
            id: 42,
            uid: "usb-duplex-headset",
            name: "USB Studio Headset",
            rawTransportType: kAudioDeviceTransportTypeUSB,
            transport: .usb,
            hasOutputStreams: true,
            hasInputStreams: true,
            sampleRateHz: 48_000,
            outputVolume: 0.50,
            hasNativeOutputVolume: true,
            outputMuted: false,
            canMuteOutput: true,
            inputVolume: 0.80,
            hasNativeInputVolume: true,
            inputMuted: false,
            canMuteInput: true,
            isDefaultOutput: true,
            isDefaultInput: true
        )

        let backend = EchoingAndRestartableBackend(
            devices: [duplexUSBHeadset],
            echoDelay: .milliseconds(20)
        )
        let module = FormaAudioModule(
            userDefaults: UserDefaults(suiteName: suiteName)!,
            selfWriteEchoWindow: .milliseconds(400),
            codeSignatureID: "test-sig-echo",
            backend: backend,
            tapEngine: InspectableTapEngine()
        )
        try await module.start()

        let appState = FormaAppState(
            eventBus: FormaEventBus(),
            registeredModules: [module],
            audioController: module,
            sliderSettleDuration: .milliseconds(300)
        )
        try await Task.sleep(for: .milliseconds(20))

        appState.setAudioDeviceSliderEditing(true, deviceUID: "usb-duplex-headset", direction: .output)
        appState.setAudioDeviceVolume(0.92, deviceUID: "usb-duplex-headset", direction: .output)
        try await Task.sleep(for: .milliseconds(5))
        appState.setAudioDeviceVolume(0.18, deviceUID: "usb-duplex-headset", direction: .output)
        try await Task.sleep(for: .milliseconds(5))
        appState.setAudioDeviceVolume(0.64, deviceUID: "usb-duplex-headset", direction: .output)
        appState.setAudioDeviceSliderEditing(false, deviceUID: "usb-duplex-headset", direction: .output)

        try await Task.sleep(for: .milliseconds(25))
        // Simulate lagging CoreAudio listener reporting the earlier intermediate `0.18` write after finger release!
        backend.simulateDelayedStaleHardwareVolumeRead(deviceID: 42, staleVolume: 0.18)
        try await Task.sleep(for: .milliseconds(45))

        let outDev = try #require(appState.audioSnapshot.defaultOutputDevice)
        #expect(abs((outDev.volume ?? 0) - 0.64) < 0.0001)
        let remembered = await module.currentSnapshot().rememberedVolumesByUID["usb-duplex-headset"]
        #expect(abs((remembered ?? 0) - 0.64) < 0.0001)

        // Dragging native CoreAudio output to 0.0 must NOT falsely mark `isMuted = true`
        appState.setAudioDeviceVolume(0.0, deviceUID: "usb-duplex-headset", direction: .output)
        #expect(appState.audioSnapshot.defaultOutputDevice?.isMuted == false)
        try await Task.sleep(for: .milliseconds(30))
        appState.setAudioDeviceVolume(0.64, deviceUID: "usb-duplex-headset", direction: .output)
        try await Task.sleep(for: .milliseconds(30))

        // Duplex Input Mic volume & mute (`direction: .input`) NEVER touches Output Speaker!
        appState.setAudioDeviceVolume(0.33, deviceUID: "usb-duplex-headset", direction: .input)
        appState.toggleAudioDeviceMute(deviceUID: "usb-duplex-headset", direction: .input)
        try await Task.sleep(for: .milliseconds(40))

        let finalSnap = await module.currentSnapshot()
        let finalOut = try #require(finalSnap.defaultOutputDevice)
        let finalIn = try #require(finalSnap.defaultInputDevice)

        #expect(abs((finalOut.volume ?? 0) - 0.64) < 0.0001)
        #expect(finalOut.isMuted == false)
        #expect(abs((finalIn.volume ?? 0) - 0.33) < 0.0001)
        #expect(finalIn.isMuted == true)

        appState.prepareForSystemTermination()
        await module.stop()
    }

    // ③ `coreaudiod` Restart (`.serviceRestarted`) Listener Purge & Active Tap Recovery
    @Test("Group 3: Recovers from coreaudiod .serviceRestarted by purging stale ID listeners, preserving desired mixes across transient empty list, and remounting taps")
    func coreAudioServiceRestartRecovery() async throws {
        let suiteName = "com.forma.tests.qa004.restart.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let speaker = RawAudioDeviceRecord(
            id: 30,
            uid: "builtin-speaker",
            name: "Mac mini扬声器",
            rawTransportType: kAudioDeviceTransportTypeBuiltIn,
            transport: .builtIn,
            hasOutputStreams: true,
            hasInputStreams: false,
            sampleRateHz: 48_000,
            outputVolume: 0.50,
            hasNativeOutputVolume: true,
            outputMuted: false,
            canMuteOutput: true,
            inputVolume: nil,
            hasNativeInputVolume: false,
            inputMuted: false,
            canMuteInput: false,
            isDefaultOutput: true,
            isDefaultInput: false
        )
        let chromeProc = RawAudioProcessRecord(
            processObjectID: 501,
            pid: 5566,
            bundleID: "com.google.Chrome",
            displayName: "Google Chrome",
            appBundlePath: "/Applications/Google Chrome.app",
            isRunningOutput: true
        )

        let backend = EchoingAndRestartableBackend(devices: [speaker], processes: [chromeProc])
        let tapEngine = InspectableTapEngine()

        let module = FormaAudioModule(
            userDefaults: UserDefaults(suiteName: suiteName)!,
            serviceRestartSettleDelay: .milliseconds(35),
            codeSignatureID: "test-sig-restart",
            backend: backend,
            tapEngine: tapEngine
        )
        try await module.start()
        try await module.setAppAudioGain(0.45, pid: 5566)
        #expect(await module.currentSnapshot().activeTapCount == 1)

        backend.setProcesses([])
        backend.emitEvent(.serviceRestarted)
        backend.emitEvent(.processesChanged)

        try await Task.sleep(for: .milliseconds(15))
        #expect(await tapEngine.teardownAllCount >= 1)
        backend.setProcesses([chromeProc])

        try await Task.sleep(for: .milliseconds(50))

        #expect(backend.resetAndReregisterCount == 1)
        #expect(backend.lastResetProcessIDs.contains(501))
        #expect(await module.currentSnapshot().activeTapCount == 1)
        #expect(abs((await module.currentSnapshot().appChannels.first?.gain ?? 0) - 0.45) < 0.0001)

        await module.stop()
        try await module.start()
        #expect(await module.currentSnapshot().activeTapCount == 0)
        await module.stop()
    }

    // ④ Sleep Guard (`isSystemSleeping`), `verifyAudioCaptureAccess` Probe State Preservation & Code-Signature Persistence
    @Test("Group 4: Blocks concurrent callbacks during system sleep, preserves explicit permission probe state, and scopes persisted confirmation to code signature")
    func sleepGuardAndPermissionProbePersistence() async throws {
        let suiteName = "com.forma.tests.qa004.sleepprobe.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let wakeCenter = NotificationCenter()
        let speaker = RawAudioDeviceRecord(
            id: 30,
            uid: "builtin-speaker",
            name: "Mac mini扬声器",
            rawTransportType: kAudioDeviceTransportTypeBuiltIn,
            transport: .builtIn,
            hasOutputStreams: true,
            hasInputStreams: false,
            sampleRateHz: 48_000,
            outputVolume: 0.60,
            hasNativeOutputVolume: true,
            outputMuted: false,
            canMuteOutput: true,
            inputVolume: nil,
            hasNativeInputVolume: false,
            inputMuted: false,
            canMuteInput: false,
            isDefaultOutput: true,
            isDefaultInput: false
        )
        let musicProc = RawAudioProcessRecord(
            processObjectID: 801,
            pid: 3344,
            bundleID: "com.netease.163music",
            displayName: "网易云音乐",
            appBundlePath: "/Applications/NeteaseMusic.app",
            isRunningOutput: true
        )

        let backend = EchoingAndRestartableBackend(devices: [speaker], processes: [musicProc])
        let tapEngine = InspectableTapEngine()

        let module = FormaAudioModule(
            userDefaults: UserDefaults(suiteName: suiteName)!,
            sleepWakeCenter: wakeCenter,
            wakeRecoveryDelay: .milliseconds(45),
            codeSignatureID: "designated:com.forma.app:FORMA-Dev-v1",
            backend: backend,
            tapEngine: tapEngine
        )
        try await module.start()

        try await module.verifyAudioCaptureAccess()
        #expect(await module.currentSnapshot().capturePermissionState == .probeTriggeredAwaitingPlayback)

        let afterRefresh = await module.refreshDevices()
        #expect(afterRefresh.capturePermissionState == .probeTriggeredAwaitingPlayback)

        try await module.setAppAudioGain(0.35, pid: 3344)
        #expect(await module.currentSnapshot().activeTapCount == 1)

        wakeCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        try await Task.sleep(for: .milliseconds(20))
        #expect(await module.currentSnapshot().activeTapCount == 0)

        backend.emitEvent(.devicesChanged)
        backend.emitEvent(.defaultOutputChanged)
        backend.emitEvent(.processesChanged)
        try await Task.sleep(for: .milliseconds(25))
        #expect(await module.currentSnapshot().activeTapCount == 0)

        wakeCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        try await Task.sleep(for: .milliseconds(80))
        #expect(await module.currentSnapshot().activeTapCount == 1)

        await module.stop()

        // Code-signature-scoped permission confirmation persistence & revocation on explicit denial
        PerDeviceVolumeStore(userDefaults: UserDefaults(suiteName: suiteName)!)
            .markCaptureConfirmed(forSignature: "designated:com.forma.app:FORMA-Dev-v1")

        let relaunchedSameSig = FormaAudioModule(
            userDefaults: UserDefaults(suiteName: suiteName)!,
            codeSignatureID: "designated:com.forma.app:FORMA-Dev-v1",
            backend: backend,
            tapEngine: tapEngine
        )
        #expect(await relaunchedSameSig.currentSnapshot().capturePermissionState == .activeConfirmed)

        let relaunchedDifferentSig = FormaAudioModule(
            userDefaults: UserDefaults(suiteName: suiteName)!,
            codeSignatureID: "cdhash:deadbeef9999",
            backend: backend,
            tapEngine: tapEngine
        )
        #expect(await relaunchedDifferentSig.currentSnapshot().capturePermissionState == .standbyNotRequested)

        try await relaunchedSameSig.start()
        await tapEngine.setShouldDenyPermission(true)
        await #expect(throws: FormaError.self) {
            try await relaunchedSameSig.verifyAudioCaptureAccess()
        }
        let checkStore = PerDeviceVolumeStore(userDefaults: UserDefaults(suiteName: suiteName)!)
        #expect(checkStore.isCaptureConfirmed(forSignature: "designated:com.forma.app:FORMA-Dev-v1") == false)
        await relaunchedSameSig.stop()
    }

    // ⑤ Stable Device & App Ordering + Stream-Stop Grace Period Anti-Flicker
    @Test("Group 5: Preserves exact device and app row ordering across switches/taps and holds alive apps during brief stream-stop grace window")
    func stableListOrderingAndStreamStopGraceAntiFlicker() async throws {
        let suiteName = "com.forma.tests.qa004.stability.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let devices: [RawAudioDeviceRecord] = [
            RawAudioDeviceRecord(
                id: 10,
                uid: "bt-studio-speaker",
                name: "Studio BT Speaker",
                rawTransportType: kAudioDeviceTransportTypeBluetooth,
                transport: .bluetooth,
                hasOutputStreams: true,
                hasInputStreams: false,
                sampleRateHz: 44_100,
                outputVolume: 0.40,
                hasNativeOutputVolume: true,
                outputMuted: false,
                canMuteOutput: true,
                inputVolume: nil,
                hasNativeInputVolume: false,
                inputMuted: false,
                canMuteInput: false,
                isDefaultOutput: true,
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
                isDefaultOutput: false,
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
                outputVolume: 0.60,
                hasNativeOutputVolume: true,
                outputMuted: false,
                canMuteOutput: true,
                inputVolume: nil,
                hasNativeInputVolume: false,
                inputMuted: false,
                canMuteInput: false,
                isDefaultOutput: false,
                isDefaultInput: false
            )
        ]

        let appleMusic = RawAudioProcessRecord(
            processObjectID: 901,
            pid: 1001,
            bundleID: "com.apple.Music",
            displayName: "Apple Music",
            appBundlePath: "/System/Applications/Music.app",
            isRunningOutput: true
        )
        let netease = RawAudioProcessRecord(
            processObjectID: 902,
            pid: 2002,
            bundleID: "com.netease.163music",
            displayName: "网易云音乐",
            appBundlePath: "/Applications/NeteaseMusic.app",
            isRunningOutput: true
        )

        let backend = EchoingAndRestartableBackend(devices: devices, processes: [netease, appleMusic])
        let module = FormaAudioModule(
            userDefaults: UserDefaults(suiteName: suiteName)!,
            streamStopGraceDuration: .milliseconds(120),
            codeSignatureID: "test-sig-stability",
            backend: backend,
            tapEngine: InspectableTapEngine()
        )
        try await module.start()

        // 5A. Switching default output across all 3 devices NEVER shuffles row order!
        let initialOrder = await module.currentSnapshot().outputDevices.map(\.uid)
        #expect(initialOrder == ["builtin-mac-mini-speaker", "hdmi-external-4k", "bt-studio-speaker"])

        try await module.setDefaultDevice(uid: "hdmi-external-4k", direction: .output)
        #expect(await module.currentSnapshot().outputDevices.map(\.uid) == initialOrder)
        #expect(await module.currentSnapshot().defaultOutputDevice?.uid == "hdmi-external-4k")

        try await module.setDefaultDevice(uid: "builtin-mac-mini-speaker", direction: .output)
        #expect(await module.currentSnapshot().outputDevices.map(\.uid) == initialOrder)
        #expect(await module.currentSnapshot().defaultOutputDevice?.uid == "builtin-mac-mini-speaker")

        // 5B. Attenuating or muting the 2nd app ("网易云音乐") NEVER jumps it above the 1st app ("Apple Music")!
        let initialAppOrder = await module.currentSnapshot().appChannels.map(\.pid)
        #expect(initialAppOrder == [1001, 2002])

        try await module.setAppAudioGain(0.45, pid: 2002)
        #expect(await module.currentSnapshot().appChannels.map(\.pid) == [1001, 2002])

        try await module.setAppAudioMuted(true, pid: 2002)
        #expect(await module.currentSnapshot().appChannels.map(\.pid) == [1001, 2002])

        // Restore both to 100% unmuted so neither is held by an active tap
        await module.resetAllAppAudioChannels()
        #expect(await module.currentSnapshot().appChannels.map(\.pid) == [1001, 2002])

        // 5C. Stream-stop grace window: Apple Music briefly flips `isRunningOutput` 1 -> 0 while alive -> stays visible inside 120ms,
        //     then auto-expires cleanly after 120ms if still silent!
        let pausedAppleMusic = RawAudioProcessRecord(
            processObjectID: 901,
            pid: 1001,
            bundleID: "com.apple.Music",
            displayName: "Apple Music",
            appBundlePath: "/System/Applications/Music.app",
            isRunningOutput: false
        )
        backend.setProcesses([netease, pausedAppleMusic])
        backend.emitEvent(.processesChanged)
        try await Task.sleep(for: .milliseconds(25))

        // Inside 120ms grace window: Apple Music is STILL retained without flickering out!
        #expect(await module.currentSnapshot().appChannels.map(\.pid) == [1001, 2002])

        // Wait past 120ms grace window -> Apple Music cleanly expires!
        try await Task.sleep(for: .milliseconds(140))
        #expect(await module.currentSnapshot().appChannels.map(\.pid) == [2002])

        // 5D. Genuine process exit (`processes = []`) removes immediately in 0ms without waiting for grace window!
        let pausedNetease = RawAudioProcessRecord(
            processObjectID: 902,
            pid: 2002,
            bundleID: "com.netease.163music",
            displayName: "网易云音乐",
            appBundlePath: "/Applications/NeteaseMusic.app",
            isRunningOutput: false
        )
        backend.setProcesses([pausedNetease])
        backend.emitEvent(.processesChanged)
        try await Task.sleep(for: .milliseconds(15))
        #expect(await module.currentSnapshot().appChannels.map(\.pid) == [2002])

        backend.setProcesses([])
        backend.emitEvent(.processesChanged)
        try await Task.sleep(for: .milliseconds(15))
        #expect(await module.currentSnapshot().appChannels.isEmpty == true)

        await module.stop()
    }

    // ⑥ Bluetooth Volume Fast-Path & Self-Echo Storm Elimination
    @Test("Group 6: Native Bluetooth volume writes and self-echo bursts skip process/HDMI rebuild storms while external changes still sync cleanly")
    func bluetoothVolumeFastPathEliminatesIPCStorm() async throws {
        let suiteName = "com.forma.tests.qa004.btfast.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let btSpeaker = RawAudioDeviceRecord(
            id: 270,
            uid: "AA-BB-CC-DD-EE-01:output",
            name: "Studio BT Speaker",
            rawTransportType: kAudioDeviceTransportTypeBluetooth,
            transport: .bluetooth,
            hasOutputStreams: true,
            hasInputStreams: false,
            sampleRateHz: 44_100,
            outputVolume: 0.25,
            hasNativeOutputVolume: true,
            outputMuted: false,
            canMuteOutput: true,
            inputVolume: nil,
            hasNativeInputVolume: false,
            inputMuted: false,
            canMuteInput: false,
            isDefaultOutput: true,
            isDefaultInput: false
        )

        let backend = EchoingAndRestartableBackend(
            devices: [btSpeaker],
            echoDelay: .milliseconds(5)
        )
        let module = FormaAudioModule(
            userDefaults: UserDefaults(suiteName: suiteName)!,
            selfWriteEchoWindow: .milliseconds(450),
            codeSignatureID: "test-sig-bt-fast",
            backend: backend,
            tapEngine: InspectableTapEngine()
        )
        try await module.start()
        backend.resetReadCounters()

        // 1. Write Bluetooth volume + simulate 6 simultaneous CoreAudio property listener echoes (vmvc, vol[0..2], mute[0..1])
        try await module.setDeviceVolume(0.55, deviceUID: btSpeaker.uid, direction: .output)
        for _ in 0..<6 {
            backend.emitEvent(.devicePropertyChanged(deviceID: btSpeaker.id))
        }
        try await Task.sleep(for: .milliseconds(35))

        // Fast-path must perform ZERO `readAudioProcesses()` scans and at most 1 `readDevices()` per call/event (never 2x rebuild storms!)
        #expect(backend.readProcessesCount == 0)
        #expect(backend.readDevicesCount <= 8)
        let afterSelfWrite = await module.currentSnapshot().defaultOutputDevice
        #expect(abs((afterSelfWrite?.volume ?? 0.0) - 0.55) < 0.0001)

        // 2. Genuine external ControlCenter volume change (0.75) updates snapshot via fast-path with ZERO `readAudioProcesses()` scans!
        backend.resetReadCounters()
        backend.simulateDelayedStaleHardwareVolumeRead(deviceID: btSpeaker.id, staleVolume: 0.75)
        try await Task.sleep(for: .milliseconds(35))

        #expect(backend.readProcessesCount == 0)
        #expect(backend.readDevicesCount == 1)
        let afterExternal = await module.currentSnapshot().defaultOutputDevice
        #expect(abs((afterExternal?.volume ?? 0.0) - 0.75) < 0.0001)

        await module.stop()
    }
}
