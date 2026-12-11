import FormaCore
import Foundation

public enum DisplaySliderField: String, Hashable, Sendable {
    case brightness
    case contrast
    case volume
}

public enum SliderSlotTarget: Hashable, Sendable {
    case display(displayID: UInt32, field: DisplaySliderField)
    case audioDevice(uid: String, direction: AudioDeviceDirection)
    case appChannel(pid: Int32)
}

public struct SliderSlotKey: Hashable, Sendable {
    public let target: SliderSlotTarget

    public init(target: SliderSlotTarget) {
        self.target = target
    }

    public init(displayID: UInt32, field: DisplaySliderField) {
        self.target = .display(displayID: displayID, field: field)
    }

    public static func audioDevice(
        uid: String,
        direction: AudioDeviceDirection = .output
    ) -> SliderSlotKey {
        SliderSlotKey(target: .audioDevice(uid: uid, direction: direction))
    }

    public static func appChannel(pid: Int32) -> SliderSlotKey {
        SliderSlotKey(target: .appChannel(pid: pid))
    }
}

@MainActor
public final class SliderSendCoordinator {
    public typealias SendAction = @MainActor (SliderSlotKey, Double) async -> Void
    public typealias MinIntervalProvider = @MainActor (SliderSlotKey) -> Duration
    public typealias DedupeQuantumProvider = @MainActor (SliderSlotKey) -> Double

    private let settleDuration: Duration
    private let minIntervalProvider: MinIntervalProvider?
    private let dedupeQuantumProvider: DedupeQuantumProvider?
    private let sender: SendAction

    private var pendingValues: [SliderSlotKey: Double] = [:]
    private var latestSubmittedValues: [SliderSlotKey: Double] = [:]
    private var lastSentAtByKey: [SliderSlotKey: ContinuousClock.Instant] = [:]
    private var lastSentQuantumByKey: [SliderSlotKey: Double] = [:]
    private var activeDrainTasks: [SliderSlotKey: Task<Void, Never>] = [:]
    private var activelyEditingKeys: Set<SliderSlotKey> = []
    private var cooldownUntilByKey: [SliderSlotKey: ContinuousClock.Instant] = [:]

    public init(
        settleDuration: Duration = .milliseconds(350),
        minIntervalProvider: MinIntervalProvider? = nil,
        dedupeQuantumProvider: DedupeQuantumProvider? = nil,
        sender: @escaping SendAction
    ) {
        self.settleDuration = settleDuration
        self.minIntervalProvider = minIntervalProvider
        self.dedupeQuantumProvider = dedupeQuantumProvider
        self.sender = sender
    }

    public func setEditing(_ isEditing: Bool, for key: SliderSlotKey) {
        if isEditing {
            if !activelyEditingKeys.contains(key) {
                lastSentQuantumByKey.removeValue(forKey: key)
            }
            activelyEditingKeys.insert(key)
        } else {
            activelyEditingKeys.remove(key)
            cooldownUntilByKey[key] = ContinuousClock.now.advanced(by: settleDuration)
        }
    }

    public func submit(_ value: Double, for key: SliderSlotKey) {
        guard value.isFinite else { return }
        let clamped = min(max(value, 0.0), 1.0)
        latestSubmittedValues[key] = clamped
        pendingValues[key] = clamped
        cooldownUntilByKey[key] = ContinuousClock.now.advanced(by: settleDuration)

        guard activeDrainTasks[key] == nil else {
            return
        }

        activeDrainTasks[key] = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.activeDrainTasks[key] = nil
                self.cooldownUntilByKey[key] = ContinuousClock.now.advanced(by: self.settleDuration)
                if !self.activelyEditingKeys.contains(key) {
                    self.lastSentQuantumByKey.removeValue(forKey: key)
                }
            }

            while self.pendingValues[key] != nil {
                guard !Task.isCancelled else { break }

                let minInterval = self.minIntervalProvider?(key) ?? .zero
                if minInterval > .zero, let lastSent = self.lastSentAtByKey[key] {
                    let elapsed = lastSent.duration(to: .now)
                    if elapsed < minInterval {
                        try? await Task.sleep(for: minInterval - elapsed)
                        guard !Task.isCancelled else { break }
                    }
                }

                // Always pull the freshest value accumulated during any pacing sleep.
                guard let rawValue = self.pendingValues.removeValue(forKey: key) else {
                    break
                }

                let quantum = self.dedupeQuantumProvider?(key) ?? 0.0
                let effectiveValue: Double
                if quantum > 0.0 {
                    let quantized = min(max((rawValue / quantum).rounded() * quantum, 0.0), 1.0)
                    if let prevQuantized = self.lastSentQuantumByKey[key],
                       abs(prevQuantized - quantized) < 1e-6 {
                        continue
                    }
                    effectiveValue = quantized
                    self.lastSentQuantumByKey[key] = quantized
                } else {
                    effectiveValue = rawValue
                }

                self.lastSentAtByKey[key] = .now
                await self.sender(key, effectiveValue)
            }
        }
    }

    public func isActivelyEditing(_ key: SliderSlotKey) -> Bool {
        activelyEditingKeys.contains(key)
    }

    public func hasInFlightWork(_ key: SliderSlotKey) -> Bool {
        activelyEditingKeys.contains(key)
            || activeDrainTasks[key] != nil
            || pendingValues[key] != nil
    }

    public func isShielded(_ key: SliderSlotKey) -> Bool {
        if hasInFlightWork(key) {
            return true
        }
        if let until = cooldownUntilByKey[key], ContinuousClock.now < until {
            return true
        }
        return false
    }

    public func shieldedValue(for key: SliderSlotKey) -> Double? {
        guard isShielded(key) else { return nil }
        return latestSubmittedValues[key]
    }

    public func clearCooldownIfReleased(for key: SliderSlotKey) {
        guard !hasInFlightWork(key) else { return }
        cooldownUntilByKey.removeValue(forKey: key)
        latestSubmittedValues.removeValue(forKey: key)
        lastSentQuantumByKey.removeValue(forKey: key)
    }

    public func cancel(for key: SliderSlotKey) {
        pendingValues.removeValue(forKey: key)
        latestSubmittedValues.removeValue(forKey: key)
        lastSentAtByKey.removeValue(forKey: key)
        lastSentQuantumByKey.removeValue(forKey: key)
        activelyEditingKeys.remove(key)
        cooldownUntilByKey.removeValue(forKey: key)
        if let task = activeDrainTasks.removeValue(forKey: key) {
            task.cancel()
        }
    }

    public func clearAllShields() {
        activelyEditingKeys.removeAll()
        cooldownUntilByKey.removeAll()
        latestSubmittedValues.removeAll()
        lastSentQuantumByKey.removeAll()
    }

    public func cancelAll() {
        pendingValues.removeAll()
        latestSubmittedValues.removeAll()
        lastSentAtByKey.removeAll()
        lastSentQuantumByKey.removeAll()
        activelyEditingKeys.removeAll()
        cooldownUntilByKey.removeAll()
        for task in activeDrainTasks.values {
            task.cancel()
        }
        activeDrainTasks.removeAll()
    }
}
