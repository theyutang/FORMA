import FormaCore
import Foundation

public actor DDCWriteCoalescer {
    private struct SlotKey: Hashable, Sendable {
        let displayID: UInt32
        let code: VCPFeatureCode
    }

    public typealias WriteHandler = @Sendable (UInt32, VCPFeatureCode, UInt16) async throws -> Void

    private let minInterval: Duration
    private let writer: WriteHandler

    private var pendingValues: [SlotKey: UInt16] = [:]
    private var activeTasks: [SlotKey: Task<Void, any Error>] = [:]
    private var lastWriteFinishedAt: [SlotKey: ContinuousClock.Instant] = [:]

    public init(
        minInterval: Duration = .milliseconds(50),
        writer: @escaping WriteHandler
    ) {
        self.minInterval = minInterval
        self.writer = writer
    }

    public func submit(displayID: UInt32, code: VCPFeatureCode, rawValue: UInt16) async throws {
        let key = SlotKey(displayID: displayID, code: code)
        pendingValues[key] = rawValue

        if let existingTask = activeTasks[key] {
            do {
                try await existingTask.value
            } catch is CancellationError {
                return
            }
            return
        }

        let drainTask = Task { [weak self] in
            guard let self else { return }
            try await self.drainLoop(for: key)
        }
        activeTasks[key] = drainTask

        do {
            try await drainTask.value
        } catch is CancellationError {
            return
        }
    }

    /// Cancels any queued value for `(displayID, code)`, cancels cooldown sleep on any active drain task,
    /// and awaits any already-in-flight write so subsequent operations (e.g. `setMuted(true)`) cannot be overwritten.
    public func cancelAndDrain(displayID: UInt32, code: VCPFeatureCode) async {
        let key = SlotKey(displayID: displayID, code: code)
        pendingValues.removeValue(forKey: key)
        if let task = activeTasks[key] {
            task.cancel()
            _ = try? await task.value
            activeTasks[key] = nil
        }
    }

    public func cancelAll() {
        pendingValues.removeAll()
        for task in activeTasks.values {
            task.cancel()
        }
        activeTasks.removeAll()
    }

    private func drainLoop(for key: SlotKey) async throws {
        defer {
            activeTasks[key] = nil
        }

        while let targetValue = pendingValues.removeValue(forKey: key) {
            try Task.checkCancellation()

            if let last = lastWriteFinishedAt[key] {
                let elapsed = last.duration(to: ContinuousClock.now)
                if elapsed < minInterval {
                    try await Task.sleep(for: minInterval - elapsed)
                    try Task.checkCancellation()
                    if let newerValue = pendingValues.removeValue(forKey: key) {
                        try await writer(key.displayID, key.code, newerValue)
                        lastWriteFinishedAt[key] = ContinuousClock.now
                        continue
                    }
                }
            }

            try Task.checkCancellation()
            try await writer(key.displayID, key.code, targetValue)
            lastWriteFinishedAt[key] = ContinuousClock.now
        }
    }
}
