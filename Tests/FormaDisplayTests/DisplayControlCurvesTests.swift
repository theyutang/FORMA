import CoreAudio
import FormaCore
import FormaDisplay
import Foundation
import os
import Testing

@Suite("Brightness, Smart Audio Routing & 5% Step Calculator")
struct DisplayControlCurvesTests {
    @Test("Defaults strictly to pure hardware 0-100%, smart volume ON, 30% min visibility, and Capsule OSD")
    func defaultConfigurationAndSmartVolumeMigration() throws {
        let defaultConfig = DisplayHotkeyConfiguration()
        #expect(defaultConfig.interceptBrightnessKeys == true)
        #expect(defaultConfig.interceptVolumeKeys == true)
        #expect(defaultConfig.allowSubZeroSoftwareDimming == false)
        #expect(abs(defaultConfig.subZeroMinimumVisibility - 0.30) < 0.0001)
        #expect(defaultConfig.osdStyle == .liquidGlassCapsule)

        // Legacy v1 JSON upgrades interceptVolumeKeys to true for smart routing, keeping allowSubZero false
        let legacyJSON = Data(#"{"interceptBrightnessKeys":true,"interceptVolumeKeys":false}"#.utf8)
        let migrated = try JSONDecoder().decode(DisplayHotkeyConfiguration.self, from: legacyJSON)
        #expect(migrated.interceptVolumeKeys == true)
        #expect(migrated.allowSubZeroSoftwareDimming == false)

        // Explicit v2 user opt-out of volume keys is preserved across encode/decode
        let explicitOff = DisplayHotkeyConfiguration(interceptBrightnessKeys: true, interceptVolumeKeys: false)
        let encoded = try JSONEncoder().encode(explicitOff)
        let roundTripped = try JSONDecoder().decode(DisplayHotkeyConfiguration.self, from: encoded)
        #expect(roundTripped.interceptVolumeKeys == false)

        // Pure 0-100% linear hardware mapping with zero software overlay
        let atTenPercent = HybridBrightnessMapping.evaluate(sliderValue: 0.10, maxHardwareRaw: 100, subZeroEnabled: false)
        #expect(atTenPercent.hardwareRaw == 10)
        #expect(atTenPercent.isSubZero == false)
        #expect(atTenPercent.softwareOverlayOpacity == 0.0)
    }

    @Test("Opt-in sub-zero respects adjustable 15%-60% minimum visibility floor (default 30% -> 70% max darkening)")
    func optInSubZeroAdjustableVisibilityMapping() {
        let atBoundary = HybridBrightnessMapping.evaluate(sliderValue: 0.25, maxHardwareRaw: 100, subZeroEnabled: true)
        #expect(atBoundary.hardwareRaw == 0)
        #expect(atBoundary.isSubZero == false)
        #expect(atBoundary.softwareOverlayOpacity == 0.0)

        let bottomDefault = HybridBrightnessMapping.evaluate(
            sliderValue: 0.0,
            maxHardwareRaw: 100,
            subZeroEnabled: true,
            minimumVisibility: 0.30
        )
        #expect(bottomDefault.hardwareRaw == 0)
        #expect(bottomDefault.isSubZero == true)
        #expect(abs(bottomDefault.softwareOverlayOpacity - 0.70) < 0.0001)

        let bottomDeep = HybridBrightnessMapping.evaluate(
            sliderValue: 0.0,
            maxHardwareRaw: 100,
            subZeroEnabled: true,
            minimumVisibility: 0.15
        )
        #expect(abs(bottomDeep.softwareOverlayOpacity - 0.85) < 0.0001)

        let bottomBright = HybridBrightnessMapping.evaluate(
            sliderValue: 0.0,
            maxHardwareRaw: 100,
            subZeroEnabled: true,
            minimumVisibility: 0.60
        )
        #expect(abs(bottomBright.softwareOverlayOpacity - 0.40) < 0.0001)
    }

    @Test("Smart audio output matcher intercepts HDMI/DP monitor and passes through Bluetooth/Built-in")
    func smartDefaultAudioOutputMatching() {
        let candidates = [
            DisplayAudioCandidate(displayID: 1, name: "External 4K Display"),
            DisplayAudioCandidate(displayID: 2, name: "Studio DP")
        ]

        // 1. External 4K Display over HDMI -> matches display #1
        let hdmiQSN = AudioOutputDeviceDescriptor(
            deviceID: 10,
            name: "External 4K Display",
            transportType: kAudioDeviceTransportTypeHDMI
        )
        #expect(
            DefaultAudioOutputMatcher.matchedExternalDisplayID(
                defaultOutput: hdmiQSN,
                volumeCapableDisplays: candidates
            ) == 1
        )

        // 2. DisplayPort monitor -> matches display #2
        let dpMonitor = AudioOutputDeviceDescriptor(
            deviceID: 11,
            name: "Studio DP Audio",
            transportType: kAudioDeviceTransportTypeDisplayPort
        )
        #expect(
            DefaultAudioOutputMatcher.matchedExternalDisplayID(
                defaultOutput: dpMonitor,
                volumeCapableDisplays: candidates
            ) == 2
        )

        // 3. Bluetooth speaker (Studio BT Speaker) -> nil (passthrough to macOS!)
        let bluetoothSpeaker = AudioOutputDeviceDescriptor(
            deviceID: 12,
            name: "Studio BT Speaker",
            transportType: kAudioDeviceTransportTypeBluetooth
        )
        #expect(
            DefaultAudioOutputMatcher.matchedExternalDisplayID(
                defaultOutput: bluetoothSpeaker,
                volumeCapableDisplays: candidates
            ) == nil
        )

        // 4. Built-in Mac mini speaker -> nil (passthrough to macOS!)
        let builtInSpeaker = AudioOutputDeviceDescriptor(
            deviceID: 13,
            name: "Mac mini扬声器",
            transportType: kAudioDeviceTransportTypeBuiltIn
        )
        #expect(
            DefaultAudioOutputMatcher.matchedExternalDisplayID(
                defaultOutput: builtInSpeaker,
                volumeCapableDisplays: candidates
            ) == nil
        )
    }

    @Test("MediaKeyStepCalculator steps cleanly on 5% grid and 1% fine step without odd fractions")
    func mediaKeyFivePercentAndOnePercentSteps() {
        // Starting from probed 87%, normal Up snaps to 90% -> 95% -> 100%
        let up1 = MediaKeyStepCalculator.nextValue(current: 0.87, isUp: true, fineStep: false)
        let up2 = MediaKeyStepCalculator.nextValue(current: up1, isUp: true, fineStep: false)
        let up3 = MediaKeyStepCalculator.nextValue(current: up2, isUp: true, fineStep: false)
        #expect(abs(up1 - 0.90) < 0.0001)
        #expect(abs(up2 - 0.95) < 0.0001)
        #expect(abs(up3 - 1.00) < 0.0001)

        // Starting from 87%, normal Down snaps to 85% -> 80%
        let down1 = MediaKeyStepCalculator.nextValue(current: 0.87, isUp: false, fineStep: false)
        let down2 = MediaKeyStepCalculator.nextValue(current: down1, isUp: false, fineStep: false)
        #expect(abs(down1 - 0.85) < 0.0001)
        #expect(abs(down2 - 0.80) < 0.0001)

        // Shift+Option fine step moves by exact 1%
        let fineUp = MediaKeyStepCalculator.nextValue(current: 0.87, isUp: true, fineStep: true)
        let fineDown = MediaKeyStepCalculator.nextValue(current: 0.87, isUp: false, fineStep: true)
        #expect(abs(fineUp - 0.88) < 0.0001)
        #expect(abs(fineDown - 0.86) < 0.0001)
    }

    @Test("HardwareVolumeMapping preserves exact 0 and maxRaw without software curve distortion")
    func hardwareVolumeMappingExact() {
        #expect(HardwareVolumeMapping.rawValue(fromNormalized: 0.0, max: 100) == 0)
        #expect(HardwareVolumeMapping.rawValue(fromNormalized: 0.01, max: 100) == 1)
        #expect(HardwareVolumeMapping.rawValue(fromNormalized: 0.56, max: 100) == 56)
        #expect(HardwareVolumeMapping.rawValue(fromNormalized: 1.0, max: 100) == 100)
    }

    @Test("Matched external display falls back to sole volume-capable monitor on HDMI/DP and ignores non-display sinks")
    func matchedExternalDisplaySingleMonitorFallbackAndSafety() {
        let singleDisplay = [DisplayAudioCandidate(displayID: 42, name: "Studio Reference 4K")]
        let dualDisplays = [
            DisplayAudioCandidate(displayID: 42, name: "Alpha 4K"),
            DisplayAudioCandidate(displayID: 99, name: "Beta 4K")
        ]

        // Single volume-capable external display + unmatched HDMI sink name -> safe single-monitor fallback
        let hdmiFallbackOutput = AudioOutputDeviceDescriptor(
            deviceID: 11,
            name: "Monitor Audio Sink",
            transportType: kAudioDeviceTransportTypeHDMI
        )
        #expect(
            DefaultAudioOutputMatcher.matchedExternalDisplayID(
                defaultOutput: hdmiFallbackOutput,
                volumeCapableDisplays: singleDisplay
            ) == 42
        )

        // Two volume-capable displays + ambiguous HDMI sink name -> refuse to guess
        #expect(
            DefaultAudioOutputMatcher.matchedExternalDisplayID(
                defaultOutput: hdmiFallbackOutput,
                volumeCapableDisplays: dualDisplays
            ) == nil
        )

        // DisplayPort exact/normalized match among two displays routes to the matching monitor
        let dpMatchedOutput = AudioOutputDeviceDescriptor(
            deviceID: 12,
            name: "beta 4k",
            transportType: kAudioDeviceTransportTypeDisplayPort
        )
        #expect(
            DefaultAudioOutputMatcher.matchedExternalDisplayID(
                defaultOutput: dpMatchedOutput,
                volumeCapableDisplays: dualDisplays
            ) == 99
        )

        // Bluetooth / Built-in outputs never route keys to external monitor even with one external display
        let btOutput = AudioOutputDeviceDescriptor(
            deviceID: 13,
            name: "Studio BT Speaker",
            transportType: kAudioDeviceTransportTypeBluetooth
        )
        let builtInOutput = AudioOutputDeviceDescriptor(
            deviceID: 14,
            name: "Built-in Speaker",
            transportType: kAudioDeviceTransportTypeBuiltIn
        )
        #expect(
            DefaultAudioOutputMatcher.matchedExternalDisplayID(
                defaultOutput: btOutput,
                volumeCapableDisplays: singleDisplay
            ) == nil
        )
        #expect(
            DefaultAudioOutputMatcher.matchedExternalDisplayID(
                defaultOutput: builtInOutput,
                volumeCapableDisplays: singleDisplay
            ) == nil
        )
        #expect(
            DefaultAudioOutputMatcher.matchedExternalDisplayID(
                defaultOutput: nil,
                volumeCapableDisplays: singleDisplay
            ) == nil
        )
    }

    @MainActor
    @Test("DefaultAudioOutputObserver fast-path hits cache and self-heals on live AudioDeviceID drift")
    func audioOutputObserverSelfHealsOnDeviceSwitch() async {
        struct MockAudioState: Sendable {
            var active: AudioOutputDeviceDescriptor?
            var readDeviceCalls = 0
            var readIDCalls = 0
        }

        let initialBT = AudioOutputDeviceDescriptor(
            deviceID: 100,
            name: "Studio BT Speaker",
            transportType: kAudioDeviceTransportTypeBluetooth
        )
        let switchedHDMI = AudioOutputDeviceDescriptor(
            deviceID: 200,
            name: "External 4K Display",
            transportType: kAudioDeviceTransportTypeHDMI
        )

        let stateLock = OSAllocatedUnfairLock(initialState: MockAudioState(active: initialBT))
        let observer = DefaultAudioOutputObserver(
            readDevice: {
                stateLock.withLock { state in
                    state.readDeviceCalls += 1
                    return state.active
                }
            },
            readDeviceID: {
                stateLock.withLock { state in
                    state.readIDCalls += 1
                    return state.active?.deviceID
                }
            }
        )

        observer.refreshCacheNow()
        #expect(observer.latestCachedOutputDevice() == initialBT)
        #expect(stateLock.withLock { $0.readDeviceCalls } == 1)

        // Fast-path: live ID matches cached ID -> no full descriptor re-read
        let hit = observer.resolveLatestOutputDevice()
        #expect(hit == initialBT)
        #expect(stateLock.withLock { ($0.readIDCalls, $0.readDeviceCalls) } == (1, 1))

        // Switch live device BT -> HDMI without any HAL notification firing
        stateLock.withLock { $0.active = switchedHDMI }
        let healed = observer.resolveLatestOutputDevice()
        #expect(healed == switchedHDMI)
        #expect(observer.latestCachedOutputDevice() == switchedHDMI)
        #expect(stateLock.withLock { ($0.readIDCalls, $0.readDeviceCalls) } == (2, 2))

        // Next lookup hits updated cache cleanly
        let hitAfterHeal = observer.resolveLatestOutputDevice()
        #expect(hitAfterHeal == switchedHDMI)
        #expect(stateLock.withLock { ($0.readIDCalls, $0.readDeviceCalls) } == (3, 2))

        // Clearing active device clears cache safely
        stateLock.withLock { $0.active = nil }
        #expect(observer.resolveLatestOutputDevice() == nil)
        #expect(observer.latestCachedOutputDevice() == nil)
        await Task.yield()
        #expect(observer.cachedOutputDevice == nil)
    }
}
