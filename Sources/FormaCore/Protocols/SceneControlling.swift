import Foundation

// MARK: - Thermal Pressure Severity Ordering

public extension SystemThermalPressure {
    var severityLevel: Int {
        switch self {
        case .nominal:
            return 0
        case .fair:
            return 1
        case .serious:
            return 2
        case .critical:
            return 3
        }
    }

    func isAtLeast(_ threshold: SystemThermalPressure) -> Bool {
        severityLevel >= threshold.severityLevel
    }
}

// MARK: - Schedule Weekday

public enum SceneWeekday: Int, Codable, Sendable, Equatable, Hashable, CaseIterable, Identifiable, Comparable {
    case sunday = 1
    case monday = 2
    case tuesday = 3
    case wednesday = 4
    case thursday = 5
    case friday = 6
    case saturday = 7

    public var id: Int { rawValue }

    public static let everyDay: Set<SceneWeekday> = Set(allCases)
    public static let workdays: Set<SceneWeekday> = [.monday, .tuesday, .wednesday, .thursday, .friday]
    public static let weekends: Set<SceneWeekday> = [.saturday, .sunday]

    public static func < (lhs: SceneWeekday, rhs: SceneWeekday) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var displayName: String {
        switch self {
        case .sunday:
            return "周日"
        case .monday:
            return "周一"
        case .tuesday:
            return "周二"
        case .wednesday:
            return "周三"
        case .thursday:
            return "周四"
        case .friday:
            return "周五"
        case .saturday:
            return "周六"
        }
    }

    public var shortLabel: String {
        switch self {
        case .sunday:
            return "日"
        case .monday:
            return "一"
        case .tuesday:
            return "二"
        case .wednesday:
            return "三"
        case .thursday:
            return "四"
        case .friday:
            return "五"
        case .saturday:
            return "六"
        }
    }
}

// MARK: - Scene Trigger

public enum SceneTrigger: Codable, Sendable, Equatable, Hashable {
    case manual
    case displayConnected(nameContains: String? = nil)
    case displayDisconnected(nameContains: String? = nil)
    case scheduledTime(hour: Int, minute: Int, weekdays: Set<SceneWeekday> = SceneWeekday.everyDay)
    case thermalPressureAtLeast(SystemThermalPressure)
    case appLaunched(bundleID: String)
    case appTerminated(bundleID: String)

    public var symbolName: String {
        switch self {
        case .manual:
            return "hand.tap"
        case .displayConnected:
            return "display.badge.plus"
        case .displayDisconnected:
            return "display.trianglebadge.exclamationmark"
        case .scheduledTime:
            return "clock"
        case .thermalPressureAtLeast:
            return "thermometer.high"
        case .appLaunched:
            return "app.badge.checkmark"
        case .appTerminated:
            return "xmark.app"
        }
    }

    public var summaryText: String {
        switch self {
        case .manual:
            return "手动一键触发"
        case let .displayConnected(nameContains):
            if let keyword = Self.nonEmptyTrimmed(nameContains) {
                return "外接屏接入（含「\(keyword)」）"
            }
            return "任意外接显示器接入"
        case let .displayDisconnected(nameContains):
            if let keyword = Self.nonEmptyTrimmed(nameContains) {
                return "外接屏断开（含「\(keyword)」）"
            }
            return "外接显示器断开"
        case let .scheduledTime(hour, minute, weekdays):
            let timeText = String(format: "%02d:%02d", hour, minute)
            if weekdays == SceneWeekday.everyDay {
                return "每天 \(timeText)"
            }
            if weekdays == SceneWeekday.workdays {
                return "工作日 \(timeText)"
            }
            if weekdays == SceneWeekday.weekends {
                return "周末 \(timeText)"
            }
            let daysText = weekdays.sorted().map(\.displayName).joined(separator: "、")
            return "\(daysText) \(timeText)"
        case let .thermalPressureAtLeast(pressure):
            return "系统热压力达到「\(pressure.displayName)」"
        case let .appLaunched(bundleID):
            return "应用启动（\(bundleID)）"
        case let .appTerminated(bundleID):
            return "应用退出（\(bundleID)）"
        }
    }

    private static func nonEmptyTrimmed(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

// MARK: - Scene Action

public enum SceneAction: Codable, Sendable, Equatable, Hashable {
    /// 设置外接显示器纯硬件背光亮度（0.0 ~ 1.0），严格遵守纯硬件原则，绝不主动开启软件超暗遮罩。
    case setExternalDisplayBrightness(brightness: Double, displayNameContains: String? = nil)
    /// 按设备名称关键字与/或传输类型切换默认音频输出设备。
    case switchAudioOutput(nameContains: String? = nil, transport: AudioTransportKind? = nil)
    /// 直接设置当前默认输出设备主音量（0.0 ~ 1.0）。
    case setMasterVolume(Double)
    /// 限制当前默认输出设备主音量上限（0.0 ~ 1.0）：超过上限才压低，已不高于上限则保持原状。
    case capMasterVolume(maxLevel: Double)
    /// 切换防休眠断言模式。
    case setSleepAssertion(SleepAssertionMode)
    /// 切换温控与风扇策略模式。
    case setThermalMode(ThermalControlMode)

    public var symbolName: String {
        switch self {
        case .setExternalDisplayBrightness:
            return "sun.max"
        case .switchAudioOutput:
            return "hifispeaker.2"
        case .setMasterVolume, .capMasterVolume:
            return "speaker.wave.2"
        case .setSleepAssertion:
            return "cup.and.saucer"
        case .setThermalMode:
            return "fan"
        }
    }

    public var summaryText: String {
        switch self {
        case let .setExternalDisplayBrightness(brightness, displayNameContains):
            guard let pct = Self.safeUnitPercentage(brightness) else {
                if let keyword = Self.nonEmptyTrimmed(displayNameContains) {
                    return "外接屏「\(keyword)」纯硬件亮度（数值无效）"
                }
                return "外接屏纯硬件亮度（数值无效）"
            }
            if let keyword = Self.nonEmptyTrimmed(displayNameContains) {
                return "外接屏「\(keyword)」纯硬件亮度设为 \(pct)%"
            }
            return "外接屏纯硬件亮度设为 \(pct)%"
        case let .switchAudioOutput(nameContains, transport):
            let namePart = Self.nonEmptyTrimmed(nameContains)
            switch (namePart, transport) {
            case let (name?, kind?):
                return "切换音频输出至「\(name)」（\(kind.displayName)）"
            case let (name?, nil):
                return "切换音频输出至「\(name)」"
            case let (nil, kind?):
                return "切换音频输出至 \(kind.displayName)"
            case (nil, nil):
                return "切换默认音频输出设备"
            }
        case let .setMasterVolume(level):
            guard let pct = Self.safeUnitPercentage(level) else {
                return "主音量设置（数值无效）"
            }
            return "主音量设为 \(pct)%"
        case let .capMasterVolume(maxLevel):
            guard let pct = Self.safeUnitPercentage(maxLevel) else {
                return "主音量限幅（数值无效）"
            }
            return "主音量限幅不高于 \(pct)%"
        case let .setSleepAssertion(mode):
            switch mode {
            case .inactive:
                return "关闭防休眠保持"
            case .preventIdleSleep:
                return "开启防系统空闲休眠"
            case .preventDisplaySleep:
                return "开启防息屏与防休眠"
            }
        case let .setThermalMode(mode):
            return "切换温控至「\(mode.displayName)」"
        }
    }

    private static func safeUnitPercentage(_ value: Double) -> Int? {
        guard value.isFinite else { return nil }
        let clamped = value <= 0.0 ? 0.0 : (value >= 1.0 ? 1.0 : value)
        return Int((clamped * 100.0).rounded())
    }

    private static func nonEmptyTrimmed(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

// MARK: - Smart Scene Model

public struct SmartScene: Identifiable, Codable, Sendable, Equatable, Hashable {
    public static let highLoadDevelopmentID = UUID(uuidString: "00000008-0001-4000-8000-000000000001")!
    public static let lateNightQuietID = UUID(uuidString: "00000008-0001-4000-8000-000000000002")!
    public static let externalDesktopReadyID = UUID(uuidString: "00000008-0001-4000-8000-000000000003")!

    public static let builtInSceneIDs: Set<UUID> = [
        highLoadDevelopmentID,
        lateNightQuietID,
        externalDesktopReadyID
    ]

    public static let defaultCooldownSeconds: TimeInterval = 15.0

    public let id: UUID
    public var name: String
    public var symbolName: String
    public let isBuiltIn: Bool
    public var isEnabled: Bool
    public var triggers: [SceneTrigger]
    public var actions: [SceneAction]
    public var cooldownSeconds: TimeInterval

    public init(
        id: UUID = UUID(),
        name: String,
        symbolName: String = "sparkles",
        isBuiltIn: Bool = false,
        isEnabled: Bool = true,
        triggers: [SceneTrigger] = [.manual],
        actions: [SceneAction],
        cooldownSeconds: TimeInterval = SmartScene.defaultCooldownSeconds
    ) {
        self.id = id
        self.name = name
        self.symbolName = symbolName
        self.isBuiltIn = isBuiltIn
        self.isEnabled = isEnabled
        self.triggers = triggers
        self.actions = actions
        self.cooldownSeconds = cooldownSeconds
    }
}

// MARK: - Execution Outcomes & Reports

public enum SceneActionOutcome: Codable, Sendable, Equatable, Hashable {
    case succeeded
    case skipped(reason: String)
    case degraded(reason: String)
    case failed(reason: String)

    public var isSucceeded: Bool {
        if case .succeeded = self { return true }
        return false
    }

    public var isSkipped: Bool {
        if case .skipped = self { return true }
        return false
    }

    public var isDegraded: Bool {
        if case .degraded = self { return true }
        return false
    }

    public var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }

    public var reason: String? {
        switch self {
        case .succeeded:
            return nil
        case let .skipped(reason), let .degraded(reason), let .failed(reason):
            return reason
        }
    }

    public var badgeText: String {
        switch self {
        case .succeeded:
            return "已生效"
        case .skipped:
            return "已跳过"
        case .degraded:
            return "降级执行"
        case .failed:
            return "执行失败"
        }
    }
}

public struct SceneActionResult: Codable, Sendable, Equatable, Hashable {
    public let action: SceneAction
    public let outcome: SceneActionOutcome

    public init(action: SceneAction, outcome: SceneActionOutcome) {
        self.action = action
        self.outcome = outcome
    }
}

public enum SceneExecutionOrigin: Codable, Sendable, Equatable, Hashable {
    case manual
    case automatic(SceneTrigger)
    case revert

    public var displayName: String {
        switch self {
        case .manual:
            return "手动触发"
        case let .automatic(trigger):
            return "自动触发 · \(trigger.summaryText)"
        case .revert:
            return "撤销还原前态"
        }
    }
}

public struct SceneExecutionReport: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let sceneID: UUID
    public let sceneName: String
    public let origin: SceneExecutionOrigin
    public let actionResults: [SceneActionResult]
    public let canRevert: Bool
    public let executedAt: Date

    public init(
        id: UUID = UUID(),
        sceneID: UUID,
        sceneName: String,
        origin: SceneExecutionOrigin,
        actionResults: [SceneActionResult],
        canRevert: Bool,
        executedAt: Date = Date()
    ) {
        self.id = id
        self.sceneID = sceneID
        self.sceneName = sceneName
        self.origin = origin
        self.actionResults = actionResults
        self.canRevert = canRevert
        self.executedAt = executedAt
    }

    public var succeededCount: Int {
        actionResults.filter(\.outcome.isSucceeded).count
    }

    public var skippedCount: Int {
        actionResults.filter(\.outcome.isSkipped).count
    }

    public var degradedCount: Int {
        actionResults.filter(\.outcome.isDegraded).count
    }

    public var failedCount: Int {
        actionResults.filter(\.outcome.isFailed).count
    }

    public var hasDegradations: Bool {
        degradedCount > 0
    }

    public var hasFailures: Bool {
        failedCount > 0
    }

    public var isFullySucceeded: Bool {
        !actionResults.isEmpty && succeededCount == actionResults.count
    }

    public var summaryText: String {
        var parts: [String] = []
        if succeededCount > 0 {
            parts.append("\(succeededCount) 项生效")
        }
        if degradedCount > 0 {
            parts.append("\(degradedCount) 项降级")
        }
        if skippedCount > 0 {
            parts.append("\(skippedCount) 项跳过")
        }
        if failedCount > 0 {
            parts.append("\(failedCount) 项失败")
        }
        return parts.isEmpty ? "无可执行动作" : parts.joined(separator: " · ")
    }
}

// MARK: - Scene State Snapshot & Controlling Protocol

public struct SceneStateSnapshot: Codable, Sendable, Equatable {
    public let scenes: [SmartScene]
    public let activeSceneID: UUID?
    public let lastExecutionReport: SceneExecutionReport?
    public let canRevertLastScene: Bool
    public let revertTargetSceneName: String?
    public let updatedAt: Date

    public init(
        scenes: [SmartScene] = [],
        activeSceneID: UUID? = nil,
        lastExecutionReport: SceneExecutionReport? = nil,
        canRevertLastScene: Bool = false,
        revertTargetSceneName: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.scenes = scenes
        self.activeSceneID = activeSceneID
        self.lastExecutionReport = lastExecutionReport
        self.canRevertLastScene = canRevertLastScene
        self.revertTargetSceneName = revertTargetSceneName
        self.updatedAt = updatedAt
    }

    public var activeScene: SmartScene? {
        guard let activeSceneID else { return nil }
        return scenes.first(where: { $0.id == activeSceneID })
    }

    public var enabledScenes: [SmartScene] {
        scenes.filter(\.isEnabled)
    }
}

public protocol SceneControlling: Sendable {
    func listScenes() async -> [SmartScene]
    @discardableResult
    func saveScene(_ scene: SmartScene) async throws -> SmartScene
    func deleteScene(id: UUID) async throws
    @discardableResult
    func setSceneEnabled(_ enabled: Bool, id: UUID) async throws -> SmartScene
    @discardableResult
    func resetBuiltInScenes() async -> [SmartScene]

    @discardableResult
    func executeScene(id: UUID) async throws -> SceneExecutionReport
    @discardableResult
    func revertLastScene() async throws -> SceneExecutionReport

    func activeScene() async -> SmartScene?
    func lastExecutionReport() async -> SceneExecutionReport?
    func currentSnapshot() async -> SceneStateSnapshot
    func stateUpdates() async -> AsyncStream<SceneStateSnapshot>
}

public extension SceneControlling {
    func activeScene() async -> SmartScene? {
        await currentSnapshot().activeScene
    }

    func lastExecutionReport() async -> SceneExecutionReport? {
        await currentSnapshot().lastExecutionReport
    }

    func stateUpdates() async -> AsyncStream<SceneStateSnapshot> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }
}
