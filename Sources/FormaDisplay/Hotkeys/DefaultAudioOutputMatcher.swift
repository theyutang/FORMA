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

private struct AudioListenerState: @unchecked Sendable {
    var token: AudioListenerBlockToken?
}

@MainActor
public final class DefaultAudioOutputObserver {
    private let readDevice: @Sendable () -> AudioOutputDeviceDescriptor?
    private let listenerBox = OSAllocatedUnfairLock(initialState: AudioListenerState())
    private let cachedOutputLock = OSAllocatedUnfairLock<AudioOutputDeviceDescriptor?>(initialState: nil)
    public private(set) var cachedOutputDevice: AudioOutputDeviceDescriptor? {
        didSet {
            let latest = cachedOutputDevice
            cachedOutputLock.withLock { $0 = latest }
        }
    }

    public nonisolated func latestCachedOutputDevice() -> AudioOutputDeviceDescriptor? {
        cachedOutputLock.withLock { $0 }
    }

    public init(
        readDevice: @escaping @Sendable () -> AudioOutputDeviceDescriptor? = {
            DefaultAudioOutputMatcher.readLiveDefaultOutputDevice()
        }
    ) {
        self.readDevice = readDevice
    }

    deinit {
        Self.unregisterListener(from: listenerBox)
    }

    public func start() {
        cachedOutputDevice = readDevice()

        let alreadyRegistered = listenerBox.withLock { $0.token != nil }
        guard !alreadyRegistered else { return }

        var address = Self.defaultOutputPropertyAddress
        let reader = readDevice
        let token = AudioListenerBlockToken { [weak self] _, _ in
            let updated = reader()
            MainActor.assumeIsolated {
                self?.cachedOutputDevice = updated
            }
        }

        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            DispatchQueue.main,
            token.block
        )

        if status == noErr {
            listenerBox.withLock { $0.token = token }
            FormaLogger.display.debug("Registered CoreAudio default output property listener")
        } else {
            FormaLogger.display.warning("Failed to register CoreAudio output listener: \(status)")
        }
    }

    public func refreshCacheNow() {
        cachedOutputDevice = readDevice()
    }

    public func stop() {
        Self.unregisterListener(from: listenerBox)
    }

    private nonisolated static var defaultOutputPropertyAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private nonisolated static func unregisterListener(from box: OSAllocatedUnfairLock<AudioListenerState>) {
        guard let token = box.withLock({ state -> AudioListenerBlockToken? in
            let current = state.token
            state.token = nil
            return current
        }) else {
            return
        }

        var address = defaultOutputPropertyAddress
        _ = AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            DispatchQueue.main,
            token.block
        )
    }
}

public enum DefaultAudioOutputMatcher {
    public static func readLiveDefaultOutputDevice() -> AudioOutputDeviceDescriptor? {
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
        guard !trimmedAudioName.isEmpty else {
            return nil
        }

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
