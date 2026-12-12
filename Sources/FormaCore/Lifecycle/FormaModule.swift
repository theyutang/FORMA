import Foundation

public enum FormaModuleID: String, CaseIterable, Codable, Sendable, Identifiable, Hashable {
    case display
    case thermal
    case audio
    case system
    case automation

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .display:
            return "显示器"
        case .thermal:
            return "温控与风扇"
        case .audio:
            return "音频与混音"
        case .system:
            return "系统与电源"
        case .automation:
            return "场景联动"
        }
    }

    public var symbolName: String {
        switch self {
        case .display:
            return "display"
        case .thermal:
            return "fan"
        case .audio:
            return "speaker.wave.2"
        case .system:
            return "cpu"
        case .automation:
            return "sparkles"
        }
    }
}

public enum SamplingMode: String, Codable, Sendable, Equatable, CaseIterable {
    case idle
    case menuBarVisible
    case popoverOpen
    case detailWindowOpen

    public var displayName: String {
        switch self {
        case .idle:
            return "空闲省电（零后台占用）"
        case .menuBarVisible:
            return "状态栏低功耗监控"
        case .popoverOpen:
            return "控制弹窗开启"
        case .detailWindowOpen:
            return "控制台窗口开启"
        }
    }
}

public enum ModuleRuntimeState: String, Codable, Sendable, Equatable {
    case pendingIntegration
    case stopped
    case running
    case degraded
    case error

    public var badgeText: String {
        switch self {
        case .pendingIntegration:
            return "待接入"
        case .stopped:
            return "已停止"
        case .running:
            return "运行中"
        case .degraded:
            return "降级运行"
        case .error:
            return "异常"
        }
    }
}

public struct FormaModuleDescriptor: Identifiable, Sendable, Equatable {
    public let id: FormaModuleID
    public let displayName: String
    public let symbolName: String
    public let state: ModuleRuntimeState
    public let milestoneTag: String
    public let statusSummary: String

    public init(
        id: FormaModuleID,
        displayName: String? = nil,
        symbolName: String? = nil,
        state: ModuleRuntimeState,
        milestoneTag: String,
        statusSummary: String
    ) {
        self.id = id
        self.displayName = displayName ?? id.displayName
        self.symbolName = symbolName ?? id.symbolName
        self.state = state
        self.milestoneTag = milestoneTag
        self.statusSummary = statusSummary
    }
}

public protocol FormaModule: Sendable {
    var moduleID: FormaModuleID { get }
    var isEnabled: Bool { get async }
    var runtimeState: ModuleRuntimeState { get async }
    var descriptor: FormaModuleDescriptor { get async }

    func start() async throws
    func stop() async
    func setSamplingMode(_ mode: SamplingMode) async
}
