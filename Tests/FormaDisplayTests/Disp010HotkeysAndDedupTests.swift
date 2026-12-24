import CoreAudio
import CoreGraphics
import Darwin
import FormaCore
@testable import FormaDisplay
import Foundation
import os
import Testing

private actor Disp010MockDDCTransport: DDCTransport {
    struct WriteEvent: Sendable, Equatable {
        let displayID: UInt32
        let code: VCPFeatureCode
        let raw: UInt16
    }

    var matchedDisplayIDs: Set<UInt32>
    var brightnessByDisplay: [UInt32: UInt16]
    var volumeByDisplay: [UInt32: UInt16]
    private(set) var writes: [WriteEvent] = []

    init(
        matchedDisplayIDs: Set<UInt32>,
        brightnessByDisplay: [UInt32: UInt16],
        volumeByDisplay: [UInt32: UInt16]
    ) {
        self.matchedDisplayIDs = matchedDisplayIDs
        self.brightnessByDisplay = brightnessByDisplay
        self.volumeByDisplay = volumeByDisplay
    }

    func setBrightness(_ raw: UInt16, for displayID: UInt32) {
        brightnessByDisplay[displayID] = raw
    }

    func clearWrites() {
        writes.removeAll()
    }

    func refreshServiceMap(externalDisplayIDs: [UInt32]) async {}

    func hasMatchedService(for displayID: UInt32) async -> Bool {
        matchedDisplayIDs.contains(displayID)
    }

    func readVCP(_ code: VCPFeatureCode, for displayID: UInt32) async throws -> DDCVCPReply {
        switch code {
        case .brightness:
            return .init(vcpCode: 0x10, resultCode: 0, vcpType: 0, maxValue: 100, currentValue: brightnessByDisplay[displayID] ?? 50)
        case .speakerVolume:
            return .init(vcpCode: 0x62, resultCode: 0, vcpType: 0, maxValue: 100, currentValue: volumeByDisplay[displayID] ?? 50)
        case .audioMute:
            return .init(vcpCode: 0x8D, resultCode: 0, vcpType: 0, maxValue: 2, currentValue: 2)
        case .inputSource:
            return .init(vcpCode: 0x60, resultCode: 0, vcpType: 0, maxValue: 0, currentValue: 0x12)
        case .contrast:
            return .init(vcpCode: 0x12, resultCode: 1, vcpType: 0, maxValue: 100, currentValue: 50)
        }
    }

    func writeVCP(_ code: VCPFeatureCode, rawValue: UInt16, for displayID: UInt32) async throws {
        writes.append(WriteEvent(displayID: displayID, code: code, raw: rawValue))
    }
}

@Suite("DISP-010 Zero-IPC Hotkeys, Cursor Display Routing & Broadcast Deduplication")
struct Disp010HotkeysAndDedupTests {
    @Test("Built-in + external coexistence passes built-in brightness through, handles negative CG coordinates, and keeps keyUp paired")
    func builtInAndExternalCoexistenceBrightnessRouting() async throws {
        let suite = "com.forma.tests.disp010.builtin.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        let builtIn = DisplayCapability(
            id: 1,
            name: "Built-in Retina Display",
            isBuiltIn: true,
            isMain: true,
            pixelWidth: 3024,
            pixelHeight: 1964,
            logicalWidth: 1512,
            logicalHeight: 982,
            refreshRateHz: 120,
            controlMode: .nativeApple
        )
        let externalAbove = DisplayCapability(
            id: 2,
            name: "Upper 4K Monitor",
            isBuiltIn: false,
            isMain: false,
            pixelWidth: 3840,
            pixelHeight: 2160,
            logicalWidth: 1920,
            logicalHeight: 1080,
            refreshRateHz: 60,
            controlMode: .hardwareDDC
        )

        // CoreGraphics global coordinates (top-left origin):
        // Built-in occupies (0, 0, 1512, 982); external sits directly above at (0, -1080, 1920, 1080).
        let boundsByID: [UInt32: CGRect] = [
            1: CGRect(x: 0, y: 0, width: 1512, height: 982),
            2: CGRect(x: 0, y: -1080, width: 1920, height: 1080)
        ]
        let boundsReadCount = OSAllocatedUnfairLock(initialState: 0)
        let transport = Disp010MockDDCTransport(
            matchedDisplayIDs: [2],
            brightnessByDisplay: [2: 50],
            volumeByDisplay: [2: 40]
        )

        let module = FormaDisplayModule(
            transport: transport,
            coalesceInterval: .milliseconds(5),
            userDefaults: defaults,
            enumerateOnlineDisplays: { [builtIn, externalAbove] },
            readDisplayBounds: { id in
                boundsReadCount.withLock { $0 += 1 }
                return boundsByID[id] ?? .zero
            },
            isAccessibilityTrusted: { true },
            isInputMonitoringTrusted: { false }
        )

        try await module.start()
        let boundsReadsBeforeHotkeys = boundsReadCount.withLock { $0 }

        // 1. Cursor on built-in screen -> pass through keyDown and keyUp (no swallow, no DDC write)
        #expect(await module.processKeyboardEventForTesting(keyCode: 144, keyDown: true, location: CGPoint(x: 700, y: 500)) == false)
        // Moving onto external before keyUp must still pass keyUp through to match native keyDown
        #expect(await module.processKeyboardEventForTesting(keyCode: 144, keyDown: false, location: CGPoint(x: 500, y: -500)) == false)

        // 2. Coordinate miss while built-in exists -> fail open (pass through to macOS native)
        #expect(await module.processKeyboardEventForTesting(keyCode: 144, keyDown: true, location: CGPoint(x: 9000, y: 9000)) == false)

        try await Task.sleep(for: .milliseconds(40))
        #expect(await transport.writes.isEmpty)

        // 3. Cursor on external display above built-in (negative CG y) -> swallow & adjust display #2
        #expect(await module.processKeyboardEventForTesting(keyCode: 144, keyDown: true, location: CGPoint(x: 500, y: -500)) == true)
        // Moving onto built-in before keyUp must still swallow keyUp (no orphan keyUp sent to macOS)
        #expect(await module.processKeyboardEventForTesting(keyCode: 144, keyDown: false, location: CGPoint(x: 700, y: 500)) == true)

        for _ in 0..<40 {
            if await transport.writes.contains(.init(displayID: 2, code: .brightness, raw: 55)) {
                break
            }
            try await Task.sleep(for: .milliseconds(5))
        }

        let snap2 = try await module.readState(for: 2)
        #expect(abs((snap2.brightness ?? 0) - 0.55) < 0.0001)
        #expect(await module.lastPresentedOSDTargetForTesting?.displayID == 2)
        #expect(await module.lastPresentedOSDTargetForTesting?.displayName == "Upper 4K Monitor")
        #expect(await transport.writes.contains(.init(displayID: 2, code: .brightness, raw: 55)))
        // Zero CGDisplayBounds lookups during the EventTap callback hot path
        #expect(boundsReadCount.withLock { $0 } == boundsReadsBeforeHotkeys)

        await module.stop()
    }

    @Test("Dual external displays route brightness keys by cursor screen, refresh bounds on topology change, and keep Mac mini miss fallback")
    func dualExternalDisplayCursorSwitchingAndFallback() async throws {
        let suite = "com.forma.tests.disp010.dual.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        let displayA = DisplayCapability(
            id: 10,
            name: "Left 4K",
            isBuiltIn: false,
            isMain: false,
            pixelWidth: 3840,
            pixelHeight: 2160,
            logicalWidth: 1920,
            logicalHeight: 1080,
            refreshRateHz: 60,
            controlMode: .hardwareDDC
        )
        let displayB = DisplayCapability(
            id: 20,
            name: "Right 5K",
            isBuiltIn: false,
            isMain: true,
            pixelWidth: 5120,
            pixelHeight: 2880,
            logicalWidth: 2560,
            logicalHeight: 1440,
            refreshRateHz: 60,
            controlMode: .hardwareDDC
        )

        let boundsLock = OSAllocatedUnfairLock<[UInt32: CGRect]>(initialState: [
            10: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            20: CGRect(x: 1920, y: 0, width: 2560, height: 1440)
        ])
        let transport = Disp010MockDDCTransport(
            matchedDisplayIDs: [10, 20],
            brightnessByDisplay: [10: 50, 20: 70],
            volumeByDisplay: [10: 30, 20: 40]
        )

        let module = FormaDisplayModule(
            transport: transport,
            coalesceInterval: .milliseconds(5),
            userDefaults: defaults,
            enumerateOnlineDisplays: { [displayA, displayB] },
            readDisplayBounds: { id in boundsLock.withLock { $0[id] ?? .zero } },
            isAccessibilityTrusted: { true },
            isInputMonitoringTrusted: { false }
        )

        try await module.start()

        // 1. Cursor on Left 4K (#10) -> only #10 changes (50 -> 55), OSD targets #10
        #expect(await module.processKeyboardEventForTesting(keyCode: 144, keyDown: true, location: CGPoint(x: 500, y: 500)) == true)
        #expect(await module.processKeyboardEventForTesting(keyCode: 144, keyDown: false, location: CGPoint(x: 500, y: 500)) == true)

        for _ in 0..<40 {
            if await transport.writes.contains(.init(displayID: 10, code: .brightness, raw: 55)) {
                break
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await module.lastPresentedOSDTargetForTesting?.displayID == 10)
        #expect(await module.lastPresentedOSDTargetForTesting?.contextHint == "Left 4K")
        #expect(abs(((try await module.readState(for: 20)).brightness ?? 0) - 0.70) < 0.0001)

        // 2. Cursor switches to Right 5K (#20) -> only #20 changes (70 -> 65), OSD targets #20
        #expect(await module.processKeyboardEventForTesting(keyCode: 145, keyDown: true, location: CGPoint(x: 2400, y: 600)) == true)
        #expect(await module.processKeyboardEventForTesting(keyCode: 145, keyDown: false, location: CGPoint(x: 2400, y: 600)) == true)

        for _ in 0..<40 {
            if await transport.writes.contains(.init(displayID: 20, code: .brightness, raw: 65)) {
                break
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await module.lastPresentedOSDTargetForTesting?.displayID == 20)
        #expect(await module.lastPresentedOSDTargetForTesting?.contextHint == "Right 5K")
        #expect(abs(((try await module.readState(for: 10)).brightness ?? 0) - 0.55) < 0.0001)

        // 3. Coordinate miss on headless/desktop Mac mini (no built-in display) -> falls back to main external (#20)
        #expect(await module.resolvedCachedBrightnessTargetDisplayIDForTesting(at: CGPoint(x: -5000, y: 9000)) == 20)

        // 4. Swap display positions and refresh -> cached CGDisplayBounds updates immediately
        boundsLock.withLock {
            $0[10] = CGRect(x: 2560, y: 0, width: 1920, height: 1080)
            $0[20] = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        }
        _ = await module.refreshDisplays(forceProbe: false)
        #expect(await module.resolvedCachedBrightnessTargetDisplayIDForTesting(at: CGPoint(x: 500, y: 500)) == 20)
        #expect(await module.resolvedCachedBrightnessTargetDisplayIDForTesting(at: CGPoint(x: 3000, y: 500)) == 10)

        await module.stop()
    }

    @Test("Volume hotkey callback reads pure memory cache with zero synchronous CoreAudio IPC and self-heals asynchronously")
    func eventTapCallbackZeroSyncCoreAudioIPCAndAsyncSelfHeal() async throws {
        struct AudioProbeStats: Sendable {
            var active: AudioOutputDeviceDescriptor
            var inCallback = false
            var callbackThreadID: mach_port_t = 0
            var readIDDuringCallback = 0
            var readDeviceDuringCallback = 0
            var readIDCalls = 0
            var readIDThreads: [mach_port_t] = []
        }

        let btSpeaker = AudioOutputDeviceDescriptor(
            deviceID: 100,
            name: "BT Speaker",
            transportType: kAudioDeviceTransportTypeBluetooth
        )
        let hdmiMonitor = AudioOutputDeviceDescriptor(
            deviceID: 200,
            name: "Studio HDMI Monitor",
            transportType: kAudioDeviceTransportTypeHDMI
        )

        let statsLock = OSAllocatedUnfairLock(initialState: AudioProbeStats(active: btSpeaker))
        let suite = "com.forma.tests.disp010.zeroipc.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        let monitor = DisplayCapability(
            id: 7,
            name: "Studio HDMI Monitor",
            isBuiltIn: false,
            isMain: true,
            pixelWidth: 3840,
            pixelHeight: 2160,
            logicalWidth: 1920,
            logicalHeight: 1080,
            refreshRateHz: 60,
            controlMode: .hardwareDDC
        )
        let transport = Disp010MockDDCTransport(
            matchedDisplayIDs: [7],
            brightnessByDisplay: [7: 50],
            volumeByDisplay: [7: 40]
        )

        let module = FormaDisplayModule(
            transport: transport,
            coalesceInterval: .milliseconds(5),
            userDefaults: defaults,
            enumerateOnlineDisplays: { [monitor] },
            readDisplayBounds: { _ in CGRect(x: 0, y: 0, width: 1920, height: 1080) },
            isAccessibilityTrusted: { true },
            isInputMonitoringTrusted: { false },
            readDefaultAudioOutput: {
                statsLock.withLock { state in
                    if state.inCallback {
                        state.readDeviceDuringCallback += 1
                    }
                    return state.active
                }
            },
            readDefaultAudioOutputID: {
                let currentThread = pthread_mach_thread_np(pthread_self())
                return statsLock.withLock { state in
                    state.readIDCalls += 1
                    state.readIDThreads.append(currentThread)
                    if state.inCallback {
                        state.readIDDuringCallback += 1
                    }
                    return state.active.deviceID
                }
            }
        )

        try await module.start()
        #expect(await module.cachedAudioOutputForTesting() == btSpeaker)

        // Simulate silent BT -> HDMI switch without any HAL/EventBus notification
        statsLock.withLock {
            $0.active = hdmiMonitor
            $0.readIDCalls = 0
            $0.readIDThreads.removeAll()
        }

        // First volume press sees stale BT cache -> passes through with ZERO sync IPC inside callback,
        // and triggers background self-heal on listenerQueue.
        let firstSwallowed = await module.processKeyboardEventForTesting(
            keyCode: 72,
            keyDown: true,
            location: CGPoint(x: 300, y: 300),
            onBeforeCallback: {
                let thread = pthread_mach_thread_np(pthread_self())
                statsLock.withLock {
                    $0.inCallback = true
                    $0.callbackThreadID = thread
                }
            },
            onAfterCallback: {
                statsLock.withLock { $0.inCallback = false }
            }
        )
        #expect(firstSwallowed == false)
        let afterFirst = statsLock.withLock { $0 }
        #expect(afterFirst.readIDDuringCallback == 0)
        #expect(afterFirst.readDeviceDuringCallback == 0)

        // Wait for async listenerQueue self-heal to refresh cache to HDMI
        for _ in 0..<60 {
            if await module.cachedAudioOutputForTesting() == hdmiMonitor {
                break
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await module.cachedAudioOutputForTesting() == hdmiMonitor)

        let postHealStats = statsLock.withLock { $0 }
        #expect(postHealStats.readIDCalls >= 1)
        #expect(postHealStats.readIDThreads.allSatisfy { $0 != postHealStats.callbackThreadID })

        // Second volume press hits warmed cache -> swallowed & routed to display #7, still ZERO sync IPC!
        let secondSwallowed = await module.processKeyboardEventForTesting(
            keyCode: 72,
            keyDown: true,
            location: CGPoint(x: 300, y: 300),
            onBeforeCallback: {
                let thread = pthread_mach_thread_np(pthread_self())
                statsLock.withLock {
                    $0.inCallback = true
                    $0.callbackThreadID = thread
                }
            },
            onAfterCallback: {
                statsLock.withLock { $0.inCallback = false }
            }
        )
        #expect(secondSwallowed == true)
        let afterSecond = statsLock.withLock { $0 }
        #expect(afterSecond.readIDDuringCallback == 0)
        #expect(afterSecond.readDeviceDuringCallback == 0)

        for _ in 0..<40 {
            if await transport.writes.contains(.init(displayID: 7, code: .speakerVolume, raw: 45)) {
                break
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await transport.writes.contains(.init(displayID: 7, code: .speakerVolume, raw: 45)))

        await module.stop()
    }

    @Test("refreshDisplays suppresses duplicate broadcasts for unchanged displays while syncing first probe, hotplug, value changes, and source transitions")
    func deduplicatesUnchangedMultiDisplayBroadcasts() async throws {
        let suite = "com.forma.tests.disp010.dedup.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        let builtIn = DisplayCapability(
            id: 1,
            name: "Built-in",
            isBuiltIn: true,
            isMain: true,
            pixelWidth: 3024,
            pixelHeight: 1964,
            logicalWidth: 1512,
            logicalHeight: 982,
            refreshRateHz: 120,
            controlMode: .nativeApple
        )
        let extA = DisplayCapability(
            id: 2,
            name: "Monitor A",
            isBuiltIn: false,
            isMain: false,
            pixelWidth: 3840,
            pixelHeight: 2160,
            logicalWidth: 1920,
            logicalHeight: 1080,
            refreshRateHz: 60,
            controlMode: .hardwareDDC
        )
        let extB = DisplayCapability(
            id: 3,
            name: "Monitor B",
            isBuiltIn: false,
            isMain: false,
            pixelWidth: 2560,
            pixelHeight: 1440,
            logicalWidth: 2560,
            logicalHeight: 1440,
            refreshRateHz: 60,
            controlMode: .hardwareDDC
        )

        let onlineLock = OSAllocatedUnfairLock<[DisplayCapability]>(initialState: [builtIn, extA, extB])
        let transport = Disp010MockDDCTransport(
            matchedDisplayIDs: [2, 3],
            brightnessByDisplay: [2: 50, 3: 40],
            volumeByDisplay: [2: 30, 3: 20]
        )

        let module = FormaDisplayModule(
            transport: transport,
            coalesceInterval: .milliseconds(5),
            userDefaults: defaults,
            enumerateOnlineDisplays: { onlineLock.withLock { $0 } },
            readDisplayBounds: { _ in .zero },
            isAccessibilityTrusted: { false },
            isInputMonitoringTrusted: { false }
        )

        let receivedLock = OSAllocatedUnfairLock<[DisplayControlSnapshot]>(initialState: [])
        let stream = await module.stateUpdates()
        let collectorTask = Task {
            for await snap in stream {
                receivedLock.withLock { $0.append(snap) }
            }
        }
        defer { collectorTask.cancel() }

        // 1. First probe -> broadcasts all 3 displays once
        try await module.start()
        try await Task.sleep(for: .milliseconds(25))
        let initialIDs = receivedLock.withLock { $0.map(\.displayID) }
        #expect(initialIDs == [1, 2, 3])

        // 2. Repeated refreshes with no substantive change -> ZERO redundant broadcasts
        receivedLock.withLock { $0.removeAll() }
        _ = await module.refreshDisplays(forceProbe: false)
        _ = await module.refreshDisplays(forceProbe: true)
        try await Task.sleep(for: .milliseconds(25))
        #expect(receivedLock.withLock { $0.isEmpty })

        // 3. Only Monitor A changes brightness (50 -> 70) -> ONLY Monitor A broadcasts
        await transport.setBrightness(70, for: 2)
        _ = await module.refreshDisplays(forceProbe: true)
        try await Task.sleep(for: .milliseconds(25))
        let afterAChange = receivedLock.withLock { $0 }
        #expect(afterAChange.map(\.displayID) == [2])
        #expect(afterAChange.first?.hardwareBrightnessRaw == 70)

        // 4. Hotplug: unplug Monitor B -> no broadcast for unchanged Built-in/A; re-plug Monitor B -> ONLY B broadcasts
        receivedLock.withLock { $0.removeAll() }
        onlineLock.withLock { $0 = [builtIn, extA] }
        _ = await module.refreshDisplays(forceProbe: true)
        try await Task.sleep(for: .milliseconds(25))
        #expect(receivedLock.withLock { $0.isEmpty })

        onlineLock.withLock { $0 = [builtIn, extA, extB] }
        _ = await module.refreshDisplays(forceProbe: true)
        try await Task.sleep(for: .milliseconds(25))
        let afterReplug = receivedLock.withLock { $0.map(\.displayID) }
        #expect(afterReplug == [3])

        // 5. User slider writes same hardware raw value (70) -> forceProbe transitions updateSource to .hardwareProbe and broadcasts
        receivedLock.withLock { $0.removeAll() }
        try await module.setBrightness(0.70, for: 2)
        try await Task.sleep(for: .milliseconds(25))
        let sliderBroadcast = receivedLock.withLock { $0 }
        #expect(sliderBroadcast.last?.displayID == 2)
        #expect(sliderBroadcast.last?.updateSource == .userSlider)

        receivedLock.withLock { $0.removeAll() }
        _ = await module.refreshDisplays(forceProbe: true)
        try await Task.sleep(for: .milliseconds(25))
        let probeSyncBroadcast = receivedLock.withLock { $0 }
        #expect(probeSyncBroadcast.map(\.displayID) == [2])
        #expect(probeSyncBroadcast.first?.updateSource == .hardwareProbe)

        await module.stop()
    }
}
