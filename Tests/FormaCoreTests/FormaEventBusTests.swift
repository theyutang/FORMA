import FormaCore
import Testing

@Suite("FormaEventBus")
struct FormaEventBusTests {
    @Test("Delivers events to multiple subscribers in order")
    func deliversEventsToMultipleSubscribersInOrder() async {
        let bus = FormaEventBus()
        let streamA = await bus.subscribe()
        let streamB = await bus.subscribe()

        #expect(await bus.subscriberCount == 2)

        let expected: [FormaEvent] = [
            .displayTopologyChanged,
            .defaultAudioOutputChanged(deviceUID: "studio-bt-speaker"),
            .powerAssertionChanged(isPreventingSleep: true),
            .systemWillSleep,
            .systemDidWake
        ]

        let readerA = Task<[FormaEvent], Never> {
            var collected: [FormaEvent] = []
            for await event in streamA {
                collected.append(event)
                if collected.count == expected.count { break }
            }
            return collected
        }

        let readerB = Task<[FormaEvent], Never> {
            var collected: [FormaEvent] = []
            for await event in streamB {
                collected.append(event)
                if collected.count == expected.count { break }
            }
            return collected
        }

        for event in expected {
            await bus.publish(event)
        }

        let receivedA = await readerA.value
        let receivedB = await readerB.value

        #expect(receivedA == expected)
        #expect(receivedB == expected)
    }

    @Test("Cleans up subscriber when stream finishes or consumer cancels")
    func cleansUpSubscriberWhenConsumerCancels() async {
        let bus = FormaEventBus()
        let stream = await bus.subscribe()
        #expect(await bus.subscriberCount == 1)

        let consumer = Task {
            for await _ in stream {
                if Task.isCancelled { break }
            }
        }

        consumer.cancel()
        await consumer.value

        // Allow onTermination cleanup task to execute
        for _ in 0..<20 {
            if await bus.subscriberCount == 0 {
                break
            }
            try? await Task.sleep(for: .milliseconds(10))
        }

        #expect(await bus.subscriberCount == 0)
    }

    @Test("finishAll terminates active streams and resets subscriber count")
    func finishAllTerminatesStreams() async {
        let bus = FormaEventBus()
        let stream = await bus.subscribe()
        #expect(await bus.subscriberCount == 1)

        let consumer = Task<Int, Never> {
            var count = 0
            for await _ in stream {
                count += 1
            }
            return count
        }

        await bus.publish(.displayTopologyChanged)
        await bus.finishAll()

        let count = await consumer.value
        #expect(count == 1)
        #expect(await bus.subscriberCount == 0)
    }
}
