import Foundation

public enum FormaPermission: String, Sendable, Equatable, Codable, CaseIterable {
    case accessibility
    case audioCapture
    case privilegedHelper

    public var displayName: String {
        switch self {
        case .accessibility:
            return "辅助功能"
        case .audioCapture:
            return "音频捕获"
        case .privilegedHelper:
            return "特权温控助手"
        }
    }
}

public enum FormaError: Error, LocalizedError, Sendable, Equatable {
    case moduleUnavailable(FormaModuleID, reason: String)
    case capabilityUnsupported(String)
    case permissionDenied(FormaPermission)
    case hardwareProbeFailed(component: String, code: Int32, message: String)
    case hardwareIOFailed(component: String, code: Int32, message: String)
    case helperConnectionFailed(reason: String)
    case safetyClampViolation(requestedRPM: Int, minimumSafeRPM: Int, maximumSafeRPM: Int)
    case invalidParameter(String)

    public var errorDescription: String? {
        switch self {
        case let .moduleUnavailable(moduleID, reason):
            return "模块 \(moduleID.displayName) 暂不可用：\(reason)"
        case let .capabilityUnsupported(detail):
            return "当前硬件不支持此能力：\(detail)"
        case let .permissionDenied(permission):
            return "缺少系统权限：\(permission.displayName)"
        case let .hardwareProbeFailed(component, code, message):
            return "硬件探测失败（\(component), code=\(code)）：\(message)"
        case let .hardwareIOFailed(component, code, message):
            return "硬件通信失败（\(component), code=\(code)）：\(message)"
        case let .helperConnectionFailed(reason):
            return "特权助手连接失败：\(reason)"
        case let .safetyClampViolation(requestedRPM, minimumSafeRPM, maximumSafeRPM):
            return "目标转速 \(requestedRPM) RPM 超出硬件安全范围 [\(minimumSafeRPM), \(maximumSafeRPM)]"
        case let .invalidParameter(message):
            return "参数无效：\(message)"
        }
    }
}
