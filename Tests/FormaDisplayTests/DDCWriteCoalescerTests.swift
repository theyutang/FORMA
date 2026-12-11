import FormaCore
import FormaDisplay
import Testing

private actor WriteRecorder {
    struct Entry: Sendable, Equatable {
        let displayID: UInt32
        let code: VCPFeatureCode
        let value: UInt16
    }

    private(set) var entries: [Entry] = []

    func record(displayID: UInt32, code: VCPFeatureCode, value: UInt16) {
        entries.append(Entry(displayID: displayID, code: code, value: value))
    }
}

@Suite("DDC Slider Write Coalescing & Throttling")
struct DDCWriteCoalescerTests {
    @Test("Coalesces rapid burst of slider updates while preserving exact final value")
    func coalescesBurstWrites() async throws {
        let recorder = WriteRecorder()
        let coalescer = DDCWriteCoalescer(minInterval: .milliseconds(45)) { displayID, code, value in
            await recorder.record(displayID: displayID, code: code, value: value)
        }

        await withThrowingTaskGroup(of: Void.self) { group in
            for step in 1...25 {
                let raw = UInt16(step * 4)
                group.addTask {
                    try await coalescer.submit(displayID: 101, code: .brightness, rawValue: raw)
                }
                // Simulate 120Hz UI drag ticks (~2ms apart)
                try? await Task.sleep(for: .milliseconds(2))
            }
        }

        let recorded = await recorder.entries
        #expect(!recorded.isEmpty)
        #expect(recorded.count < 10)
        #expect(recorded.last?.value == 100)
    }

    @Test("Independent VCP codes do not overwrite each other's pending values")
    func independentSlotsPreserved() async throws {
        let recorder = WriteRecorder()
        let coalescer = DDCWriteCoalescer(minInterval: .milliseconds(20)) { displayID, code, value in
            await recorder.record(displayID: displayID, code: code, value: value)
        }

        async let writeBrightness: Void = coalescer.submit(displayID: 1, code: .brightness, rawValue: 80)
        async let writeVolume: Void = coalescer.submit(displayID: 1, code: .speakerVolume, rawValue: 35)
        _ = try await (writeBrightness, writeVolume)

        let entries = await recorder.entries
        #expect(entries.contains(.init(displayID: 1, code: .brightness, value: 80)))
        #expect(entries.contains(.init(displayID: 1, code: .speakerVolume, value: 35)))
    }
}
