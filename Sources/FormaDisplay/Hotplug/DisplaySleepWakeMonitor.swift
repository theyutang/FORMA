import AppKit
import FormaCore
import Foundation
import os

private struct SleepWakeCleanupState: @unchecked Sendable {
    var observers: [NSObjectProtocol] = []
    var recoveryTask: Task<Void, Never>?
}

@MainActor
public final class DisplaySleepWakeMonitor {
    private let wakeRecoveryDelay: Duration
    private let notificationCenter: NotificationCenter
    private let onWillSleep: @Sendable () async -> Void
    private let onDidWake: @Sendable () async -> Void
    private let stateBox = OSAllocatedUnfairLock(initialState: SleepWakeCleanupState())

    public init(
        wakeRecoveryDelay: Duration = .milliseconds(1500),
        notificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        onWillSleep: @escaping @Sendable () async -> Void = {},
        onDidWake: @escaping @Sendable () async -> Void
    ) {
        self.wakeRecoveryDelay = wakeRecoveryDelay
        self.notificationCenter = notificationCenter
        self.onWillSleep = onWillSleep
        self.onDidWake = onDidWake
    }

    deinit {
        Self.teardown(stateBox: stateBox, center: notificationCenter)
    }

    public func start() {
        let alreadyStarted = stateBox.withLock { !$0.observers.isEmpty }
        guard !alreadyStarted else { return }

        let sleepObs = notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleWillSleep()
            }
        }

        let wakeObs = notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.scheduleWakeRecovery()
            }
        }

        let screensWakeObs = notificationCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.scheduleWakeRecovery()
            }
        }

        stateBox.withLockUnchecked { state in
            state.observers = [sleepObs, wakeObs, screensWakeObs]
        }
        FormaLogger.display.info("Registered NSWorkspace sleep/screen-wake recovery observers")
    }

    public func stop() {
        Self.teardown(stateBox: stateBox, center: notificationCenter)
    }

    private func handleWillSleep() {
        stateBox.withLock { state in
            state.recoveryTask?.cancel()
            state.recoveryTask = nil
        }
        let handler = onWillSleep
        Task {
            await handler()
        }
    }

    private func scheduleWakeRecovery() {
        let delay = wakeRecoveryDelay
        let handler = onDidWake

        stateBox.withLock { state in
            state.recoveryTask?.cancel()
            state.recoveryTask = Task {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                await handler()
            }
        }
    }

    private nonisolated static func teardown(
        stateBox: OSAllocatedUnfairLock<SleepWakeCleanupState>,
        center: NotificationCenter
    ) {
        let (observers, task) = stateBox.withLockUnchecked { state -> ([NSObjectProtocol], Task<Void, Never>?) in
            let obs = state.observers
            let recovery = state.recoveryTask
            state.observers.removeAll()
            state.recoveryTask = nil
            return (obs, recovery)
        }

        task?.cancel()
        for obs in observers {
            center.removeObserver(obs)
        }
    }
}
