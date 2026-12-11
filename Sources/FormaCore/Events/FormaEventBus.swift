import Foundation

public enum FormaEvent: Sendable, Equatable {
    case capabilitiesUpdated(HardwareCapabilities)
    case displayTopologyChanged
    case defaultAudioOutputChanged(deviceUID: String?)
    case thermalStateChanged(ThermalControlMode)
    case powerAssertionChanged(isPreventingSleep: Bool)
    case systemWillSleep
    case systemDidWake
    case moduleStateChanged(FormaModuleID, ModuleRuntimeState)
}

public actor FormaEventBus {
    private var subscribers: [UUID: AsyncStream<FormaEvent>.Continuation] = [:]

    public init() {}

    public var subscriberCount: Int {
        subscribers.count
    }

    public func subscribe(
        bufferingPolicy: AsyncStream<FormaEvent>.Continuation.BufferingPolicy = .bufferingNewest(64)
    ) -> AsyncStream<FormaEvent> {
        let subscriberID = UUID()
        var capturedContinuation: AsyncStream<FormaEvent>.Continuation?

        let stream = AsyncStream<FormaEvent>(bufferingPolicy: bufferingPolicy) { continuation in
            capturedContinuation = continuation
        }

        if let continuation = capturedContinuation {
            subscribers[subscriberID] = continuation
            continuation.onTermination = { @Sendable [weak self] _ in
                Task {
                    await self?.removeSubscriber(id: subscriberID)
                }
            }
        }

        return stream
    }

    public func publish(_ event: FormaEvent) {
        for continuation in subscribers.values {
            continuation.yield(event)
        }
    }

    public func finishAll() {
        let active = subscribers.values
        subscribers.removeAll()
        for continuation in active {
            continuation.finish()
        }
    }

    private func removeSubscriber(id: UUID) {
        subscribers.removeValue(forKey: id)
    }
}
