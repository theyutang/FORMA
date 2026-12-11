import AppKit
import AudioToolbox
import CoreAudio
import Darwin
import Dispatch
import FormaCore
import Foundation
import os

public struct RawAudioDeviceRecord: Sendable, Equatable {
    public let id: UInt32
    public let uid: String
    public let name: String
    public let rawTransportType: UInt32
    public let transport: AudioTransportKind
    public let hasOutputStreams: Bool
    public let hasInputStreams: Bool
    public let sampleRateHz: Double?
    public let outputVolume: Double?
    public let hasNativeOutputVolume: Bool
    public let outputMuted: Bool
    public let canMuteOutput: Bool
    public let inputVolume: Double?
    public let hasNativeInputVolume: Bool
    public let inputMuted: Bool
    public let canMuteInput: Bool
    public let isDefaultOutput: Bool
    public let isDefaultInput: Bool

    public init(
        id: UInt32,
        uid: String,
        name: String,
        rawTransportType: UInt32,
        transport: AudioTransportKind,
        hasOutputStreams: Bool,
        hasInputStreams: Bool,
        sampleRateHz: Double?,
        outputVolume: Double?,
        hasNativeOutputVolume: Bool,
        outputMuted: Bool,
        canMuteOutput: Bool,
        inputVolume: Double?,
        hasNativeInputVolume: Bool,
        inputMuted: Bool,
        canMuteInput: Bool,
        isDefaultOutput: Bool,
        isDefaultInput: Bool
    ) {
        self.id = id
        self.uid = uid
        self.name = name
        self.rawTransportType = rawTransportType
        self.transport = transport
        self.hasOutputStreams = hasOutputStreams
        self.hasInputStreams = hasInputStreams
        self.sampleRateHz = sampleRateHz
        self.outputVolume = outputVolume
        self.hasNativeOutputVolume = hasNativeOutputVolume
        self.outputMuted = outputMuted
        self.canMuteOutput = canMuteOutput
        self.inputVolume = inputVolume
        self.hasNativeInputVolume = hasNativeInputVolume
        self.inputMuted = inputMuted
        self.canMuteInput = canMuteInput
        self.isDefaultOutput = isDefaultOutput
        self.isDefaultInput = isDefaultInput
    }

    public var isDigitalDisplayTransport: Bool {
        transport == .hdmi
            || rawTransportType == kAudioDeviceTransportTypeHDMI
            || rawTransportType == kAudioDeviceTransportTypeDisplayPort
    }
}

public struct RawAudioProcessRecord: Sendable, Equatable {
    public let processObjectID: UInt32
    public let pid: Int32
    public let bundleID: String?
    public let displayName: String
    public let appBundlePath: String?
    public let isRunningOutput: Bool

    public init(
        processObjectID: UInt32,
        pid: Int32,
        bundleID: String?,
        displayName: String,
        appBundlePath: String?,
        isRunningOutput: Bool
    ) {
        self.processObjectID = processObjectID
        self.pid = pid
        self.bundleID = bundleID
        self.displayName = displayName
        self.appBundlePath = appBundlePath
        self.isRunningOutput = isRunningOutput
    }
}

public enum AudioBackendEvent: Sendable, Equatable {
    case devicesChanged
    case defaultOutputChanged
    case defaultInputChanged
    case devicePropertyChanged(deviceID: UInt32)
    case processesChanged
    case serviceRestarted
}

public protocol AudioHardwareBackend: Sendable {
    func readDevices() -> [RawAudioDeviceRecord]
    func readAudioProcesses() -> [RawAudioProcessRecord]
    func setDefaultDevice(deviceID: UInt32, direction: AudioDeviceDirection) throws
    func setNativeVolume(_ volume: Double, deviceID: UInt32, direction: AudioDeviceDirection) throws
    func setNativeMuted(_ muted: Bool, deviceID: UInt32, direction: AudioDeviceDirection) throws
    func startListening(_ handler: @escaping @Sendable (AudioBackendEvent) -> Void)
    func refreshDynamicListeners(deviceIDs: Set<UInt32>, processObjectIDs: Set<UInt32>)
    func resetAndReregisterListeners(deviceIDs: Set<UInt32>, processObjectIDs: Set<UInt32>)
    func stopListening()
}

public extension AudioHardwareBackend {
    func resetAndReregisterListeners(deviceIDs: Set<UInt32>, processObjectIDs: Set<UInt32>) {
        refreshDynamicListeners(deviceIDs: deviceIDs, processObjectIDs: processObjectIDs)
    }
}

// MARK: - Live CoreAudio Event-Driven Backend

private final class PropertyListenerRegistration: @unchecked Sendable {
    let objectID: AudioObjectID
    let address: AudioObjectPropertyAddress
    let block: AudioObjectPropertyListenerBlock

    init(
        objectID: AudioObjectID,
        address: AudioObjectPropertyAddress,
        block: @escaping AudioObjectPropertyListenerBlock
    ) {
        self.objectID = objectID
        self.address = address
        self.block = block
    }
}

private final class CoalescedWorkToken: @unchecked Sendable {
    let item: DispatchWorkItem
    init(_ item: DispatchWorkItem) {
        self.item = item
    }
}

private struct ListenerRegistryState: @unchecked Sendable {
    var isListening = false
    var handler: (@Sendable (AudioBackendEvent) -> Void)?
    var systemRegistrations: [PropertyListenerRegistration] = []
    var deviceRegistrationsByID: [AudioObjectID: [PropertyListenerRegistration]] = [:]
    var processRegistrationsByID: [AudioObjectID: [PropertyListenerRegistration]] = [:]
    var pendingDevicePropertyWorkItems: [AudioObjectID: CoalescedWorkToken] = [:]
    var pendingProcessesWorkItem: CoalescedWorkToken?
}

public final class LiveCoreAudioBackend: AudioHardwareBackend {
    public static let internalAggregateUIDPrefix = "com.forma.app.catap."

    private let listenerQueue = DispatchQueue(label: "com.forma.app.audio.coreaudio-listeners")
    private let registryLock = OSAllocatedUnfairLock(initialState: ListenerRegistryState())
    private let devicePropertyCoalesceDelay: DispatchTimeInterval
    private let processesCoalesceDelay: DispatchTimeInterval

    public init(
        devicePropertyCoalesceDelay: DispatchTimeInterval = .milliseconds(50),
        processesCoalesceDelay: DispatchTimeInterval = .milliseconds(80)
    ) {
        self.devicePropertyCoalesceDelay = devicePropertyCoalesceDelay
        self.processesCoalesceDelay = processesCoalesceDelay
    }

    deinit {
        Self.extractAndUnregisterAll(from: registryLock, on: listenerQueue)
    }

    public static func shouldHideDevice(isHiddenProperty: UInt32?, uid: String) -> Bool {
        if uid.isEmpty || uid.hasPrefix(internalAggregateUIDPrefix) {
            return true
        }
        // P1-4: Strictly coalesce `nil` to `0` so third-party drivers without `kAudioDevicePropertyIsHidden` remain visible!
        return (isHiddenProperty ?? 0) != 0
    }

    // MARK: - Device Enumeration

    public func readDevices() -> [RawAudioDeviceRecord] {
        let allDeviceIDs = Self.readObjectIDArray(
            objectID: AudioObjectID(kAudioObjectSystemObject),
            selector: kAudioHardwarePropertyDevices,
            scope: kAudioObjectPropertyScopeGlobal
        )

        struct PendingDeviceEntry {
            let id: AudioObjectID
            let uid: String
            let name: String
            let rawTransport: UInt32
            let transportKind: AudioTransportKind
            let hasOutputStreams: Bool
            let hasInputStreams: Bool
            let sampleRate: Double?
            let outVolState: (volume: Double?, settable: Bool)
            let outMuteState: (muted: Bool, settable: Bool)
            let inVolState: (volume: Double?, settable: Bool)
            let inMuteState: (muted: Bool, settable: Bool)
        }

        var entries: [PendingDeviceEntry] = []
        entries.reserveCapacity(allDeviceIDs.count)
        var hasAnyOutput = false
        var hasAnyInput = false

        for deviceID in allDeviceIDs {
            let isHiddenRaw = Self.readUInt32Property(
                objectID: deviceID,
                selector: kAudioDevicePropertyIsHidden,
                scope: kAudioObjectPropertyScopeGlobal
            )

            guard let uid = Self.readCFStringProperty(
                objectID: deviceID,
                selector: kAudioDevicePropertyDeviceUID,
                scope: kAudioObjectPropertyScopeGlobal
            ), !Self.shouldHideDevice(isHiddenProperty: isHiddenRaw, uid: uid) else {
                continue
            }

            let outputChannels = Self.streamChannelCount(for: deviceID, scope: kAudioObjectPropertyScopeOutput)
            let inputChannels = Self.streamChannelCount(for: deviceID, scope: kAudioObjectPropertyScopeInput)
            guard outputChannels > 0 || inputChannels > 0 else {
                continue
            }

            if outputChannels > 0 { hasAnyOutput = true }
            if inputChannels > 0 { hasAnyInput = true }

            let name = Self.readCFStringProperty(
                objectID: deviceID,
                selector: kAudioObjectPropertyName,
                scope: kAudioObjectPropertyScopeGlobal
            ) ?? uid

            let rawTransport = Self.readUInt32Property(
                objectID: deviceID,
                selector: kAudioDevicePropertyTransportType,
                scope: kAudioObjectPropertyScopeGlobal
            ) ?? 0
            let transportKind = Self.mapTransportKind(rawTransport)

            let sampleRate = Self.readFloat64Property(
                objectID: deviceID,
                selector: kAudioDevicePropertyNominalSampleRate,
                scope: kAudioObjectPropertyScopeGlobal
            )

            let outVolState = outputChannels > 0
                ? Self.readScalarVolumeState(deviceID: deviceID, scope: kAudioObjectPropertyScopeOutput)
                : (volume: nil, settable: false)
            let outMuteState = outputChannels > 0
                ? Self.readMuteState(deviceID: deviceID, scope: kAudioObjectPropertyScopeOutput)
                : (muted: false, settable: false)

            let inVolState = inputChannels > 0
                ? Self.readScalarVolumeState(deviceID: deviceID, scope: kAudioObjectPropertyScopeInput)
                : (volume: nil, settable: false)
            let inMuteState = inputChannels > 0
                ? Self.readMuteState(deviceID: deviceID, scope: kAudioObjectPropertyScopeInput)
                : (muted: false, settable: false)

            entries.append(
                PendingDeviceEntry(
                    id: deviceID,
                    uid: uid,
                    name: name,
                    rawTransport: rawTransport,
                    transportKind: transportKind,
                    hasOutputStreams: outputChannels > 0,
                    hasInputStreams: inputChannels > 0,
                    sampleRate: sampleRate,
                    outVolState: outVolState,
                    outMuteState: outMuteState,
                    inVolState: inVolState,
                    inMuteState: inMuteState
                )
            )
        }

        // Only query default output/input device IDs when at least one device of that direction exists;
        // avoids spamming `HALDefaultDevice.cpp:746 Could not find default device` on 0-input Macs (Mac mini).
        let defaultOutputID = hasAnyOutput
            ? Self.readDefaultDeviceID(selector: kAudioHardwarePropertyDefaultOutputDevice)
            : AudioObjectID(kAudioObjectUnknown)
        let defaultInputID = hasAnyInput
            ? Self.readDefaultDeviceID(selector: kAudioHardwarePropertyDefaultInputDevice)
            : AudioObjectID(kAudioObjectUnknown)

        return entries.map { entry in
            RawAudioDeviceRecord(
                id: entry.id,
                uid: entry.uid,
                name: entry.name,
                rawTransportType: entry.rawTransport,
                transport: entry.transportKind,
                hasOutputStreams: entry.hasOutputStreams,
                hasInputStreams: entry.hasInputStreams,
                sampleRateHz: entry.sampleRate,
                outputVolume: entry.outVolState.settable ? entry.outVolState.volume : nil,
                hasNativeOutputVolume: entry.outVolState.settable,
                outputMuted: entry.outMuteState.muted,
                canMuteOutput: entry.outMuteState.settable,
                inputVolume: entry.inVolState.settable ? entry.inVolState.volume : nil,
                hasNativeInputVolume: entry.inVolState.settable,
                inputMuted: entry.inMuteState.muted,
                canMuteInput: entry.inMuteState.settable,
                isDefaultOutput: entry.id == defaultOutputID,
                isDefaultInput: entry.id == defaultInputID
            )
        }
    }

    // MARK: - Active Audio Process Enumeration

    public func readAudioProcesses() -> [RawAudioProcessRecord] {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let processObjectIDs = Self.readObjectIDArray(
            objectID: AudioObjectID(kAudioObjectSystemObject),
            selector: kAudioHardwarePropertyProcessObjectList,
            scope: kAudioObjectPropertyScopeGlobal
        )

        var results: [RawAudioProcessRecord] = []
        results.reserveCapacity(processObjectIDs.count)

        for procObjID in processObjectIDs {
            guard let pid = Self.readInt32Property(
                objectID: procObjID,
                selector: kAudioProcessPropertyPID,
                scope: kAudioObjectPropertyScopeGlobal
            ), pid > 0, pid != selfPID else {
                continue
            }

            let runningOutput = (Self.readUInt32Property(
                objectID: procObjID,
                selector: kAudioProcessPropertyIsRunningOutput,
                scope: kAudioObjectPropertyScopeGlobal
            ) ?? 0) != 0

            let rawBundleID = Self.readCFStringProperty(
                objectID: procObjID,
                selector: kAudioProcessPropertyBundleID,
                scope: kAudioObjectPropertyScopeGlobal
            )

            let resolvedMeta = AudioProcessMetadataResolver.resolve(pid: pid, rawBundleID: rawBundleID)

            results.append(
                RawAudioProcessRecord(
                    processObjectID: procObjID,
                    pid: pid,
                    bundleID: resolvedMeta.bundleID,
                    displayName: resolvedMeta.displayName,
                    appBundlePath: resolvedMeta.appBundlePath,
                    isRunningOutput: runningOutput
                )
            )
        }

        return results
    }

    // MARK: - Non-Intrusive Device Switching & Native Volume/Mute

    public func setDefaultDevice(deviceID: UInt32, direction: AudioDeviceDirection) throws {
        switch direction {
        case .output:
            let previousOutputID = Self.readDefaultDeviceID(selector: kAudioHardwarePropertyDefaultOutputDevice)
            let previousSystemOutputID = Self.readDefaultDeviceID(selector: kAudioHardwarePropertyDefaultSystemOutputDevice)

            var targetID = AudioObjectID(deviceID)
            var outAddr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            let status = AudioObjectSetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &outAddr,
                0,
                nil,
                UInt32(MemoryLayout<AudioObjectID>.size),
                &targetID
            )
            guard status == noErr else {
                throw FormaError.hardwareIOFailed(
                    component: "CoreAudio.DefaultOutput",
                    code: status,
                    message: "切换默认输出设备失败"
                )
            }

            let canBeSystem = (Self.readUInt32Property(
                objectID: targetID,
                selector: kAudioDevicePropertyDeviceCanBeDefaultSystemDevice,
                scope: kAudioObjectPropertyScopeOutput
            ) ?? 0) != 0

            if canBeSystem && (previousSystemOutputID == previousOutputID || previousSystemOutputID == kAudioObjectUnknown) {
                var sysAddr = AudioObjectPropertyAddress(
                    mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice,
                    mScope: kAudioObjectPropertyScopeGlobal,
                    mElement: kAudioObjectPropertyElementMain
                )
                _ = AudioObjectSetPropertyData(
                    AudioObjectID(kAudioObjectSystemObject),
                    &sysAddr,
                    0,
                    nil,
                    UInt32(MemoryLayout<AudioObjectID>.size),
                    &targetID
                )
            }

        case .input:
            var targetID = AudioObjectID(deviceID)
            var inAddr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultInputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            let status = AudioObjectSetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &inAddr,
                0,
                nil,
                UInt32(MemoryLayout<AudioObjectID>.size),
                &targetID
            )
            guard status == noErr else {
                throw FormaError.hardwareIOFailed(
                    component: "CoreAudio.DefaultInput",
                    code: status,
                    message: "切换默认输入设备失败"
                )
            }
        }
    }

    public func setNativeVolume(_ volume: Double, deviceID: UInt32, direction: AudioDeviceDirection) throws {
        let scope: AudioObjectPropertyScope = (direction == .output)
            ? kAudioObjectPropertyScopeOutput
            : kAudioObjectPropertyScopeInput
        let scalar = Float32(min(max(volume, 0.0), 1.0))

        var vmAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        if Self.isPropertySettable(objectID: deviceID, address: &vmAddr) {
            var mutableVal = scalar
            let status = AudioObjectSetPropertyData(
                deviceID,
                &vmAddr,
                0,
                nil,
                UInt32(MemoryLayout<Float32>.size),
                &mutableVal
            )
            if status == noErr {
                return
            }
        }

        var mainVolAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        if Self.isPropertySettable(objectID: deviceID, address: &mainVolAddr) {
            var mutableVal = scalar
            let status = AudioObjectSetPropertyData(
                deviceID,
                &mainVolAddr,
                0,
                nil,
                UInt32(MemoryLayout<Float32>.size),
                &mutableVal
            )
            if status == noErr {
                return
            }
        }

        var wroteAnyChannel = false
        for channel: UInt32 in [1, 2] {
            var chAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: scope,
                mElement: channel
            )
            if Self.isPropertySettable(objectID: deviceID, address: &chAddr) {
                var mutableVal = scalar
                if AudioObjectSetPropertyData(
                    deviceID,
                    &chAddr,
                    0,
                    nil,
                    UInt32(MemoryLayout<Float32>.size),
                    &mutableVal
                ) == noErr {
                    wroteAnyChannel = true
                }
            }
        }

        if !wroteAnyChannel {
            throw FormaError.capabilityUnsupported("音频设备 #\(deviceID) 不支持原生 CoreAudio 音量调节")
        }
    }

    public func setNativeMuted(_ muted: Bool, deviceID: UInt32, direction: AudioDeviceDirection) throws {
        let scope: AudioObjectPropertyScope = (direction == .output)
            ? kAudioObjectPropertyScopeOutput
            : kAudioObjectPropertyScopeInput
        let rawMute: UInt32 = muted ? 1 : 0

        var mainMuteAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        if Self.isPropertySettable(objectID: deviceID, address: &mainMuteAddr) {
            var mutableMute = rawMute
            let status = AudioObjectSetPropertyData(
                deviceID,
                &mainMuteAddr,
                0,
                nil,
                UInt32(MemoryLayout<UInt32>.size),
                &mutableMute
            )
            if status == noErr {
                return
            }
        }

        var wroteAnyChannel = false
        for channel: UInt32 in [1, 2] {
            var chAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: scope,
                mElement: channel
            )
            if Self.isPropertySettable(objectID: deviceID, address: &chAddr) {
                var mutableMute = rawMute
                if AudioObjectSetPropertyData(
                    deviceID,
                    &chAddr,
                    0,
                    nil,
                    UInt32(MemoryLayout<UInt32>.size),
                    &mutableMute
                ) == noErr {
                    wroteAnyChannel = true
                }
            }
        }

        if !wroteAnyChannel {
            throw FormaError.capabilityUnsupported("音频设备 #\(deviceID) 不支持原生 CoreAudio 静音控制")
        }
    }

    // MARK: - Event-Driven Property Listeners (Lock-Inside Extract, Lock-Outside Unregister)

    public func startListening(_ handler: @escaping @Sendable (AudioBackendEvent) -> Void) {
        Self.extractAndUnregisterAll(from: registryLock, on: listenerQueue)

        registryLock.withLock { state in
            state.isListening = true
            state.handler = handler
        }

        installSystemListeners()
    }

    /// P0-3: On `coreaudiod` restart (`kAudioHardwarePropertyServiceRestarted`), stale `AudioObjectID`s may be reused
    /// for brand-new objects. Force-purge all cached listener maps and re-register system, device, and process listeners from scratch.
    public func resetAndReregisterListeners(deviceIDs: Set<UInt32>, processObjectIDs: Set<UInt32>) {
        let extracted = registryLock.withLock { state -> (
            active: Bool,
            stale: [PropertyListenerRegistration],
            workItems: [CoalescedWorkToken]
        ) in
            guard state.isListening else { return (false, [], []) }
            var allStale: [PropertyListenerRegistration] = []
            allStale.append(contentsOf: state.systemRegistrations)
            for regs in state.deviceRegistrationsByID.values {
                allStale.append(contentsOf: regs)
            }
            for regs in state.processRegistrationsByID.values {
                allStale.append(contentsOf: regs)
            }
            var items = Array(state.pendingDevicePropertyWorkItems.values)
            if let procItem = state.pendingProcessesWorkItem {
                items.append(procItem)
            }
            state.systemRegistrations.removeAll()
            state.deviceRegistrationsByID.removeAll()
            state.processRegistrationsByID.removeAll()
            state.pendingDevicePropertyWorkItems.removeAll()
            state.pendingProcessesWorkItem = nil
            return (true, allStale, items)
        }

        for token in extracted.workItems {
            token.item.cancel()
        }
        for reg in extracted.stale {
            Self.unregisterSingle(reg, on: listenerQueue)
        }

        guard extracted.active else { return }
        installSystemListeners()
        refreshDynamicListeners(deviceIDs: deviceIDs, processObjectIDs: processObjectIDs)
    }

    private func installSystemListeners() {
        let sysID = AudioObjectID(kAudioObjectSystemObject)
        let systemBindings: [(AudioObjectPropertySelector, AudioBackendEvent)] = [
            (kAudioHardwarePropertyDevices, .devicesChanged),
            (kAudioHardwarePropertyDefaultOutputDevice, .defaultOutputChanged),
            (kAudioHardwarePropertyDefaultInputDevice, .defaultInputChanged),
            (kAudioHardwarePropertyProcessObjectList, .processesChanged),
            (kAudioHardwarePropertyServiceRestarted, .serviceRestarted)
        ]

        var added: [PropertyListenerRegistration] = []
        added.reserveCapacity(systemBindings.count)

        for (selector, mappedEvent) in systemBindings {
            let addr = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            if let reg = registerListener(objectID: sysID, address: addr, event: mappedEvent) {
                added.append(reg)
            }
        }

        let addedSnapshot = added
        let orphanCleanup = registryLock.withLock { state -> [PropertyListenerRegistration] in
            if state.isListening {
                let prev = state.systemRegistrations
                state.systemRegistrations = addedSnapshot
                return prev
            }
            return addedSnapshot
        }

        for reg in orphanCleanup {
            Self.unregisterSingle(reg, on: listenerQueue)
        }
    }

    public func refreshDynamicListeners(deviceIDs: Set<UInt32>, processObjectIDs: Set<UInt32>) {
        let diff = registryLock.withLock { state -> (
            active: Bool,
            toUnregister: [PropertyListenerRegistration],
            missingDeviceIDs: [AudioObjectID],
            missingProcessIDs: [AudioObjectID]
        ) in
            guard state.isListening else {
                return (false, [], [], [])
            }

            var removedRegs: [PropertyListenerRegistration] = []

            let existingDevIDs = Set(state.deviceRegistrationsByID.keys)
            for removedID in existingDevIDs.subtracting(deviceIDs) {
                if let regs = state.deviceRegistrationsByID.removeValue(forKey: removedID) {
                    removedRegs.append(contentsOf: regs)
                }
            }
            let missingDevs = Array(deviceIDs.subtracting(existingDevIDs))

            let existingProcIDs = Set(state.processRegistrationsByID.keys)
            for removedProcID in existingProcIDs.subtracting(processObjectIDs) {
                if let regs = state.processRegistrationsByID.removeValue(forKey: removedProcID) {
                    removedRegs.append(contentsOf: regs)
                }
            }
            let missingProcs = Array(processObjectIDs.subtracting(existingProcIDs))

            return (true, removedRegs, missingDevs, missingProcs)
        }

        for reg in diff.toUnregister {
            Self.unregisterSingle(reg, on: listenerQueue)
        }

        guard diff.active else { return }

        var builtDeviceRegs: [AudioObjectID: [PropertyListenerRegistration]] = [:]
        for devID in diff.missingDeviceIDs {
            var regs: [PropertyListenerRegistration] = []
            // P2: Complete property coverage across main + stereo channels 1/2 (Output & Input) + SampleRate + IsAlive
            let candidates: [AudioObjectPropertyAddress] = [
                AudioObjectPropertyAddress(
                    mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                    mScope: kAudioObjectPropertyScopeOutput,
                    mElement: kAudioObjectPropertyElementMain
                ),
                AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyVolumeScalar,
                    mScope: kAudioObjectPropertyScopeOutput,
                    mElement: kAudioObjectPropertyElementMain
                ),
                AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyVolumeScalar,
                    mScope: kAudioObjectPropertyScopeOutput,
                    mElement: 1
                ),
                AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyVolumeScalar,
                    mScope: kAudioObjectPropertyScopeOutput,
                    mElement: 2
                ),
                AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyMute,
                    mScope: kAudioObjectPropertyScopeOutput,
                    mElement: kAudioObjectPropertyElementMain
                ),
                AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyMute,
                    mScope: kAudioObjectPropertyScopeOutput,
                    mElement: 1
                ),
                AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyMute,
                    mScope: kAudioObjectPropertyScopeOutput,
                    mElement: 2
                ),
                AudioObjectPropertyAddress(
                    mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                    mScope: kAudioObjectPropertyScopeInput,
                    mElement: kAudioObjectPropertyElementMain
                ),
                AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyVolumeScalar,
                    mScope: kAudioObjectPropertyScopeInput,
                    mElement: kAudioObjectPropertyElementMain
                ),
                AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyVolumeScalar,
                    mScope: kAudioObjectPropertyScopeInput,
                    mElement: 1
                ),
                AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyVolumeScalar,
                    mScope: kAudioObjectPropertyScopeInput,
                    mElement: 2
                ),
                AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyMute,
                    mScope: kAudioObjectPropertyScopeInput,
                    mElement: kAudioObjectPropertyElementMain
                ),
                AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyMute,
                    mScope: kAudioObjectPropertyScopeInput,
                    mElement: 1
                ),
                AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyMute,
                    mScope: kAudioObjectPropertyScopeInput,
                    mElement: 2
                ),
                AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyNominalSampleRate,
                    mScope: kAudioObjectPropertyScopeGlobal,
                    mElement: kAudioObjectPropertyElementMain
                ),
                AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyDeviceIsAlive,
                    mScope: kAudioObjectPropertyScopeGlobal,
                    mElement: kAudioObjectPropertyElementMain
                )
            ]

            for var addr in candidates where AudioObjectHasProperty(devID, &addr) {
                if let reg = registerListener(
                    objectID: devID,
                    address: addr,
                    event: .devicePropertyChanged(deviceID: devID)
                ) {
                    regs.append(reg)
                }
            }
            builtDeviceRegs[devID] = regs
        }

        var builtProcessRegs: [AudioObjectID: [PropertyListenerRegistration]] = [:]
        for procID in diff.missingProcessIDs {
            var runOutAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyIsRunningOutput,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            if AudioObjectHasProperty(procID, &runOutAddr),
               let reg = registerListener(objectID: procID, address: runOutAddr, event: .processesChanged) {
                builtProcessRegs[procID] = [reg]
            } else {
                builtProcessRegs[procID] = []
            }
        }

        let newDeviceRegs = builtDeviceRegs
        let newProcessRegs = builtProcessRegs

        let lateOrphans = registryLock.withLock { state -> [PropertyListenerRegistration] in
            var orphans: [PropertyListenerRegistration] = []
            if state.isListening {
                for (id, regs) in newDeviceRegs {
                    if let prev = state.deviceRegistrationsByID.updateValue(regs, forKey: id) {
                        orphans.append(contentsOf: prev)
                    }
                }
                for (id, regs) in newProcessRegs {
                    if let prev = state.processRegistrationsByID.updateValue(regs, forKey: id) {
                        orphans.append(contentsOf: prev)
                    }
                }
            } else {
                for regs in newDeviceRegs.values {
                    orphans.append(contentsOf: regs)
                }
                for regs in newProcessRegs.values {
                    orphans.append(contentsOf: regs)
                }
            }
            return orphans
        }

        for reg in lateOrphans {
            Self.unregisterSingle(reg, on: listenerQueue)
        }
    }

    public func stopListening() {
        Self.extractAndUnregisterAll(from: registryLock, on: listenerQueue)
    }

    // MARK: - Private Listener & Property Helpers

    private func registerListener(
        objectID: AudioObjectID,
        address: AudioObjectPropertyAddress,
        event: AudioBackendEvent
    ) -> PropertyListenerRegistration? {
        let box = registryLock
        let queue = listenerQueue
        let deviceDelay = devicePropertyCoalesceDelay
        let procDelay = processesCoalesceDelay

        let block: AudioObjectPropertyListenerBlock = { _, _ in
            switch event {
            case let .devicePropertyChanged(deviceID):
                // A single volume write fires up to 6 listeners (VirtualMainVolume + VolumeScalar[0..2] + Mute[0..2]).
                // Fixed-window batching collapses each burst into 1 event without starving continuous external drags.
                let tokenToSchedule: CoalescedWorkToken? = box.withLock { state -> CoalescedWorkToken? in
                    guard state.isListening, state.pendingDevicePropertyWorkItems[deviceID] == nil else {
                        return nil
                    }
                    let work = DispatchWorkItem {
                        let callback = box.withLock { inner -> (@Sendable (AudioBackendEvent) -> Void)? in
                            inner.pendingDevicePropertyWorkItems.removeValue(forKey: deviceID)
                            guard inner.isListening else { return nil }
                            return inner.handler
                        }
                        callback?(.devicePropertyChanged(deviceID: deviceID))
                    }
                    let token = CoalescedWorkToken(work)
                    state.pendingDevicePropertyWorkItems[deviceID] = token
                    return token
                }
                if let tokenToSchedule {
                    queue.asyncAfter(deadline: .now() + deviceDelay, execute: tokenToSchedule.item)
                }

            case .processesChanged:
                let tokenToSchedule: CoalescedWorkToken? = box.withLock { state -> CoalescedWorkToken? in
                    guard state.isListening, state.pendingProcessesWorkItem == nil else {
                        return nil
                    }
                    let work = DispatchWorkItem {
                        let callback = box.withLock { inner -> (@Sendable (AudioBackendEvent) -> Void)? in
                            inner.pendingProcessesWorkItem = nil
                            guard inner.isListening else { return nil }
                            return inner.handler
                        }
                        callback?(.processesChanged)
                    }
                    let token = CoalescedWorkToken(work)
                    state.pendingProcessesWorkItem = token
                    return token
                }
                if let tokenToSchedule {
                    queue.asyncAfter(deadline: .now() + procDelay, execute: tokenToSchedule.item)
                }

            case .serviceRestarted, .devicesChanged, .defaultOutputChanged, .defaultInputChanged:
                let (callback, cancelledTokens) = box.withLock { state -> ((@Sendable (AudioBackendEvent) -> Void)?, [CoalescedWorkToken]) in
                    guard state.isListening else { return (nil, []) }
                    var toCancel: [CoalescedWorkToken] = []
                    if event == .serviceRestarted || event == .devicesChanged {
                        toCancel.append(contentsOf: state.pendingDevicePropertyWorkItems.values)
                        state.pendingDevicePropertyWorkItems.removeAll()
                        if let procToken = state.pendingProcessesWorkItem {
                            toCancel.append(procToken)
                            state.pendingProcessesWorkItem = nil
                        }
                    }
                    return (state.handler, toCancel)
                }
                for token in cancelledTokens {
                    token.item.cancel()
                }
                callback?(event)
            }
        }

        var mutableAddress = address
        let status = AudioObjectAddPropertyListenerBlock(
            objectID,
            &mutableAddress,
            listenerQueue,
            block
        )
        guard status == noErr else {
            return nil
        }

        return PropertyListenerRegistration(objectID: objectID, address: address, block: block)
    }

    private nonisolated static func extractAndUnregisterAll(
        from lock: OSAllocatedUnfairLock<ListenerRegistryState>,
        on queue: DispatchQueue
    ) {
        let (extracted, workTokens) = lock.withLock { state -> ([PropertyListenerRegistration], [CoalescedWorkToken]) in
            var all: [PropertyListenerRegistration] = []
            all.append(contentsOf: state.systemRegistrations)
            for regs in state.deviceRegistrationsByID.values {
                all.append(contentsOf: regs)
            }
            for regs in state.processRegistrationsByID.values {
                all.append(contentsOf: regs)
            }
            var items = Array(state.pendingDevicePropertyWorkItems.values)
            if let procItem = state.pendingProcessesWorkItem {
                items.append(procItem)
            }
            state = ListenerRegistryState()
            return (all, items)
        }

        for token in workTokens {
            token.item.cancel()
        }
        for reg in extracted {
            unregisterSingle(reg, on: queue)
        }
    }

    private nonisolated static func unregisterSingle(
        _ reg: PropertyListenerRegistration,
        on queue: DispatchQueue
    ) {
        var addr = reg.address
        _ = AudioObjectRemovePropertyListenerBlock(reg.objectID, &addr, queue, reg.block)
    }

    public static func mapTransportKind(_ raw: UInt32) -> AudioTransportKind {
        switch raw {
        case kAudioDeviceTransportTypeBuiltIn:
            return .builtIn
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort:
            return .hdmi
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            return .bluetooth
        case kAudioDeviceTransportTypeUSB:
            return .usb
        case kAudioDeviceTransportTypeAggregate:
            return .aggregate
        case kAudioDeviceTransportTypeVirtual:
            return .virtual
        default:
            return .other
        }
    }

    private static func readDefaultDeviceID(selector: AudioObjectPropertySelector) -> AudioObjectID {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        return status == noErr ? deviceID : AudioObjectID(kAudioObjectUnknown)
    }

    private static func readObjectIDArray(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope
    ) -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(objectID, &address, 0, nil, &dataSize) == noErr,
              dataSize > 0
        else {
            return []
        }

        let count = Int(dataSize) / MemoryLayout<AudioObjectID>.size
        guard count > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: count)
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &dataSize, &ids)
        return status == noErr ? ids : []
    }

    private static func readCFStringProperty(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope
    ) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(objectID, &address) else { return nil }
        var unmanaged: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &unmanaged) { ptr in
            AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, ptr)
        }
        guard status == noErr, let cfStr = unmanaged?.takeRetainedValue() else {
            return nil
        }
        return cfStr as String
    }

    private static func readUInt32Property(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope
    ) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(objectID, &address) else { return nil }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &value)
        return status == noErr ? value : nil
    }

    private static func readInt32Property(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope
    ) -> Int32? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(objectID, &address) else { return nil }
        var value: Int32 = 0
        var size = UInt32(MemoryLayout<Int32>.size)
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &value)
        return status == noErr ? value : nil
    }

    private static func readFloat64Property(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope
    ) -> Double? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(objectID, &address) else { return nil }
        var value: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &value)
        return status == noErr ? value : nil
    }

    private static func isPropertySettable(
        objectID: AudioObjectID,
        address: inout AudioObjectPropertyAddress
    ) -> Bool {
        guard AudioObjectHasProperty(objectID, &address) else { return false }
        var settable = DarwinBoolean(false)
        let status = AudioObjectIsPropertySettable(objectID, &address, &settable)
        return status == noErr && settable.boolValue
    }

    private static func readScalarVolumeState(
        deviceID: AudioObjectID,
        scope: AudioObjectPropertyScope
    ) -> (volume: Double?, settable: Bool) {
        var vmAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        if isPropertySettable(objectID: deviceID, address: &vmAddr) {
            var val: Float32 = 0
            var size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(deviceID, &vmAddr, 0, nil, &size, &val) == noErr {
                return (min(max(Double(val), 0.0), 1.0), true)
            }
        }

        var mainAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        if isPropertySettable(objectID: deviceID, address: &mainAddr) {
            var val: Float32 = 0
            var size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(deviceID, &mainAddr, 0, nil, &size, &val) == noErr {
                return (min(max(Double(val), 0.0), 1.0), true)
            }
        }

        var channelValues: [Double] = []
        for channel: UInt32 in [1, 2] {
            var chAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: scope,
                mElement: channel
            )
            if isPropertySettable(objectID: deviceID, address: &chAddr) {
                var val: Float32 = 0
                var size = UInt32(MemoryLayout<Float32>.size)
                if AudioObjectGetPropertyData(deviceID, &chAddr, 0, nil, &size, &val) == noErr {
                    channelValues.append(min(max(Double(val), 0.0), 1.0))
                }
            }
        }

        if !channelValues.isEmpty {
            let avg = channelValues.reduce(0, +) / Double(channelValues.count)
            return (avg, true)
        }

        return (nil, false)
    }

    private static func readMuteState(
        deviceID: AudioObjectID,
        scope: AudioObjectPropertyScope
    ) -> (muted: Bool, settable: Bool) {
        var mainAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &mainAddr) {
            let settable = isPropertySettable(objectID: deviceID, address: &mainAddr)
            var val: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(deviceID, &mainAddr, 0, nil, &size, &val) == noErr {
                return (val != 0, settable)
            }
        }

        var anySettable = false
        var allChannelsMuted = true
        var foundChannel = false
        for channel: UInt32 in [1, 2] {
            var chAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: scope,
                mElement: channel
            )
            if AudioObjectHasProperty(deviceID, &chAddr) {
                if isPropertySettable(objectID: deviceID, address: &chAddr) {
                    anySettable = true
                }
                var val: UInt32 = 0
                var size = UInt32(MemoryLayout<UInt32>.size)
                if AudioObjectGetPropertyData(deviceID, &chAddr, 0, nil, &size, &val) == noErr {
                    foundChannel = true
                    if val == 0 {
                        allChannelsMuted = false
                    }
                }
            }
        }

        if foundChannel {
            return (allChannelsMuted, anySettable)
        }
        return (false, false)
    }

    private static func streamChannelCount(
        for deviceID: AudioObjectID,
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

        let rawPointer = UnsafeMutableRawPointer.allocate(
            byteCount: Int(dataSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawPointer.deallocate() }

        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, rawPointer) == noErr else {
            return 0
        }

        let bufferList = rawPointer.assumingMemoryBound(to: AudioBufferList.self)
        let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
        return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}

// MARK: - Process Metadata & Outer .app Bundle Resolver

public enum AudioProcessMetadataResolver {
    public struct Metadata: Sendable, Equatable {
        public let displayName: String
        public let bundleID: String?
        public let appBundlePath: String?
    }

    public static func resolve(pid: Int32, rawBundleID: String?) -> Metadata {
        let executablePath = readExecutablePath(pid: pid)
        let outerAppPath = executablePath.flatMap { extractOutermostAppBundlePath(from: $0) }

        if let outerAppPath, let outerBundle = Bundle(path: outerAppPath) {
            let name = (outerBundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (outerBundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? URL(fileURLWithPath: outerAppPath).deletingPathExtension().lastPathComponent
            let bundleID = outerBundle.bundleIdentifier ?? rawBundleID
            return Metadata(displayName: name, bundleID: bundleID, appBundlePath: outerAppPath)
        }

        if rawBundleID == "com.apple.WebKit.GPU" {
            let safariPath = "/Applications/Safari.app"
            let hasSafari = FileManager.default.fileExists(atPath: safariPath)
            return Metadata(
                displayName: "Safari / WebKit 网页媒体",
                bundleID: rawBundleID,
                appBundlePath: hasSafari ? safariPath : nil
            )
        }

        if let running = NSRunningApplication(processIdentifier: pid) {
            let bundlePath = running.bundleURL?.path
            if let name = running.localizedName, !name.isEmpty {
                return Metadata(
                    displayName: cleanHelperSuffix(name),
                    bundleID: running.bundleIdentifier ?? rawBundleID,
                    appBundlePath: outerAppPath ?? bundlePath
                )
            }
        }

        if let execPath = executablePath {
            let fallbackName = URL(fileURLWithPath: execPath).lastPathComponent
            if !fallbackName.isEmpty {
                return Metadata(
                    displayName: cleanHelperSuffix(fallbackName),
                    bundleID: rawBundleID,
                    appBundlePath: outerAppPath
                )
            }
        }

        let fallback = rawBundleID ?? "音频进程 #\(pid)"
        return Metadata(displayName: fallback, bundleID: rawBundleID, appBundlePath: nil)
    }

    public static func extractOutermostAppBundlePath(from fullPath: String) -> String? {
        let components = fullPath.split(separator: "/", omittingEmptySubsequences: false)
        var built = ""
        for component in components {
            if component.isEmpty { continue }
            built += "/\(component)"
            if component.hasSuffix(".app") {
                return built
            }
        }
        return nil
    }

    private static func cleanHelperSuffix(_ name: String) -> String {
        var cleaned = name
        for suffix in [" Helper (Audio)", " Helper (Renderer)", " Helper (GPU)", " Helper"] {
            if cleaned.hasSuffix(suffix) {
                cleaned = String(cleaned.dropLast(suffix.count))
                break
            }
        }
        return cleaned.isEmpty ? name : cleaned
    }

    private static func readExecutablePath(pid: Int32) -> String? {
        let bufferSize = Int(MAXPATHLEN) * 4
        var buffer = [CChar](repeating: 0, count: bufferSize)
        let length = proc_pidpath(pid, &buffer, UInt32(bufferSize))
        guard length > 0 else { return nil }
        let bytes = buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }
}
