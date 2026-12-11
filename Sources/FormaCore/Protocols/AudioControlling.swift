import Foundation

public enum AudioDeviceDirection: String, Codable, Sendable, Equatable, Hashable {
    case output
    case input
}

public enum AudioTransportKind: String, Codable, Sendable, Equatable {
    case builtIn
    case hdmi
    case bluetooth
    case usb
    case aggregate
    case virtual
    case other

    public var displayName: String {
        switch self {
        case .builtIn:
            return "内置音频"
        case .hdmi:
            return "HDMI / DP"
        case .bluetooth:
            return "蓝牙音频"
        case .usb:
            return "USB 音频"
        case .aggregate:
            return "聚合设备"
        case .virtual:
            return "虚拟音频"
        case .other:
            return "其他接口"
        }
    }

    public var symbolName: String {
        switch self {
        case .builtIn:
            return "hifispeaker"
        case .hdmi:
            return "tv.and.hifispeaker.fill"
        case .bluetooth:
            return "dot.radiowaves.left.and.right"
        case .usb:
            return "cable.connector"
        case .aggregate:
            return "square.stack.3d.up"
        case .virtual:
            return "waveform"
        case .other:
            return "speaker.wave.2"
        }
    }
}

public enum AudioVolumeControlCapability: Codable, Sendable, Equatable {
    case nativeCoreAudio
    case hardwareDDC(displayID: UInt32, displayName: String)
    case unsupportedFixedLevel(reason: String)

    public var isControllable: Bool {
        switch self {
        case .nativeCoreAudio, .hardwareDDC:
            return true
        case .unsupportedFixedLevel:
            return false
        }
    }

    public var badgeText: String {
        switch self {
        case .nativeCoreAudio:
            return "系统原生"
        case .hardwareDDC:
            return "硬件音量"
        case .unsupportedFixedLevel:
            return "不支持调音"
        }
    }
}

public struct AudioDeviceInfo: Identifiable, Sendable, Equatable {
    public let id: UInt32
    public let uid: String
    public let name: String
    public let direction: AudioDeviceDirection
    public let transport: AudioTransportKind
    public let volume: Double?
    public let isMuted: Bool
    public let isDefault: Bool
    public let sampleRateHz: Double?
    public let volumeControl: AudioVolumeControlCapability
    public let canMute: Bool

    public init(
        id: UInt32,
        uid: String,
        name: String,
        direction: AudioDeviceDirection,
        transport: AudioTransportKind,
        volume: Double?,
        isMuted: Bool,
        isDefault: Bool,
        sampleRateHz: Double? = nil,
        volumeControl: AudioVolumeControlCapability = .nativeCoreAudio,
        canMute: Bool = true
    ) {
        self.id = id
        self.uid = uid
        self.name = name
        self.direction = direction
        self.transport = transport
        self.volume = volume
        self.isMuted = isMuted
        self.isDefault = isDefault
        self.sampleRateHz = sampleRateHz
        self.volumeControl = volumeControl
        self.canMute = canMute
    }

    public var formattedSampleRate: String? {
        guard let sampleRateHz, sampleRateHz > 0 else { return nil }
        let khz = sampleRateHz / 1000.0
        if abs(khz - khz.rounded()) < 0.05 {
            return "\(Int(khz.rounded())) kHz"
        }
        return String(format: "%.1f kHz", khz)
    }
}

public struct AppAudioChannel: Identifiable, Sendable, Equatable {
    public let pid: Int32
    public let bundleID: String?
    public let name: String
    public let gain: Double
    public let isMuted: Bool
    public let appBundlePath: String?
    public let isTapMounted: Bool
    public let isRunningOutput: Bool

    public var id: Int32 { pid }

    public init(
        pid: Int32,
        bundleID: String?,
        name: String,
        gain: Double,
        isMuted: Bool,
        appBundlePath: String? = nil,
        isTapMounted: Bool = false,
        isRunningOutput: Bool = true
    ) {
        self.pid = pid
        self.bundleID = bundleID
        self.name = name
        self.gain = gain
        self.isMuted = isMuted
        self.appBundlePath = appBundlePath
        self.isTapMounted = isTapMounted
        self.isRunningOutput = isRunningOutput
    }
}

public enum AudioUpdateSource: String, Codable, Sendable, Equatable {
    case hardwareEvent
    case userSlider
    case deviceSwitch
}

public enum AudioCapturePermissionState: Codable, Sendable, Equatable {
    case standbyNotRequested
    case probeTriggeredAwaitingPlayback
    case activeAwaitingSignal
    case activeConfirmed
    case noSignalDetected(reason: String)
    case suspectedSilentOrDenied(reason: String)
    case deniedOrFailed(reason: String)

    public var badgeText: String {
        switch self {
        case .standbyNotRequested:
            return "按需懒触发（零骚扰）"
        case .probeTriggeredAwaitingPlayback:
            return "已触发权限检查（调节播放中应用确认）"
        case .activeAwaitingSignal:
            return "分流就绪（等待音频帧）"
        case .activeConfirmed:
            return "已授权生效"
        case .noSignalDetected, .suspectedSilentOrDenied:
            return "未检测到音频信号"
        case .deniedOrFailed:
            return "未授权或挂载异常"
        }
    }

    public var isWarning: Bool {
        switch self {
        case .noSignalDetected, .suspectedSilentOrDenied, .deniedOrFailed:
            return true
        case .standbyNotRequested, .probeTriggeredAwaitingPlayback, .activeAwaitingSignal, .activeConfirmed:
            return false
        }
    }

    public var warningReason: String? {
        switch self {
        case let .noSignalDetected(reason),
             let .suspectedSilentOrDenied(reason),
             let .deniedOrFailed(reason):
            return reason
        default:
            return nil
        }
    }
}

public struct AudioStateSnapshot: Sendable, Equatable {
    public let outputDevices: [AudioDeviceInfo]
    public let inputDevices: [AudioDeviceInfo]
    public let appChannels: [AppAudioChannel]
    public let rememberedVolumesByUID: [String: Double]
    public let isVolumeMemoryEnabled: Bool
    public let capturePermissionState: AudioCapturePermissionState
    public let activeTapCount: Int
    public let updateSource: AudioUpdateSource
    public let updatedAt: Date

    public init(
        outputDevices: [AudioDeviceInfo] = [],
        inputDevices: [AudioDeviceInfo] = [],
        appChannels: [AppAudioChannel] = [],
        rememberedVolumesByUID: [String: Double] = [:],
        isVolumeMemoryEnabled: Bool = true,
        capturePermissionState: AudioCapturePermissionState = .standbyNotRequested,
        activeTapCount: Int = 0,
        updateSource: AudioUpdateSource = .hardwareEvent,
        updatedAt: Date = Date()
    ) {
        self.outputDevices = outputDevices
        self.inputDevices = inputDevices
        self.appChannels = appChannels
        self.rememberedVolumesByUID = rememberedVolumesByUID
        self.isVolumeMemoryEnabled = isVolumeMemoryEnabled
        self.capturePermissionState = capturePermissionState
        self.activeTapCount = activeTapCount
        self.updateSource = updateSource
        self.updatedAt = updatedAt
    }

    public var defaultOutputDevice: AudioDeviceInfo? {
        outputDevices.first(where: \.isDefault) ?? outputDevices.first
    }

    public var defaultInputDevice: AudioDeviceInfo? {
        inputDevices.first(where: \.isDefault) ?? inputDevices.first
    }
}

public protocol AudioControlling: Sendable {
    func listDevices(direction: AudioDeviceDirection) async throws -> [AudioDeviceInfo]
    func setDefaultDevice(uid: String, direction: AudioDeviceDirection) async throws
    func setDeviceVolume(_ volume: Double, deviceUID: String) async throws
    func setDeviceMuted(_ muted: Bool, deviceUID: String) async throws
    func setDeviceVolume(_ volume: Double, deviceUID: String, direction: AudioDeviceDirection) async throws
    func setDeviceMuted(_ muted: Bool, deviceUID: String, direction: AudioDeviceDirection) async throws
    func listAppAudioChannels() async throws -> [AppAudioChannel]
    func setAppAudioGain(_ gain: Double, pid: Int32) async throws
    func setAppAudioMuted(_ muted: Bool, pid: Int32) async throws

    func currentSnapshot() async -> AudioStateSnapshot
    func stateUpdates() async -> AsyncStream<AudioStateSnapshot>
    func refreshDevices() async -> AudioStateSnapshot
    func setVolumeMemoryEnabled(_ enabled: Bool) async
    func removeRememberedVolume(for deviceUID: String) async
    func clearAllRememberedVolumes() async
    func resetAllAppAudioChannels() async
    func verifyAudioCaptureAccess() async throws
    func clearCaptureWarningBanner() async
}

public extension AudioControlling {
    func setDeviceVolume(_ volume: Double, deviceUID: String, direction: AudioDeviceDirection) async throws {
        try await setDeviceVolume(volume, deviceUID: deviceUID)
    }

    func setDeviceMuted(_ muted: Bool, deviceUID: String, direction: AudioDeviceDirection) async throws {
        try await setDeviceMuted(muted, deviceUID: deviceUID)
    }

    func currentSnapshot() async -> AudioStateSnapshot {
        let outputs = (try? await listDevices(direction: .output)) ?? []
        let inputs = (try? await listDevices(direction: .input)) ?? []
        let apps = (try? await listAppAudioChannels()) ?? []
        return AudioStateSnapshot(
            outputDevices: outputs,
            inputDevices: inputs,
            appChannels: apps
        )
    }

    func stateUpdates() async -> AsyncStream<AudioStateSnapshot> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }

    func refreshDevices() async -> AudioStateSnapshot {
        await currentSnapshot()
    }

    func setVolumeMemoryEnabled(_ enabled: Bool) async {}

    func removeRememberedVolume(for deviceUID: String) async {}

    func clearAllRememberedVolumes() async {}

    func resetAllAppAudioChannels() async {}

    func verifyAudioCaptureAccess() async throws {}

    func clearCaptureWarningBanner() async {}
}
