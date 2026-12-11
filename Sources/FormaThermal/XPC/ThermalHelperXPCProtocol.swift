import Foundation

public enum ThermalHelperConstants {
    public static let machServiceName = "com.forma.thermal-helper"
    public static let daemonPlistName = "com.forma.thermal-helper.plist"
    public static let authorizedClientBundleID = "com.forma.app"
    public static let helperBundleID = "com.forma.thermal-helper"
    public static let helperVersion = "1.0.0"

    public static let defaultHeartbeatInterval: Duration = .milliseconds(1500)
    public static let defaultWatchdogTimeoutSeconds: TimeInterval = 5.0
    public static let defaultEmergencyAutoFallbackCelsius: Double = 105.0
    public static let maxConsecutiveSensorFailuresBeforeFallback: Int = 2
}

/// Strictly whitelisted privileged XPC protocol (`docs/ARCHITECTURE.md` Section 5).
/// Exposes ONLY safe fan target RPM setting, automatic control restoration, watchdog heartbeat, and status ping.
/// Generic/arbitrary SMC key read or write methods are strictly forbidden.
@objc(FormaThermalHelperXPCProtocol)
public protocol FormaThermalHelperXPCProtocol {
    /// Sets the target speed (RPM) for a specific fan index after Helper-side hardware `[F{i}Mn, F{i}Mx]` clamping.
    /// Replies `(succeeded, appliedClampedRPM, errorMessage)`.
    func setFanTargetRPM(
        fanIndex: Int,
        targetRPM: Int,
        withReply reply: @escaping @Sendable (Bool, Int, String?) -> Void
    )

    /// Immediately restores 100% native macOS AppleSMC automatic fan control (`F{i}Md = 0`) across all fans.
    /// Replies `(succeeded, errorMessage)`.
    func restoreSystemAutoControl(
        withReply reply: @escaping @Sendable (Bool, String?) -> Void
    )

    /// Feeds the Helper's `5s` multi-source Watchdog while the main app is actively controlling fan curves.
    /// Replies `(accepted, isManualOverrideActive, errorMessage)`.
    func heartbeat(
        withReply reply: @escaping @Sendable (Bool, Bool, String?) -> Void
    )

    /// Lightweight health and state probe for capability inspection and connection handshake.
    /// Replies `(isReachable, isManualOverrideActive, fanCount, helperVersion)`.
    func pingStatus(
        withReply reply: @escaping @Sendable (Bool, Bool, Int, String) -> Void
    )
}
