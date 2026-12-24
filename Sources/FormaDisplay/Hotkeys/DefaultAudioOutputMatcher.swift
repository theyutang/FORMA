import CoreAudio
import Dispatch
import FormaCore
import Foundation
import os

public struct AudioOutputDeviceDescriptor: Sendable, Equatable {
    public let deviceID: UInt32
    public let name: String
    public let transportType: UInt32

    public init(deviceID: UInt32, name: String, transportType: UInt32) {
        self.deviceID = deviceID
        self.name = name
        self.transportType = transportType
    }

    public var isDisplayDigitalTransport: Bool {
        transportType == kAudioDeviceTransportTypeHDMI
            || transportType == kAudioDeviceTransportTypeDisplayPort
    }
}

public struct DisplayAudioCandidate: Sendable, Equatable {
    public let displayID: UInt32
    public let name: String

    public init(displayID: UInt32, name: String) {
        self.displayID = displayID
        self.name = name
    }
}

private final class AudioListenerBlockToken: @unchecked Sendable {
    let block: AudioObjectPropertyListenerBlock
    init(_ block: @escaping AudioObjectPropertyListenerBlock) {
        self.block = block
    }
}

private final class SettleWorkToken: @unchecked Sendable {
    let item: DispatchWorkItem
    init(_ item: DispatchWorkItem) {
        self.item = item
    }
}

private struct AudioListenerState: @unchecked Sendable {
    var defaultOutputToken: AudioListenerBlockToken?
    var devicesChangedToken: AudioListenerBlockToken?
    var serviceRestartedToken: AudioListenerBlockToken?
    var settleWorkToken: SettleWorkToken?
    var reRegisterWorkToken: SettleWorkToken?
    var verifyWorkToken: SettleWorkToken?
    var isMonitoring = false
    var isVerifyInFlight = false
    var verifyGeneration: UInt64 = 0
    var lastVerifyRequestAt: ContinuousClock.Instant?
}

private struct CachedOutputState: Sendable {
    var version: UInt64 = 0
    var descriptor: AudioOutputDeviceDescriptor?
}

@MainActor
public final class DefaultAudioOutputObserver {
    private let readDevice: @Sendable () -> AudioOutputDeviceDescriptor?
    private let readDeviceID: (@Sendable () -> UInt32?)?
    private let settleDelay: DispatchTimeInterval
    private let verifyCooldown: Duration
    private let listenerQueue = DispatchQueue(label: "com.forma.display.audio-output-observer")
    private let listenerBox = OSAllocatedUnfairLock(initialState: AudioListenerState())
    private let cachedOutputLock = OSAllocatedUnfairLock(initialState: CachedOutputState())
    public private(set) var cachedOutputDevice: AudioOutputDeviceDescriptor?

    public nonisolated func latestCachedOutputDevice() -> AudioOutputDeviceDescriptor? {
        cachedOutputLock.withLock { $0.descriptor }
    }

    /// Returns the cached default audio output when its CoreAudio `AudioDeviceID` still matches
    /// live hardware (~12µs fast check), or immediately refreshes and updates cache if CoreAudio
    /// switched devices ahead of / despite a missed listener callback.
    public nonisolated func resolveLatestOutputDevice() -> AudioOutputDeviceDescriptor? {
        let current = cachedOutputLock.withLock { ($0.version, $0.descriptor) }
        guard let readDeviceID else {
            return current.1
        }

        let liveID = readDeviceID()
        if let liveID {
            if let cached = current.1, cached.deviceID == liveID {
                return cached
            }
            let refreshed = readDevice()
            let nextVersion = Self.storeDescriptor(refreshed, into: cachedOutputLock)
            Task { @MainActor [weak self] in
                self?.syncMainActorCachedOutput(refreshed, expectedVersion: nextVersion)
            }
            return refreshed
        } else {
            if current.1 != nil {
                let nextVersion = Self.storeDescriptor(nil, into: cachedOutputLock)
                Task { @MainActor [weak self] in
                    self?.syncMainActorCachedOutput(nil, expectedVersion: nextVersion)
                }
            }
            return nil
        }
    }

    /// Schedules a coalesced, cooldown-gated background check on `listenerQueue` so hot paths
    /// (such as the `.cgSessionEventTap` callback) never perform synchronous CoreAudio IPC.
    public nonisolated func verifyCacheInBackground() {
        let queue = listenerQueue
        let cooldown = verifyCooldown
        let box = listenerBox
        let token = box.withLock { state -> SettleWorkToken? in
            guard state.isMonitoring, !state.isVerifyInFlight else {
                return nil
            }
            let now = ContinuousClock.now
            if cooldown > .zero,
               let last = state.lastVerifyRequestAt,
               last.duration(to: now) < cooldown {
                return nil
            }
            state.lastVerifyRequestAt = now
            state.isVerifyInFlight = true
            state.verifyGeneration &+= 1
            let generation = state.verifyGeneration

            let item = DispatchWorkItem { [weak self] in
                defer {
                    box.withLock { inner in
                        if inner.verifyGeneration == generation {
                            inner.isVerifyInFlight = false
                            inner.verifyWorkToken = nil
                        }
                    }
                }
                guard let self else { return }
                let stillActive = box.withLock { $0.isMonitoring && $0.verifyGeneration == generation }
                guard stillActive else { return }
                _ = self.resolveLatestOutputDevice()
            }
            let wrapped = SettleWorkToken(item)
            state.verifyWorkToken = wrapped
            return wrapped
        }
        if let token {
            queue.async(execute: token.item)
        }
    }

    public init(
        readDevice: (@Sendable () -> AudioOutputDeviceDescriptor?)? = nil,
        readDeviceID: (@Sendable () -> UInt32?)? = nil,
        settleDelay: DispatchTimeInterval = .milliseconds(250),
        verifyCooldown: Duration = .milliseconds(200)
    ) {
        if let readDevice {
            self.readDevice = readDevice
            self.readDeviceID = readDeviceID
        } else {
            self.readDevice = { DefaultAudioOutputMatcher.readLiveDefaultOutputDevice() }
            self.readDeviceID = readDeviceID ?? { DefaultAudioOutputMatcher.readLiveDefaultOutputDeviceID() }
        }
        self.settleDelay = settleDelay
        self.verifyCooldown = verifyCooldown
    }

    deinit {
        Self.unregisterListeners(from: listenerBox, on: listenerQueue, stopMonitoring: true)
    }

    public func start() {
        listenerBox.withLock { $0.isMonitoring = true }
        refreshCacheNow()
        Self.installListenersIfNeeded(
            observer: self,
            listenerBox: listenerBox,
            cachedOutputLock: cachedOutputLock,
            listenerQueue: listenerQueue,
            readDevice: readDevice,
            settleDelay: settleDelay
        )
    }

    public func refreshCacheNow() {
        let fresh = readDevice()
        let nextVersion = Self.storeDescriptor(fresh, into: cachedOutputLock)
        syncMainActorCachedOutput(fresh, expectedVersion: nextVersion)
    }

    public func stop() {
        Self.unregisterListeners(from: listenerBox, on: listenerQueue, stopMonitoring: true)
    }

    private func syncMainActorCachedOutput(_ descriptor: AudioOutputDeviceDescriptor?, expectedVersion: UInt64) {
        let currentVersion = cachedOutputLock.withLock { $0.version }
        guard currentVersion == expectedVersion else { return }
        cachedOutputDevice = descriptor
    }

    private nonisolated static func storeDescriptor(
        _ descriptor: AudioOutputDeviceDescriptor?,
        into lock: OSAllocatedUnfairLock<CachedOutputState>
    ) -> UInt64 {
        lock.withLock { state in
            state.version &+= 1
            state.descriptor = descriptor
            return state.version
        }
    }

    private enum AudioListenerSlot: Sendable {
        case defaultOutput
        case devicesChanged
        case serviceRestarted

        var address: AudioObjectPropertyAddress {
            switch self {
            case .defaultOutput: defaultOutputPropertyAddress
            case .devicesChanged: devicesPropertyAddress
            case .serviceRestarted: serviceRestartedPropertyAddress
            }
        }
    }

    private nonisolated static func commitOrDiscardListenerToken(
        _ token: AudioListenerBlockToken,
        slot: AudioListenerSlot,
        listenerBox: OSAllocatedUnfairLock<AudioListenerState>,
        queue: DispatchQueue
    ) {
        let duplicate = listenerBox.withLock { state -> AudioListenerBlockToken? in
            switch slot {
            case .defaultOutput:
                guard state.defaultOutputToken == nil else { return token }
                state.defaultOutputToken = token
            case .devicesChanged:
                guard state.devicesChangedToken == nil else { return token }
                state.devicesChangedToken = token
            case .serviceRestarted:
                guard state.serviceRestartedToken == nil else { return token }
                state.serviceRestartedToken = token
            }
            return nil
        }
        if let duplicate {
            var rem = slot.address
            _ = AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &rem,
                queue,
                duplicate.block
            )
        }
    }

    private nonisolated static func installListenersIfNeeded(
        observer: DefaultAudioOutputObserver,
        listenerBox: OSAllocatedUnfairLock<AudioListenerState>,
        cachedOutputLock: OSAllocatedUnfairLock<CachedOutputState>,
        listenerQueue: DispatchQueue,
        readDevice: @escaping @Sendable () -> AudioOutputDeviceDescriptor?,
        settleDelay: DispatchTimeInterval
    ) {
        let missing = listenerBox.withLock { state -> (defaultOut: Bool, devices: Bool, restart: Bool) in
            (
                state.defaultOutputToken == nil,
                state.devicesChangedToken == nil,
                state.serviceRestartedToken == nil
            )
        }
        guard missing.defaultOut || missing.devices || missing.restart else {
            return
        }

        if missing.defaultOut {
            var addr = defaultOutputPropertyAddress
            let token = AudioListenerBlockToken { [weak observer] _, _ in
                let updated = readDevice()
                let version = storeDescriptor(updated, into: cachedOutputLock)
                if let observer {
                    Task { @MainActor in
                        observer.syncMainActorCachedOutput(updated, expectedVersion: version)
                    }
                }
                scheduleSettleRefresh(
                    observer: observer,
                    listenerBox: listenerBox,
                    cachedOutputLock: cachedOutputLock,
                    listenerQueue: listenerQueue,
                    readDevice: readDevice,
                    delay: settleDelay
                )
            }
            let status = AudioObjectAddPropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &addr,
                listenerQueue,
                token.block
            )
            if status == noErr {
                commitOrDiscardListenerToken(token, slot: .defaultOutput, listenerBox: listenerBox, queue: listenerQueue)
            } else {
                FormaLogger.display.warning("Failed to register CoreAudio default output listener: \(status)")
            }
        }

        if missing.devices {
            var devAddr = devicesPropertyAddress
            let token = AudioListenerBlockToken { [weak observer] _, _ in
                let updated = readDevice()
                let version = storeDescriptor(updated, into: cachedOutputLock)
                if let observer {
                    Task { @MainActor in
                        observer.syncMainActorCachedOutput(updated, expectedVersion: version)
                    }
                }
            }
            let status = AudioObjectAddPropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &devAddr,
                listenerQueue,
                token.block
            )
            if status == noErr {
                commitOrDiscardListenerToken(token, slot: .devicesChanged, listenerBox: listenerBox, queue: listenerQueue)
            } else {
                FormaLogger.display.warning("Failed to register CoreAudio device-list listener: \(status)")
            }
        }

        if missing.restart {
            var restartAddr = serviceRestartedPropertyAddress
            let token = AudioListenerBlockToken { [weak observer] _, _ in
                FormaLogger.display.warning("CoreAudio service restarted; re-registering default output observer")
                unregisterListeners(from: listenerBox, on: listenerQueue, stopMonitoring: false)

                let work = DispatchWorkItem { [weak observer] in
                    guard let obs = observer else { return }
                    let fresh = readDevice()
                    let version = storeDescriptor(fresh, into: cachedOutputLock)
                    Task { @MainActor in
                        obs.syncMainActorCachedOutput(fresh, expectedVersion: version)
                        installListenersIfNeeded(
                            observer: obs,
                            listenerBox: listenerBox,
                            cachedOutputLock: cachedOutputLock,
                            listenerQueue: listenerQueue,
                            readDevice: readDevice,
                            settleDelay: settleDelay
                        )
                    }
                }
                let wrap = SettleWorkToken(work)
                let previousRestart = listenerBox.withLock { state -> SettleWorkToken? in
                    let old = state.reRegisterWorkToken
                    state.reRegisterWorkToken = wrap
                    return old
                }
                previousRestart?.item.cancel()
                listenerQueue.asyncAfter(deadline: .now() + .milliseconds(200), execute: work)
            }
            let status = AudioObjectAddPropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &restartAddr,
                listenerQueue,
                token.block
            )
            if status == noErr {
                commitOrDiscardListenerToken(token, slot: .serviceRestarted, listenerBox: listenerBox, queue: listenerQueue)
            } else {
                FormaLogger.display.warning("Failed to register CoreAudio service-restart listener: \(status)")
            }
        }
    }

    private nonisolated static func scheduleSettleRefresh(
        observer: DefaultAudioOutputObserver?,
        listenerBox: OSAllocatedUnfairLock<AudioListenerState>,
        cachedOutputLock: OSAllocatedUnfairLock<CachedOutputState>,
        listenerQueue: DispatchQueue,
        readDevice: @escaping @Sendable () -> AudioOutputDeviceDescriptor?,
        delay: DispatchTimeInterval
    ) {
        let work = DispatchWorkItem { [weak observer] in
            let updated = readDevice()
            let version = storeDescriptor(updated, into: cachedOutputLock)
            if let observer {
                Task { @MainActor in
                    observer.syncMainActorCachedOutput(updated, expectedVersion: version)
                }
            }
        }
        let token = SettleWorkToken(work)
        let prev = listenerBox.withLock { state -> SettleWorkToken? in
            let old = state.settleWorkToken
            state.settleWorkToken = token
            return old
        }
        prev?.item.cancel()
        listenerQueue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private nonisolated static var defaultOutputPropertyAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private nonisolated static var devicesPropertyAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private nonisolated static var serviceRestartedPropertyAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyServiceRestarted,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private nonisolated static func unregisterListeners(
        from box: OSAllocatedUnfairLock<AudioListenerState>,
        on queue: DispatchQueue,
        stopMonitoring: Bool
    ) {
        let extracted = box.withLock { state -> (
            AudioListenerBlockToken?,
            AudioListenerBlockToken?,
            AudioListenerBlockToken?,
            SettleWorkToken?,
            SettleWorkToken?,
            SettleWorkToken?
        ) in
            let result = (
                state.defaultOutputToken,
                state.devicesChangedToken,
                state.serviceRestartedToken,
                state.settleWorkToken,
                state.reRegisterWorkToken,
                state.verifyWorkToken
            )
            let keepMonitoring = stopMonitoring ? false : state.isMonitoring
            let nextGeneration = state.verifyGeneration &+ 1
            state = AudioListenerState()
            state.isMonitoring = keepMonitoring
            state.verifyGeneration = nextGeneration
            return result
        }

        extracted.3?.item.cancel()
        extracted.4?.item.cancel()
        extracted.5?.item.cancel()

        if let tok = extracted.0 {
            var addr = defaultOutputPropertyAddress
            _ = AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, queue, tok.block)
        }
        if let tok = extracted.1 {
            var addr = devicesPropertyAddress
            _ = AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, queue, tok.block)
        }
        if let tok = extracted.2 {
            var addr = serviceRestartedPropertyAddress
            _ = AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, queue, tok.block)
        }
    }
}

public enum DefaultAudioOutputMatcher {
    public static func readLiveDefaultOutputDeviceID() -> UInt32? {
        var defaultDevAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &defaultDevAddress,
            0,
            nil,
            &size,
            &deviceID
        )
        guard status == noErr, deviceID != kAudioObjectUnknown else {
            return nil
        }
        return deviceID
    }

    public static func readLiveDefaultOutputDevice() -> AudioOutputDeviceDescriptor? {
        guard let deviceID = readLiveDefaultOutputDeviceID() else {
            return nil
        }

        let transport = readTransportType(for: deviceID)
        let name = readDeviceName(for: deviceID) ?? ""
        return AudioOutputDeviceDescriptor(
            deviceID: deviceID,
            name: name,
            transportType: transport
        )
    }

    public static func matchedExternalDisplayID(
        defaultOutput: AudioOutputDeviceDescriptor?,
        volumeCapableDisplays: [DisplayAudioCandidate]
    ) -> UInt32? {
        guard let output = defaultOutput,
              output.isDisplayDigitalTransport,
              !volumeCapableDisplays.isEmpty
        else {
            return nil
        }

        let trimmedAudioName = output.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedAudioName.isEmpty {
            if let exact = volumeCapableDisplays.first(where: {
                $0.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    .caseInsensitiveCompare(trimmedAudioName) == .orderedSame
            }) {
                return exact.displayID
            }

            if let partial = volumeCapableDisplays.first(where: { candidate in
                let candidateName = candidate.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !candidateName.isEmpty else { return false }
                return trimmedAudioName.localizedCaseInsensitiveContains(candidateName)
                    || candidateName.localizedCaseInsensitiveContains(trimmedAudioName)
            }) {
                return partial.displayID
            }
        }

        if volumeCapableDisplays.count == 1 {
            return volumeCapableDisplays[0].displayID
        }

        return nil
    }

    private static func readTransportType(for deviceID: AudioDeviceID) -> UInt32 {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &transport)
        return status == noErr ? transport : 0
    }

    private static func readDeviceName(for deviceID: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var unmanagedName: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &unmanagedName) { ptr in
            AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, ptr)
        }
        guard status == noErr, let cfStr = unmanagedName?.takeRetainedValue() else {
            return nil
        }
        return cfStr as String
    }
}

public enum MediaKeyStepCalculator {
    public static let normalStep: Double = 0.05 // 5% (20 clean steps)
    public static let fineStep: Double = 0.01   // 1% (Shift+Option fine step)

    public static func nextValue(current: Double, isUp: Bool, fineStep isFine: Bool) -> Double {
        let clamped = min(max(current, 0.0), 1.0)

        if isFine {
            let rawNext = isUp ? (clamped + fineStep) : (clamped - fineStep)
            let snapped = (rawNext * 100.0).rounded() / 100.0
            return min(max(snapped, 0.0), 1.0)
        }

        let gridPosition = clamped / normalStep
        let targetGridIndex: Double
        if isUp {
            targetGridIndex = floor(gridPosition + 0.0001) + 1.0
        } else {
            targetGridIndex = ceil(gridPosition - 0.0001) - 1.0
        }
        let next = (targetGridIndex * normalStep * 100.0).rounded() / 100.0
        return min(max(next, 0.0), 1.0)
    }
}
