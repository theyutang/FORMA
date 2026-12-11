import FormaCore
import FormaDisplay
import Foundation
import Testing

private actor MockDDCTransport: DDCTransport {
    struct WriteRecord: Sendable, Equatable {
        let displayID: UInt32
        let code: VCPFeatureCode
        let raw: UInt16
    }

    var matchedDisplayIDs: Set<UInt32>
    var repliesByDisplayAndCode: [UInt32: [VCPFeatureCode: Result<DDCVCPReply, FormaError>]]
    private(set) var writtenValues: [WriteRecord] = []

    init(
        matchedDisplayIDs: Set<UInt32>,
        repliesByDisplayAndCode: [UInt32: [VCPFeatureCode: Result<DDCVCPReply, FormaError>]]
    ) {
        self.matchedDisplayIDs = matchedDisplayIDs
        self.repliesByDisplayAndCode = repliesByDisplayAndCode
    }

    func refreshServiceMap(externalDisplayIDs: [UInt32]) async {}

    func hasMatchedService(for displayID: UInt32) async -> Bool {
        matchedDisplayIDs.contains(displayID)
    }

    func readVCP(_ code: VCPFeatureCode, for displayID: UInt32) async throws -> DDCVCPReply {
        guard let result = repliesByDisplayAndCode[displayID]?[code] else {
            throw FormaError.hardwareIOFailed(component: "MockDDC", code: -1, message: "No response")
        }
        return try result.get()
    }

    func writeVCP(_ code: VCPFeatureCode, rawValue: UInt16, for displayID: UInt32) async throws {
        writtenValues.append(WriteRecord(displayID: displayID, code: code, raw: rawValue))
    }

    func clearWrites() {
        writtenValues.removeAll()
    }
}

@Suite("FormaDisplayModule Hardware DDC, Sub-Zero Opt-In & 0x8D Sync")
struct FormaDisplayModuleTests {
    @Test("Pure hardware brightness by default, opt-in sub-zero toggle, and 0% volume syncs 0x8D mute")
    func pureHardwareBrightnessAnd0x8DVolumeSync() async throws {
        let qsnDisplay = DisplayCapability(
            id: 42,
            name: "External 4K Display",
            isBuiltIn: false,
            isMain: true,
            pixelWidth: 3840,
            pixelHeight: 2160,
            logicalWidth: 1920,
            logicalHeight: 1080,
            refreshRateHz: 120.0,
            controlMode: .unprobed
        )

        let replies: [VCPFeatureCode: Result<DDCVCPReply, FormaError>] = [
            .brightness: .success(.init(vcpCode: 0x10, resultCode: 0, vcpType: 0, maxValue: 100, currentValue: 87)),
            .contrast: .success(.init(vcpCode: 0x12, resultCode: 0, vcpType: 0, maxValue: 100, currentValue: 50)),
            .speakerVolume: .success(.init(vcpCode: 0x62, resultCode: 0, vcpType: 0, maxValue: 100, currentValue: 56)),
            .audioMute: .success(.init(vcpCode: 0x8D, resultCode: 0, vcpType: 0, maxValue: 2, currentValue: 2)),
            .inputSource: .success(.init(vcpCode: 0x60, resultCode: 0, vcpType: 0, maxValue: 0, currentValue: 0x12))
        ]

        let transport = MockDDCTransport(
            matchedDisplayIDs: [42],
            repliesByDisplayAndCode: [42: replies]
        )

        let isolatedDefaults = UserDefaults(suiteName: "com.forma.tests.module1.\(UUID().uuidString)")!
        let module = FormaDisplayModule(
            transport: transport,
            coalesceInterval: .milliseconds(5),
            userDefaults: isolatedDefaults,
            enumerateOnlineDisplays: { [qsnDisplay] },
            isAccessibilityTrusted: { false },
            isInputMonitoringTrusted: { false }
        )

        await module.updateHotkeyConfiguration(
            DisplayHotkeyConfiguration(
                interceptBrightnessKeys: true,
                interceptVolumeKeys: false,
                allowSubZeroSoftwareDimming: false,
                osdStyle: .liquidGlassCapsule
            )
        )
        try await module.start()

        // 1. Default pure hardware DDC: 10% slider writes raw 10 with zero sub-zero flag
        try await module.setBrightness(0.10, for: 42)
        let pureSnap = try await module.readState(for: 42)
        #expect(pureSnap.isSubZeroDimmingActive == false)
        #expect(pureSnap.hardwareBrightnessRaw == 10)
        let writes1 = await transport.writtenValues
        #expect(writes1.last == .init(displayID: 42, code: .brightness, raw: 10))

        // 2. Opt-in allowSubZeroSoftwareDimming = true -> < 25% pins hardware 0x10 at 0 & sets sub-zero active
        await transport.clearWrites()
        await module.updateHotkeyConfiguration(
            DisplayHotkeyConfiguration(
                interceptBrightnessKeys: true,
                interceptVolumeKeys: false,
                allowSubZeroSoftwareDimming: true,
                osdStyle: .liquidGlassCapsule
            )
        )
        try await module.setBrightness(0.10, for: 42)
        let subZeroSnap = try await module.readState(for: 42)
        #expect(subZeroSnap.isSubZeroDimmingActive == true)
        #expect(subZeroSnap.hardwareBrightnessRaw == 0)
        let writesSubZero = await transport.writtenValues
        #expect(writesSubZero.last == .init(displayID: 42, code: .brightness, raw: 0))

        // Turning off allowSubZeroSoftwareDimming immediately clears isSubZeroDimmingActive
        await module.updateHotkeyConfiguration(
            DisplayHotkeyConfiguration(
                interceptBrightnessKeys: true,
                interceptVolumeKeys: false,
                allowSubZeroSoftwareDimming: false,
                osdStyle: .liquidGlassCapsule
            )
        )
        let clearedSnap = try await module.readState(for: 42)
        #expect(clearedSnap.isSubZeroDimmingActive == false)

        // 3. Dragging volume to 0% writes 0x62 = 0 AND 0x8D = 1; dragging up writes 0x8D = 2 AND 0x62 = 35
        await transport.clearWrites()
        try await module.setVolume(0.0, for: 42)
        let zeroVolWrites = await transport.writtenValues
        #expect(zeroVolWrites.contains(.init(displayID: 42, code: .speakerVolume, raw: 0)))
        #expect(zeroVolWrites.contains(.init(displayID: 42, code: .audioMute, raw: 1)))

        await transport.clearWrites()
        try await module.setVolume(0.35, for: 42)
        let unmuteWrites = await transport.writtenValues
        #expect(unmuteWrites == [
            .init(displayID: 42, code: .audioMute, raw: 2),
            .init(displayID: 42, code: .speakerVolume, raw: 35)
        ])

        await module.stop()
    }

    @Test("Falls back to 0x62 zeroing mute when 0x8D unsupported and degrades to software dimming when 0x10 unsupported")
    func muteFallbackAndSoftwareDegradation() async throws {
        let partialDisplay = DisplayCapability(
            id: 55,
            name: "Partial DDC Monitor",
            isBuiltIn: false,
            isMain: true,
            pixelWidth: 2560,
            pixelHeight: 1440,
            logicalWidth: 2560,
            logicalHeight: 1440,
            refreshRateHz: 60.0,
            controlMode: .unprobed
        )

        let replies: [VCPFeatureCode: Result<DDCVCPReply, FormaError>] = [
            .brightness: .success(.init(vcpCode: 0x10, resultCode: 0, vcpType: 0, maxValue: 100, currentValue: 70)),
            .contrast: .success(.init(vcpCode: 0x12, resultCode: 1, vcpType: 0, maxValue: 100, currentValue: 50)),
            .speakerVolume: .success(.init(vcpCode: 0x62, resultCode: 0, vcpType: 0, maxValue: 100, currentValue: 40)),
            .audioMute: .success(.init(vcpCode: 0x8D, resultCode: 1, vcpType: 0, maxValue: 2, currentValue: 2)),
            .inputSource: .success(.init(vcpCode: 0x60, resultCode: 1, vcpType: 0, maxValue: 0, currentValue: 0))
        ]

        let isolatedDefaultsA = UserDefaults(suiteName: "com.forma.tests.module2a.\(UUID().uuidString)")!
        let transport = MockDDCTransport(matchedDisplayIDs: [55], repliesByDisplayAndCode: [55: replies])
        let module = FormaDisplayModule(
            transport: transport,
            coalesceInterval: .milliseconds(5),
            userDefaults: isolatedDefaultsA,
            enumerateOnlineDisplays: { [partialDisplay] },
            isAccessibilityTrusted: { false },
            isInputMonitoringTrusted: { false }
        )

        try await module.start()
        try await module.setMuted(true, for: 55)
        let mutedSnap = try await module.readState(for: 55)
        #expect(mutedSnap.isMuted == true)
        #expect(mutedSnap.muteStrategyNote == "经 0x62 归零静音")

        try await module.setMuted(false, for: 55)
        let restoredSnap = try await module.readState(for: 55)
        #expect(restoredSnap.isMuted == false)
        #expect(restoredSnap.volume == 0.40)
        await module.stop()

        // Non-DDC monitor falls back to softwareGammaOverlay
        let nonDDCDisplay = DisplayCapability(
            id: 77,
            name: "Non-DDC Monitor",
            isBuiltIn: false,
            isMain: true,
            pixelWidth: 1920,
            pixelHeight: 1080,
            logicalWidth: 1920,
            logicalHeight: 1080,
            refreshRateHz: 60.0,
            controlMode: .unprobed
        )
        let isolatedDefaultsB = UserDefaults(suiteName: "com.forma.tests.module2b.\(UUID().uuidString)")!
        let emptyTransport = MockDDCTransport(matchedDisplayIDs: [], repliesByDisplayAndCode: [:])
        let fallbackModule = FormaDisplayModule(
            transport: emptyTransport,
            coalesceInterval: .milliseconds(5),
            userDefaults: isolatedDefaultsB,
            enumerateOnlineDisplays: { [nonDDCDisplay] },
            isAccessibilityTrusted: { false },
            isInputMonitoringTrusted: { false }
        )

        try await fallbackModule.start()
        let displays = await fallbackModule.listDisplays()
        #expect(displays[0].controlMode == .softwareGammaOverlay)
        #expect(await fallbackModule.runtimeState == .degraded)

        let maxOpacity = SoftwareDimmingController.overlayOpacity(forNormalizedBrightness: 0.0)
        #expect(abs(maxOpacity - 0.85) < 0.0001)
        await fallbackModule.stop()
    }
}
