import Foundation

public enum DisplayControlMode: String, Codable, Sendable, Equatable, Hashable {
    case hardwareDDC
    case softwareGammaOverlay
    case nativeApple
    case unprobed

    public var displayName: String {
        switch self {
        case .hardwareDDC:
            return "硬件背光"
        case .softwareGammaOverlay:
            return "软件遮罩"
        case .nativeApple:
            return "原生背光"
        case .unprobed:
            return "检测中"
        }
    }
}

public struct DisplayCapability: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: UInt32
    public let name: String
    public let isBuiltIn: Bool
    public let isMain: Bool
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let logicalWidth: Int
    public let logicalHeight: Int
    public let refreshRateHz: Double
    public let controlMode: DisplayControlMode

    public init(
        id: UInt32,
        name: String,
        isBuiltIn: Bool,
        isMain: Bool,
        pixelWidth: Int,
        pixelHeight: Int,
        logicalWidth: Int,
        logicalHeight: Int,
        refreshRateHz: Double,
        controlMode: DisplayControlMode
    ) {
        self.id = id
        self.name = name
        self.isBuiltIn = isBuiltIn
        self.isMain = isMain
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.logicalWidth = logicalWidth
        self.logicalHeight = logicalHeight
        self.refreshRateHz = refreshRateHz
        self.controlMode = controlMode
    }

    public var pixelResolutionText: String {
        "\(pixelWidth)×\(pixelHeight)"
    }

    public var logicalResolutionText: String {
        "\(logicalWidth)×\(logicalHeight)"
    }

    public var isHiDPI: Bool {
        pixelWidth > logicalWidth && logicalWidth > 0
    }

    public var refreshRateText: String? {
        guard refreshRateHz > 0 else { return nil }
        let rounded = refreshRateHz.rounded()
        if abs(refreshRateHz - rounded) < 0.05 {
            return "\(Int(rounded)) Hz"
        }
        return String(format: "%.1f Hz", refreshRateHz)
    }
}

public enum HelperStatus: String, Codable, Sendable, Equatable {
    case notInstalled
    case requiresApproval
    case registeredDisconnected
    case connected
    case unsupported

    public var displayName: String {
        switch self {
        case .notInstalled:
            return "未安装（仅只读探测）"
        case .requiresApproval:
            return "等待系统设置批准"
        case .registeredDisconnected:
            return "已注册但未连接"
        case .connected:
            return "已连接"
        case .unsupported:
            return "当前环境不支持"
        }
    }
}

public struct HardwareCapabilities: Codable, Sendable, Equatable {
    public let machineModel: String
    public let chipName: String
    public let macOSVersion: String
    public let performanceCoreCount: Int
    public let efficiencyCoreCount: Int
    public let memoryBytes: UInt64
    public let hasBattery: Bool
    public let fanCount: Int?
    public let smcEndpointDetected: Bool
    public let ddcServiceProxyDetected: Bool
    public let audioInputAvailable: Bool
    public let audioInputCount: Int
    public let audioOutputCount: Int
    public let displays: [DisplayCapability]
    public let helperStatus: HelperStatus
    public let accessibilityGranted: Bool
    public let probedAt: Date

    public init(
        machineModel: String,
        chipName: String,
        macOSVersion: String,
        performanceCoreCount: Int,
        efficiencyCoreCount: Int,
        memoryBytes: UInt64,
        hasBattery: Bool,
        fanCount: Int?,
        smcEndpointDetected: Bool,
        ddcServiceProxyDetected: Bool,
        audioInputAvailable: Bool,
        audioInputCount: Int,
        audioOutputCount: Int,
        displays: [DisplayCapability],
        helperStatus: HelperStatus,
        accessibilityGranted: Bool,
        probedAt: Date = Date()
    ) {
        self.machineModel = machineModel
        self.chipName = chipName
        self.macOSVersion = macOSVersion
        self.performanceCoreCount = performanceCoreCount
        self.efficiencyCoreCount = efficiencyCoreCount
        self.memoryBytes = memoryBytes
        self.hasBattery = hasBattery
        self.fanCount = fanCount
        self.smcEndpointDetected = smcEndpointDetected
        self.ddcServiceProxyDetected = ddcServiceProxyDetected
        self.audioInputAvailable = audioInputAvailable
        self.audioInputCount = audioInputCount
        self.audioOutputCount = audioOutputCount
        self.displays = displays
        self.helperStatus = helperStatus
        self.accessibilityGranted = accessibilityGranted
        self.probedAt = probedAt
    }

    public var externalDisplays: [DisplayCapability] {
        displays.filter { !$0.isBuiltIn }
    }

    public var builtInDisplays: [DisplayCapability] {
        displays.filter(\.isBuiltIn)
    }

    public var totalCoreCount: Int {
        performanceCoreCount + efficiencyCoreCount
    }

    public var coreSummaryText: String {
        if performanceCoreCount > 0 && efficiencyCoreCount > 0 {
            return "\(totalCoreCount) 核（\(performanceCoreCount)P + \(efficiencyCoreCount)E）"
        }
        if totalCoreCount > 0 {
            return "\(totalCoreCount) 核"
        }
        return "未知"
    }

    public var memoryGigabytes: Int {
        Int(memoryBytes / 1_073_741_824)
    }

    public var formattedMemory: String {
        guard memoryBytes > 0 else { return "未知" }
        let gib = Double(memoryBytes) / 1_073_741_824.0
        if abs(gib - gib.rounded()) < 0.05 {
            return "\(Int(gib.rounded())) GB"
        }
        return String(format: "%.1f GB", gib)
    }

    public var shouldShowBatteryUI: Bool {
        hasBattery
    }

    public var shouldShowThermalUI: Bool {
        smcEndpointDetected || (fanCount ?? 0) > 0
    }

    public var fanStatusText: String {
        if let fanCount {
            return fanCount == 0 ? "无主动风扇（被动散热）" : "\(fanCount) 枚主动风扇"
        }
        if smcEndpointDetected {
            return "SMC 在线 · 风扇数待 THRM 读取"
        }
        return "未探测到 SMC 节点"
    }
}
