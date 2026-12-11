import CoreGraphics
import FormaCore
import Foundation

public enum MenuBarMetricCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case pairedGroup
    case singleMetric
    case eventBadge

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .pairedGroup:
            return "双行成对黄金组"
        case .singleMetric:
            return "独立单项"
        case .eventBadge:
            return "纯事件驱动状态标"
        }
    }

    public var shortTag: String {
        switch self {
        case .pairedGroup:
            return "成对组"
        case .singleMetric:
            return "单项"
        case .eventBadge:
            return "0 轮询"
        }
    }
}

public enum MenuBarMetricSignal: String, Hashable, Sendable {
    case network
    case cpu
    case gpu
    case memory
    case temperature
    case fan
    case diskIO
    case battery
    case sleepGuard

    public var displayName: String {
        switch self {
        case .network: return "网速"
        case .cpu: return "CPU 利用率"
        case .gpu: return "GPU 利用率"
        case .memory: return "内存占用"
        case .temperature: return "CPU 温度"
        case .fan: return "风扇转速"
        case .diskIO: return "磁盘读写"
        case .battery: return "电池功耗"
        case .sleepGuard: return "防休眠状态"
        }
    }
}

public enum MenuBarMetricItem: String, Codable, CaseIterable, Identifiable, Sendable, Hashable {
    // Dual-line golden pairs
    case networkSpeed
    case cpuAndGPU
    case cpuAndMemory
    case thermalAndFan
    case diskIO
    case batteryPower

    // Standalone single items
    case cpuUsage
    case memoryUsage
    case gpuUsage
    case cpuTemperature
    case fanSpeed

    // Pure event-driven badge
    case sleepGuardBadge

    public var id: String { rawValue }

    public static let defaultOrder: [MenuBarMetricItem] = [
        .networkSpeed,
        .cpuAndGPU,
        .cpuAndMemory,
        .thermalAndFan,
        .diskIO,
        .batteryPower,
        .cpuUsage,
        .memoryUsage,
        .gpuUsage,
        .cpuTemperature,
        .fanSpeed,
        .sleepGuardBadge
    ]

    public var category: MenuBarMetricCategory {
        switch self {
        case .networkSpeed, .cpuAndGPU, .cpuAndMemory, .thermalAndFan, .diskIO, .batteryPower:
            return .pairedGroup
        case .cpuUsage, .memoryUsage, .gpuUsage, .cpuTemperature, .fanSpeed:
            return .singleMetric
        case .sleepGuardBadge:
            return .eventBadge
        }
    }

    public var title: String {
        switch self {
        case .networkSpeed:
            return "实时网速（↑ / ↓）"
        case .cpuAndGPU:
            return "算力对（CPU + GPU）"
        case .cpuAndMemory:
            return "瓶颈对（CPU + 内存）"
        case .thermalAndFan:
            return "散热因果对（温度 + 风扇）"
        case .diskIO:
            return "存储吞吐对（读 R / 写 W）"
        case .batteryPower:
            return "电池能耗对（电量 + 实时功率）"
        case .cpuUsage:
            return "CPU 利用率"
        case .memoryUsage:
            return "内存占用"
        case .gpuUsage:
            return "GPU 利用率"
        case .cpuTemperature:
            return "CPU 核心均温"
        case .fanSpeed:
            return "风扇转速"
        case .sleepGuardBadge:
            return "防休眠激活徽章"
        }
    }

    public var shortTitle: String {
        switch self {
        case .networkSpeed: return "网速"
        case .cpuAndGPU: return "CPU+GPU"
        case .cpuAndMemory: return "CPU+内存"
        case .thermalAndFan: return "温度+风扇"
        case .diskIO: return "磁盘 I/O"
        case .batteryPower: return "电池功耗"
        case .cpuUsage: return "CPU"
        case .memoryUsage: return "内存"
        case .gpuUsage: return "GPU"
        case .cpuTemperature: return "温度"
        case .fanSpeed: return "风扇"
        case .sleepGuardBadge: return "防休眠"
        }
    }

    public var subtitle: String {
        switch self {
        case .networkSpeed:
            return "上行上传 ↑ / 下行下载 ↓，过滤回环与 VPN 虚拟隧道双计"
        case .cpuAndGPU:
            return "上行 CPU % / 下行 GPU %，同量纲算力一格直览"
        case .cpuAndMemory:
            return "上行 CPU % / 下行内存 % 或已用 GB，最省顶栏宽度"
        case .thermalAndFan:
            return "上行 CPU 核心均温 °C / 下行风扇转速；无风扇机型自动仅显温度"
        case .diskIO:
            return "上行读取 R / 下行写入 W，与网速统一右对齐防抖风格"
        case .batteryPower:
            return "上行电量 % / 下行实时瓦数（-14W / +65W），仅内置电池机型显示"
        case .cpuUsage:
            return "Mach 处理器真实瞬时增量利用率"
        case .memoryUsage:
            return "支持百分比 % 或已用 GB 切换，附内存压力状态提示"
        case .gpuUsage:
            return "IOAccelerator 实时图形核心利用率"
        case .cpuTemperature:
            return "AppleSMC / IOHID 核心代表平均温度"
        case .fanSpeed:
            return "AppleSMC 真实风扇转速，无风扇机型自动隐藏"
        case .sleepGuardBadge:
            return "纯事件驱动严格 0 轮询；关闭时 0 pt 占位，开启后自动浮现及定时倒计时"
        }
    }

    public var symbolName: String {
        switch self {
        case .networkSpeed: return "arrow.up.arrow.down"
        case .cpuAndGPU: return "cpu.fill"
        case .cpuAndMemory: return "gauge.with.dots.needle.67percent"
        case .thermalAndFan: return "thermometer.medium"
        case .diskIO: return "internaldrive"
        case .batteryPower: return "battery.100percent.bolt"
        case .cpuUsage: return "cpu"
        case .memoryUsage: return "memorychip"
        case .gpuUsage: return "sparkles.tv"
        case .cpuTemperature: return "thermometer.low"
        case .fanSpeed: return "fanblades"
        case .sleepGuardBadge: return "bolt.shield.fill"
        }
    }

    public var systemMetricMask: MenuBarSystemMetricMask {
        switch self {
        case .networkSpeed:
            return [.network]
        case .cpuAndGPU:
            return [.cpu, .gpu]
        case .cpuAndMemory:
            return [.cpu, .memory]
        case .thermalAndFan:
            return []
        case .diskIO:
            return [.diskIO]
        case .batteryPower:
            return [.battery]
        case .cpuUsage:
            return [.cpu]
        case .memoryUsage:
            return [.memory]
        case .gpuUsage:
            return [.gpu]
        case .cpuTemperature, .fanSpeed, .sleepGuardBadge:
            return []
        }
    }

    public var requiresThermalSampling: Bool {
        switch self {
        case .thermalAndFan, .cpuTemperature, .fanSpeed:
            return true
        default:
            return false
        }
    }

    public var samplingCostTag: String {
        switch self {
        case .networkSpeed: return "仅采网卡"
        case .cpuAndGPU: return "CPU + GPU"
        case .cpuAndMemory: return "CPU + 内存"
        case .thermalAndFan: return "温控 5s 轻采"
        case .diskIO: return "仅采磁盘"
        case .batteryPower: return "仅采电池"
        case .cpuUsage: return "仅采 CPU"
        case .memoryUsage: return "仅采内存"
        case .gpuUsage: return "仅采 GPU"
        case .cpuTemperature: return "温控 5s 轻采"
        case .fanSpeed: return "温控 5s 轻采"
        case .sleepGuardBadge: return "0 轮询"
        }
    }

    public func representedSignals(hasFans: Bool) -> Set<MenuBarMetricSignal> {
        switch self {
        case .networkSpeed: return [.network]
        case .cpuAndGPU: return [.cpu, .gpu]
        case .cpuAndMemory: return [.cpu, .memory]
        case .thermalAndFan: return hasFans ? [.temperature, .fan] : [.temperature]
        case .diskIO: return [.diskIO]
        case .batteryPower: return [.battery]
        case .cpuUsage: return [.cpu]
        case .memoryUsage: return [.memory]
        case .gpuUsage: return [.gpu]
        case .cpuTemperature: return [.temperature]
        case .fanSpeed: return [.fan]
        case .sleepGuardBadge: return [.sleepGuard]
        }
    }

    public func isAvailable(hasBattery: Bool, hasFans: Bool) -> Bool {
        switch self {
        case .batteryPower:
            return hasBattery
        case .fanSpeed:
            return hasFans
        default:
            return true
        }
    }
}

public enum MenuBarMetricsLayoutStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Project-custom dual-row compact numeric layout (18pt canvas inside 24pt HIG menu bar; zero light/thin weights).
    case minimalTwoLine
    /// Project-custom dual-row + 2pt continuous capacity micro-gauge (20pt canvas; echoes HIG Gauges continuous capacity style).
    case miniGaugeTwoLine
    /// Single-row 12pt Medium monospaced layout (18pt canvas; suited for 1–2 items preferring larger text).
    case singleLineLarge

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .minimalTwoLine:
            return "样式 A · 极简双行"
        case .miniGaugeTwoLine:
            return "样式 B · 数字 + 微条"
        case .singleLineLarge:
            return "样式 C · 单行大字"
        }
    }

    public var styleDescription: String {
        switch self {
        case .minimalTwoLine:
            return "默认 · 18pt 双行纯数字，标签次级透明度、数值 Semibold 等宽右对齐，严禁细体字重，最省顶栏宽度且零抖动。"
        case .miniGaugeTwoLine:
            return "20pt 双行 + 2pt 连续容量微条（呼应 Apple HIG Gauges），为 CPU/GPU/内存 配极细图形负载条，扫一眼即知压力。"
        case .singleLineLarge:
            return "18pt 单行 12pt Medium 等宽大字横排，视觉更舒展，适合只勾选 1–2 项偏好大字号的用户。"
        }
    }

    public var canvasHeight: CGFloat {
        switch self {
        case .minimalTwoLine, .singleLineLarge:
            return 18
        case .miniGaugeTwoLine:
            return 20
        }
    }
}

public enum MenuBarMemoryDisplayUnit: String, Codable, CaseIterable, Identifiable, Sendable {
    case percent
    case gigabytes

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .percent: return "百分比 (%)"
        case .gigabytes: return "已用容量 (GB)"
        }
    }
}

public enum MenuBarFanDisplayUnit: String, Codable, CaseIterable, Identifiable, Sendable {
    case compactK
    case rpm

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .compactK: return "紧凑千转 (1.4k)"
        case .rpm: return "完整转速 (1450)"
        }
    }
}

public enum MenuBarMetricsPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case iconOnly
    case minimalNetwork
    case computeAndThermal
    case proDeveloper

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .iconOnly: return "仅图标"
        case .minimalNetwork: return "极简网速"
        case .computeAndThermal: return "算力 + 温控"
        case .proDeveloper: return "全能开发"
        }
    }

    public var subtitle: String {
        switch self {
        case .iconOnly: return "0 轮询"
        case .minimalNetwork: return "仅采网卡"
        case .computeAndThermal: return "CPU/GPU + 温控"
        case .proDeveloper: return "网速/瓶颈/温控/磁盘/防休眠"
        }
    }

    public var symbolName: String {
        switch self {
        case .iconOnly: return "app.dashed"
        case .minimalNetwork: return "arrow.up.arrow.down"
        case .computeAndThermal: return "cpu.fill"
        case .proDeveloper: return "terminal.fill"
        }
    }

    public func items(hasBattery: Bool, hasFans: Bool) -> [MenuBarMetricItem] {
        let raw: [MenuBarMetricItem]
        switch self {
        case .iconOnly:
            raw = []
        case .minimalNetwork:
            raw = [.networkSpeed]
        case .computeAndThermal:
            raw = [.cpuAndGPU, .thermalAndFan]
        case .proDeveloper:
            raw = [.networkSpeed, .cpuAndMemory, .thermalAndFan, .diskIO, .sleepGuardBadge]
        }
        return raw.filter { $0.isAvailable(hasBattery: hasBattery, hasFans: hasFans) }
    }
}

public struct MenuBarMetricsOverlapWarning: Identifiable, Equatable, Sendable {
    public let signal: MenuBarMetricSignal
    public let items: [MenuBarMetricItem]

    public var id: String { signal.rawValue }

    public var message: String {
        let names = items.map(\.shortTitle).joined(separator: " 与 ")
        return "\(names) 都包含「\(signal.displayName)」，建议只保留一项以节省顶栏宽度。"
    }
}

public enum MenuBarMetricsCatalog {
    /// Soft warning threshold (project-custom; macOS hides menu bar extras dynamically when space is tight).
    public static let widthWarningThreshold: CGFloat = 220

    public static func availableItems(hasBattery: Bool, hasFans: Bool) -> [MenuBarMetricItem] {
        MenuBarMetricItem.defaultOrder.filter { $0.isAvailable(hasBattery: hasBattery, hasFans: hasFans) }
    }

    public static func overlapWarnings(
        for orderedEnabledItems: [MenuBarMetricItem],
        hasFans: Bool
    ) -> [MenuBarMetricsOverlapWarning] {
        var signalMap: [MenuBarMetricSignal: [MenuBarMetricItem]] = [:]
        for item in orderedEnabledItems {
            for signal in item.representedSignals(hasFans: hasFans) {
                signalMap[signal, default: []].append(item)
            }
        }
        let orderedSignals: [MenuBarMetricSignal] = [
            .cpu, .gpu, .memory, .temperature, .fan, .network, .diskIO, .battery, .sleepGuard
        ]
        return orderedSignals.compactMap { signal in
            guard let owners = signalMap[signal], owners.count > 1 else {
                return nil
            }
            return MenuBarMetricsOverlapWarning(signal: signal, items: owners)
        }
    }

    /// Removes redundant single-metric items already covered by an enabled paired group,
    /// then drops any later paired group whose primary signal overlaps an earlier enabled paired group.
    public static func deduplicatedMetrics(
        from orderedEnabledItems: [MenuBarMetricItem],
        hasFans: Bool
    ) -> [MenuBarMetricItem] {
        let pairedSignals = orderedEnabledItems
            .filter { $0.category == .pairedGroup }
            .reduce(into: Set<MenuBarMetricSignal>()) { acc, item in
                acc.formUnion(item.representedSignals(hasFans: hasFans))
            }

        var kept: [MenuBarMetricItem] = []
        var claimedSignals = Set<MenuBarMetricSignal>()

        for item in orderedEnabledItems {
            let signals = item.representedSignals(hasFans: hasFans)
            if item.category == .singleMetric && !signals.isDisjoint(with: pairedSignals) {
                continue
            }
            if !signals.isDisjoint(with: claimedSignals) {
                continue
            }
            kept.append(item)
            claimedSignals.formUnion(signals)
        }
        return kept
    }
}

public enum MenuBarMetricValueFormatter {
    public static func formatPercent(_ ratio: Double?) -> String {
        guard let ratio, ratio.isFinite else { return "—" }
        let clamped = min(max(ratio, 0.0), 1.0)
        return "\(Int((clamped * 100.0).rounded()))%"
    }

    public static func formatMemoryGigabytes(usedBytes: UInt64, totalBytes: UInt64) -> String {
        guard totalBytes > 0 else { return "—" }
        let gib = Double(usedBytes) / 1_073_741_824.0
        guard gib.isFinite, gib >= 0 else { return "—" }
        if gib >= 99.95 {
            return String(format: "%.0fG", gib)
        }
        return String(format: "%.1fG", gib)
    }

    public static func formatTemperatureCelsius(_ celsius: Double?) -> String {
        guard let celsius, celsius.isFinite, celsius > 0 else { return "—" }
        let clamped = min(max(celsius, 0.0), 199.0)
        return "\(Int(clamped.rounded()))°C"
    }

    public static func formatFanSpeed(_ rpm: Int?, unit: MenuBarFanDisplayUnit) -> String {
        guard let rpm, rpm > 0 else { return "—" }
        switch unit {
        case .compactK:
            if rpm >= 1000 {
                let kValue = Double(rpm) / 1000.0
                return String(format: "%.1fk", kValue)
            }
            return "\(rpm)"
        case .rpm:
            return "\(rpm)"
        }
    }

    public static func formatBatteryPercent(_ percent: Double?) -> String {
        guard let percent, percent.isFinite else { return "—" }
        let clamped = min(max(percent, 0.0), 100.0)
        return "\(Int(clamped.rounded()))%"
    }

    public static func formatBatteryPowerWatts(
        _ watts: Double?,
        isPluggedIn: Bool,
        isCharging: Bool
    ) -> String {
        if let watts, watts.isFinite {
            if abs(watts) < 0.5 {
                return isPluggedIn ? "AC" : "0W"
            }
            let rounded = Int(abs(watts).rounded())
            return watts >= 0 ? "+\(rounded)W" : "-\(rounded)W"
        }
        if isPluggedIn {
            return isCharging ? "CHG" : "AC"
        }
        return "—"
    }

    /// Formats remaining timed sleep-guard duration for the compact menu bar badge.
    /// Returns `nil` once `now >= expiresAt` so the badge never gets stuck at `0m`.
    public static func formatSleepCountdown(expiresAt: Date?, now: Date = Date()) -> String? {
        guard let expiresAt else { return nil }
        let remaining = expiresAt.timeIntervalSince(now)
        guard remaining.isFinite, remaining > 0 else {
            return nil
        }
        if remaining < 60 {
            return "<1m"
        }
        let totalMinutes = Int(ceil(remaining / 60.0))
        if totalMinutes < 60 {
            return "\(totalMinutes)m"
        }
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if minutes == 0 {
            return "\(hours)h"
        }
        return "\(hours)h\(minutes)m"
    }
}

public struct MenuBarMetricsRenderSnapshot: Sendable, Equatable {
    public let iconStyle: MenuBarIconStyle
    public let layoutStyle: MenuBarMetricsLayoutStyle
    public let orderedEnabledItems: [MenuBarMetricItem]
    public let hideBrandIconWhenMetricsVisible: Bool
    public let useSemanticAlertColors: Bool
    public let memoryUnit: MenuBarMemoryDisplayUnit
    public let fanUnit: MenuBarFanDisplayUnit
    public let hasBattery: Bool
    public let hasFans: Bool

    public let networkUploadBytesPerSec: Double?
    public let networkDownloadBytesPerSec: Double?
    public let diskReadBytesPerSec: Double?
    public let diskWriteBytesPerSec: Double?
    public let cpuUsageRatio: Double?
    public let gpuUsageRatio: Double?
    public let memoryUsedBytes: UInt64
    public let memoryTotalBytes: UInt64
    public let memoryPressure: SystemMemoryPressureLevel
    public let cpuTemperatureCelsius: Double?
    public let fanCurrentRPM: Int?
    public let batteryChargePercent: Double?
    public let batteryPowerWatts: Double?
    public let batteryIsPluggedIn: Bool
    public let batteryIsCharging: Bool
    public let sleepGuardActive: Bool
    public let sleepGuardPreventsDisplay: Bool
    public let sleepGuardCountdownText: String?

    public init(
        iconStyle: MenuBarIconStyle = .monochromeTemplate,
        layoutStyle: MenuBarMetricsLayoutStyle = .minimalTwoLine,
        orderedEnabledItems: [MenuBarMetricItem] = [],
        hideBrandIconWhenMetricsVisible: Bool = false,
        useSemanticAlertColors: Bool = false,
        memoryUnit: MenuBarMemoryDisplayUnit = .percent,
        fanUnit: MenuBarFanDisplayUnit = .compactK,
        hasBattery: Bool = false,
        hasFans: Bool = true,
        networkUploadBytesPerSec: Double? = nil,
        networkDownloadBytesPerSec: Double? = nil,
        diskReadBytesPerSec: Double? = nil,
        diskWriteBytesPerSec: Double? = nil,
        cpuUsageRatio: Double? = nil,
        gpuUsageRatio: Double? = nil,
        memoryUsedBytes: UInt64 = 0,
        memoryTotalBytes: UInt64 = 0,
        memoryPressure: SystemMemoryPressureLevel = .normal,
        cpuTemperatureCelsius: Double? = nil,
        fanCurrentRPM: Int? = nil,
        batteryChargePercent: Double? = nil,
        batteryPowerWatts: Double? = nil,
        batteryIsPluggedIn: Bool = false,
        batteryIsCharging: Bool = false,
        sleepGuardActive: Bool = false,
        sleepGuardPreventsDisplay: Bool = false,
        sleepGuardCountdownText: String? = nil
    ) {
        self.iconStyle = iconStyle
        self.layoutStyle = layoutStyle
        self.orderedEnabledItems = orderedEnabledItems
        self.hideBrandIconWhenMetricsVisible = hideBrandIconWhenMetricsVisible
        self.useSemanticAlertColors = useSemanticAlertColors
        self.memoryUnit = memoryUnit
        self.fanUnit = fanUnit
        self.hasBattery = hasBattery
        self.hasFans = hasFans
        self.networkUploadBytesPerSec = networkUploadBytesPerSec
        self.networkDownloadBytesPerSec = networkDownloadBytesPerSec
        self.diskReadBytesPerSec = diskReadBytesPerSec
        self.diskWriteBytesPerSec = diskWriteBytesPerSec
        self.cpuUsageRatio = cpuUsageRatio
        self.gpuUsageRatio = gpuUsageRatio
        self.memoryUsedBytes = memoryUsedBytes
        self.memoryTotalBytes = memoryTotalBytes
        self.memoryPressure = memoryPressure
        self.cpuTemperatureCelsius = cpuTemperatureCelsius
        self.fanCurrentRPM = fanCurrentRPM
        self.batteryChargePercent = batteryChargePercent
        self.batteryPowerWatts = batteryPowerWatts
        self.batteryIsPluggedIn = batteryIsPluggedIn
        self.batteryIsCharging = batteryIsCharging
        self.sleepGuardActive = sleepGuardActive
        self.sleepGuardPreventsDisplay = sleepGuardPreventsDisplay
        self.sleepGuardCountdownText = sleepGuardCountdownText
    }

    public var memoryUsageRatio: Double? {
        guard memoryTotalBytes > 0 else { return nil }
        return min(max(Double(memoryUsedBytes) / Double(memoryTotalBytes), 0.0), 1.0)
    }

    public var batteryChargeRatio: Double? {
        guard let batteryChargePercent, batteryChargePercent.isFinite else { return nil }
        return min(max(batteryChargePercent / 100.0, 0.0), 1.0)
    }
}
