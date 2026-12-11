import CoreGraphics
import FormaCore
import Foundation
import os

private final class HotplugCallbackRelay: @unchecked Sendable {
    let onTrigger: @Sendable () -> Void

    init(onTrigger: @escaping @Sendable () -> Void) {
        self.onTrigger = onTrigger
    }
}

private let displayReconfigurationCallback: CGDisplayReconfigurationCallBack = { _, flags, userInfo in
    guard !flags.contains(.beginConfigurationFlag), let userInfo else {
        return
    }
    let relay = Unmanaged<HotplugCallbackRelay>.fromOpaque(userInfo).takeUnretainedValue()
    relay.onTrigger()
}

private struct HotplugCleanupState: @unchecked Sendable {
    var relay: HotplugCallbackRelay?
    var debounceTask: Task<Void, Never>?
    var isRegistered = false
}

@MainActor
public final class DisplayHotplugMonitor {
    private let debounceDuration: Duration
    private let onTopologyChanged: @Sendable () async -> Void
    private let stateBox = OSAllocatedUnfairLock(initialState: HotplugCleanupState())

    public init(
        debounceDuration: Duration = .milliseconds(450),
        onTopologyChanged: @escaping @Sendable () async -> Void
    ) {
        self.debounceDuration = debounceDuration
        self.onTopologyChanged = onTopologyChanged
    }

    deinit {
        Self.teardown(stateBox: stateBox)
    }

    public func start() {
        let alreadyRegistered = stateBox.withLock { $0.isRegistered }
        guard !alreadyRegistered else { return }

        let callbackRelay = HotplugCallbackRelay { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleDebouncedRefresh()
            }
        }
        let pointer = Unmanaged.passUnretained(callbackRelay).toOpaque()
        let status = CGDisplayRegisterReconfigurationCallback(displayReconfigurationCallback, pointer)
        if status == .success {
            stateBox.withLock { state in
                state.relay = callbackRelay
                state.isRegistered = true
            }
            FormaLogger.display.info("Registered CGDisplay hotplug callback")
        } else {
            FormaLogger.display.error("Failed to register hotplug callback: \(status.rawValue)")
        }
    }

    public func stop() {
        Self.teardown(stateBox: stateBox)
    }

    private func scheduleDebouncedRefresh() {
        let waitDuration = debounceDuration
        let handler = onTopologyChanged

        stateBox.withLock { state in
            state.debounceTask?.cancel()
            state.debounceTask = Task {
                try? await Task.sleep(for: waitDuration)
                guard !Task.isCancelled else { return }
                await handler()
            }
        }
    }

    private nonisolated static func teardown(stateBox: OSAllocatedUnfairLock<HotplugCleanupState>) {
        let extracted = stateBox.withLock { state -> (HotplugCallbackRelay?, Bool, Task<Void, Never>?) in
            let relay = state.relay
            let wasRegistered = state.isRegistered
            let task = state.debounceTask
            state.relay = nil
            state.isRegistered = false
            state.debounceTask = nil
            return (relay, wasRegistered, task)
        }

        extracted.2?.cancel()
        if extracted.1, let relay = extracted.0 {
            let pointer = Unmanaged.passUnretained(relay).toOpaque()
            CGDisplayRemoveReconfigurationCallback(displayReconfigurationCallback, pointer)
            FormaLogger.display.info("Removed CGDisplay hotplug callback")
        }
    }
}
