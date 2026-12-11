import Foundation

public enum SleepAssertionMode: String, Codable, Sendable, Equatable, Hashable, CaseIterable, Identifiable {
    case inactive
    case preventIdleSleep
    case preventDisplaySleep

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .inactive:
            return "关闭防休眠"
        case .preventIdleSleep:
            return "防止系统休眠（允许息屏）"
        case .preventDisplaySleep:
            return "防止息屏与系统休眠"
        }
    }

    public var shortLabel: String {
        switch self {
        case .inactive:
            return "已关闭"
        case .preventIdleSleep:
            return "保后台不休眠"
        case .preventDisplaySleep:
            return "常亮不息屏"
        }
    }

    public var subtitle: String {
        switch self {
        case .inactive:
            return "遵循 macOS 原生节能与自动休眠策略"
        case .preventIdleSleep:
            return "允许显示器正常息屏，保持 CPU 与网络后台任务持续运行"
        case .preventDisplaySleep:
            return "同时阻止显示器息屏与系统进入空闲休眠"
        }
    }

    public var symbolName: String {
        switch self {
        case .inactive:
            return "moon.zzz"
        case .preventIdleSleep:
            return "bolt.shield.fill"
        case .preventDisplaySleep:
            return "sun.max.fill"
        }
    }

    public var isPreventingSleep: Bool {
        self != .inactive
    }

    public var priorityRank: Int {
        switch self {
        case .inactive:
            return 0
        case .preventIdleSleep:
            return 1
        case .preventDisplaySleep:
            return 2
        }
    }

    public func stronger(with other: SleepAssertionMode) -> SleepAssertionMode {
        priorityRank >= other.priorityRank ? self : other
    }
}

public enum SleepAssertionDurationPreset: String, Codable, Sendable, Equatable, Hashable, CaseIterable, Identifiable {
    case indefinite
    case minutes15
    case minutes30
    case hour1
    case hours2

    public var id: String { rawValue }

    public var seconds: TimeInterval? {
        switch self {
        case .indefinite:
            return nil
        case .minutes15:
            return 15 * 60
        case .minutes30:
            return 30 * 60
        case .hour1:
            return 60 * 60
        case .hours2:
            return 2 * 60 * 60
        }
    }

    public var displayName: String {
        switch self {
        case .indefinite:
            return "永久保持"
        case .minutes15:
            return "15 分钟"
        case .minutes30:
            return "30 分钟"
        case .hour1:
            return "1 小时"
        case .hours2:
            return "2 小时"
        }
    }

    public var shortLabel: String {
        switch self {
        case .indefinite:
            return "永久"
        case .minutes15:
            return "15m"
        case .minutes30:
            return "30m"
        case .hour1:
            return "1h"
        case .hours2:
            return "2h"
        }
    }
}

public struct AppSleepRule: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let bundleID: String
    public var appName: String
    public var assertionMode: SleepAssertionMode
    public var isEnabled: Bool

    public var id: String { bundleID }

    public init(
        bundleID: String,
        appName: String,
        assertionMode: SleepAssertionMode = .preventIdleSleep,
        isEnabled: Bool = true
    ) {
        self.bundleID = bundleID
        self.appName = appName
        self.assertionMode = assertionMode == .inactive ? .preventIdleSleep : assertionMode
        self.isEnabled = isEnabled
    }
}

public struct SleepAssertionState: Sendable, Equatable {
    public static let inactive = SleepAssertionState()

    public let effectiveMode: SleepAssertionMode
    public let manualMode: SleepAssertionMode
    public let durationPreset: SleepAssertionDurationPreset
    public let expiresAt: Date?
    public let activeRuleMatchedApps: [String]
    public let activeRuleMatchedBundleIDs: Set<String>
    public let appRules: [AppSleepRule]
    public let hasActiveAssertionHandle: Bool

    public init(
        effectiveMode: SleepAssertionMode = .inactive,
        manualMode: SleepAssertionMode = .inactive,
        durationPreset: SleepAssertionDurationPreset = .indefinite,
        expiresAt: Date? = nil,
        activeRuleMatchedApps: [String] = [],
        activeRuleMatchedBundleIDs: Set<String> = [],
        appRules: [AppSleepRule] = [],
        hasActiveAssertionHandle: Bool = false
    ) {
        self.effectiveMode = effectiveMode
        self.manualMode = manualMode
        self.durationPreset = durationPreset
        self.expiresAt = expiresAt
        self.activeRuleMatchedApps = activeRuleMatchedApps
        self.activeRuleMatchedBundleIDs = activeRuleMatchedBundleIDs
        self.appRules = appRules
        self.hasActiveAssertionHandle = hasActiveAssertionHandle
    }

    public func remainingSeconds(from now: Date = Date()) -> TimeInterval? {
        guard manualMode.isPreventingSleep, let expiresAt else {
            return nil
        }
        return max(0, expiresAt.timeIntervalSince(now))
    }

    public func formattedCountdown(from now: Date = Date()) -> String? {
        guard let remaining = remainingSeconds(from: now) else {
            return nil
        }
        let totalSeconds = Int(remaining.rounded(.up))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }
}

public enum SystemMemoryPressureLevel: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case normal
    case warning
    case critical
    case unknown

    public init(rawKernelLevel: Int) {
        switch rawKernelLevel {
        case 1:
            self = .normal
        case 2:
            self = .warning
        case 4:
            self = .critical
        default:
            self = .unknown
        }
    }

    public var displayName: String {
        switch self {
        case .normal:
            return "正常"
        case .warning:
            return "偏高"
        case .critical:
            return "吃紧"
        case .unknown:
            return "未知"
        }
    }

    public var isElevated: Bool {
        switch self {
        case .warning, .critical:
            return true
        case .normal, .unknown:
            return false
        }
    }
}

public struct BatterySnapshot: Sendable, Equatable, Codable {
    public let chargePercent: Double
    public let isCharging: Bool
    public let cycleCount: Int?
    public let healthPercent: Double?
    public let isPluggedIn: Bool
    public let timeRemainingMinutes: Int?
    public let powerSourceText: String?
    public let powerWatts: Double?

    public init(
        chargePercent: Double,
        isCharging: Bool,
        cycleCount: Int? = nil,
        healthPercent: Double? = nil,
        isPluggedIn: Bool = false,
        timeRemainingMinutes: Int? = nil,
        powerSourceText: String? = nil,
        powerWatts: Double? = nil
    ) {
        self.chargePercent = chargePercent
        self.isCharging = isCharging
        self.cycleCount = cycleCount
        self.healthPercent = healthPercent
        self.isPluggedIn = isPluggedIn
        self.timeRemainingMinutes = timeRemainingMinutes
        self.powerSourceText = powerSourceText
        self.powerWatts = powerWatts
    }
}

public struct MenuBarSystemMetricMask: OptionSet, Codable, Sendable, Equatable, Hashable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public static let network = MenuBarSystemMetricMask(rawValue: 1 << 0)
    public static let cpu = MenuBarSystemMetricMask(rawValue: 1 << 1)
    public static let memory = MenuBarSystemMetricMask(rawValue: 1 << 2)
    public static let gpu = MenuBarSystemMetricMask(rawValue: 1 << 3)
    public static let diskIO = MenuBarSystemMetricMask(rawValue: 1 << 4)
    public static let battery = MenuBarSystemMetricMask(rawValue: 1 << 5)

    public static let allMetrics: MenuBarSystemMetricMask = [
        .network,
        .cpu,
        .memory,
        .gpu,
        .diskIO,
        .battery
    ]
}

public enum SystemDataFormatter {
    public static func formatBytes(_ bytes: UInt64) -> String {
        let gib = 1_073_741_824.0
        let mib = 1_048_576.0
        let kib = 1_024.0
        let value = Double(bytes)

        if value >= gib * 100.0 {
            return String(format: "%.0f GB", value / gib)
        }
        if value >= gib {
            return String(format: "%.1f GB", value / gib)
        }
        if value >= mib {
            return String(format: "%.0f MB", value / mib)
        }
        if value >= kib {
            return String(format: "%.0f KB", value / kib)
        }
        return "\(bytes) B"
    }

    public static func formatTransferRate(_ bytesPerSec: Double?) -> String {
        guard let bytesPerSec, bytesPerSec.isFinite, bytesPerSec >= 0 else {
            return "建立基线…"
        }
        let gib = 1_073_741_824.0
        let mib = 1_048_576.0
        let kib = 1_024.0

        if bytesPerSec >= gib {
            return String(format: "%.2f GB/s", bytesPerSec / gib)
        }
        if bytesPerSec >= mib * 10.0 {
            return String(format: "%.1f MB/s", bytesPerSec / mib)
        }
        if bytesPerSec >= mib {
            return String(format: "%.2f MB/s", bytesPerSec / mib)
        }
        if bytesPerSec >= kib {
            return String(format: "%.0f KB/s", bytesPerSec / kib)
        }
        if bytesPerSec < 1.0 {
            return "0 KB/s"
        }
        return String(format: "%.0f B/s", bytesPerSec)
    }

    public static func formatPercentage(_ ratio: Double?) -> String {
        guard let ratio, ratio.isFinite else {
            return "—"
        }
        let clamped = min(max(ratio, 0.0), 1.0)
        return "\(Int((clamped * 100.0).rounded()))%"
    }
}

public struct SystemMetricsSnapshot: Sendable, Equatable {
    public static let empty = SystemMetricsSnapshot(
        performanceCoreUsage: nil,
        efficiencyCoreUsage: nil,
        memoryUsedBytes: 0,
        memoryTotalBytes: 0,
        battery: nil,
        timestamp: Date(timeIntervalSince1970: 0)
    )

    public let performanceCoreUsage: Double?
    public let efficiencyCoreUsage: Double?
    public let totalCPUUsage: Double?
    public let gpuUsage: Double?
    public let memoryUsedBytes: UInt64
    public let memoryTotalBytes: UInt64
    public let memoryCompressedBytes: UInt64
    public let swapUsedBytes: UInt64
    public let swapTotalBytes: UInt64
    public let memoryPressure: SystemMemoryPressureLevel
    public let networkDownloadBytesPerSec: Double?
    public let networkUploadBytesPerSec: Double?
    public let diskReadBytesPerSec: Double?
    public let diskWriteBytesPerSec: Double?
    public let rootVolumeAvailableBytes: UInt64?
    public let rootVolumeTotalBytes: UInt64?
    public let battery: BatterySnapshot?
    public let timestamp: Date

    public init(
        performanceCoreUsage: Double?,
        efficiencyCoreUsage: Double?,
        memoryUsedBytes: UInt64,
        memoryTotalBytes: UInt64,
        battery: BatterySnapshot? = nil,
        timestamp: Date = Date(),
        totalCPUUsage: Double? = nil,
        gpuUsage: Double? = nil,
        memoryCompressedBytes: UInt64 = 0,
        swapUsedBytes: UInt64 = 0,
        swapTotalBytes: UInt64 = 0,
        memoryPressure: SystemMemoryPressureLevel = .normal,
        networkDownloadBytesPerSec: Double? = nil,
        networkUploadBytesPerSec: Double? = nil,
        diskReadBytesPerSec: Double? = nil,
        diskWriteBytesPerSec: Double? = nil,
        rootVolumeAvailableBytes: UInt64? = nil,
        rootVolumeTotalBytes: UInt64? = nil
    ) {
        self.performanceCoreUsage = performanceCoreUsage
        self.efficiencyCoreUsage = efficiencyCoreUsage
        self.totalCPUUsage = totalCPUUsage
        self.gpuUsage = gpuUsage
        self.memoryUsedBytes = memoryUsedBytes
        self.memoryTotalBytes = memoryTotalBytes
        self.memoryCompressedBytes = memoryCompressedBytes
        self.swapUsedBytes = swapUsedBytes
        self.swapTotalBytes = swapTotalBytes
        self.memoryPressure = memoryPressure
        self.networkDownloadBytesPerSec = networkDownloadBytesPerSec
        self.networkUploadBytesPerSec = networkUploadBytesPerSec
        self.diskReadBytesPerSec = diskReadBytesPerSec
        self.diskWriteBytesPerSec = diskWriteBytesPerSec
        self.rootVolumeAvailableBytes = rootVolumeAvailableBytes
        self.rootVolumeTotalBytes = rootVolumeTotalBytes
        self.battery = battery
        self.timestamp = timestamp
    }

    public var memoryUsageRatio: Double {
        guard memoryTotalBytes > 0 else { return 0.0 }
        return min(max(Double(memoryUsedBytes) / Double(memoryTotalBytes), 0.0), 1.0)
    }

    public var rootVolumeUsedRatio: Double? {
        guard let total = rootVolumeTotalBytes,
              let avail = rootVolumeAvailableBytes,
              total > 0,
              total >= avail
        else {
            return nil
        }
        return min(max(Double(total - avail) / Double(total), 0.0), 1.0)
    }
}

public struct ExternalVolumeInfo: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let mountPath: String
    public let isEjectable: Bool
    public let totalBytes: UInt64?
    public let availableBytes: UInt64?
    public let fileSystemName: String?
    public let isRemovable: Bool

    public init(
        id: String,
        name: String,
        mountPath: String,
        isEjectable: Bool,
        totalBytes: UInt64? = nil,
        availableBytes: UInt64? = nil,
        fileSystemName: String? = nil,
        isRemovable: Bool = true
    ) {
        self.id = id
        self.name = name
        self.mountPath = mountPath
        self.isEjectable = isEjectable
        self.totalBytes = totalBytes
        self.availableBytes = availableBytes
        self.fileSystemName = fileSystemName
        self.isRemovable = isRemovable
    }

    public var capacitySummaryText: String? {
        if let availableBytes, let totalBytes, totalBytes > 0 {
            return "可用 \(SystemDataFormatter.formatBytes(availableBytes)) / 共 \(SystemDataFormatter.formatBytes(totalBytes))"
        }
        if let availableBytes {
            return "可用 \(SystemDataFormatter.formatBytes(availableBytes))"
        }
        return nil
    }
}

public struct BluetoothPeripheralBatteryInfo: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let symbolName: String
    public let batteryPercent: Int?
    public let statusNote: String

    public init(
        id: String,
        name: String,
        symbolName: String = "dot.radiowaves.left.and.right",
        batteryPercent: Int?,
        statusNote: String
    ) {
        self.id = id
        self.name = name
        self.symbolName = symbolName
        self.batteryPercent = batteryPercent.map { min(max($0, 0), 100) }
        self.statusNote = statusNote
    }
}

public struct ListeningPortEntry: Identifiable, Sendable, Equatable {
    public let id: String
    public let port: UInt16
    public let protocolName: String
    public let bindAddress: String
    public let pid: Int32
    public let processName: String
    public let userID: UInt32
    public let isProtectedSystemProcess: Bool
    public let protectionReason: String?

    public init(
        id: String? = nil,
        port: UInt16,
        protocolName: String = "TCP",
        bindAddress: String,
        pid: Int32,
        processName: String,
        userID: UInt32,
        isProtectedSystemProcess: Bool,
        protectionReason: String? = nil
    ) {
        self.id = id ?? "\(pid):\(port):\(protocolName):\(bindAddress)"
        self.port = port
        self.protocolName = protocolName
        self.bindAddress = bindAddress
        self.pid = pid
        self.processName = processName
        self.userID = userID
        self.isProtectedSystemProcess = isProtectedSystemProcess
        self.protectionReason = protectionReason
    }
}

public struct SystemStateSnapshot: Sendable, Equatable {
    public static let empty = SystemStateSnapshot()

    public let metrics: SystemMetricsSnapshot
    public let sleepAssertion: SleepAssertionState
    public let externalVolumes: [ExternalVolumeInfo]
    public let bluetoothPeripherals: [BluetoothPeripheralBatteryInfo]
    public let updatedAt: Date

    public init(
        metrics: SystemMetricsSnapshot = .empty,
        sleepAssertion: SleepAssertionState = .inactive,
        externalVolumes: [ExternalVolumeInfo] = [],
        bluetoothPeripherals: [BluetoothPeripheralBatteryInfo] = [],
        updatedAt: Date = Date(timeIntervalSince1970: 0)
    ) {
        self.metrics = metrics
        self.sleepAssertion = sleepAssertion
        self.externalVolumes = externalVolumes
        self.bluetoothPeripherals = bluetoothPeripherals
        self.updatedAt = updatedAt
    }
}

public protocol PowerAndSystemControlling: Sendable {
    func readMetricsSnapshot() async throws -> SystemMetricsSnapshot
    func currentSleepAssertionMode() async -> SleepAssertionMode
    func setSleepAssertionMode(_ mode: SleepAssertionMode) async throws
    func listExternalVolumes() async throws -> [ExternalVolumeInfo]
    func ejectVolume(mountPath: String) async throws

    func currentStateSnapshot() async -> SystemStateSnapshot
    func stateUpdates() async -> AsyncStream<SystemStateSnapshot>
    func sleepAssertionState() async -> SleepAssertionState
    func setSleepAssertion(mode: SleepAssertionMode, duration: SleepAssertionDurationPreset) async throws
    func upsertAppSleepRule(_ rule: AppSleepRule) async
    func removeAppSleepRule(bundleID: String) async
    func setAppSleepRuleEnabled(_ enabled: Bool, bundleID: String) async
    func listBluetoothPeripherals() async -> [BluetoothPeripheralBatteryInfo]
    func scanListeningPorts() async -> [ListeningPortEntry]
    func terminatePortProcess(pid: Int32, expectedProcessName: String?) async throws
    func setMenuBarSystemMetricMask(_ mask: MenuBarSystemMetricMask) async
}

public extension PowerAndSystemControlling {
    func currentStateSnapshot() async -> SystemStateSnapshot {
        let metrics = (try? await readMetricsSnapshot()) ?? .empty
        let mode = await currentSleepAssertionMode()
        let volumes = (try? await listExternalVolumes()) ?? []
        let peripherals = await listBluetoothPeripherals()
        return SystemStateSnapshot(
            metrics: metrics,
            sleepAssertion: SleepAssertionState(
                effectiveMode: mode,
                manualMode: mode,
                hasActiveAssertionHandle: mode.isPreventingSleep
            ),
            externalVolumes: volumes,
            bluetoothPeripherals: peripherals,
            updatedAt: metrics.timestamp
        )
    }

    func stateUpdates() async -> AsyncStream<SystemStateSnapshot> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }

    func sleepAssertionState() async -> SleepAssertionState {
        let mode = await currentSleepAssertionMode()
        return SleepAssertionState(
            effectiveMode: mode,
            manualMode: mode,
            hasActiveAssertionHandle: mode.isPreventingSleep
        )
    }

    func setSleepAssertion(mode: SleepAssertionMode, duration: SleepAssertionDurationPreset) async throws {
        try await setSleepAssertionMode(mode)
    }

    func upsertAppSleepRule(_ rule: AppSleepRule) async {}

    func removeAppSleepRule(bundleID: String) async {}

    func setAppSleepRuleEnabled(_ enabled: Bool, bundleID: String) async {}

    func listBluetoothPeripherals() async -> [BluetoothPeripheralBatteryInfo] {
        []
    }

    func scanListeningPorts() async -> [ListeningPortEntry] {
        []
    }

    func terminatePortProcess(pid: Int32, expectedProcessName: String?) async throws {
        throw FormaError.capabilityUnsupported("当前系统控制器未启用端口进程释放")
    }

    func setMenuBarSystemMetricMask(_ mask: MenuBarSystemMetricMask) async {}
}
