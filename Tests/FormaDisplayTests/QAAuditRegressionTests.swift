import AppKit
import CoreAudio
import FormaCore
@testable import FormaDisplay
import Foundation
import IOKit
import os
import Testing

private actor AuditMockDDCTransport: DDCTransport {
    struct WriteEvent: Sendable, Equatable {
        let displayID: UInt32
        let code: VCPFeatureCode
        let raw: UInt16
    }

    var matchedDisplayIDs: Set<UInt32>
    var brightnessCurrentRaw: UInt16
    var volumeCurrentRaw: UInt16
    var muteCurrentRaw: UInt16
    var writeDelay: Duration
    private(set) var writes: [WriteEvent] = []
    private(set) var refreshMapCallCount = 0

    init(
        matchedDisplayIDs: Set<UInt32> = [1],
        brightnessCurrentRaw: UInt16 = 50,
        volumeCurrentRaw: UInt16 = 50,
        muteCurrentRaw: UInt16 = 2,
        writeDelay: Duration = .zero
    ) {
        self.matchedDisplayIDs = matchedDisplayIDs
        self.brightnessCurrentRaw = brightnessCurrentRaw
        self.volumeCurrentRaw = volumeCurrentRaw
        self.muteCurrentRaw = muteCurrentRaw
        self.writeDelay = writeDelay
    }

    func setSimulatedMonitorBrightness(_ raw: UInt16) {
        brightnessCurrentRaw = raw
    }

    func clearWrites() {
        writes.removeAll()
    }

    func refreshServiceMap(externalDisplayIDs: [UInt32]) async {
        refreshMapCallCount += 1
    }

    func hasMatchedService(for displayID: UInt32) async -> Bool {
        matchedDisplayIDs.contains(displayID)
    }

    func readVCP(_ code: VCPFeatureCode, for displayID: UInt32) async throws -> DDCVCPReply {
        switch code {
        case .brightness:
            return .init(vcpCode: 0x10, resultCode: 0, vcpType: 0, maxValue: 100, currentValue: brightnessCurrentRaw)
        case .speakerVolume:
            return .init(vcpCode: 0x62, resultCode: 0, vcpType: 0, maxValue: 100, currentValue: volumeCurrentRaw)
        case .audioMute:
            return .init(vcpCode: 0x8D, resultCode: 0, vcpType: 0, maxValue: 2, currentValue: muteCurrentRaw)
        case .inputSource:
            return .init(vcpCode: 0x60, resultCode: 0, vcpType: 0, maxValue: 0, currentValue: 0x12)
        case .contrast:
            return .init(vcpCode: 0x12, resultCode: 1, vcpType: 0, maxValue: 100, currentValue: 50)
        }
    }

    func writeVCP(_ code: VCPFeatureCode, rawValue: UInt16, for displayID: UInt32) async throws {
        if writeDelay > .zero {
            try? await Task.sleep(for: writeDelay)
        }
        writes.append(WriteEvent(displayID: displayID, code: code, raw: rawValue))
    }
}

private final class MockHandleToken: NSObject, @unchecked Sendable {
    let label: String
    init(_ label: String) { self.label = label }
}

@Suite("QA-003 P0 & P1 Regression Suites")
struct QAAuditRegressionTests {
    // 1. Bidirectional HID <-> CGEventTap & Volume Deduplication
    @Test("MediaKeyDeduplicator eliminates HID-first and CGEvent-first double jumps while preserving key-repeats")
    func bidirectionalBrightnessAndVolumeDeduplication() {
        var dedup = MediaKeyDeduplicator(window: .milliseconds(50))
        let t0 = ContinuousClock.now

        // Case A: HID Consumer arrives 3ms BEFORE KeyCode 144 and 6ms BEFORE NX_SYSDEFINED -> only 1 accepted!
        #expect(dedup.shouldAccept(category: .brightness(isUp: true), origin: .hidConsumer, now: t0) == true)
        #expect(dedup.shouldAccept(category: .brightness(isUp: true), origin: .virtualKeyCode, now: t0.advanced(by: .milliseconds(3))) == false)
        #expect(dedup.shouldAccept(category: .brightness(isUp: true), origin: .nxSystemDefined, now: t0.advanced(by: .milliseconds(6))) == false)

        // Same-origin key-repeat at 33ms is NOT throttled!
        let tRepeat = t0.advanced(by: .milliseconds(33))
        #expect(dedup.shouldAccept(category: .brightness(isUp: true), origin: .hidConsumer, now: tRepeat) == true)
        // Shadow virtualKeyCode 2ms after that repeat is STILL rejected!
        #expect(dedup.shouldAccept(category: .brightness(isUp: true), origin: .virtualKeyCode, now: tRepeat.advanced(by: .milliseconds(2))) == false)

        // Case B: VirtualKeyCode arrives BEFORE HID Consumer after 100ms idle -> only 1 accepted!
        let tLater = t0.advanced(by: .milliseconds(120))
        #expect(dedup.shouldAccept(category: .brightness(isUp: false), origin: .virtualKeyCode, now: tLater) == true)
        #expect(dedup.shouldAccept(category: .brightness(isUp: false), origin: .hidConsumer, now: tLater.advanced(by: .milliseconds(4))) == false)

        // Case C: Volume Up & Mute deduplicate across KeyCode (72/74) and NX_SYSDEFINED (0/7)
        #expect(dedup.shouldAccept(category: .volume(isUp: true), origin: .virtualKeyCode, now: tLater) == true)
        #expect(dedup.shouldAccept(category: .volume(isUp: true), origin: .nxSystemDefined, now: tLater.advanced(by: .milliseconds(5))) == false)

        #expect(dedup.shouldAccept(category: .mute, origin: .nxSystemDefined, now: tLater) == true)
        #expect(dedup.shouldAccept(category: .mute, origin: .virtualKeyCode, now: tLater.advanced(by: .milliseconds(2))) == false)
    }

    // 2. Actor Reentrancy on Rapid Keypresses & Symmetrical Muted Volume Stepping
    @Test("Rapid concurrent media key presses never drop steps and muted volume steps symmetrically")
    func hotkeyReentrancyAndMutedVolumeSymmetry() async throws {
        let display = DisplayCapability(
            id: 1,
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
        let transport = AuditMockDDCTransport(brightnessCurrentRaw: 50, volumeCurrentRaw: 50, muteCurrentRaw: 2)
        let defaults = UserDefaults(suiteName: "com.forma.tests.qa.reentrancy.\(UUID().uuidString)")!

        let module = FormaDisplayModule(
            transport: transport,
            coalesceInterval: .milliseconds(5),
            userDefaults: defaults,
            enumerateOnlineDisplays: { [display] },
            isAccessibilityTrusted: { false },
            isInputMonitoringTrusted: { false }
        )

        try await module.start()

        // Fire 4 concurrent Brightness Up (+5% each) from 50% -> must land on exact 70% (0.70), never 55%!
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<4 {
                group.addTask {
                    await module.handleMediaKeyCommandForTesting(.brightnessUp(fineStep: false), preferredDisplayID: 1)
                }
            }
        }
        let afterBurst = try await module.readState(for: 1)
        #expect(abs((afterBurst.brightness ?? 0) - 0.70) < 0.0001)
        #expect(afterBurst.updateSource == .hotkey)

        // Fire 2 concurrent toggleMute calls (false -> true -> false) -> must land back on unmuted (false)!
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await module.handleMediaKeyCommandForTesting(.toggleMute, preferredDisplayID: 1) }
            group.addTask { await module.handleMediaKeyCommandForTesting(.toggleMute, preferredDisplayID: 1) }
        }
        let afterDoubleMute = try await module.readState(for: 1)
        #expect(afterDoubleMute.isMuted == false)

        // Mute at 50% volume, then press Volume Up -> must step symmetrically from 50% to 55% (NOT drop to 5%!)
        await module.handleMediaKeyCommandForTesting(.toggleMute, preferredDisplayID: 1)
        #expect(try await module.readState(for: 1).isMuted == true)

        await module.handleMediaKeyCommandForTesting(.volumeUp(fineStep: false), preferredDisplayID: 1)
        let afterMutedUp = try await module.readState(for: 1)
        #expect(afterMutedUp.isMuted == false)
        #expect(abs((afterMutedUp.volume ?? 0) - 0.55) < 0.0001)

        // Mute again at 55%, then press Volume Down -> must step symmetrically from 55% to 50%!
        await module.handleMediaKeyCommandForTesting(.toggleMute, preferredDisplayID: 1)
        #expect(try await module.readState(for: 1).isMuted == true)

        await module.handleMediaKeyCommandForTesting(.volumeDown(fineStep: false), preferredDisplayID: 1)
        let afterMutedDown = try await module.readState(for: 1)
        #expect(afterMutedDown.isMuted == false)
        #expect(abs((afterMutedDown.volume ?? 0) - 0.50) < 0.0001)

        await module.stop()
    }

    // 3. setVolume vs setMuted Race Prevention
    @Test("Calling setMuted(true) cancels pending speakerVolume coalescer slot so mute is never overwritten")
    func setVolumeVsSetMutedRaceSafety() async throws {
        let display = DisplayCapability(
            id: 1,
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
        let transport = AuditMockDDCTransport(volumeCurrentRaw: 40, muteCurrentRaw: 2, writeDelay: .milliseconds(5))
        let defaults = UserDefaults(suiteName: "com.forma.tests.qa.muterace.\(UUID().uuidString)")!

        // Use an 80ms coalesce interval so the 2nd volume call sleeps in the coalescer queue
        let module = FormaDisplayModule(
            transport: transport,
            coalesceInterval: .milliseconds(80),
            userDefaults: defaults,
            enumerateOnlineDisplays: { [display] },
            isAccessibilityTrusted: { false },
            isInputMonitoringTrusted: { false }
        )

        try await module.start()
        await transport.clearWrites()

        // Launch two rapid volume changes (second one queues in 80ms sleep), then immediately mute!
        let volTask1 = Task { try await module.setVolume(0.75, for: 1) }
        try await Task.sleep(for: .milliseconds(10))
        let volTask2 = Task { try await module.setVolume(0.65, for: 1) }
        try await Task.sleep(for: .milliseconds(10))

        try await module.setMuted(true, for: 1)
        _ = try? await volTask1.value
        _ = try? await volTask2.value

        // Wait well past the 80ms coalesce window to ensure nothing fires late to unmute!
        try await Task.sleep(for: .milliseconds(120))

        let finalSnap = try await module.readState(for: 1)
        #expect(finalSnap.isMuted == true)

        let writes = await transport.writes
        #expect(writes.last == .init(displayID: 1, code: .audioMute, raw: 1))

        await module.stop()
    }

    // 4. Sleep/Wake Notification Auto-Recovery & IOAVServiceTransport Stale Handle Rebind
    @Test("IOAVServiceTransport rebinds stale post-sleep handles and FormaDisplayModule recovers on wake notification")
    func sleepWakeAndStaleHandleAutoRebind() async throws {
        // Part A: Test IOAVServiceTransport rebinding when stale handle returns kIOReturnNotReady
        let staleToken = MockHandleToken("stale-pre-sleep")
        let freshToken = MockHandleToken("fresh-post-wake")
        let discoveryCount = OSAllocatedUnfairLock(initialState: 0)
        let writtenTokens = OSAllocatedUnfairLock(initialState: [String]())

        let backend = IOAVLowLevelBackend(
            discoverExternalServices: {
                let callIndex = discoveryCount.withLock { count -> Int in
                    count += 1
                    return count
                }
                let token = (callIndex == 1) ? staleToken : freshToken
                return [IOAVServiceHandle(ref: token, registryPath: "dispext0", externalPipeIndex: 0)]
            },
            discoverFramebuffers: { [] },
            createDefaultService: { nil },
            writeI2C: { handle, _, _, _ in
                let label = (handle.ref as? MockHandleToken)?.label ?? "unknown"
                writtenTokens.withLock { $0.append(label) }
                return label == "stale-pre-sleep" ? kIOReturnNotReady : kIOReturnSuccess
            },
            readI2C: { _, _, _, _ in (kIOReturnSuccess, []) }
        )

        let rebindingTransport = IOAVServiceTransport(
            minInterCommandDelay: .milliseconds(2),
            readReplyDelay: .milliseconds(2),
            maxAttempts: 3,
            backend: backend
        )

        await rebindingTransport.refreshServiceMap(externalDisplayIDs: [1])
        try await rebindingTransport.writeVCP(.brightness, rawValue: 65, for: 1)

        let observedTokens = writtenTokens.withLock { $0 }
        #expect(observedTokens == ["stale-pre-sleep", "fresh-post-wake"])

        // Part B: Test FormaDisplayModule wake notification recovery
        let wakeCenter = NotificationCenter()
        let eventBus = FormaEventBus()
        let eventStream = await eventBus.subscribe()

        let display = DisplayCapability(
            id: 1,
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
        let mockTransport = AuditMockDDCTransport(brightnessCurrentRaw: 80)
        let defaults = UserDefaults(suiteName: "com.forma.tests.qa.wake.\(UUID().uuidString)")!

        let module = FormaDisplayModule(
            eventBus: eventBus,
            transport: mockTransport,
            coalesceInterval: .milliseconds(5),
            userDefaults: defaults,
            sleepWakeCenter: wakeCenter,
            wakeRecoveryDelay: .milliseconds(25),
            enumerateOnlineDisplays: { [display] },
            isAccessibilityTrusted: { false },
            isInputMonitoringTrusted: { false }
        )

        try await module.start()
        #expect(abs((try await module.readState(for: 1).brightness ?? 0) - 0.80) < 0.0001)
        let initialRefreshCount = await mockTransport.refreshMapCallCount

        // Monitor brightness changed while asleep -> post didWakeNotification
        await mockTransport.setSimulatedMonitorBrightness(35)
        await MainActor.run {
            wakeCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        }

        try await Task.sleep(for: .milliseconds(90))

        let postWakeRefreshCount = await mockTransport.refreshMapCallCount
        #expect(postWakeRefreshCount > initialRefreshCount)
        #expect(abs((try await module.readState(for: 1).brightness ?? 0) - 0.35) < 0.0001)

        var sawWakeEvent = false
        for await ev in eventStream {
            if ev == .systemDidWake {
                sawWakeEvent = true
                break
            }
        }
        #expect(sawWakeEvent == true)

        await module.stop()
    }

    // 5. macOS 26/27 WindowServer Click-Lockout Prevention: Live AX Trust Gate & Event-Driven Revocation Teardown
    @Test("MediaKeyInterceptor enforces live AX trust gate and immediately revokes tap trust on com.apple.accessibility.api and workspace switch")
    @MainActor
    func mediaKeyLiveTrustGateAndRevocationWatchdog() async throws {
        #expect(MediaKeyInterceptor.shouldPermitEventTap(accessibilityGranted: true, moduleEnabled: true, wantsAnyKey: true) == true)
        #expect(MediaKeyInterceptor.shouldPermitEventTap(accessibilityGranted: false, moduleEnabled: true, wantsAnyKey: true) == false)
        #expect(MediaKeyInterceptor.shouldPermitEventTap(accessibilityGranted: true, moduleEnabled: false, wantsAnyKey: true) == false)
        #expect(MediaKeyInterceptor.shouldPermitEventTap(accessibilityGranted: true, moduleEnabled: true, wantsAnyKey: false) == false)

        let trustFlag = OSAllocatedUnfairLock(initialState: true)
        let axCenter = NotificationCenter()
        let wsCenter = NotificationCenter()

        let interceptor = MediaKeyInterceptor(
            isAccessibilityTrusted: { trustFlag.withLock { $0 } },
            isInputMonitoringTrusted: { false },
            hasControllableExternalDisplay: { true },
            resolveVolumeTargetDisplayID: { 1 },
            onCommand: { _, _ in },
            accessibilityNotificationCenter: axCenter,
            workspaceNotificationCenter: wsCenter,
            allowLiveSystemTapCreation: false
        )

        let config = DisplayHotkeyConfiguration(interceptBrightnessKeys: true, interceptVolumeKeys: true)
        interceptor.applyConfiguration(config, moduleEnabled: true)
        #expect(interceptor.hasVerifiedDualTrustForTesting == true)
        #expect(interceptor.currentStatus().accessibilityGranted == true)
        #expect(interceptor.currentStatus().isHIDConsumerActive == false)

        // Revoke Accessibility -> com.apple.accessibility.api immediately clears trust!
        trustFlag.withLock { $0 = false }
        axCenter.post(name: MediaKeyInterceptor.accessibilityChangedNotification, object: nil)
        try await Task.sleep(for: .milliseconds(30))
        #expect(interceptor.hasVerifiedDualTrustForTesting == false)
        #expect(interceptor.currentStatus().accessibilityGranted == false)

        // Restore Accessibility -> workspace activation immediately recovers trust!
        trustFlag.withLock { $0 = true }
        wsCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        try await Task.sleep(for: .milliseconds(30))
        #expect(interceptor.hasVerifiedDualTrustForTesting == true)

        // Revoke Accessibility via external reset -> workspace switch immediately revokes trust!
        trustFlag.withLock { $0 = false }
        wsCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        try await Task.sleep(for: .milliseconds(30))
        #expect(interceptor.hasVerifiedDualTrustForTesting == false)

        interceptor.stop()
    }

    @Test("FormaDisplayModule updates cached audio output via FormaEventBus and self-heals hotkey routing end-to-end")
    func eventBusAndLiveIDSelfHealRouteMonitorVolumeKeysAfterBTToHDMISwitch() async throws {
        let suiteNamePhase1 = "forma.qa.audio-switch.p1.\(UUID().uuidString)"
        let suiteNamePhase2 = "forma.qa.audio-switch.p2.\(UUID().uuidString)"
        let defaultsPhase1 = try #require(UserDefaults(suiteName: suiteNamePhase1))
        let defaultsPhase2 = try #require(UserDefaults(suiteName: suiteNamePhase2))
        defer {
            UserDefaults.standard.removePersistentDomain(forName: suiteNamePhase1)
            UserDefaults.standard.removePersistentDomain(forName: suiteNamePhase2)
        }

        let display = DisplayCapability(
            id: 2,
            name: "External 4K Display",
            isBuiltIn: false,
            isMain: true,
            pixelWidth: 3840,
            pixelHeight: 2160,
            logicalWidth: 1920,
            logicalHeight: 1080,
            refreshRateHz: 120,
            controlMode: .hardwareDDC
        )

        let btSpeaker = AudioOutputDeviceDescriptor(
            deviceID: 10,
            name: "Studio BT Speaker",
            transportType: kAudioDeviceTransportTypeBluetooth
        )
        let hdmiDisplayAudio = AudioOutputDeviceDescriptor(
            deviceID: 20,
            name: "External 4K Display",
            transportType: kAudioDeviceTransportTypeHDMI
        )
        let secondHDMIAudio = AudioOutputDeviceDescriptor(
            deviceID: 30,
            name: "Monitor Audio Sink",
            transportType: kAudioDeviceTransportTypeHDMI
        )

        // Phase 1: Prove FormaEventBus `.defaultAudioOutputChanged` updates cache even with readDeviceID disabled (nil)
        let eventAudioLock = OSAllocatedUnfairLock(initialState: btSpeaker)
        let eventBus = FormaEventBus()
        let transport = AuditMockDDCTransport(matchedDisplayIDs: [2], volumeCurrentRaw: 25)
        let moduleWithoutLiveID = FormaDisplayModule(
            eventBus: eventBus,
            transport: transport,
            coalesceInterval: .milliseconds(5),
            userDefaults: defaultsPhase1,
            sleepWakeCenter: NotificationCenter(),
            wakeRecoveryDelay: .milliseconds(25),
            enumerateOnlineDisplays: { [display] },
            isAccessibilityTrusted: { false },
            isInputMonitoringTrusted: { false },
            readDefaultAudioOutput: { eventAudioLock.withLock { $0 } },
            readDefaultAudioOutputID: nil
        )

        try await moduleWithoutLiveID.start()
        #expect(await moduleWithoutLiveID.cachedAudioOutputForTesting() == btSpeaker)
        #expect(await moduleWithoutLiveID.resolvedHotkeyVolumeTargetDisplayIDForTesting() == nil)

        // Simulate audio switch to HDMI and publish eventBus notification (without closing popover / setSamplingMode)
        eventAudioLock.withLock { $0 = hdmiDisplayAudio }
        await eventBus.publish(.defaultAudioOutputChanged(deviceUID: "mock-external-hdmi-uid"))

        for _ in 0 ..< 60 {
            if await moduleWithoutLiveID.cachedAudioOutputForTesting() == hdmiDisplayAudio {
                break
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await moduleWithoutLiveID.cachedAudioOutputForTesting() == hdmiDisplayAudio)
        #expect(await moduleWithoutLiveID.resolvedHotkeyVolumeTargetDisplayIDForTesting() == 2)
        await moduleWithoutLiveID.stop()

        // Phase 2: Prove live AudioDeviceID fast check self-heals even if no eventBus/HAL notification ever fired,
        // and executes DDC volume write via handleMediaKeyCommandForTesting.
        let selfHealLock = OSAllocatedUnfairLock(initialState: btSpeaker)
        let selfHealTransport = AuditMockDDCTransport(matchedDisplayIDs: [2], volumeCurrentRaw: 25)
        let moduleWithLiveID = FormaDisplayModule(
            eventBus: FormaEventBus(),
            transport: selfHealTransport,
            coalesceInterval: .milliseconds(5),
            userDefaults: defaultsPhase2,
            sleepWakeCenter: NotificationCenter(),
            wakeRecoveryDelay: .milliseconds(25),
            enumerateOnlineDisplays: { [display] },
            isAccessibilityTrusted: { false },
            isInputMonitoringTrusted: { false },
            readDefaultAudioOutput: { selfHealLock.withLock { $0 } },
            readDefaultAudioOutputID: { selfHealLock.withLock { $0.deviceID } }
        )

        try await moduleWithLiveID.start()
        #expect(await moduleWithLiveID.resolvedHotkeyVolumeTargetDisplayIDForTesting() == nil)

        // Switch BT -> HDMI with unmatched generic HDMI name and ZERO notifications; live ID mismatch self-heals cleanly
        selfHealLock.withLock { $0 = secondHDMIAudio }
        let targetDisplayID = await moduleWithLiveID.resolvedHotkeyVolumeTargetDisplayIDForTesting()
        #expect(targetDisplayID == 2)

        await moduleWithLiveID.handleMediaKeyCommandForTesting(.volumeUp(fineStep: false), preferredDisplayID: targetDisplayID)
        for _ in 0 ..< 40 {
            let writes = await selfHealTransport.writes
            if writes.contains(AuditMockDDCTransport.WriteEvent(displayID: 2, code: .speakerVolume, raw: 30)) {
                break
            }
            try await Task.sleep(for: .milliseconds(5))
        }

        let writes = await selfHealTransport.writes
        #expect(writes.contains(AuditMockDDCTransport.WriteEvent(displayID: 2, code: .speakerVolume, raw: 30)))
        await moduleWithLiveID.stop()
    }
}
