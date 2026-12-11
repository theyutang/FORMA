import AppKit
import Foundation
import ServiceManagement

public enum LoginItemStatus: String, Sendable, Equatable, Codable {
    case enabled
    case requiresApproval
    case notRegistered
    case unavailable

    public var badgeText: String {
        switch self {
        case .enabled:
            return "已开启开机自启"
        case .requiresApproval:
            return "需在系统设置批准"
        case .notRegistered:
            return "未开启"
        case .unavailable:
            return "仅 .app 安装包支持"
        }
    }

    public var detailNote: String {
        switch self {
        case .enabled:
            return "登录 macOS 时将自动在顶栏静默启动 FORMA。"
        case .requiresApproval:
            return "系统已收到开机自启请求，请前往「系统设置 → 通用 → 登录项与扩展」中允许 FORMA。"
        case .notRegistered:
            return "开启后登录 macOS 时自动常驻顶栏，无需手动打开。"
        case .unavailable:
            return "当前非标准 .app 应用包环境，请将 FORMA.app 放入「应用程序 (/Applications)」后开启。"
        }
    }
}

public protocol LoginItemControlling: Sendable {
    func currentStatus() -> LoginItemStatus
    func setEnabled(_ enabled: Bool) throws -> LoginItemStatus
    func openSystemSettingsLoginItems()
    func isRunningFromApplicationsFolder() -> Bool
}

public struct LiveLoginItemController: LoginItemControlling {
    public init() {}

    public func currentStatus() -> LoginItemStatus {
        guard isRunningAsAppBundle() else {
            return .unavailable
        }
        return mapStatus(SMAppService.mainApp.status)
    }

    public func setEnabled(_ enabled: Bool) throws -> LoginItemStatus {
        guard isRunningAsAppBundle() else {
            return .unavailable
        }
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
        return mapStatus(SMAppService.mainApp.status)
    }

    public func openSystemSettingsLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }

    public func isRunningFromApplicationsFolder() -> Bool {
        let path = Bundle.main.bundleURL.standardizedFileURL.path
        let userAppsPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications", isDirectory: true)
            .standardizedFileURL.path
        return path.hasSuffix(".app")
            && (path.hasPrefix("/Applications/") || path.hasPrefix(userAppsPath + "/"))
    }

    private func isRunningAsAppBundle() -> Bool {
        Bundle.main.bundleURL.pathExtension.lowercased() == "app"
    }

    private func mapStatus(_ status: SMAppService.Status) -> LoginItemStatus {
        switch status {
        case .enabled:
            return .enabled
        case .requiresApproval:
            return .requiresApproval
        case .notRegistered:
            return .notRegistered
        case .notFound:
            return .unavailable
        @unknown default:
            return .notRegistered
        }
    }
}
