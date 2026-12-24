import Foundation

/// Stable internal primary keys and display-name helpers for built-in thermal presets.
public enum ThermalPresetID: Sendable {
    /// Active cooling preset (`"积极散热"`).
    public static let activeCooling = "preset.active_cooling"
    /// High-load development preset (`"高负载开发"`).
    public static let maxPerformance = "preset.max_performance"
    /// Deprecated legacy silent-balanced preset kept only for compatibility with historical configs and scenes.
    /// The execution layer (`FormaThermal`) maps this preset back to `.systemAuto`.
    public static let legacySilentBalanced = "preset.silent_balanced"

    private static let activeCoolingDisplayName = "积极散热"
    private static let maxPerformanceDisplayName = "高负载开发"
    private static let legacySilentBalancedDisplayName = "静音均衡"

    /// Normalizes legacy Chinese preset names (after trimming whitespace and newlines) to their canonical English IDs.
    /// Unrecognized custom keys are returned trimmed as-is.
    public static func canonicalID(for rawKey: String) -> String {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        switch trimmed {
        case activeCooling, activeCoolingDisplayName:
            return activeCooling
        case maxPerformance, maxPerformanceDisplayName:
            return maxPerformance
        case legacySilentBalanced, legacySilentBalancedDisplayName:
            return legacySilentBalanced
        default:
            return trimmed
        }
    }

    /// Resolves a preset ID or legacy Chinese preset name (after trimming whitespace and newlines) to its Chinese display name.
    /// Unrecognized custom keys are returned trimmed as-is.
    public static func displayName(for rawKey: String) -> String {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        switch trimmed {
        case activeCooling, activeCoolingDisplayName:
            return activeCoolingDisplayName
        case maxPerformance, maxPerformanceDisplayName:
            return maxPerformanceDisplayName
        case legacySilentBalanced, legacySilentBalancedDisplayName:
            return legacySilentBalancedDisplayName
        default:
            return trimmed
        }
    }

    /// Returns `true` when `rawKey` (after trimming whitespace and newlines) identifies the deprecated silent-balanced preset.
    public static func isLegacySilentPreset(_ rawKey: String) -> Bool {
        canonicalID(for: rawKey) == legacySilentBalanced
    }
}

public enum ThermalControlMode: Codable, Sendable, Equatable, Hashable {
    case systemAuto
    case preset(String)
    case customCurve(String)
    case fixedRPM(Int)

    public var displayName: String {
        switch self {
        case .systemAuto:
            return "系统自动温控"
        case let .preset(name):
            return "预设：\(ThermalPresetID.displayName(for: name))"
        case let .customCurve(name):
            return "自定义曲线：\(name)"
        case let .fixedRPM(rpm):
            return "固定转速：\(rpm) RPM"
        }
    }
}

/// Selects how multi-sensor thermal groups (such as M4 CPU P/E cores) are aggregated into the curve driving temperature.
/// Safety emergency redlines always monitor true instantaneous peak temperature independently.
public enum ThermalTemperatureAggregation: String, Codable, Sendable, Equatable, Hashable, CaseIterable, Identifiable {
    case average
    case peak

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .average:
            return "核心平均（推荐）"
        case .peak:
            return "最高热点"
        }
    }

    public var shortLabel: String {
        switch self {
        case .average:
            return "平均温度"
        case .peak:
            return "最高热点"
        }
    }

    public var detailText: String {
        switch self {
        case .average:
            return "取全部核心的平均温度，屏蔽单核瞬间波动，日常转速更平稳安静。"
        case .peak:
            return "追踪最热核心温度，对单核突发负载响应更快（仍带防抖保护）。"
        }
    }
}

/// Controls temperature EMA filtering, asymmetric RPM slew-rate limiting, and write deadband
/// to eliminate abrupt fan speed hunting while keeping emergency over-temperature protection instant.
public enum ThermalSmoothingProfile: String, Codable, Sendable, Equatable, Hashable, CaseIterable, Identifiable {
    case gentle
    case balanced
    case responsive

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .gentle:
            return "柔和静音"
        case .balanced:
            return "均衡线性"
        case .responsive:
            return "灵敏响应"
        }
    }

    public var shortSummary: String {
        switch self {
        case .gentle:
            return "温和缓慢响应 · 减少频繁变速，日常最安静"
        case .balanced:
            return "均衡线性响应 · 兼顾压温与安静（推荐）"
        case .responsive:
            return "灵敏积极响应 · 温度升高迅速跟进，适合编译与高负载"
        }
    }

    public var emaTimeConstantSeconds: TimeInterval {
        switch self {
        case .gentle:
            return 12.0
        case .balanced:
            return 6.5
        case .responsive:
            return 3.5
        }
    }

    public var rampUpRPMPerSecond: Double {
        switch self {
        case .gentle:
            return 75.0
        case .balanced:
            return 135.0
        case .responsive:
            return 220.0
        }
    }

    public var rampDownRPMPerSecond: Double {
        switch self {
        case .gentle:
            return 45.0
        case .balanced:
            return 80.0
        case .responsive:
            return 125.0
        }
    }

    /// Fixed maximum RPM increase per active write tick (never overdrafted by idle elapsed time).
    public var maxStepUpRPM: Int {
        switch self {
        case .gentle:
            return 90
        case .balanced:
            return 160
        case .responsive:
            return 260
        }
    }

    /// Fixed maximum RPM decrease per active write tick (~60% of `maxStepUpRPM` for quieter acoustic decay).
    public var maxStepDownRPM: Int {
        switch self {
        case .gentle:
            return 55
        case .balanced:
            return 95
        case .responsive:
            return 150
        }
    }

    public var deadbandRPM: Int {
        switch self {
        case .gentle:
            return 35
        case .balanced:
            return 30
        case .responsive:
            return 25
        }
    }

    public var stepQuantizationRPM: Int {
        20
    }

    public var minWriteIntervalSeconds: TimeInterval {
        switch self {
        case .gentle:
            return 1.15
        case .balanced:
            return 1.05
        case .responsive:
            return 0.95
        }
    }
}

public enum ThermalSensorCategory: String, Codable, Sendable, Equatable, Hashable, CaseIterable, Identifiable {
    case cpu
    case gpu
    case soc
    case storage
    case boardAndPower

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .cpu:
            return "CPU 处理器"
        case .gpu:
            return "GPU 图形核心"
        case .soc:
            return "SoC 与内存封装"
        case .storage:
            return "SSD 闪存存储"
        case .boardAndPower:
            return "主机板与供电"
        }
    }

    public var shortLabel: String {
        switch self {
        case .cpu:
            return "CPU"
        case .gpu:
            return "GPU"
        case .soc:
            return "SoC"
        case .storage:
            return "SSD"
        case .boardAndPower:
            return "主板"
        }
    }

    public var symbolName: String {
        switch self {
        case .cpu:
            return "cpu"
        case .gpu:
            return "sparkles.tv"
        case .soc:
            return "memorychip"
        case .storage:
            return "internaldrive"
        case .boardAndPower:
            return "bolt.horizontal.circle"
        }
    }
}

public enum ThermalSensorSource: String, Codable, Sendable, Equatable, Hashable {
    case smc
    case iohid

    public var badgeText: String {
        switch self {
        case .smc:
            return "SMC"
        case .iohid:
            return "IOHID"
        }
    }
}

public enum SystemThermalPressure: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case nominal
    case fair
    case serious
    case critical

    public init(processThermalState: ProcessInfo.ThermalState) {
        switch processThermalState {
        case .nominal:
            self = .nominal
        case .fair:
            self = .fair
        case .serious:
            self = .serious
        case .critical:
            self = .critical
        @unknown default:
            self = .serious
        }
    }

    public var displayName: String {
        switch self {
        case .nominal:
            return "正常"
        case .fair:
            return "微温"
        case .serious:
            return "偏高（主动降温）"
        case .critical:
            return "过热（降频保护）"
        }
    }

    public var detailText: String {
        switch self {
        case .nominal:
            return "机身散热负荷正常，性能无限制"
        case .fair:
            return "机身温度轻度上升，风扇开始温和介入"
        case .serious:
            return "机身散热负荷偏高，系统正全力排热"
        case .critical:
            return "温度接近安全上限，系统已启动降频保护"
        }
    }

    public var isElevated: Bool {
        self != .nominal
    }
}

public struct ThermalSensorReading: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let label: String
    public let celsius: Double
    public let category: ThermalSensorCategory
    public let source: ThermalSensorSource
    public let rawKey: String?
    public let isPrimaryRepresentative: Bool

    public init(
        id: String,
        label: String,
        celsius: Double,
        category: ThermalSensorCategory = .soc,
        source: ThermalSensorSource = .smc,
        rawKey: String? = nil,
        isPrimaryRepresentative: Bool = true
    ) {
        self.id = id
        self.label = label
        self.celsius = celsius
        self.category = category
        self.source = source
        self.rawKey = rawKey
        self.isPrimaryRepresentative = isPrimaryRepresentative
    }
}

public struct FanReading: Identifiable, Codable, Sendable, Equatable {
    public let index: Int
    public let currentRPM: Int
    public let minimumSafeRPM: Int
    public let maximumSafeRPM: Int
    public let targetRPM: Int?
    public let rawModeCode: UInt8?

    public var id: Int { index }

    public init(
        index: Int,
        currentRPM: Int,
        minimumSafeRPM: Int,
        maximumSafeRPM: Int,
        targetRPM: Int? = nil,
        rawModeCode: UInt8? = nil
    ) {
        self.index = index
        self.currentRPM = currentRPM
        self.minimumSafeRPM = minimumSafeRPM
        self.maximumSafeRPM = maximumSafeRPM
        self.targetRPM = targetRPM
        self.rawModeCode = rawModeCode
    }

    public var utilizationRatio: Double {
        let span = maximumSafeRPM - minimumSafeRPM
        guard span > 0 else { return 0.0 }
        let normalized = Double(currentRPM - minimumSafeRPM) / Double(span)
        return min(max(normalized, 0.0), 1.0)
    }
}

public struct ThermalSnapshot: Codable, Sendable, Equatable {
    public static let empty = ThermalSnapshot(
        sensors: [],
        fans: [],
        mode: .systemAuto,
        helperStatus: .notInstalled,
        timestamp: Date(timeIntervalSince1970: 0)
    )

    public let sensors: [ThermalSensorReading]
    public let fans: [FanReading]
    public let mode: ThermalControlMode
    public let helperStatus: HelperStatus
    public let thermalPressure: SystemThermalPressure
    public let smcConnected: Bool
    public let iohidSensorCount: Int
    public let smoothedDrivingCelsius: Double?
    public let smoothingProfile: ThermalSmoothingProfile
    public let temperatureAggregation: ThermalTemperatureAggregation
    public let lastAutoFallbackNotice: String?
    public let timestamp: Date

    public init(
        sensors: [ThermalSensorReading],
        fans: [FanReading],
        mode: ThermalControlMode,
        helperStatus: HelperStatus,
        thermalPressure: SystemThermalPressure = .nominal,
        smcConnected: Bool = false,
        iohidSensorCount: Int = 0,
        smoothedDrivingCelsius: Double? = nil,
        smoothingProfile: ThermalSmoothingProfile = .balanced,
        temperatureAggregation: ThermalTemperatureAggregation = .average,
        lastAutoFallbackNotice: String? = nil,
        timestamp: Date = Date()
    ) {
        self.sensors = sensors
        self.fans = fans
        self.mode = mode
        self.helperStatus = helperStatus
        self.thermalPressure = thermalPressure
        self.smcConnected = smcConnected
        self.iohidSensorCount = iohidSensorCount
        self.smoothedDrivingCelsius = smoothedDrivingCelsius
        self.smoothingProfile = smoothingProfile
        self.temperatureAggregation = temperatureAggregation
        self.lastAutoFallbackNotice = lastAutoFallbackNotice
        self.timestamp = timestamp
    }

    public func sensors(in category: ThermalSensorCategory) -> [ThermalSensorReading] {
        sensors.filter { $0.category == category }
    }

    public func primarySensors(in category: ThermalSensorCategory) -> [ThermalSensorReading] {
        let allInGroup = sensors(in: category)
        let primaries = allInGroup.filter(\.isPrimaryRepresentative)
        return primaries.isEmpty ? allInGroup : primaries
    }

    public func peakCelsius(in category: ThermalSensorCategory) -> Double? {
        sensors(in: category).map(\.celsius).max()
    }

    public func minimumCelsius(in category: ThermalSensorCategory) -> Double? {
        sensors(in: category).map(\.celsius).min()
    }

    public func averageCelsius(in category: ThermalSensorCategory) -> Double? {
        let group = sensors(in: category)
        guard !group.isEmpty else { return nil }
        let sum = group.reduce(0.0) { $0 + $1.celsius }
        return sum / Double(group.count)
    }

    /// Computes stable core average for a category using primary sensors while excluding single-point aggregate peak keys (e.g. `TCMz`).
    public func coreAverageCelsius(in category: ThermalSensorCategory) -> Double? {
        let primaries = primarySensors(in: category)
        guard !primaries.isEmpty else { return nil }
        let coreReadings = primaries.filter { $0.rawKey != "TCMz" }
        let pool = coreReadings.isEmpty ? primaries : coreReadings
        let sum = pool.reduce(0.0) { $0 + $1.celsius }
        return sum / Double(pool.count)
    }

    public var overallPeakSensor: ThermalSensorReading? {
        sensors.max { $0.celsius < $1.celsius }
    }
}

public protocol ThermalControlling: Sendable {
    func readSnapshot() async throws -> ThermalSnapshot
    func setMode(_ mode: ThermalControlMode) async throws
    func restoreSystemAutoControl() async throws

    func currentSnapshot() async -> ThermalSnapshot
    func stateUpdates() async -> AsyncStream<ThermalSnapshot>
    func helperStatus() async -> HelperStatus
    func registerPrivilegedHelper() async throws -> HelperStatus
    func setSmoothingProfile(_ profile: ThermalSmoothingProfile) async
    func setTemperatureAggregation(_ aggregation: ThermalTemperatureAggregation) async
}

public extension ThermalControlling {
    func currentSnapshot() async -> ThermalSnapshot {
        (try? await readSnapshot()) ?? .empty
    }

    func stateUpdates() async -> AsyncStream<ThermalSnapshot> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }

    func helperStatus() async -> HelperStatus {
        await currentSnapshot().helperStatus
    }

    func registerPrivilegedHelper() async throws -> HelperStatus {
        throw FormaError.capabilityUnsupported("当前温控控制器未接入特权 XPC 助手注册能力")
    }

    func setSmoothingProfile(_ profile: ThermalSmoothingProfile) async {}

    func setTemperatureAggregation(_ aggregation: ThermalTemperatureAggregation) async {}
}
