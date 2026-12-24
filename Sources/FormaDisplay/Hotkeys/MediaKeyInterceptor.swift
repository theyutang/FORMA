import AppKit
import ApplicationServices
import CoreGraphics
import FormaCore
import Foundation
import os

public enum MediaKeyCommand: Sendable, Equatable {
    case brightnessUp(fineStep: Bool)
    case brightnessDown(fineStep: Bool)
    case volumeUp(fineStep: Bool)
    case volumeDown(fineStep: Bool)
    case toggleMute

    public var shortLabel: String {
        switch self {
        case let .brightnessUp(fine):
            return fine ? "亮度+ (微调)" : "亮度+"
        case let .brightnessDown(fine):
            return fine ? "亮度- (微调)" : "亮度-"
        case let .volumeUp(fine):
            return fine ? "音量+ (微调)" : "音量+"
        case let .volumeDown(fine):
            return fine ? "音量- (微调)" : "音量-"
        case .toggleMute:
            return "静音切换"
        }
    }
}

public struct MediaKeyDeduplicator: Sendable {
    public enum EventOrigin: Sendable, Equatable {
        case virtualKeyCode
        case nxSystemDefined
        case hidConsumer
    }

    public enum KeyCategory: Hashable, Sendable {
        case brightness(isUp: Bool)
        case volume(isUp: Bool)
        case mute
    }

    private struct Stamp: Sendable {
        let origin: EventOrigin
        let timestamp: ContinuousClock.Instant
    }

    public let window: Duration
    private var lastAcceptedByCategory: [KeyCategory: Stamp] = [:]

    public init(window: Duration = .milliseconds(50)) {
        self.window = window
    }

    /// Accepts same-origin key-repeats without throttling, while rejecting duplicate cross-origin events
    /// (e.g. KeyCode 144 + NX_SYSDEFINED 2 from the same physical keypress) within `window`.
    public mutating func shouldAccept(
        category: KeyCategory,
        origin: EventOrigin,
        now: ContinuousClock.Instant = ContinuousClock.now
    ) -> Bool {
        if let previous = lastAcceptedByCategory[category],
           previous.origin != origin,
           previous.timestamp.duration(to: now) < window {
            return false
        }

        lastAcceptedByCategory[category] = Stamp(origin: origin, timestamp: now)
        return true
    }

    public mutating func reset() {
        lastAcceptedByCategory.removeAll()
    }
}

private struct WorkerRunLoopBox: @unchecked Sendable {
    var runLoop: CFRunLoop?
    var isStopped = false
}

/// Dedicated background `CFRunLoop` worker owning the session `CGEventTap` so UI work or modal panels
/// on `@MainActor` can never stall global event delivery.
/// Holds a strong reference to `relay` for the entire thread lifetime so `userInfo` can never dangle
/// while an in-flight callback drains during `stop()` / `deinit`.
private final class EventTapWorkerThread: Thread, @unchecked Sendable {
    private let tap: CFMachPort
    private let source: CFRunLoopSource
    private let relay: MediaKeyCallbackRelay
    private let readySemaphore = DispatchSemaphore(value: 0)
    private let runLoopLock = OSAllocatedUnfairLock(initialState: WorkerRunLoopBox())

    init(tap: CFMachPort, source: CFRunLoopSource, relay: MediaKeyCallbackRelay) {
        self.tap = tap
        self.source = source
        self.relay = relay
        super.init()
        self.name = "com.forma.display.session-event-tap"
        self.qualityOfService = .userInteractive
    }

    override func main() {
        let loop = CFRunLoopGetCurrent()
        let alreadyStopped = runLoopLock.withLockUnchecked { state -> Bool in
            if state.isStopped {
                return true
            }
            state.runLoop = loop
            return false
        }
        guard !alreadyStopped else {
            readySemaphore.signal()
            return
        }

        CFRunLoopAddSource(loop, source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        readySemaphore.signal()

        CFRunLoopRun()

        CFRunLoopRemoveSource(loop, source, .commonModes)
        runLoopLock.withLockUnchecked { $0.runLoop = nil }
    }

    func startAndWaitUntilReady() {
        start()
        _ = readySemaphore.wait(timeout: .now() + .seconds(1))
    }

    func stopImmediately() {
        CGEvent.tapEnable(tap: tap, enable: false)
        CFMachPortInvalidate(tap)
        let loop = runLoopLock.withLockUnchecked { state -> CFRunLoop? in
            state.isStopped = true
            return state.runLoop
        }
        if let loop {
            CFRunLoopRemoveSource(loop, source, .commonModes)
            CFRunLoopStop(loop)
            CFRunLoopWakeUp(loop)
        }
    }
}

private struct SwallowedBrightnessKey: Hashable, Sendable {
    let origin: MediaKeyDeduplicator.EventOrigin
    let isUp: Bool
}

private enum BrightnessRoute: Sendable, Equatable {
    case passThrough
    case intercept(displayID: UInt32?)
}

private struct TapRuntimeState: Sendable {
    var isModuleEnabled = false
    var hasVerifiedDualTrust = false
    var interceptBrightnessKeys = true
    var interceptVolumeKeys = true
    var deduplicator = MediaKeyDeduplicator(window: .milliseconds(50))
    var swallowedBrightnessKeys: Set<SwallowedBrightnessKey> = []
}

private struct TapHardwareHandles: @unchecked Sendable {
    var eventTap: CFMachPort?
    var runLoopSource: CFRunLoopSource?
    var workerThread: EventTapWorkerThread?
    var activeTapLayerName: String?
    var relay: MediaKeyCallbackRelay?
    var axNotificationObserver: NSObjectProtocol?
    var workspaceActivationObserver: NSObjectProtocol?
    var appTerminationObserver: NSObjectProtocol?
}

private final class MediaKeyCallbackRelay: @unchecked Sendable {
    let runtimeStateLock: OSAllocatedUnfairLock<TapRuntimeState>
    let hasControllableExternalDisplay: @Sendable () -> Bool
    let resolveBrightnessTargetDisplayID: (@Sendable (CGPoint) -> UInt32?)?
    let resolveVolumeTargetDisplayID: @Sendable () -> UInt32?
    let onVolumeKeyBypassed: @Sendable () -> Void
    let onMatchedCommand: @Sendable (MediaKeyCommand, String, UInt32?) -> Void
    let onTapDisabledBySystem: @Sendable () -> Void

    init(
        runtimeStateLock: OSAllocatedUnfairLock<TapRuntimeState>,
        hasControllableExternalDisplay: @escaping @Sendable () -> Bool,
        resolveBrightnessTargetDisplayID: (@Sendable (CGPoint) -> UInt32?)?,
        resolveVolumeTargetDisplayID: @escaping @Sendable () -> UInt32?,
        onVolumeKeyBypassed: @escaping @Sendable () -> Void,
        onMatchedCommand: @escaping @Sendable (MediaKeyCommand, String, UInt32?) -> Void,
        onTapDisabledBySystem: @escaping @Sendable () -> Void
    ) {
        self.runtimeStateLock = runtimeStateLock
        self.hasControllableExternalDisplay = hasControllableExternalDisplay
        self.resolveBrightnessTargetDisplayID = resolveBrightnessTargetDisplayID
        self.resolveVolumeTargetDisplayID = resolveVolumeTargetDisplayID
        self.onVolumeKeyBypassed = onVolumeKeyBypassed
        self.onMatchedCommand = onMatchedCommand
        self.onTapDisabledBySystem = onTapDisabledBySystem
    }

    func resolveBrightnessRoute(at cgLocation: CGPoint) -> BrightnessRoute {
        if let resolveBrightnessTargetDisplayID {
            if let displayID = resolveBrightnessTargetDisplayID(cgLocation) {
                return .intercept(displayID: displayID)
            }
            return .passThrough
        }
        return hasControllableExternalDisplay() ? .intercept(displayID: nil) : .passThrough
    }
}

private func handleBrightnessEvent(
    event: CGEvent,
    isUp: Bool,
    isKeyDown: Bool,
    origin: MediaKeyDeduplicator.EventOrigin,
    label: String,
    isFineStep: Bool,
    brightnessInterceptionEnabled: Bool,
    relay: MediaKeyCallbackRelay
) -> Unmanaged<CGEvent>? {
    let keyIdentity = SwallowedBrightnessKey(origin: origin, isUp: isUp)

    if !isKeyDown {
        let wasSwallowed = relay.runtimeStateLock.withLock { state in
            state.swallowedBrightnessKeys.remove(keyIdentity) != nil
        }
        return wasSwallowed ? nil : Unmanaged.passUnretained(event)
    }

    guard brightnessInterceptionEnabled else {
        relay.runtimeStateLock.withLock { state in
            _ = state.swallowedBrightnessKeys.remove(keyIdentity)
        }
        return Unmanaged.passUnretained(event)
    }

    switch relay.resolveBrightnessRoute(at: event.location) {
    case .passThrough:
        relay.runtimeStateLock.withLock { state in
            _ = state.swallowedBrightnessKeys.remove(keyIdentity)
        }
        return Unmanaged.passUnretained(event)

    case let .intercept(targetDisplayID):
        let accepted = relay.runtimeStateLock.withLock { state in
            state.swallowedBrightnessKeys.insert(keyIdentity)
            return state.deduplicator.shouldAccept(category: .brightness(isUp: isUp), origin: origin)
        }
        if accepted {
            let cmd: MediaKeyCommand = isUp
                ? .brightnessUp(fineStep: isFineStep)
                : .brightnessDown(fineStep: isFineStep)
            relay.onMatchedCommand(cmd, label, targetDisplayID)
        }
        return nil
    }
}

/// Runs strictly on `EventTapWorkerThread` — zero `@MainActor` hops, zero TCC/CoreAudio IPC,
/// and instant fail-open pass-through if trust was revoked or tap was disabled by macOS.
private let mediaKeyEventTapCallback: CGEventTapCallBack = { _, type, event, userInfo in
    guard let userInfo else {
        return Unmanaged.passUnretained(event)
    }

    let relay = Unmanaged<MediaKeyCallbackRelay>.fromOpaque(userInfo).takeUnretainedValue()

    // NEVER blindly re-enable on timeout/disabled from stale cache — defer to verified dual-trust check!
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        relay.onTapDisabledBySystem()
        return Unmanaged.passUnretained(event)
    }

    let snapshot = relay.runtimeStateLock.withLock { state -> (enabled: Bool, trusted: Bool, bri: Bool, vol: Bool) in
        (state.isModuleEnabled, state.hasVerifiedDualTrust, state.interceptBrightnessKeys, state.interceptVolumeKeys)
    }
    guard snapshot.enabled && snapshot.trusted else {
        return Unmanaged.passUnretained(event)
    }

    let flags = event.flags
    if flags.contains(.maskCommand) || flags.contains(.maskControl) {
        return Unmanaged.passUnretained(event)
    }
    let isFineStep = flags.contains(.maskShift) && flags.contains(.maskAlternate)

    // Path 1: Virtual KeyCodes (Apple 144/145, F14/F15 107/113, Volume 72/73/74)
    if type == .keyDown || type == .keyUp {
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        switch keyCode {
        case MediaKeyInterceptor.keyCodeBrightnessUpApple, MediaKeyInterceptor.keyCodeF15,
             MediaKeyInterceptor.keyCodeBrightnessDownApple, MediaKeyInterceptor.keyCodeF14:
            let isUp = (keyCode == MediaKeyInterceptor.keyCodeBrightnessUpApple || keyCode == MediaKeyInterceptor.keyCodeF15)
            let label = keyCode == 144 ? "KeyCode 144(0x90)"
                : (keyCode == 145 ? "KeyCode 145(0x91)" : "KeyCode \(keyCode)")
            return handleBrightnessEvent(
                event: event,
                isUp: isUp,
                isKeyDown: type == .keyDown,
                origin: .virtualKeyCode,
                label: label,
                isFineStep: isFineStep,
                brightnessInterceptionEnabled: snapshot.bri,
                relay: relay
            )

        case MediaKeyInterceptor.keyCodeVolumeUp, MediaKeyInterceptor.keyCodeVolumeDown, MediaKeyInterceptor.keyCodeMute:
            guard snapshot.vol else {
                return Unmanaged.passUnretained(event)
            }
            guard let matchedAudioDisplayID = relay.resolveVolumeTargetDisplayID() else {
                if type == .keyDown {
                    relay.onVolumeKeyBypassed()
                }
                return Unmanaged.passUnretained(event)
            }
            if type == .keyDown {
                let category: MediaKeyDeduplicator.KeyCategory
                let cmd: MediaKeyCommand
                if keyCode == MediaKeyInterceptor.keyCodeVolumeUp {
                    category = .volume(isUp: true)
                    cmd = .volumeUp(fineStep: isFineStep)
                } else if keyCode == MediaKeyInterceptor.keyCodeVolumeDown {
                    category = .volume(isUp: false)
                    cmd = .volumeDown(fineStep: isFineStep)
                } else {
                    category = .mute
                    cmd = .toggleMute
                }
                let accepted = relay.runtimeStateLock.withLock { state in
                    state.deduplicator.shouldAccept(category: category, origin: .virtualKeyCode)
                }
                if accepted {
                    relay.onMatchedCommand(cmd, "KeyCode \(keyCode)", matchedAudioDisplayID)
                }
            }
            return nil

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    // Path 2: NX_SYSDEFINED Aux Control Buttons (subtype 8)
    guard type.rawValue == MediaKeyInterceptor.nxEventSystemDefined,
          let nsEvent = NSEvent(cgEvent: event),
          nsEvent.type == .systemDefined,
          nsEvent.subtype.rawValue == MediaKeyInterceptor.nxSubtypeAuxControlButtons
    else {
        return Unmanaged.passUnretained(event)
    }

    let data1 = nsEvent.data1
    let nxKeyType = Int32((data1 & 0xFFFF_0000) >> 16)
    let keyFlags = data1 & 0x0000_FFFF
    let keyState = (keyFlags & 0xFF00) >> 8
    let isKeyDown = keyState == 0x0A
    let isKeyUp = keyState == 0x0B

    guard isKeyDown || isKeyUp else {
        return Unmanaged.passUnretained(event)
    }

    switch nxKeyType {
    case MediaKeyInterceptor.nxKeyBrightnessUp, MediaKeyInterceptor.nxKeyBrightnessDown:
        let isUp = (nxKeyType == MediaKeyInterceptor.nxKeyBrightnessUp)
        return handleBrightnessEvent(
            event: event,
            isUp: isUp,
            isKeyDown: isKeyDown,
            origin: .nxSystemDefined,
            label: "NX_SYSDEFINED(\(nxKeyType))",
            isFineStep: isFineStep,
            brightnessInterceptionEnabled: snapshot.bri,
            relay: relay
        )

    case MediaKeyInterceptor.nxKeySoundUp, MediaKeyInterceptor.nxKeySoundDown, MediaKeyInterceptor.nxKeyMute:
        guard snapshot.vol else {
            return Unmanaged.passUnretained(event)
        }
        guard let matchedAudioDisplayID = relay.resolveVolumeTargetDisplayID() else {
            if isKeyDown {
                relay.onVolumeKeyBypassed()
            }
            return Unmanaged.passUnretained(event)
        }
        if isKeyDown {
            let category: MediaKeyDeduplicator.KeyCategory
            let cmd: MediaKeyCommand
            if nxKeyType == MediaKeyInterceptor.nxKeySoundUp {
                category = .volume(isUp: true)
                cmd = .volumeUp(fineStep: isFineStep)
            } else if nxKeyType == MediaKeyInterceptor.nxKeySoundDown {
                category = .volume(isUp: false)
                cmd = .volumeDown(fineStep: isFineStep)
            } else {
                category = .mute
                cmd = .toggleMute
            }
            let accepted = relay.runtimeStateLock.withLock { state in
                state.deduplicator.shouldAccept(category: category, origin: .nxSystemDefined)
            }
            if accepted {
                relay.onMatchedCommand(cmd, "NX_SYSDEFINED(\(nxKeyType))", matchedAudioDisplayID)
            }
        }
        return nil

    default:
        return Unmanaged.passUnretained(event)
    }
}

@MainActor
public final class MediaKeyInterceptor {
    // NX_SYSDEFINED media key types (IOKit/hidsystem/ev_keymap.h)
    fileprivate nonisolated static let nxEventSystemDefined: UInt32 = 14
    fileprivate nonisolated static let nxSubtypeAuxControlButtons: Int16 = 8
    fileprivate nonisolated static let nxKeySoundUp: Int32 = 0
    fileprivate nonisolated static let nxKeySoundDown: Int32 = 1
    fileprivate nonisolated static let nxKeyBrightnessUp: Int32 = 2
    fileprivate nonisolated static let nxKeyBrightnessDown: Int32 = 3
    fileprivate nonisolated static let nxKeyMute: Int32 = 7

    // Virtual keycodes (HIToolbox/Events.h + Apple HID Brightness virtual keycodes)
    fileprivate nonisolated static let keyCodeBrightnessUpApple: Int64 = 144   // 0x90
    fileprivate nonisolated static let keyCodeBrightnessDownApple: Int64 = 145 // 0x91
    fileprivate nonisolated static let keyCodeF14: Int64 = 107                 // 0x6B
    fileprivate nonisolated static let keyCodeF15: Int64 = 113                 // 0x71
    fileprivate nonisolated static let keyCodeVolumeUp: Int64 = 72             // 0x48
    fileprivate nonisolated static let keyCodeVolumeDown: Int64 = 73           // 0x49
    fileprivate nonisolated static let keyCodeMute: Int64 = 74                 // 0x4A

    public nonisolated static let accessibilityChangedNotification = Notification.Name("com.apple.accessibility.api")

    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private let isAccessibilityTrusted: @Sendable () -> Bool
    private let isInputMonitoringTrusted: @Sendable () -> Bool
    private let hasControllableExternalDisplay: @Sendable () -> Bool
    private let resolveBrightnessTargetDisplayID: (@Sendable (CGPoint) -> UInt32?)?
    private let resolveVolumeTargetDisplayID: @Sendable () -> UInt32?
    private let onVolumeKeyBypassed: @Sendable () -> Void
    private let onCommand: @Sendable (MediaKeyCommand, UInt32?) -> Void
    private let onStatusChanged: @Sendable (DisplayHotkeyStatus) -> Void
    private let accessibilityNotificationCenter: NotificationCenter
    private let workspaceNotificationCenter: NotificationCenter
    private let allowLiveSystemTapCreation: Bool

    private let runtimeStateLock = OSAllocatedUnfairLock(initialState: TapRuntimeState())
    private let handlesBox = OSAllocatedUnfairLock(initialState: TapHardwareHandles())
    private var configuration = DisplayHotkeyConfiguration()
    private var moduleEnabled = false
    private var cachedAXGranted = false
    private var cachedListenGranted = false
    private var delayedRevocationCheckTask: Task<Void, Never>?
    private var tapRecoveryRetryTask: Task<Void, Never>?

    private var capturedCount = 0
    private var lastCapturedKeyText: String?

    public init(
        isAccessibilityTrusted: @escaping @Sendable () -> Bool = { AXIsProcessTrusted() },
        isInputMonitoringTrusted: @escaping @Sendable () -> Bool = { CGPreflightListenEventAccess() },
        hasControllableExternalDisplay: @escaping @Sendable () -> Bool,
        resolveBrightnessTargetDisplayID: (@Sendable (CGPoint) -> UInt32?)? = nil,
        resolveVolumeTargetDisplayID: @escaping @Sendable () -> UInt32?,
        onVolumeKeyBypassed: @escaping @Sendable () -> Void = {},
        onCommand: @escaping @Sendable (MediaKeyCommand, UInt32?) -> Void,
        onStatusChanged: @escaping @Sendable (DisplayHotkeyStatus) -> Void = { _ in },
        accessibilityNotificationCenter: NotificationCenter = DistributedNotificationCenter.default(),
        workspaceNotificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        allowLiveSystemTapCreation: Bool = true
    ) {
        self.isAccessibilityTrusted = isAccessibilityTrusted
        self.isInputMonitoringTrusted = isInputMonitoringTrusted
        self.hasControllableExternalDisplay = hasControllableExternalDisplay
        self.resolveBrightnessTargetDisplayID = resolveBrightnessTargetDisplayID
        self.resolveVolumeTargetDisplayID = resolveVolumeTargetDisplayID
        self.onVolumeKeyBypassed = onVolumeKeyBypassed
        self.onCommand = onCommand
        self.onStatusChanged = onStatusChanged
        self.accessibilityNotificationCenter = accessibilityNotificationCenter
        self.workspaceNotificationCenter = workspaceNotificationCenter
        self.allowLiveSystemTapCreation = allowLiveSystemTapCreation
    }

    deinit {
        Self.teardownAllHandles(
            from: handlesBox,
            runtimeStateLock: runtimeStateLock,
            accessibilityCenter: accessibilityNotificationCenter,
            workspaceCenter: workspaceNotificationCenter
        )
    }

    /// Pure gate policy: installing or keeping an intercepting `.defaultTap` strictly requires live
    /// un-cached `AXIsProcessTrusted()` (`kTCCServiceAccessibility`, which in macOS TCC is the parent
    /// service governing `kTCCServicePostEvent`). Never gate on `CGPreflightPostEventAccess()` because
    /// CoreGraphics caches its launch-time boolean for the entire process lifetime and never updates
    /// after runtime grant or revocation.
    public nonisolated static func shouldPermitEventTap(
        accessibilityGranted: Bool,
        moduleEnabled: Bool,
        wantsAnyKey: Bool
    ) -> Bool {
        moduleEnabled && wantsAnyKey && accessibilityGranted
    }

    public func currentStatus() -> DisplayHotkeyStatus {
        let wantsAnyKey = configuration.interceptBrightnessKeys || configuration.interceptVolumeKeys
        let sigInfo = CodeSignatureInspector.current
        let (hasTap, tapLayer) = handlesBox.withLock {
            ($0.eventTap != nil, $0.activeTapLayerName)
        }
        let trusted = cachedAXGranted

        let summary: String
        if !moduleEnabled {
            summary = "未激活：显示器模块已停止"
        } else if !wantsAnyKey {
            summary = "未激活：亮度与音量接管开关均已关闭"
        } else if let layer = tapLayer, hasTap, trusted {
            summary = "已激活（\(layer) · 独立安全线程）"
        } else if !cachedAXGranted {
            summary = sigInfo.isAdHocSigned
                ? "未激活：当前临时签名版本未获辅助功能授权（请使用正式签名版并在「辅助功能」中勾选）"
                : "未激活：尚未授予「辅助功能」权限"
        } else {
            summary = "未激活：事件通道创建被拒（请在「系统设置 → 辅助功能」中移除旧项后重新添加 FORMA）"
        }

        return DisplayHotkeyStatus(
            isEventTapActive: hasTap && trusted,
            isHIDConsumerActive: false,
            accessibilityGranted: trusted,
            inputMonitoringGranted: cachedListenGranted,
            statusSummary: summary,
            lastCapturedKey: lastCapturedKeyText,
            capturedCount: capturedCount,
            bundlePath: sigInfo.bundlePath,
            codeSignatureSummary: sigInfo.summary,
            isAdHocSigned: sigInfo.isAdHocSigned
        )
    }

    public func requestInteractiveAccessibilityPrompt() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        applyConfiguration(configuration, moduleEnabled: moduleEnabled)
    }

    public func applyConfiguration(_ nextConfig: DisplayHotkeyConfiguration, moduleEnabled: Bool) {
        self.configuration = nextConfig
        self.moduleEnabled = moduleEnabled

        // Refresh live TCC checks strictly outside the EventTap hot path
        self.cachedAXGranted = isAccessibilityTrusted()
        self.cachedListenGranted = isInputMonitoringTrusted()

        let wantsAnyKey = nextConfig.interceptBrightnessKeys || nextConfig.interceptVolumeKeys
        let canRunTap = Self.shouldPermitEventTap(
            accessibilityGranted: cachedAXGranted,
            moduleEnabled: moduleEnabled,
            wantsAnyKey: wantsAnyKey
        )

        runtimeStateLock.withLock { state in
            state.isModuleEnabled = moduleEnabled
            state.hasVerifiedDualTrust = canRunTap
            state.interceptBrightnessKeys = nextConfig.interceptBrightnessKeys
            state.interceptVolumeKeys = nextConfig.interceptVolumeKeys
            if !canRunTap {
                state.deduplicator.reset()
                state.swallowedBrightnessKeys.removeAll()
            }
        }

        if moduleEnabled {
            installRevocationWatchdogsIfNeeded()
        } else {
            removeRevocationWatchdogs()
        }

        if canRunTap {
            let shouldCheckLiveTap = allowLiveSystemTapCreation && NSApp != nil
            let needsRecreateDisabledTap = handlesBox.withLock { state -> Bool in
                guard shouldCheckLiveTap, let existingTap = state.eventTap else {
                    return false
                }
                return !CGEvent.tapIsEnabled(tap: existingTap)
            }
            if needsRecreateDisabledTap {
                FormaLogger.display.warning("Existing CGEventTap found disabled during configuration sync; recreating cleanly")
                Self.tearDownTapOnly(from: handlesBox, runtimeStateLock: runtimeStateLock)
            }
            installSessionTapIfNeeded()
        } else {
            Self.tearDownTapOnly(from: handlesBox, runtimeStateLock: runtimeStateLock)
        }

        emitCurrentStatus()
    }

    /// Immediately re-verifies live un-cached `AXIsProcessTrusted()`.
    /// If Accessibility was revoked, synchronously destroys the `CGEventTap` so WindowServer never enters
    /// a `Sender is prohibited from synthesizing events` lockout state.
    public func verifyLiveTrustAndReconcile() {
        let liveAX = isAccessibilityTrusted()
        let liveListen = isInputMonitoringTrusted()
        let shouldCheckLiveTap = allowLiveSystemTapCreation && NSApp != nil
        let (hadTap, isTapEnabled) = handlesBox.withLock { state -> (Bool, Bool) in
            guard let existingTap = state.eventTap else {
                return (false, false)
            }
            let enabled = !shouldCheckLiveTap || CGEvent.tapIsEnabled(tap: existingTap)
            return (true, enabled)
        }
        let wantsAnyKey = configuration.interceptBrightnessKeys || configuration.interceptVolumeKeys
        let canRunTap = Self.shouldPermitEventTap(
            accessibilityGranted: liveAX,
            moduleEnabled: moduleEnabled,
            wantsAnyKey: wantsAnyKey
        )

        let trustChanged = (liveAX != cachedAXGranted) || (liveListen != cachedListenGranted)
        cachedAXGranted = liveAX
        cachedListenGranted = liveListen

        runtimeStateLock.withLock { state in
            state.hasVerifiedDualTrust = canRunTap
        }

        if !canRunTap {
            tapRecoveryRetryTask?.cancel()
            tapRecoveryRetryTask = nil
            if hadTap {
                FormaLogger.display.warning(
                    "Accessibility trust revoked (ax=\(liveAX)); immediately destroying CGEventTap for WindowServer safety"
                )
            }
            Self.tearDownTapOnly(from: handlesBox, runtimeStateLock: runtimeStateLock)
            if hadTap || trustChanged {
                emitCurrentStatus()
            }
            return
        }

        if !hadTap || !isTapEnabled {
            if hadTap && !isTapEnabled {
                FormaLogger.display.warning("Session CGEventTap was disabled externally; recreating cleanly")
                Self.tearDownTapOnly(from: handlesBox, runtimeStateLock: runtimeStateLock)
            }
            installSessionTapIfNeeded()
            if handlesBox.withLock({ $0.eventTap != nil }) {
                tapRecoveryRetryTask?.cancel()
                tapRecoveryRetryTask = nil
            }
            emitCurrentStatus()
        } else if trustChanged {
            emitCurrentStatus()
        }
    }

    public func stop() {
        delayedRevocationCheckTask?.cancel()
        delayedRevocationCheckTask = nil
        tapRecoveryRetryTask?.cancel()
        tapRecoveryRetryTask = nil
        moduleEnabled = false
        Self.teardownAllHandles(
            from: handlesBox,
            runtimeStateLock: runtimeStateLock,
            accessibilityCenter: accessibilityNotificationCenter,
            workspaceCenter: workspaceNotificationCenter
        )
        emitCurrentStatus()
    }

    /// Exposed for unit tests to verify revocation guard behavior without spawning real WindowServer Mach ports.
    internal var hasVerifiedDualTrustForTesting: Bool {
        runtimeStateLock.withLock { $0.hasVerifiedDualTrust }
    }

    /// Invokes the production `mediaKeyEventTapCallback` directly for unit tests without installing a WindowServer tap.
    /// Returns `true` if the event was swallowed (`nil`), or `false` if passed through to macOS native.
    internal func processEventViaCallbackForTesting(
        type: CGEventType,
        event: CGEvent,
        onBeforeCallback: () -> Void = {},
        onAfterCallback: () -> Void = {}
    ) -> Bool {
        let relay = ensureRelay()
        let userInfo = Unmanaged.passUnretained(relay).toOpaque()
        let dummyProxy = OpaquePointer(bitPattern: 0x1)!
        onBeforeCallback()
        defer { onAfterCallback() }
        let result = mediaKeyEventTapCallback(dummyProxy, type, event, userInfo)
        return result == nil
    }

    // MARK: - Event-Driven TCC Revocation Watchdogs (Zero Polling Timers)

    private func installRevocationWatchdogsIfNeeded() {
        let alreadyInstalled = handlesBox.withLock { $0.axNotificationObserver != nil }
        guard !alreadyInstalled else { return }

        let axObs = accessibilityNotificationCenter.addObserver(
            forName: Self.accessibilityChangedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleAccessibilitySystemNotification()
            }
        }

        let wsObs = workspaceNotificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                // Event-driven guard: whenever user switches apps (e.g. System Settings / Terminal),
                // immediately verify trust if a tap is active or if waiting for authorization.
                self?.verifyLiveTrustAndReconcile()
            }
        }

        let termObs = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stop()
            }
        }

        handlesBox.withLockUnchecked { state in
            state.axNotificationObserver = axObs
            state.workspaceActivationObserver = wsObs
            state.appTerminationObserver = termObs
        }
    }

    private func removeRevocationWatchdogs() {
        delayedRevocationCheckTask?.cancel()
        delayedRevocationCheckTask = nil
        tapRecoveryRetryTask?.cancel()
        tapRecoveryRetryTask = nil
        Self.removeWatchdogObservers(
            from: handlesBox,
            accessibilityCenter: accessibilityNotificationCenter,
            workspaceCenter: workspaceNotificationCenter
        )
    }

    private func handleAccessibilitySystemNotification() {
        verifyLiveTrustAndReconcile()
        // Follow up once after 300ms in case tccd finishes committing the revocation asynchronously
        delayedRevocationCheckTask?.cancel()
        delayedRevocationCheckTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.verifyLiveTrustAndReconcile()
        }
    }

    private func handleTapDisabledBySystem() {
        // Tear down first so an unverified tap can never linger, then re-install ONLY if live dual trust still holds
        Self.tearDownTapOnly(from: handlesBox, runtimeStateLock: runtimeStateLock)
        verifyLiveTrustAndReconcile()
        let needsRetry = allowLiveSystemTapCreation
            && NSApp != nil
            && handlesBox.withLock { $0.eventTap == nil }
            && moduleEnabled
            && (configuration.interceptBrightnessKeys || configuration.interceptVolumeKeys)
            && isAccessibilityTrusted()
        if needsRetry {
            tapRecoveryRetryTask?.cancel()
            tapRecoveryRetryTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                self?.verifyLiveTrustAndReconcile()
            }
        }
    }

    // MARK: - Session-Level Background CGEventTap Lifecycle (Never .cghidEventTap, Never Main Thread)

    private func ensureRelay() -> MediaKeyCallbackRelay {
        if let existing = handlesBox.withLock({ $0.relay }) {
            return existing
        }
        let created = MediaKeyCallbackRelay(
            runtimeStateLock: runtimeStateLock,
            hasControllableExternalDisplay: hasControllableExternalDisplay,
            resolveBrightnessTargetDisplayID: resolveBrightnessTargetDisplayID,
            resolveVolumeTargetDisplayID: resolveVolumeTargetDisplayID,
            onVolumeKeyBypassed: onVolumeKeyBypassed,
            onMatchedCommand: { [weak self] cmd, sourceDesc, preferredDisplayID in
                Task { @MainActor [weak self] in
                    self?.dispatchCapturedCommand(
                        cmd,
                        sourceDescription: sourceDesc,
                        preferredDisplayID: preferredDisplayID
                    )
                }
            },
            onTapDisabledBySystem: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.handleTapDisabledBySystem()
                }
            }
        )
        handlesBox.withLock { $0.relay = created }
        return created
    }

    private func installSessionTapIfNeeded() {
        let alreadyHasTap = handlesBox.withLock { $0.eventTap != nil }
        guard !alreadyHasTap, allowLiveSystemTapCreation, NSApp != nil else { return }

        // Double-check live un-cached AX trust right before creating the Mach port
        guard isAccessibilityTrusted() else {
            runtimeStateLock.withLock { $0.hasVerifiedDualTrust = false }
            return
        }

        let sysDefinedMask = CGEventMask(1) << CGEventMask(Self.nxEventSystemDefined)
        let keyDownMask = CGEventMask(1) << CGEventType.keyDown.rawValue
        let keyUpMask = CGEventMask(1) << CGEventType.keyUp.rawValue
        let mask = sysDefinedMask | keyDownMask | keyUpMask

        let relay = ensureRelay()
        let userInfo = Unmanaged.passUnretained(relay).toOpaque()

        // Strictly use `.cgSessionEventTap` (never `.cghidEventTap`) on a dedicated background RunLoop thread
        guard let sessionTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: mediaKeyEventTapCallback,
            userInfo: userInfo
        ), let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, sessionTap, 0) else {
            FormaLogger.display.warning("CGEvent.tapCreate(.cgSessionEventTap) returned nil")
            return
        }

        let worker = EventTapWorkerThread(tap: sessionTap, source: source, relay: relay)
        handlesBox.withLockUnchecked { state in
            state.eventTap = sessionTap
            state.runLoopSource = source
            state.workerThread = worker
            state.activeTapLayerName = "Session 会话事件流"
        }

        worker.startAndWaitUntilReady()
        FormaLogger.display.info("Installed session media key CGEventTap on dedicated background RunLoop thread")
    }

    private nonisolated static func tearDownTapOnly(
        from box: OSAllocatedUnfairLock<TapHardwareHandles>,
        runtimeStateLock: OSAllocatedUnfairLock<TapRuntimeState>
    ) {
        runtimeStateLock.withLock { state in
            state.hasVerifiedDualTrust = false
            state.deduplicator.reset()
            state.swallowedBrightnessKeys.removeAll()
        }

        let (tap, worker) = box.withLockUnchecked { state -> (CFMachPort?, EventTapWorkerThread?) in
            let t = state.eventTap
            let w = state.workerThread
            state.eventTap = nil
            state.runLoopSource = nil
            state.workerThread = nil
            state.activeTapLayerName = nil
            return (t, w)
        }

        if let worker {
            worker.stopImmediately()
        } else if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
    }

    private nonisolated static func removeWatchdogObservers(
        from box: OSAllocatedUnfairLock<TapHardwareHandles>,
        accessibilityCenter: NotificationCenter,
        workspaceCenter: NotificationCenter
    ) {
        let (axObs, wsObs, termObs) = box.withLockUnchecked { state -> (NSObjectProtocol?, NSObjectProtocol?, NSObjectProtocol?) in
            let a = state.axNotificationObserver
            let w = state.workspaceActivationObserver
            let t = state.appTerminationObserver
            state.axNotificationObserver = nil
            state.workspaceActivationObserver = nil
            state.appTerminationObserver = nil
            return (a, w, t)
        }

        if let axObs {
            accessibilityCenter.removeObserver(axObs)
        }
        if let wsObs {
            workspaceCenter.removeObserver(wsObs)
        }
        if let termObs {
            NotificationCenter.default.removeObserver(termObs)
        }
    }

    private nonisolated static func teardownAllHandles(
        from box: OSAllocatedUnfairLock<TapHardwareHandles>,
        runtimeStateLock: OSAllocatedUnfairLock<TapRuntimeState>,
        accessibilityCenter: NotificationCenter,
        workspaceCenter: NotificationCenter
    ) {
        removeWatchdogObservers(
            from: box,
            accessibilityCenter: accessibilityCenter,
            workspaceCenter: workspaceCenter
        )
        tearDownTapOnly(from: box, runtimeStateLock: runtimeStateLock)
        box.withLock { $0.relay = nil }
    }

    // MARK: - Command Dispatch & Cursor Screen Lookup

    private func dispatchCapturedCommand(
        _ command: MediaKeyCommand,
        sourceDescription: String,
        preferredDisplayID: UInt32? = nil
    ) {
        let resolvedDisplayID = preferredDisplayID ?? Self.displayIDUnderCursor()
        capturedCount += 1

        let timestamp = Self.timestampFormatter.string(from: Date())
        lastCapturedKeyText = "\(timestamp) · \(command.shortLabel) [\(sourceDescription)]"

        onCommand(command, resolvedDisplayID)
        emitCurrentStatus()
    }

    private func emitCurrentStatus() {
        onStatusChanged(currentStatus())
    }

    public static func displayIDUnderCursor() -> UInt32? {
        guard NSApp != nil else { return nil }
        let mouseLocation = NSEvent.mouseLocation
        let screenNumberKey = NSDeviceDescriptionKey("NSScreenNumber")

        if let hoveredScreen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) }),
           let id = (hoveredScreen.deviceDescription[screenNumberKey] as? NSNumber)?.uint32Value {
            return id
        }

        if let mainScreen = NSScreen.main,
           let id = (mainScreen.deviceDescription[screenNumberKey] as? NSNumber)?.uint32Value {
            return id
        }

        return nil
    }
}
