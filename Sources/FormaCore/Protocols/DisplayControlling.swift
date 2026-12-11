import Foundation

public enum VCPFeatureCode: UInt8, Codable, Sendable, Equatable, Hashable, CaseIterable, Identifiable {
    case brightness = 0x10
    case contrast = 0x12
    case inputSource = 0x60
    case speakerVolume = 0x62
    case audioMute = 0x8D

    public var id: UInt8 { rawValue }

    public var hexText: String {
        String(format: "0x%02X", rawValue)
    }

    public var displayName: String {
        switch self {
        case .brightness:
            return "硬件背光亮度"
        case .contrast:
            return "硬件对比度"
        case .inputSource:
            return "视频输入源"
        case .speakerVolume:
            return "扬声器硬件音量"
        case .audioMute:
            return "硬件静音控制"
        }
    }

    public var isContinuous: Bool {
        switch self {
        case .brightness, .contrast, .speakerVolume:
            return true
        case .inputSource, .audioMute:
            return false
        }
    }
}

public enum DisplayInputSourcePreset: UInt16, Codable, Sendable, Equatable, Hashable, CaseIterable, Identifiable {
    case displayPort1 = 0x0F
    case displayPort2 = 0x10
    case hdmi1 = 0x11
    case hdmi2 = 0x12
    case usbC = 0x1B

    public var id: UInt16 { rawValue }

    public var displayName: String {
        switch self {
        case .displayPort1:
            return "DisplayPort 1 (0x0F)"
        case .displayPort2:
            return "DisplayPort 2 (0x10)"
        case .hdmi1:
            return "HDMI 1 (0x11)"
        case .hdmi2:
            return "HDMI 2 (0x12)"
        case .usbC:
            return "USB-C / DP Alt (0x1B)"
        }
    }

    public static func normalizedCode(_ rawCode: UInt16) -> UInt16 {
        let lowByte = rawCode & 0x00FF
        return lowByte != 0 ? lowByte : rawCode
    }

    public static func label(for rawCode: UInt16) -> String {
        let normalized = normalizedCode(rawCode)
        if let preset = DisplayInputSourcePreset(rawValue: normalized) {
            return preset.displayName
        }
        return String(format: "未知端口 (0x%02X)", normalized)
    }
}

public struct VCPProbeEntry: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let code: VCPFeatureCode
    public let isSupported: Bool
    public let currentRaw: UInt16?
    public let maxRaw: UInt16?
    public let note: String

    public var id: UInt8 { code.rawValue }

    public init(
        code: VCPFeatureCode,
        isSupported: Bool,
        currentRaw: UInt16? = nil,
        maxRaw: UInt16? = nil,
        note: String = ""
    ) {
        self.code = code
        self.isSupported = isSupported
        self.currentRaw = currentRaw
        self.maxRaw = maxRaw
        self.note = note
    }

    public var formattedValueText: String {
        guard isSupported, let currentRaw else {
            return "不支持"
        }
        switch code {
        case .brightness, .contrast, .speakerVolume:
            if let maxRaw, maxRaw > 0 {
                return "\(currentRaw) / \(maxRaw)"
            }
            return "\(currentRaw)"
        case .inputSource:
            return DisplayInputSourcePreset.label(for: currentRaw)
        case .audioMute:
            let low = currentRaw & 0x00FF
            if low == 1 {
                return "已静音 (0x01)"
            }
            if low == 2 {
                return "未静音 (0x02)"
            }
            return String(format: "0x%02X", low)
        }
    }
}

public enum DisplayOSDStyle: String, Codable, Sendable, Equatable, Hashable, CaseIterable, Identifiable {
    case liquidGlassCapsule
    case classicCenteredHUD

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .liquidGlassCapsule:
            return "液态玻璃胶囊（默认）"
        case .classicCenteredHUD:
            return "经典居中方框"
        }
    }

    public var fullTitle: String {
        switch self {
        case .liquidGlassCapsule:
            return "液态玻璃紧凑胶囊（默认）"
        case .classicCenteredHUD:
            return "经典 macOS 居中方形浮层"
        }
    }

    public var styleDescription: String {
        switch self {
        case .liquidGlassCapsule:
            return "屏幕下沿极简液态玻璃胶囊，仅保留平滑渐变图标与液态连续进度条。"
        case .classicCenteredHUD:
            return "经典 macOS 居中毛玻璃方框，大号图标搭配底部 20 格分段刻度条。"
        }
    }
}

public enum DisplayOSDPreviewKind: Sendable, Equatable {
    case brightness(Double)
    case volume(Double)
    case muted(Bool)
}

public struct DisplayHotkeyConfiguration: Codable, Sendable, Equatable {
    public static let minSubZeroVisibility: Double = 0.15
    public static let maxSubZeroVisibility: Double = 0.60
    public static let defaultSubZeroVisibility: Double = 0.30

    public var interceptBrightnessKeys: Bool
    public var interceptVolumeKeys: Bool
    public var allowSubZeroSoftwareDimming: Bool
    public var subZeroMinimumVisibility: Double
    public var osdStyle: DisplayOSDStyle

    public init(
        interceptBrightnessKeys: Bool = true,
        interceptVolumeKeys: Bool = true,
        allowSubZeroSoftwareDimming: Bool = false,
        subZeroMinimumVisibility: Double = DisplayHotkeyConfiguration.defaultSubZeroVisibility,
        osdStyle: DisplayOSDStyle = .liquidGlassCapsule
    ) {
        self.interceptBrightnessKeys = interceptBrightnessKeys
        self.interceptVolumeKeys = interceptVolumeKeys
        self.allowSubZeroSoftwareDimming = allowSubZeroSoftwareDimming
        self.subZeroMinimumVisibility = Self.clampVisibility(subZeroMinimumVisibility)
        self.osdStyle = osdStyle
    }

    public static func clampVisibility(_ value: Double) -> Double {
        min(max(value, minSubZeroVisibility), maxSubZeroVisibility)
    }

    private enum CodingKeys: String, CodingKey {
        case interceptBrightnessKeys
        case interceptVolumeKeys
        case smartVolumeRoutingV2
        case allowSubZeroSoftwareDimming
        case subZeroMinimumVisibility
        case osdStyle
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.interceptBrightnessKeys = try container.decodeIfPresent(Bool.self, forKey: .interceptBrightnessKeys) ?? true
        let hasSmartV2 = try container.decodeIfPresent(Bool.self, forKey: .smartVolumeRoutingV2) ?? false
        if hasSmartV2 {
            self.interceptVolumeKeys = try container.decodeIfPresent(Bool.self, forKey: .interceptVolumeKeys) ?? true
        } else {
            self.interceptVolumeKeys = true
        }
        self.allowSubZeroSoftwareDimming = try container.decodeIfPresent(Bool.self, forKey: .allowSubZeroSoftwareDimming) ?? false
        let rawVis = try container.decodeIfPresent(Double.self, forKey: .subZeroMinimumVisibility) ?? Self.defaultSubZeroVisibility
        self.subZeroMinimumVisibility = Self.clampVisibility(rawVis)
        self.osdStyle = try container.decodeIfPresent(DisplayOSDStyle.self, forKey: .osdStyle) ?? .liquidGlassCapsule
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(interceptBrightnessKeys, forKey: .interceptBrightnessKeys)
        try container.encode(interceptVolumeKeys, forKey: .interceptVolumeKeys)
        try container.encode(true, forKey: .smartVolumeRoutingV2)
        try container.encode(allowSubZeroSoftwareDimming, forKey: .allowSubZeroSoftwareDimming)
        try container.encode(subZeroMinimumVisibility, forKey: .subZeroMinimumVisibility)
        try container.encode(osdStyle, forKey: .osdStyle)
    }
}

public struct DisplayHotkeyStatus: Sendable, Equatable {
    public let isEventTapActive: Bool
    public let isHIDConsumerActive: Bool
    public let accessibilityGranted: Bool
    public let inputMonitoringGranted: Bool
    public let statusSummary: String
    public let lastCapturedKey: String?
    public let capturedCount: Int
    public let bundlePath: String
    public let codeSignatureSummary: String
    public let isAdHocSigned: Bool

    public init(
        isEventTapActive: Bool = false,
        isHIDConsumerActive: Bool = false,
        accessibilityGranted: Bool = false,
        inputMonitoringGranted: Bool = false,
        statusSummary: String = "未初始化",
        lastCapturedKey: String? = nil,
        capturedCount: Int = 0,
        bundlePath: String = "",
        codeSignatureSummary: String = "待检测",
        isAdHocSigned: Bool = false
    ) {
        self.isEventTapActive = isEventTapActive
        self.isHIDConsumerActive = isHIDConsumerActive
        self.accessibilityGranted = accessibilityGranted
        self.inputMonitoringGranted = inputMonitoringGranted
        self.statusSummary = statusSummary
        self.lastCapturedKey = lastCapturedKey
        self.capturedCount = capturedCount
        self.bundlePath = bundlePath
        self.codeSignatureSummary = codeSignatureSummary
        self.isAdHocSigned = isAdHocSigned
    }

    public var isAnyHookActive: Bool {
        isEventTapActive || isHIDConsumerActive
    }
}

public enum DisplayUpdateSource: String, Codable, Sendable, Equatable {
    case hardwareProbe
    case userSlider
    case hotkey
}

public struct DisplayControlSnapshot: Sendable, Equatable {
    public let displayID: UInt32
    public let controlMode: DisplayControlMode
    public let brightness: Double?
    public let contrast: Double?
    public let volume: Double?
    public let inputSource: UInt16?
    public let isMuted: Bool?
    public let muteStrategyNote: String?
    public let isSubZeroDimmingActive: Bool
    public let hardwareBrightnessRaw: UInt16?
    public let vcpCapabilities: [VCPProbeEntry]
    public let ddcServiceMatched: Bool
    public let updateSource: DisplayUpdateSource
    public let updatedAt: Date

    public init(
        displayID: UInt32,
        controlMode: DisplayControlMode,
        brightness: Double? = nil,
        contrast: Double? = nil,
        volume: Double? = nil,
        inputSource: UInt16? = nil,
        isMuted: Bool? = nil,
        muteStrategyNote: String? = nil,
        isSubZeroDimmingActive: Bool = false,
        hardwareBrightnessRaw: UInt16? = nil,
        vcpCapabilities: [VCPProbeEntry] = [],
        ddcServiceMatched: Bool = false,
        updateSource: DisplayUpdateSource = .hardwareProbe,
        updatedAt: Date = Date()
    ) {
        self.displayID = displayID
        self.controlMode = controlMode
        self.brightness = brightness
        self.contrast = contrast
        self.volume = volume
        self.inputSource = inputSource
        self.isMuted = isMuted
        self.muteStrategyNote = muteStrategyNote
        self.isSubZeroDimmingActive = isSubZeroDimmingActive
        self.hardwareBrightnessRaw = hardwareBrightnessRaw
        self.vcpCapabilities = vcpCapabilities
        self.ddcServiceMatched = ddcServiceMatched
        self.updateSource = updateSource
        self.updatedAt = updatedAt
    }

    public func supports(_ code: VCPFeatureCode) -> Bool {
        vcpCapabilities.first(where: { $0.code == code })?.isSupported ?? false
    }

    public var supportsHardwareBrightness: Bool {
        supports(.brightness)
    }

    public var supportsHardwareContrast: Bool {
        supports(.contrast)
    }

    public var supportsHardwareVolume: Bool {
        supports(.speakerVolume)
    }

    public var supportsHardwareMuteCode: Bool {
        supports(.audioMute)
    }

    public var supportsInputSourceSwitch: Bool {
        supports(.inputSource)
    }
}

public protocol DisplayControlling: Sendable {
    func listDisplays() async -> [DisplayCapability]
    func refreshDisplays(forceProbe: Bool) async -> [DisplayCapability]
    func readState(for displayID: UInt32) async throws -> DisplayControlSnapshot
    func setBrightness(_ value: Double, for displayID: UInt32) async throws
    func setContrast(_ value: Double, for displayID: UInt32) async throws
    func setVolume(_ value: Double, for displayID: UInt32) async throws
    func setMuted(_ muted: Bool, for displayID: UInt32) async throws
    func setInputSource(_ inputCode: UInt16, for displayID: UInt32) async throws
    func hotkeyConfiguration() async -> DisplayHotkeyConfiguration
    func updateHotkeyConfiguration(_ configuration: DisplayHotkeyConfiguration) async
    func refreshPermissionsAndHooks() async
    func promptAccessibilityPermission() async
    func hotkeyStatus() async -> DisplayHotkeyStatus
    func hotkeyStatusUpdates() async -> AsyncStream<DisplayHotkeyStatus>
    func previewOSD(style: DisplayOSDStyle, kind: DisplayOSDPreviewKind, for displayID: UInt32?) async
    func stateUpdates() async -> AsyncStream<DisplayControlSnapshot>
}

public extension DisplayControlling {
    func refreshDisplays(forceProbe: Bool) async -> [DisplayCapability] {
        await listDisplays()
    }

    func setMuted(_ muted: Bool, for displayID: UInt32) async throws {
        throw FormaError.capabilityUnsupported("当前显示器控制实现不支持静音接口")
    }

    func hotkeyConfiguration() async -> DisplayHotkeyConfiguration {
        DisplayHotkeyConfiguration()
    }

    func updateHotkeyConfiguration(_ configuration: DisplayHotkeyConfiguration) async {}

    func refreshPermissionsAndHooks() async {}

    func promptAccessibilityPermission() async {}

    func hotkeyStatus() async -> DisplayHotkeyStatus {
        DisplayHotkeyStatus()
    }

    func hotkeyStatusUpdates() async -> AsyncStream<DisplayHotkeyStatus> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }

    func previewOSD(style: DisplayOSDStyle, kind: DisplayOSDPreviewKind, for displayID: UInt32?) async {}

    func stateUpdates() async -> AsyncStream<DisplayControlSnapshot> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }
}
