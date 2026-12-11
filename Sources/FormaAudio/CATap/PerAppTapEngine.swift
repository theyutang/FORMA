import CoreAudio
import Darwin
import Dispatch
import FormaCore
import Foundation
import os
import Synchronization

public enum TapSignalEvent: Sendable, Equatable {
    case confirmedNonZeroAudio(pid: Int32)
    case suspectedZeroFramesTimeout(pid: Int32)
    case tapFailed(pid: Int32, reason: String)
}

public protocol AppAudioTapControlling: Sendable {
    func applyTapState(
        pid: Int32,
        processObjectID: UInt32,
        outputDeviceUID: String,
        gain: Double,
        isMuted: Bool
    ) async throws
    func teardownTap(for pid: Int32) async
    func rebindAllActiveTaps(to outputDeviceUID: String) async
    func teardownAllTaps() async
    func activeTappedPIDs() async -> Set<Int32>
    func runNonMutingPermissionProbe(processObjectID: UInt32?, outputDeviceUID: String?) async throws -> Bool
    func setSignalEventHandler(_ handler: (@Sendable (TapSignalEvent) -> Void)?) async
}

// MARK: - Pure POD Real-Time State (100% Zero ARC, Zero Heap Allocation, Zero Locks)

enum TapSignalWireByte {
    static let confirmedNonZero: UInt8 = 1
    static let zeroTimeoutReached: UInt8 = 2
}

struct RealtimeTapPOD: ~Copyable {
    let targetGainBits: Atomic<UInt32>
    let notifiedNonZero: Atomic<Bool>
    let notifiedZeroTimeout: Atomic<Bool>
    let resetZeroCounterFlag: Atomic<Bool>
    let tapBufferOffset: Int
    let silenceThresholdFrames: UInt64
    let signalWriteFD: Int32
    var currentGain: Float
    var consecutiveZeroFrames: UInt64

    init(
        initialGain: Float,
        tapBufferOffset: Int,
        silenceThresholdFrames: UInt64,
        signalWriteFD: Int32
    ) {
        self.targetGainBits = Atomic<UInt32>(initialGain.bitPattern)
        self.notifiedNonZero = Atomic<Bool>(false)
        self.notifiedZeroTimeout = Atomic<Bool>(false)
        self.resetZeroCounterFlag = Atomic<Bool>(false)
        self.tapBufferOffset = tapBufferOffset
        self.silenceThresholdFrames = silenceThresholdFrames
        self.signalWriteFD = signalWriteFD
        self.currentGain = initialGain
        self.consecutiveZeroFrames = 0
    }
}

// MARK: - Pure Real-Time DSP & Format Validator (Directly Testable)

enum PerAppTapDSP {
    static func isFloat32NativeLinearPCM(_ asbd: AudioStreamBasicDescription) -> Bool {
        guard asbd.mFormatID == kAudioFormatLinearPCM,
              (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0,
              asbd.mBitsPerChannel == 32,
              asbd.mChannelsPerFrame >= 1
        else {
            return false
        }

        let nativeBigEndianFlag = UInt32(kAudioFormatFlagsNativeEndian) & kAudioFormatFlagIsBigEndian
        guard (asbd.mFormatFlags & kAudioFormatFlagIsBigEndian) == nativeBigEndianFlag else {
            return false
        }

        let isNonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        let expectedBytesPerFrame = isNonInterleaved
            ? UInt32(MemoryLayout<Float>.size)
            : UInt32(MemoryLayout<Float>.size) * asbd.mChannelsPerFrame

        if asbd.mBytesPerFrame != 0 && asbd.mBytesPerFrame != expectedBytesPerFrame {
            return false
        }
        return true
    }

    static func validateFloat32LPCM(_ asbd: AudioStreamBasicDescription, streamLabel: String) throws {
        guard isFloat32NativeLinearPCM(asbd) else {
            throw FormaError.capabilityUnsupported(
                "\(streamLabel) 不是 32-bit Float 原生线性 PCM 格式（formatID=\(asbd.mFormatID), bits=\(asbd.mBitsPerChannel), flags=\(asbd.mFormatFlags)），已拒绝挂载以保护硬件输出"
            )
        }
    }

    static func computeTapInputBufferOffset(
        outputSubDeviceInputBufferCount: Int,
        aggregateInputBufferCount: Int
    ) throws -> Int {
        guard outputSubDeviceInputBufferCount >= 0,
              aggregateInputBufferCount > outputSubDeviceInputBufferCount
        else {
            throw FormaError.hardwareIOFailed(
                component: "CoreAudio.TapStreamLayout",
                code: -1,
                message: "聚合设备输入缓冲不足（子设备输入缓冲=\(outputSubDeviceInputBufferCount), 聚合总输入缓冲=\(aggregateInputBufferCount)）"
            )
        }
        return outputSubDeviceInputBufferCount
    }

    @inline(__always)
    private static func bufferFrameCapacity(_ buf: AudioBuffer) -> Int {
        guard buf.mData != nil, buf.mNumberChannels >= 1, buf.mDataByteSize > 0 else {
            return 0
        }
        return Int(buf.mDataByteSize) / (MemoryLayout<Float>.size * Int(buf.mNumberChannels))
    }

    static func processRealtimeBuffers(
        inInputData: UnsafePointer<AudioBufferList>,
        outOutputData: UnsafeMutablePointer<AudioBufferList>,
        podPtr: UnsafeMutablePointer<RealtimeTapPOD>
    ) {
        let inBuffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInputData))
        let outBuffers = UnsafeMutableAudioBufferListPointer(outOutputData)

        // 1. Explicitly zero ALL output buffers upfront so 5.1/7.1 multichannel (>2ch),
        //    secondary output streams, tail frames, and early-return paths are 100% silent.
        for idx in 0..<outBuffers.count {
            if let outData = outBuffers[idx].mData, outBuffers[idx].mDataByteSize > 0 {
                memset(outData, 0, Int(outBuffers[idx].mDataByteSize))
            }
        }

        let tapOffset = podPtr.pointee.tapBufferOffset
        guard !outBuffers.isEmpty, tapOffset >= 0, tapOffset < inBuffers.count else {
            return
        }

        // 2. Strict Planar (Non-Interleaved) detection: BOTH buffer count >= 2 AND mNumberChannels == 1 on each plane!
        let tapBufCount = inBuffers.count - tapOffset
        let inBuf0 = inBuffers[tapOffset]
        let inIsPlanarStereo = tapBufCount >= 2
            && inBuf0.mNumberChannels == 1
            && inBuffers[tapOffset + 1].mNumberChannels == 1
            && inBuf0.mData != nil
            && inBuffers[tapOffset + 1].mData != nil

        let outBuf0 = outBuffers[0]
        let outIsPlanarStereo = outBuffers.count >= 2
            && outBuf0.mNumberChannels == 1
            && outBuffers[1].mNumberChannels == 1
            && outBuf0.mData != nil
            && outBuffers[1].mData != nil

        // 3. Compute safe minimum frameCount across every buffer that will actually be read or written.
        let safeInFrames = inIsPlanarStereo
            ? min(bufferFrameCapacity(inBuf0), bufferFrameCapacity(inBuffers[tapOffset + 1]))
            : bufferFrameCapacity(inBuf0)
        let safeOutFrames = outIsPlanarStereo
            ? min(bufferFrameCapacity(outBuf0), bufferFrameCapacity(outBuffers[1]))
            : bufferFrameCapacity(outBuf0)

        let frameCount = min(safeInFrames, safeOutFrames)
        guard frameCount > 0 else {
            return
        }

        let targetGain = Float(bitPattern: podPtr.pointee.targetGainBits.load(ordering: .relaxed))
        var currentGain = podPtr.pointee.currentGain
        let rampFrames = 128
        let effectiveRamp = min(frameCount, rampFrames)
        let gainStep = (targetGain - currentGain) / Float(max(rampFrames, 1))

        let inCh0 = Int(max(inBuf0.mNumberChannels, 1))
        let outCh0 = Int(max(outBuf0.mNumberChannels, 1))

        let inPtr0 = inBuf0.mData?.assumingMemoryBound(to: Float.self)
        let inPtr1 = inIsPlanarStereo ? inBuffers[tapOffset + 1].mData?.assumingMemoryBound(to: Float.self) : nil
        let outPtr0 = outBuf0.mData?.assumingMemoryBound(to: Float.self)
        let outPtr1 = outIsPlanarStereo ? outBuffers[1].mData?.assumingMemoryBound(to: Float.self) : nil

        var sawNonZeroInCycle = false

        for frame in 0..<frameCount {
            if frame < effectiveRamp {
                currentGain += gainStep
            } else {
                currentGain = targetGain
            }

            var left: Float = 0
            var right: Float = 0

            if inIsPlanarStereo, let p0 = inPtr0, let p1 = inPtr1 {
                left = p0[frame]
                right = p1[frame]
            } else if let p0 = inPtr0 {
                if inCh0 >= 2 {
                    let base = frame * inCh0
                    left = p0[base]
                    right = p0[base + 1]
                } else {
                    left = p0[frame]
                    right = left
                }
            }

            if abs(left) > 1e-7 || abs(right) > 1e-7 {
                sawNonZeroInCycle = true
            }

            let outL = left * currentGain
            let outR = right * currentGain

            if outIsPlanarStereo, let o0 = outPtr0, let o1 = outPtr1 {
                o0[frame] = outL
                o1[frame] = outR
            } else if let o0 = outPtr0 {
                if outCh0 >= 2 {
                    // Channels 2..<outCh0 (e.g. 5.1/7.1) were already explicitly zeroed upfront!
                    let base = frame * outCh0
                    o0[base] = outL
                    o0[base + 1] = outR
                } else {
                    o0[frame] = 0.5 * (outL + outR)
                }
            }
        }

        if frameCount >= rampFrames {
            podPtr.pointee.currentGain = targetGain
        } else {
            podPtr.pointee.currentGain = currentGain
        }

        if podPtr.pointee.resetZeroCounterFlag.compareExchange(
            expected: true,
            desired: false,
            ordering: .relaxed
        ).exchanged {
            podPtr.pointee.consecutiveZeroFrames = 0
        }

        let writeFD = podPtr.pointee.signalWriteFD
        if sawNonZeroInCycle {
            podPtr.pointee.consecutiveZeroFrames = 0
            if podPtr.pointee.notifiedNonZero.compareExchange(
                expected: false,
                desired: true,
                ordering: .relaxed
            ).exchanged, writeFD >= 0 {
                var byte = TapSignalWireByte.confirmedNonZero
                _ = Darwin.write(writeFD, &byte, 1)
            }
        } else if targetGain > 0.001 && !podPtr.pointee.notifiedNonZero.load(ordering: .relaxed) {
            podPtr.pointee.consecutiveZeroFrames &+= UInt64(frameCount)
            if podPtr.pointee.consecutiveZeroFrames >= podPtr.pointee.silenceThresholdFrames {
                if podPtr.pointee.notifiedZeroTimeout.compareExchange(
                    expected: false,
                    desired: true,
                    ordering: .relaxed
                ).exchanged, writeFD >= 0 {
                    var byte = TapSignalWireByte.zeroTimeoutReached
                    _ = Darwin.write(writeFD, &byte, 1)
                }
            }
        }
    }
}

private func formaRealtimeTapIOProc(
    _ inDevice: AudioObjectID,
    _ inNow: UnsafePointer<AudioTimeStamp>,
    _ inInputData: UnsafePointer<AudioBufferList>,
    _ inInputTime: UnsafePointer<AudioTimeStamp>,
    _ outOutputData: UnsafeMutablePointer<AudioBufferList>,
    _ inOutputTime: UnsafePointer<AudioTimeStamp>,
    _ inClientData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let inClientData else { return noErr }
    let podPtr = inClientData.assumingMemoryBound(to: RealtimeTapPOD.self)
    PerAppTapDSP.processRealtimeBuffers(
        inInputData: inInputData,
        outOutputData: outOutputData,
        podPtr: podPtr
    )
    return noErr
}

private func formaProbeNoOpIOProc(
    _ inDevice: AudioObjectID,
    _ inNow: UnsafePointer<AudioTimeStamp>,
    _ inInputData: UnsafePointer<AudioBufferList>,
    _ inInputTime: UnsafePointer<AudioTimeStamp>,
    _ outOutputData: UnsafeMutablePointer<AudioBufferList>,
    _ inOutputTime: UnsafePointer<AudioTimeStamp>,
    _ inClientData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let inClientData else { return noErr }
    let nonZeroFlagPtr = inClientData.assumingMemoryBound(to: Atomic<Bool>.self)
    let inBuffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInputData))
    for buf in inBuffers {
        guard let data = buf.mData?.assumingMemoryBound(to: Float.self), buf.mDataByteSize >= 4 else {
            continue
        }
        let sampleCount = Int(buf.mDataByteSize) / MemoryLayout<Float>.size
        for idx in 0..<sampleCount where abs(data[idx]) > 1e-7 {
            nonZeroFlagPtr.pointee.store(true, ordering: .relaxed)
            return noErr
        }
    }
    return noErr
}

// MARK: - Live CATap Engine

public actor LivePerAppTapEngine: AppAudioTapControlling {
    public static let passthroughGainThreshold: Double = 0.995
    // P1-1: Extended from 1.5s to 3.8s to avoid false alarms when Chrome/WebAudio keeps an idle stream open on pause.
    public static let silenceDetectionSeconds: Double = 3.8

    private final class MountedTapSession: @unchecked Sendable {
        let pid: Int32
        let processObjectID: UInt32
        let outputDeviceUID: String
        let tapObjectID: AudioObjectID
        let aggregateDeviceID: AudioObjectID
        let ioProcID: AudioDeviceIOProcID
        let podPtr: UnsafeMutablePointer<RealtimeTapPOD>
        let signalWriteFD: Int32
        let signalReadSource: (any DispatchSourceRead)?
        var desiredGain: Double
        var isMuted: Bool

        private let destroyedLock = OSAllocatedUnfairLock(initialState: false)

        init(
            pid: Int32,
            processObjectID: UInt32,
            outputDeviceUID: String,
            tapObjectID: AudioObjectID,
            aggregateDeviceID: AudioObjectID,
            ioProcID: AudioDeviceIOProcID,
            podPtr: UnsafeMutablePointer<RealtimeTapPOD>,
            signalWriteFD: Int32,
            signalReadSource: (any DispatchSourceRead)?,
            desiredGain: Double,
            isMuted: Bool
        ) {
            self.pid = pid
            self.processObjectID = processObjectID
            self.outputDeviceUID = outputDeviceUID
            self.tapObjectID = tapObjectID
            self.aggregateDeviceID = aggregateDeviceID
            self.ioProcID = ioProcID
            self.podPtr = podPtr
            self.signalWriteFD = signalWriteFD
            self.signalReadSource = signalReadSource
            self.desiredGain = desiredGain
            self.isMuted = isMuted
        }

        deinit {
            destroySynchronously()
        }

        func updateGain(gain: Double, isMuted: Bool) {
            let alreadyDestroyed = destroyedLock.withLock { $0 }
            guard !alreadyDestroyed else { return }

            let wasSilentTarget = (self.isMuted || self.desiredGain <= 0.001)
            self.desiredGain = gain
            self.isMuted = isMuted

            let effective: Float = isMuted ? 0.0 : Float(min(max(gain, 0.0), 1.0))
            podPtr.pointee.targetGainBits.store(effective.bitPattern, ordering: .relaxed)

            if wasSilentTarget && effective > 0.001 {
                podPtr.pointee.resetZeroCounterFlag.store(true, ordering: .relaxed)
                podPtr.pointee.notifiedZeroTimeout.store(false, ordering: .relaxed)
            }
        }

        func destroySynchronously() {
            let shouldDestroy = destroyedLock.withLock { alreadyDestroyed -> Bool in
                if alreadyDestroyed { return false }
                alreadyDestroyed = true
                return true
            }
            guard shouldDestroy else { return }

            // 1. AudioDeviceStop synchronously waits for any in-flight realtime IOProc cycle to complete.
            _ = AudioDeviceStop(aggregateDeviceID, ioProcID)
            // 2. Destroy IOProcID
            _ = AudioDeviceDestroyIOProcID(aggregateDeviceID, ioProcID)
            // 3. Destroy private AggregateDevice
            _ = AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            // 4. Destroy ProcessTap (restores 100% direct hardware audio immediately)
            _ = AudioHardwareDestroyProcessTap(tapObjectID)
            // 5. Tear down non-blocking signal pipe & dispatch source cleanly
            if signalWriteFD >= 0 {
                _ = Darwin.close(signalWriteFD)
            }
            signalReadSource?.cancel()
            // 6. Deinitialize and free pure POD state safely now that IOProc is stopped
            podPtr.deinitialize(count: 1)
            podPtr.deallocate()
        }
    }

    private let signalQueue = DispatchQueue(label: "com.forma.app.audio.catap-signal")
    private var sessionsByPID: [Int32: MountedTapSession] = [:]
    private var signalEventHandler: (@Sendable (TapSignalEvent) -> Void)?

    public init() {}

    deinit {
        for session in sessionsByPID.values {
            session.destroySynchronously()
        }
    }

    public func setSignalEventHandler(_ handler: (@Sendable (TapSignalEvent) -> Void)?) {
        signalEventHandler = handler
    }

    public func activeTappedPIDs() -> Set<Int32> {
        Set(sessionsByPID.keys)
    }

    public func applyTapState(
        pid: Int32,
        processObjectID: UInt32,
        outputDeviceUID: String,
        gain: Double,
        isMuted: Bool
    ) async throws {
        let clampedGain = min(max(gain, 0.0), 1.0)

        if !isMuted && clampedGain >= Self.passthroughGainThreshold {
            teardownTap(for: pid)
            return
        }

        guard !outputDeviceUID.isEmpty, processObjectID != kAudioObjectUnknown else {
            throw FormaError.invalidParameter("目标音频进程或输出设备无效")
        }

        if let existing = sessionsByPID[pid],
           existing.processObjectID == processObjectID,
           existing.outputDeviceUID == outputDeviceUID {
            existing.updateGain(gain: clampedGain, isMuted: isMuted)
            return
        }

        teardownTap(for: pid)
        let session = try createAndStartSession(
            pid: pid,
            processObjectID: processObjectID,
            outputDeviceUID: outputDeviceUID,
            gain: clampedGain,
            isMuted: isMuted
        )
        sessionsByPID[pid] = session
        FormaLogger.audio.info("Mounted CATap for pid=\(pid) on output=\(outputDeviceUID, privacy: .public)")
    }

    public func teardownTap(for pid: Int32) {
        guard let session = sessionsByPID.removeValue(forKey: pid) else { return }
        session.destroySynchronously()
        FormaLogger.audio.info("Torn down CATap for pid=\(pid)")
    }

    public func rebindAllActiveTaps(to outputDeviceUID: String) {
        guard !outputDeviceUID.isEmpty, !sessionsByPID.isEmpty else { return }

        let existingSessions = Array(sessionsByPID.values)
        for oldSession in existingSessions where oldSession.outputDeviceUID != outputDeviceUID {
            let pid = oldSession.pid
            let procObjID = oldSession.processObjectID
            let gain = oldSession.desiredGain
            let muted = oldSession.isMuted

            sessionsByPID.removeValue(forKey: pid)
            oldSession.destroySynchronously()

            do {
                let rebound = try createAndStartSession(
                    pid: pid,
                    processObjectID: procObjID,
                    outputDeviceUID: outputDeviceUID,
                    gain: gain,
                    isMuted: muted
                )
                sessionsByPID[pid] = rebound
                FormaLogger.audio.info("Rebound active CATap for pid=\(pid) to output=\(outputDeviceUID, privacy: .public)")
            } catch {
                FormaLogger.audio.error("Failed to rebind CATap for pid=\(pid): \(error.localizedDescription, privacy: .public)")
                signalEventHandler?(.tapFailed(pid: pid, reason: error.localizedDescription))
            }
        }
    }

    public func teardownAllTaps() {
        guard !sessionsByPID.isEmpty else { return }
        let active = Array(sessionsByPID.values)
        sessionsByPID.removeAll()
        for session in active {
            session.destroySynchronously()
        }
        FormaLogger.audio.info("All active CATap sessions torn down (\(active.count))")
    }

    /// Runs a strictly `.unmuted` short-lived tap + aggregate IO probe so macOS TCC prompts if undetermined
    /// while NEVER muting any playing audio. Returns `true` if live non-zero samples were observed during the probe.
    public func runNonMutingPermissionProbe(
        processObjectID: UInt32?,
        outputDeviceUID: String?
    ) async throws -> Bool {
        let tapDesc: CATapDescription
        if let processObjectID, processObjectID != kAudioObjectUnknown {
            tapDesc = CATapDescription(stereoMixdownOfProcesses: [AudioObjectID(processObjectID)])
        } else {
            let selfObj = Self.translatePIDToProcessObject(ProcessInfo.processInfo.processIdentifier)
            tapDesc = CATapDescription(stereoGlobalTapButExcludeProcesses: selfObj.map { [$0] } ?? [])
        }

        let tapUUID = UUID()
        tapDesc.uuid = tapUUID
        tapDesc.name = "FORMA AudioCapture Permission Check"
        tapDesc.isPrivate = true
        tapDesc.muteBehavior = .unmuted

        var tapID = AudioObjectID(kAudioObjectUnknown)
        let createStatus = AudioHardwareCreateProcessTap(tapDesc, &tapID)
        guard createStatus == noErr, tapID != kAudioObjectUnknown else {
            throw Self.classifyTapCreationError(status: createStatus)
        }

        defer {
            _ = AudioHardwareDestroyProcessTap(tapID)
        }

        guard let outputDeviceUID, !outputDeviceUID.isEmpty else {
            return false
        }

        let resolvedTapUID = Self.readTapUID(for: tapID) ?? tapUUID.uuidString
        let aggDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "FORMA Permission Check Aggregate",
            kAudioAggregateDeviceUIDKey: "com.forma.app.catap.probe.\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: outputDeviceUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputDeviceUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: resolvedTapUID]]
        ]

        var aggID = AudioObjectID(kAudioObjectUnknown)
        let aggStatus = AudioHardwareCreateAggregateDevice(aggDesc as CFDictionary, &aggID)
        guard aggStatus == noErr, aggID != kAudioObjectUnknown else {
            throw FormaError.hardwareIOFailed(
                component: "CoreAudio.PermissionProbeAggregate",
                code: aggStatus,
                message: "创建权限探测私有聚合设备失败 (OSStatus=\(aggStatus))"
            )
        }
        defer {
            _ = AudioHardwareDestroyAggregateDevice(aggID)
        }

        // Briefly start and stop non-muting IO (40ms) so coreaudiod/tccd exercises real stream capture authorization!
        let flagPtr = UnsafeMutablePointer<Atomic<Bool>>.allocate(capacity: 1)
        flagPtr.initialize(to: Atomic<Bool>(false))
        defer {
            flagPtr.deinitialize(count: 1)
            flagPtr.deallocate()
        }

        var procID: AudioDeviceIOProcID?
        if AudioDeviceCreateIOProcID(aggID, formaProbeNoOpIOProc, flagPtr, &procID) == noErr,
           let validProcID = procID {
            if AudioDeviceStart(aggID, validProcID) == noErr {
                try? await Task.sleep(for: .milliseconds(45))
                _ = AudioDeviceStop(aggID, validProcID)
            }
            _ = AudioDeviceDestroyIOProcID(aggID, validProcID)
        }

        return flagPtr.pointee.load(ordering: .relaxed)
    }

    // MARK: - Private Session Builder & Format/Layout Verification

    private func createAndStartSession(
        pid: Int32,
        processObjectID: UInt32,
        outputDeviceUID: String,
        gain: Double,
        isMuted: Bool
    ) throws -> MountedTapSession {
        let subDeviceInputBuffers = Self.readSubDeviceInputBufferCount(forUID: outputDeviceUID)

        let tapDesc = CATapDescription(stereoMixdownOfProcesses: [AudioObjectID(processObjectID)])
        let tapUUID = UUID()
        tapDesc.uuid = tapUUID
        tapDesc.name = "FORMA Per-App Mixer (\(pid))"
        tapDesc.isPrivate = true
        tapDesc.muteBehavior = .mutedWhenTapped

        var tapObjectID = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(tapDesc, &tapObjectID)
        guard tapStatus == noErr, tapObjectID != kAudioObjectUnknown else {
            throw Self.classifyTapCreationError(status: tapStatus)
        }

        let resolvedTapUID = Self.readTapUID(for: tapObjectID) ?? tapUUID.uuidString
        let aggregateUID = "\(LiveCoreAudioBackend.internalAggregateUIDPrefix)\(pid).\(UUID().uuidString)"
        let aggregateDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "FORMA App Mixer (\(pid))",
            kAudioAggregateDeviceUIDKey: aggregateUID,
            kAudioAggregateDeviceMainSubDeviceKey: outputDeviceUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: outputDeviceUID]
            ],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: resolvedTapUID,
                    kAudioSubTapDriftCompensationKey: true
                ]
            ]
        ]

        var aggregateDeviceID = AudioObjectID(kAudioObjectUnknown)
        let aggStatus = AudioHardwareCreateAggregateDevice(aggregateDesc as CFDictionary, &aggregateDeviceID)
        guard aggStatus == noErr, aggregateDeviceID != kAudioObjectUnknown else {
            _ = AudioHardwareDestroyProcessTap(tapObjectID)
            throw FormaError.hardwareIOFailed(
                component: "CoreAudio.AggregateDevice",
                code: aggStatus,
                message: "无法为应用 (PID \(pid)) 创建私有音频分流设备"
            )
        }

        let tapBufferOffset: Int
        do {
            // Validate Tap & Aggregate Input/Output Virtual Formats are strictly 32-bit Float Native-Endian LPCM
            try Self.validateAggregateStreamFormats(
                aggregateDeviceID: aggregateDeviceID,
                tapObjectID: tapObjectID
            )
            let aggInputBuffers = Self.readBufferCount(
                deviceID: aggregateDeviceID,
                scope: kAudioObjectPropertyScopeInput
            )
            let aggOutputBuffers = Self.readBufferCount(
                deviceID: aggregateDeviceID,
                scope: kAudioObjectPropertyScopeOutput
            )
            guard aggOutputBuffers > 0 else {
                throw FormaError.hardwareIOFailed(
                    component: "CoreAudio.AggregateOutput",
                    code: -1,
                    message: "私有聚合设备无有效输出缓冲"
                )
            }
            tapBufferOffset = try PerAppTapDSP.computeTapInputBufferOffset(
                outputSubDeviceInputBufferCount: subDeviceInputBuffers,
                aggregateInputBufferCount: aggInputBuffers
            )
        } catch {
            _ = AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            _ = AudioHardwareDestroyProcessTap(tapObjectID)
            throw error
        }

        let sampleRate = Self.readSampleRate(for: aggregateDeviceID) ?? 48_000.0
        let silenceThresholdFrames = UInt64(max(sampleRate, 8_000.0) * Self.silenceDetectionSeconds)
        let initialEffectiveGain: Float = isMuted ? 0.0 : Float(gain)

        let pipeSetup = Self.makeSignalPipeSource(
            pid: pid,
            queue: signalQueue,
            handler: signalEventHandler
        )

        let podPtr = UnsafeMutablePointer<RealtimeTapPOD>.allocate(capacity: 1)
        podPtr.initialize(
            to: RealtimeTapPOD(
                initialGain: initialEffectiveGain,
                tapBufferOffset: tapBufferOffset,
                silenceThresholdFrames: silenceThresholdFrames,
                signalWriteFD: pipeSetup.writeFD
            )
        )

        var ioProcID: AudioDeviceIOProcID?
        let createProcStatus = AudioDeviceCreateIOProcID(
            aggregateDeviceID,
            formaRealtimeTapIOProc,
            podPtr,
            &ioProcID
        )
        guard createProcStatus == noErr, let validIOProcID = ioProcID else {
            if pipeSetup.writeFD >= 0 { _ = Darwin.close(pipeSetup.writeFD) }
            pipeSetup.readSource?.cancel()
            podPtr.deinitialize(count: 1)
            podPtr.deallocate()
            _ = AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            _ = AudioHardwareDestroyProcessTap(tapObjectID)
            throw FormaError.hardwareIOFailed(
                component: "CoreAudio.IOProc",
                code: createProcStatus,
                message: "无法注册实时单应用混音回调 (OSStatus=\(createProcStatus))"
            )
        }

        // If the output sub-device is duplex (has microphone input streams), disable those input streams on our IOProc
        // so CoreAudio never activates microphone hardware while tapping app output!
        if subDeviceInputBuffers > 0 {
            Self.disableLeadingSubDeviceInputStreams(
                aggregateDeviceID: aggregateDeviceID,
                ioProcID: validIOProcID,
                subDeviceUID: outputDeviceUID
            )
        }

        let startStatus = AudioDeviceStart(aggregateDeviceID, validIOProcID)
        guard startStatus == noErr else {
            _ = AudioDeviceDestroyIOProcID(aggregateDeviceID, validIOProcID)
            if pipeSetup.writeFD >= 0 { _ = Darwin.close(pipeSetup.writeFD) }
            pipeSetup.readSource?.cancel()
            podPtr.deinitialize(count: 1)
            podPtr.deallocate()
            _ = AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            _ = AudioHardwareDestroyProcessTap(tapObjectID)
            throw Self.classifyDeviceStartError(status: startStatus)
        }

        return MountedTapSession(
            pid: pid,
            processObjectID: processObjectID,
            outputDeviceUID: outputDeviceUID,
            tapObjectID: tapObjectID,
            aggregateDeviceID: aggregateDeviceID,
            ioProcID: validIOProcID,
            podPtr: podPtr,
            signalWriteFD: pipeSetup.writeFD,
            signalReadSource: pipeSetup.readSource,
            desiredGain: gain,
            isMuted: isMuted
        )
    }

    // MARK: - Low-Level CoreAudio & Pipe Helpers

    private static func makeSignalPipeSource(
        pid: Int32,
        queue: DispatchQueue,
        handler: (@Sendable (TapSignalEvent) -> Void)?
    ) -> (writeFD: Int32, readSource: (any DispatchSourceRead)?) {
        guard let handler else { return (-1, nil) }

        var fds: [Int32] = [-1, -1]
        guard Darwin.pipe(&fds) == 0 else {
            return (-1, nil)
        }
        let readFD = fds[0]
        let writeFD = fds[1]

        _ = fcntl(readFD, F_SETFL, O_NONBLOCK)
        _ = fcntl(writeFD, F_SETFL, O_NONBLOCK)
        _ = fcntl(readFD, F_SETFD, FD_CLOEXEC)
        _ = fcntl(writeFD, F_SETFD, FD_CLOEXEC)

        let source = DispatchSource.makeReadSource(fileDescriptor: readFD, queue: queue)
        source.setEventHandler {
            var scratch = [UInt8](repeating: 0, count: 16)
            let bytesRead = Darwin.read(readFD, &scratch, scratch.count)
            guard bytesRead > 0 else { return }
            for idx in 0..<bytesRead {
                switch scratch[idx] {
                case TapSignalWireByte.confirmedNonZero:
                    handler(.confirmedNonZeroAudio(pid: pid))
                case TapSignalWireByte.zeroTimeoutReached:
                    handler(.suspectedZeroFramesTimeout(pid: pid))
                default:
                    break
                }
            }
        }
        source.setCancelHandler {
            _ = Darwin.close(readFD)
        }
        source.resume()
        return (writeFD, source)
    }

    private static func classifyTapCreationError(status: OSStatus) -> FormaError {
        // Common TCC / unauthorized HAL codes vs genuine hardware/parameter errors
        if status == kAudioHardwareIllegalOperationError || status == -66753 {
            return .permissionDenied(.audioCapture)
        }
        return .hardwareIOFailed(
            component: "CoreAudio.CreateProcessTap",
            code: status,
            message: "创建进程音频分流失败（可能未授予仅系统录音权限，OSStatus=\(status)）"
        )
    }

    private static func classifyDeviceStartError(status: OSStatus) -> FormaError {
        if status == kAudioHardwareIllegalOperationError || status == -66753 {
            return .permissionDenied(.audioCapture)
        }
        return .hardwareIOFailed(
            component: "CoreAudio.AudioDeviceStart",
            code: status,
            message: "启动应用音频分流设备失败 (OSStatus=\(status))"
        )
    }

    private static func validateAggregateStreamFormats(
        aggregateDeviceID: AudioObjectID,
        tapObjectID: AudioObjectID
    ) throws {
        var tapFmtAddr = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(tapObjectID, &tapFmtAddr) {
            var asbd = AudioStreamBasicDescription()
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            if AudioObjectGetPropertyData(tapObjectID, &tapFmtAddr, 0, nil, &size, &asbd) == noErr {
                try PerAppTapDSP.validateFloat32LPCM(asbd, streamLabel: "CATap 输入流")
            }
        }

        let outStreamIDs = readStreamIDs(deviceID: aggregateDeviceID, scope: kAudioObjectPropertyScopeOutput)
        guard !outStreamIDs.isEmpty else {
            throw FormaError.hardwareIOFailed(
                component: "CoreAudio.OutputStreams",
                code: -1,
                message: "私有聚合设备未暴露输出音频流"
            )
        }
        if let firstOutStream = outStreamIDs.first,
           let outASBD = readStreamVirtualFormat(streamID: firstOutStream) {
            try PerAppTapDSP.validateFloat32LPCM(outASBD, streamLabel: "聚合输出流")
        }

        let inStreamIDs = readStreamIDs(deviceID: aggregateDeviceID, scope: kAudioObjectPropertyScopeInput)
        if let lastInStream = inStreamIDs.last,
           let inASBD = readStreamVirtualFormat(streamID: lastInStream) {
            try PerAppTapDSP.validateFloat32LPCM(inASBD, streamLabel: "聚合分流输入流")
        }
    }

    private static func disableLeadingSubDeviceInputStreams(
        aggregateDeviceID: AudioObjectID,
        ioProcID: AudioDeviceIOProcID,
        subDeviceUID: String
    ) {
        guard let subDeviceID = translateUIDToDevice(subDeviceUID) else { return }
        let subInStreams = readStreamIDs(deviceID: subDeviceID, scope: kAudioObjectPropertyScopeInput).count
        let totalAggInStreams = readStreamIDs(deviceID: aggregateDeviceID, scope: kAudioObjectPropertyScopeInput).count
        guard subInStreams > 0, totalAggInStreams > subInStreams else { return }

        let headerBytes = MemoryLayout<UnsafeMutableRawPointer>.size + MemoryLayout<UInt32>.size
        let totalBytes = headerBytes + (totalAggInStreams * MemoryLayout<UInt32>.size)
        let rawPtr = UnsafeMutableRawPointer.allocate(
            byteCount: totalBytes,
            alignment: MemoryLayout<AudioHardwareIOProcStreamUsage>.alignment
        )
        defer { rawPtr.deallocate() }

        let procBitcast = unsafeBitCast(ioProcID, to: UnsafeMutableRawPointer.self)
        rawPtr.storeBytes(of: procBitcast, toByteOffset: 0, as: UnsafeMutableRawPointer.self)
        rawPtr.storeBytes(
            of: UInt32(totalAggInStreams),
            toByteOffset: MemoryLayout<UnsafeMutableRawPointer>.size,
            as: UInt32.self
        )

        let streamFlagsBase = rawPtr.advanced(by: headerBytes).assumingMemoryBound(to: UInt32.self)
        for idx in 0..<totalAggInStreams {
            streamFlagsBase[idx] = (idx < subDeviceInputStreamLimit(subInStreams, total: totalAggInStreams)) ? 0 : 1
        }

        var usageAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyIOProcStreamUsage,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        _ = AudioObjectSetPropertyData(aggregateDeviceID, &usageAddr, 0, nil, UInt32(totalBytes), rawPtr)
    }

    private static func subDeviceInputStreamLimit(_ subCount: Int, total: Int) -> Int {
        min(max(subCount, 0), max(total - 1, 0))
    }

    private static func readSubDeviceInputBufferCount(forUID uid: String) -> Int {
        guard let deviceID = translateUIDToDevice(uid) else { return 0 }
        return readBufferCount(deviceID: deviceID, scope: kAudioObjectPropertyScopeInput)
    }

    private static func readBufferCount(
        deviceID: AudioObjectID,
        scope: AudioObjectPropertyScope
    ) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize) == noErr,
              dataSize > 0
        else {
            return 0
        }

        let rawPtr = UnsafeMutableRawPointer.allocate(
            byteCount: Int(dataSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawPtr.deallocate() }

        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, rawPtr) == noErr else {
            return 0
        }
        let ablPtr = rawPtr.assumingMemoryBound(to: AudioBufferList.self)
        return UnsafeMutableAudioBufferListPointer(ablPtr).count
    }

    private static func readStreamIDs(
        deviceID: AudioObjectID,
        scope: AudioObjectPropertyScope
    ) -> [AudioStreamID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize) == noErr,
              dataSize > 0
        else {
            return []
        }
        let count = Int(dataSize) / MemoryLayout<AudioStreamID>.size
        guard count > 0 else { return [] }
        var ids = [AudioStreamID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, &ids) == noErr else {
            return []
        }
        return ids
    }

    private static func readStreamVirtualFormat(streamID: AudioStreamID) -> AudioStreamBasicDescription? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioStreamPropertyVirtualFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(streamID, &address) else { return nil }
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(streamID, &address, 0, nil, &size, &asbd) == noErr else {
            return nil
        }
        return asbd
    }

    private static func translateUIDToDevice(_ uid: String) -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfUID: CFString = uid as CFString
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafePointer(to: &cfUID) { uidPtr in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                UInt32(MemoryLayout<CFString>.size),
                uidPtr,
                &size,
                &deviceID
            )
        }
        return (status == noErr && deviceID != kAudioObjectUnknown) ? deviceID : nil
    }

    private static func readTapUID(for tapObjectID: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var unmanaged: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &unmanaged) { ptr in
            AudioObjectGetPropertyData(tapObjectID, &address, 0, nil, &size, ptr)
        }
        guard status == noErr, let cfStr = unmanaged?.takeRetainedValue() else {
            return nil
        }
        return cfStr as String
    }

    private static func readSampleRate(for deviceID: AudioObjectID) -> Double? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &rate)
        return (status == noErr && rate > 0) ? rate : nil
    }

    private static func translatePIDToProcessObject(_ pid: pid_t) -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var mutablePID = pid
        var objID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            UInt32(MemoryLayout<pid_t>.size),
            &mutablePID,
            &size,
            &objID
        )
        return (status == noErr && objID != kAudioObjectUnknown) ? objID : nil
    }
}
