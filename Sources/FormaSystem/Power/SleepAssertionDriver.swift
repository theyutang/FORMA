import AppKit
import FormaCore
import Foundation
import IOKit
import IOKit.pwr_mgt
import os

public struct RunningApplicationSnapshot: Sendable, Equatable {
    public let pid: Int32
    public let bundleID: String
    public let localizedName: String

    public init(pid: Int32, bundleID: String, localizedName: String) {
        self.pid = pid
        self.bundleID = bundleID
        self.localizedName = localizedName
    }
}

public struct SleepAssertionDriver: Sendable {
    public var createAssertion: @Sendable (_ mode: SleepAssertionMode, _ reason: String) throws -> IOPMAssertionID
    public var releaseAssertion: @Sendable (_ assertionID: IOPMAssertionID) -> IOReturn
    public var readRunningApplications: @Sendable () -> [RunningApplicationSnapshot]
    public var now: @Sendable () -> Date

    public init(
        createAssertion: @escaping @Sendable (_ mode: SleepAssertionMode, _ reason: String) throws -> IOPMAssertionID,
        releaseAssertion: @escaping @Sendable (_ assertionID: IOPMAssertionID) -> IOReturn,
        readRunningApplications: @escaping @Sendable () -> [RunningApplicationSnapshot],
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.createAssertion = createAssertion
        self.releaseAssertion = releaseAssertion
        self.readRunningApplications = readRunningApplications
        self.now = now
    }

    public static let live = SleepAssertionDriver(
        createAssertion: { mode, reason in
            let assertionType: String
            switch mode {
            case .inactive:
                throw FormaError.invalidParameter("inactive 模式无需创建 IOPMAssertion")
            case .preventIdleSleep:
                assertionType = kIOPMAssertionTypePreventUserIdleSystemSleep as String
            case .preventDisplaySleep:
                assertionType = kIOPMAssertionTypePreventUserIdleDisplaySleep as String
            }

            var assertionID = IOPMAssertionID(kIOPMNullAssertionID)
            let kr = IOPMAssertionCreateWithName(
                assertionType as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                reason as CFString,
                &assertionID
            )
            guard kr == kIOReturnSuccess, assertionID != IOPMAssertionID(kIOPMNullAssertionID) else {
                throw FormaError.hardwareIOFailed(
                    component: "IOPMAssertion",
                    code: kr,
                    message: "无法创建系统电源防休眠断言（mode=\(mode.rawValue)）"
                )
            }
            return assertionID
        },
        releaseAssertion: { assertionID in
            guard assertionID != IOPMAssertionID(kIOPMNullAssertionID) else {
                return kIOReturnSuccess
            }
            return IOPMAssertionRelease(assertionID)
        },
        readRunningApplications: {
            NSWorkspace.shared.runningApplications.compactMap { app in
                guard !app.isTerminated,
                      let bundleID = app.bundleIdentifier,
                      !bundleID.isEmpty
                else {
                    return nil
                }
                let name = app.localizedName ?? bundleID
                return RunningApplicationSnapshot(
                    pid: app.processIdentifier,
                    bundleID: bundleID,
                    localizedName: name
                )
            }
        }
    )
}

public final class ActiveAssertionHandleGuard: Sendable {
    private struct State: Sendable {
        var activeAssertionID: IOPMAssertionID?
        var activeMode: SleepAssertionMode = .inactive
        var isTerminated = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let driver: SleepAssertionDriver

    public init(driver: SleepAssertionDriver) {
        self.driver = driver
    }

    deinit {
        releaseImmediately(markTerminated: true)
    }

    public var hasActiveHandle: Bool {
        lock.withLock { $0.activeAssertionID != nil }
    }

    public var activeMode: SleepAssertionMode {
        lock.withLock { $0.activeMode }
    }

    public var isTerminated: Bool {
        lock.withLock { $0.isTerminated }
    }

    public func resumeAcceptingAssertions() {
        lock.withLock { $0.isTerminated = false }
    }

    /// Acquires/replaces or releases the underlying `IOPMAssertionID` without holding the unfair lock across IOKit IPC.
    public func transition(to targetMode: SleepAssertionMode, reason: String) throws -> Bool {
        let current = lock.withLock { $0 }
        if current.isTerminated {
            return false
        }
        if current.activeMode == targetMode {
            if targetMode == .inactive && current.activeAssertionID == nil {
                return false
            }
            if targetMode != .inactive && current.activeAssertionID != nil {
                return false
            }
        }

        if targetMode == .inactive {
            let previousID = lock.withLock { state -> IOPMAssertionID? in
                let old = state.activeAssertionID
                state.activeAssertionID = nil
                state.activeMode = .inactive
                return old
            }
            if let previousID {
                let kr = driver.releaseAssertion(previousID)
                FormaLogger.system.info("Released IOPMAssertion id=\(previousID) (kr=\(kr))")
                return true
            }
            return false
        }

        // Acquire new assertion outside lock first so there is zero gap and zero lock contention
        let newID = try driver.createAssertion(targetMode, reason)

        let swapOutcome = lock.withLock { state -> (accepted: Bool, oldIDToRelease: IOPMAssertionID?) in
            if state.isTerminated {
                return (false, nil)
            }
            let old = state.activeAssertionID
            state.activeAssertionID = newID
            state.activeMode = targetMode
            return (true, old)
        }

        if !swapOutcome.accepted {
            _ = driver.releaseAssertion(newID)
            return false
        }

        if let oldID = swapOutcome.oldIDToRelease {
            _ = driver.releaseAssertion(oldID)
        }

        FormaLogger.system.info(
            "Acquired IOPMAssertion id=\(newID) mode=\(targetMode.rawValue, privacy: .public)"
        )
        return true
    }

    /// Synchronous, nonisolated emergency/teardown release safe to call from `stop()`, `deinit`, and `applicationWillTerminate`.
    @discardableResult
    public func releaseImmediately(markTerminated: Bool) -> Bool {
        let extractedID = lock.withLock { state -> IOPMAssertionID? in
            if markTerminated {
                state.isTerminated = true
            }
            let old = state.activeAssertionID
            state.activeAssertionID = nil
            state.activeMode = .inactive
            return old
        }

        if let extractedID {
            let kr = driver.releaseAssertion(extractedID)
            FormaLogger.system.info(
                "Synchronously released IOPMAssertion id=\(extractedID) (kr=\(kr), terminated=\(markTerminated))"
            )
            return true
        }
        return false
    }
}
