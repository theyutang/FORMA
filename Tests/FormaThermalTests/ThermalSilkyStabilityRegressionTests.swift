import AppKit
import FormaCore
import FormaThermal
import Foundation
import os
import Testing

private final class StabilityTestBackend: ThermalHardwareBackend, Sendable {
    struct State: Sendable {
        var cpuCelsius: Double = 55.0
        var currentRPM: Int = 1200
        var smcConnected = true
        var emptySensorsNextCount = 0
        var sampleCount = 0
    }

    let lock = OSAllocatedUnfairLock(initialState: State())

    func readFanCount() -> Int? { 1 }

    func sampleRawState() -> RawThermalHardwareSample {
        lock.withLock { state in
            state.sampleCount += 1
            if state.emptySensorsNextCount > 0 {
                state.emptySensorsNextCount -= 1
                return RawThermalHardwareSample(
                    smcConnected: state.smcConnected,
                    fanCount: 1,
                    fans: [FanReading(index: 0, currentRPM: state.currentRPM, minimumSafeRPM: 1000, maximumSafeRPM: 4900)],
                    sensors: [],
                    iohidSensorCount: 0,
                    thermalPressure: .nominal
                )
            }

            let fans = state.smcConnected
                ? [FanReading(index: 0, currentRPM: state.currentRPM, minimumSafeRPM: 1000, maximumSafeRPM: 4900)]
                : []
            let sensors = state.smcConnected
                ? [
                    ThermalSensorReading(
                        id: "smc:Tp01",
                        label: "CPU 性能核探头 01 (Tp01)",
                        celsius: state.cpuCelsius,
                        category: .cpu,
                        source: .smc,
                        rawKey: "Tp01",
                        isPrimaryRepresentative: true
                    )
                ]
                : []
            return RawThermalHardwareSample(
                smcConnected: state.smcConnected,
                fanCount: 1,
                fans: fans,
                sensors: sensors,
                iohidSensorCount: 0,
                thermalPressure: .nominal
            )
        }
    }

    func close() {}
}

private actor StabilityMockHelperClient: ThermalHelperControlling {
    var writtenTargets: [Int] = []
    var restoreCount = 0
    var heartbeatCount = 0
    var connectAndPingShouldFail = false
    var nextConnectAndPingDelay: Duration?
    var nextSetTargetDelay: Duration?
    var nextSetTargetErrors: [Error] = []
    var nextHeartbeatReply: ThermalHelperHeartbeatReply?
    var disconnectHandler: (@Sendable () -> Void)?

    func setNextWriteErrors(_ errors: [Error]) {
        nextSetTargetErrors = errors
    }

    func setConnectAndPingShouldFail(_ fail: Bool) {
        connectAndPingShouldFail = fail
    }

    func setNextConnectAndPingDelay(_ delay: Duration?) {
        nextConnectAndPingDelay = delay
    }

    func setNextSetTargetDelay(_ delay: Duration?) {
        nextSetTargetDelay = delay
    }

    func setNextHeartbeatReply(_ reply: ThermalHelperHeartbeatReply?) {
        nextHeartbeatReply = reply
    }

    func clearWrittenTargets() {
        writtenTargets.removeAll()
    }

    func currentHelperStatus() async -> HelperStatus {
        connectAndPingShouldFail ? .registeredDisconnected : .connected
    }

    func registerDaemon() async throws -> HelperStatus {
        .connected
    }

    func connectAndPing() async throws -> ThermalHelperPingReply {
        if let delay = nextConnectAndPingDelay {
            nextConnectAndPingDelay = nil
            try? await Task.sleep(for: delay)
        }
        if connectAndPingShouldFail {
            throw FormaError.helperConnectionFailed(reason: "Simulated Helper unavailable after wake")
        }
        return ThermalHelperPingReply(isReachable: true, isManualOverrideActive: false, fanCount: 1, helperVersion: "1.0.0")
    }

    func setFanTargetRPM(fanIndex: Int, targetRPM: Int) async throws -> Int {
        if let delay = nextSetTargetDelay {
            nextSetTargetDelay = nil
            try? await Task.sleep(for: delay)
        }
        if !nextSetTargetErrors.isEmpty {
            let err = nextSetTargetErrors.removeFirst()
            throw err
        }
        writtenTargets.append(targetRPM)
        return targetRPM
    }

    func restoreSystemAutoControl() async throws {
        restoreCount += 1
    }

    func sendHeartbeat() async throws -> ThermalHelperHeartbeatReply {
        heartbeatCount += 1
        if let custom = nextHeartbeatReply {
            return custom
        }
        return ThermalHelperHeartbeatReply(accepted: true, isManualOverrideActive: true)
    }

    func disconnect() async {}

    func setDisconnectHandler(_ handler: (@Sendable () -> Void)?) async {
        disconnectHandler = handler
    }
}

private final class ActivityTokenTracker: Sendable {
    struct State: Sendable {
        var beginCount = 0
        var endCount = 0
        var activeCount = 0
        var lastOptions: ProcessInfo.ActivityOptions?
        var lastReason: String?
    }

    let lock = OSAllocatedUnfairLock(initialState: State())

    var adapter: ThermalProcessActivityAdapter {
        ThermalProcessActivityAdapter(
            begin: { [lock] options, reason in
                lock.withLock { state in
                    state.beginCount += 1
                    state.activeCount += 1
                    state.lastOptions = options
                    state.lastReason = reason
                }
                return ThermalActivityTokenBox(NSObject())
            },
            end: { [lock] _ in
                lock.withLock { state in
                    state.endCount += 1
                    state.activeCount -= 1
                }
            }
        )
    }
}

@Suite("THRM-005C Silky Ramp, App Nap Heartbeat, Wake Recovery & Jitter Tolerance")
struct ThermalSilkyStabilityRegressionTests {
    @Test("Long steady-state idle never overdrafts RPM step quota across gentle/balanced/responsive profiles")
    func longIdleFixedStepCapAndFineQuantization() {
        let minRPM = 1000
        let maxRPM = 4900

        for profile in ThermalSmoothingProfile.allCases {
            // Quantization at 20-25 RPM, deadband 25-35 RPM, write cadence strictly below 1.2s active sampling loop (no skipped beats!)
            #expect(profile.stepQuantizationRPM >= 20 && profile.stepQuantizationRPM <= 25)
            #expect(profile.deadbandRPM >= 25 && profile.deadbandRPM <= 35)
            #expect(profile.minWriteIntervalSeconds >= 0.9 && profile.minWriteIntervalSeconds < 1.2)
            #expect(profile.maxStepUpRPM >= 80 && profile.maxStepUpRPM <= 280)
            #expect(profile.maxStepDownRPM < profile.maxStepUpRPM)

            // After 300s steady idle, single-step climb is STRICTLY capped to maxStepUpRPM (never 950-2000 RPM!)
            let upAfterLongIdle = FanSpeedRampLimiter.computeNextTarget(
                desiredRPM: 4200,
                lastAppliedRPM: 1500,
                minimumSafeRPM: minRPM,
                maximumSafeRPM: maxRPM,
                isEmergency: false,
                elapsedSinceLastWrite: 300.0,
                profile: profile
            )
            #expect(upAfterLongIdle.shouldWrite == true)
            #expect(upAfterLongIdle.targetRPM == 1500 + profile.maxStepUpRPM)

            // After 300s steady idle, single-step fall is STRICTLY capped to maxStepDownRPM (~60% gentler)
            let downAfterLongIdle = FanSpeedRampLimiter.computeNextTarget(
                desiredRPM: 1200,
                lastAppliedRPM: 3000,
                minimumSafeRPM: minRPM,
                maximumSafeRPM: maxRPM,
                isEmergency: false,
                elapsedSinceLastWrite: 300.0,
                profile: profile
            )
            #expect(downAfterLongIdle.shouldWrite == true)
            #expect(downAfterLongIdle.targetRPM == 3000 - profile.maxStepDownRPM)
        }
    }

    @Test("Mode switch & fixed RPM soft-start from real fan.currentRPM while >=100°C emergency jumps immediately to F0Mx")
    func softStartOnPresetAndFixedRPMVersusInstantEmergencyMax() async throws {
        let backend = StabilityTestBackend()
        backend.lock.withLock { state in
            state.cpuCelsius = 80.0
            state.currentRPM = 1300
        }
        let helper = StabilityMockHelperClient()
        let virtualUptime = OSAllocatedUnfairLock<TimeInterval>(initialState: 1000.0)

        let module = FormaThermalModule(
            backend: backend,
            helperClient: helper,
            initialSmoothingProfile: .balanced,
            sleepWakeCenter: NotificationCenter(),
            processNotificationCenter: NotificationCenter(),
            activeControlSamplingInterval: .milliseconds(35),
            heartbeatInterval: .milliseconds(60),
            monotonicSeconds: { virtualUptime.withLock { $0 } }
        )

        try await module.start()

        // 1. Preset switch from real 1300 RPM when curve wants high speed -> preset transition glide (+400 RPM/0.5s for 高负载开发)!
        try await module.setMode(.preset("高负载开发"))
        let transitionStepUp = FanModeTransitionRamp.maxPerformance.maxStepUpRPM
        let presetFirstWrite = await helper.writtenTargets.first
        #expect(presetFirstWrite == 1300 + transitionStepUp)

        // Advance virtual uptime by 0.5s (aligned with 0.5s mode-transition cadence) -> next tick glides another +400 RPM!
        virtualUptime.withLock { $0 += 0.5 }
        try await Task.sleep(for: .milliseconds(80))
        let targetsAfterStep = await helper.writtenTargets
        #expect(targetsAfterStep.contains(1300 + transitionStepUp * 2))

        // 2. Manual Fixed RPM switch from real 1300 RPM to 3500 RPM -> jumps IMMEDIATELY to 3500 RPM in a single write (no crawl)!
        await helper.clearWrittenTargets()
        try await module.setMode(.fixedRPM(3500))
        let fixedWrites = await helper.writtenTargets
        #expect(fixedWrites.first == 3500)
        // Steady-state holds 3500 RPM with 0 redundant writes even after advancing time
        virtualUptime.withLock { $0 += 3.0 }
        try await Task.sleep(for: .milliseconds(80))
        #expect(await helper.writtenTargets.count == 1)

        // 3. Emergency overheat (>= 100°C) bypasses soft-start and jumps IMMEDIATELY to F0Mx (4900 RPM)!
        await helper.clearWrittenTargets()
        backend.lock.withLock { $0.cpuCelsius = 102.0 }
        try await module.setMode(.preset("积极散热"))
        #expect(await helper.writtenTargets.first == 4900)

        await helper.clearWrittenTargets()
        try await module.setMode(.fixedRPM(1800))
        #expect(await helper.writtenTargets.first == 4900)

        await module.stop()
    }

    @Test("App Nap activity token is acquired only in active manual mode and 100% paired-released on auto, sleep, stop, and deinit")
    func processActivityTokenPairedLifecycle() async throws {
        let tracker = ActivityTokenTracker()
        let backend = StabilityTestBackend()
        let helper = StabilityMockHelperClient()
        let sleepCenter = NotificationCenter()

        do {
            let module = FormaThermalModule(
                backend: backend,
                helperClient: helper,
                sleepWakeCenter: sleepCenter,
                processNotificationCenter: NotificationCenter(),
                activeControlSamplingInterval: .milliseconds(50),
                heartbeatInterval: .milliseconds(50),
                wakeRecoveryDelay: .milliseconds(30),
                processActivity: tracker.adapter
            )

            // Default heartbeat interval tightened to 1.5s while Helper watchdog stays 5.0s
            #expect(ThermalHelperConstants.defaultHeartbeatInterval == .milliseconds(1500))
            #expect(ThermalHelperConstants.defaultWatchdogTimeoutSeconds == 5.0)

            try await module.start()
            // System auto -> 0 activity tokens held!
            #expect(tracker.lock.withLock { $0.activeCount } == 0)

            // Enter manual preset -> exactly 1 activity token held with anti-App-Nap latencyCritical options
            try await module.setMode(.preset("积极散热"))
            let whileManual = tracker.lock.withLock { $0 }
            #expect(whileManual.activeCount == 1)
            #expect(whileManual.beginCount == 1)
            #expect(whileManual.lastOptions == [.userInitiatedAllowingIdleSystemSleep, .latencyCritical])
            #expect(whileManual.lastReason == "FORMA active thermal fan control heartbeat")

            // Return to .systemAuto -> paired endActivity immediately releases token (activeCount == 0)
            try await module.restoreSystemAutoControl()
            #expect(tracker.lock.withLock { $0.activeCount } == 0)
            #expect(tracker.lock.withLock { $0.endCount } == 1)

            // Re-enter manual, then sleep -> paired endActivity releases token before sleep
            try await module.setMode(.fixedRPM(2200))
            #expect(tracker.lock.withLock { $0.activeCount } == 1)
            sleepCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
            try await Task.sleep(for: .milliseconds(50))
            #expect(tracker.lock.withLock { $0.activeCount } == 0)

            // Wake recovers manual mode -> token re-acquired (activeCount == 1)
            sleepCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
            try await Task.sleep(for: .milliseconds(90))
            #expect(tracker.lock.withLock { $0.activeCount } == 1)

            // Explicit stop() -> paired endActivity releases token (activeCount == 0)
            await module.stop()
            #expect(tracker.lock.withLock { $0.activeCount } == 0)

            // Restart, enter manual again, and leave scope WITHOUT calling stop() -> deinit releases remaining token!
            try await module.start()
            try await module.setMode(.fixedRPM(2400))
            #expect(tracker.lock.withLock { $0.activeCount } == 1)
            _ = module
        }

        // Allow weak-capture sleeping tasks to release and deinit to settle -> zero leaked activity tokens
        try await Task.sleep(for: .milliseconds(90))
        let finalCounts = tracker.lock.withLock { $0 }
        #expect(finalCounts.activeCount == 0)
        #expect(finalCounts.beginCount == finalCounts.endCount)
    }

    @Test("Sleep restores auto immediately, DarkWake secondary sleep never fights sleep, and real wake soft-start recovers pre-sleep mode")
    func sleepRestoreDarkWakeSafetyAndWakeRecovery() async throws {
        let backend = StabilityTestBackend()
        backend.lock.withLock { state in
            state.cpuCelsius = 68.0
            state.currentRPM = 1400
        }
        let helper = StabilityMockHelperClient()
        let sleepCenter = NotificationCenter()

        let module = FormaThermalModule(
            backend: backend,
            helperClient: helper,
            initialSmoothingProfile: .balanced,
            sleepWakeCenter: sleepCenter,
            processNotificationCenter: NotificationCenter(),
            activeControlSamplingInterval: .milliseconds(50),
            heartbeatInterval: .milliseconds(60),
            wakeRecoveryDelay: .milliseconds(50)
        )

        try await module.start()
        try await module.setMode(.fixedRPM(3000))
        #expect(await module.currentSnapshot().mode == .fixedRPM(3000))

        // 1. System willSleep -> immediately restores auto (restoreCount == 1, mode == .systemAuto)
        await helper.clearWrittenTargets()
        sleepCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        try await Task.sleep(for: .milliseconds(50))
        #expect(await helper.restoreCount == 1)
        #expect(await module.currentSnapshot().mode == .systemAuto)

        // 2. DarkWake: brief didWake followed by secondary willSleep BEFORE 50ms wakeRecoveryDelay -> must NOT write or fight sleep!
        sleepCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        try await Task.sleep(for: .milliseconds(20))
        sleepCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        try await Task.sleep(for: .milliseconds(100))
        #expect(await module.currentSnapshot().mode == .systemAuto)
        #expect(await helper.writtenTargets.isEmpty)

        // 3. Real wake with real fan at 1400 RPM -> verifies Helper + sensors and immediately restores .fixedRPM(3000) to 3000 RPM!
        backend.lock.withLock { $0.currentRPM = 1400 }
        sleepCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        try await Task.sleep(for: .milliseconds(120))
        let recoveredSnap = await module.currentSnapshot()
        #expect(recoveredSnap.mode == .fixedRPM(3000))
        #expect(recoveredSnap.lastAutoFallbackNotice == nil)
        #expect(await helper.writtenTargets.first == 3000)

        await module.stop()
    }

    @Test("Single transient sensor/write jitter is tolerated via retry while consecutive failures or fatal errors revert to auto with lastAutoFallbackNotice")
    func transientJitterRetryConsecutiveFallbackAndCodableNotice() async throws {
        // 1. Backward-compatible Codable decoding of ThermalSnapshot without `lastAutoFallbackNotice`
        let legacyJSON = Data("""
        {
          "sensors": [],
          "fans": [],
          "mode": {"systemAuto": {}},
          "helperStatus": "connected",
          "thermalPressure": "nominal",
          "smcConnected": true,
          "iohidSensorCount": 0,
          "smoothingProfile": "balanced",
          "temperatureAggregation": "average",
          "timestamp": 0
        }
        """.utf8)
        let decodedLegacy = try JSONDecoder().decode(ThermalSnapshot.self, from: legacyJSON)
        #expect(decodedLegacy.lastAutoFallbackNotice == nil)

        let backend = StabilityTestBackend()
        backend.lock.withLock { state in
            state.cpuCelsius = 76.0
            state.currentRPM = 1200
        }
        let helper = StabilityMockHelperClient()
        let virtualUptime = OSAllocatedUnfairLock<TimeInterval>(initialState: 2000.0)

        let module = FormaThermalModule(
            backend: backend,
            helperClient: helper,
            initialSmoothingProfile: .balanced,
            sleepWakeCenter: NotificationCenter(),
            processNotificationCenter: NotificationCenter(),
            activeControlSamplingInterval: .milliseconds(40),
            heartbeatInterval: .milliseconds(200),
            transientRetryDelay: .milliseconds(15),
            monotonicSeconds: { virtualUptime.withLock { $0 } }
        )

        try await module.start()
        try await module.setMode(.preset("高负载开发"))
        #expect(await module.currentSnapshot().mode == .preset("高负载开发"))

        // 2. Single transient empty sensor sample -> MUST stay in active curve without kicking back to auto!
        backend.lock.withLock { $0.emptySensorsNextCount = 1 }
        _ = try await module.readSnapshot()
        #expect(await module.currentSnapshot().mode == .preset("高负载开发"))
        #expect(await module.currentSnapshot().lastAutoFallbackNotice == nil)

        // 3. Single transient non-fatal write failure -> retried once and succeeds, staying in active curve!
        await helper.setNextWriteErrors([
            FormaError.hardwareIOFailed(component: "FormaThermalHelper", code: -1, message: "温度探头单次读数抖动，本次跳过写入")
        ])
        virtualUptime.withLock { $0 += 2.0 }
        _ = try await module.readSnapshot()
        #expect(await module.currentSnapshot().mode == .preset("高负载开发"))
        #expect(await module.currentSnapshot().lastAutoFallbackNotice == nil)

        // 4. Two consecutive non-fatal write failures -> immediately reverts to .systemAuto with non-nil Chinese notice!
        await helper.setNextWriteErrors([
            FormaError.hardwareIOFailed(component: "FormaThermalHelper", code: -1, message: "SMC 写入暂忙 #1"),
            FormaError.hardwareIOFailed(component: "FormaThermalHelper", code: -1, message: "SMC 写入暂忙 #2")
        ])
        virtualUptime.withLock { $0 += 2.0 }
        _ = try await module.readSnapshot()
        let afterDoubleFail = await module.currentSnapshot()
        #expect(afterDoubleFail.mode == .systemAuto)
        #expect(afterDoubleFail.lastAutoFallbackNotice?.isEmpty == false)

        // 5. User switches mode again -> clears lastAutoFallbackNotice to nil!
        try await module.setMode(.fixedRPM(2600))
        #expect(await module.currentSnapshot().mode == .fixedRPM(2600))
        #expect(await module.currentSnapshot().lastAutoFallbackNotice == nil)

        // 6. Two consecutive empty sensor reads -> immediately reverts to .systemAuto with notice!
        backend.lock.withLock { $0.emptySensorsNextCount = 2 }
        _ = try await module.readSnapshot()
        #expect(await module.currentSnapshot().mode == .fixedRPM(2600))
        _ = try await module.readSnapshot()
        let afterSensorFail = await module.currentSnapshot()
        #expect(afterSensorFail.mode == .systemAuto)
        #expect(afterSensorFail.lastAutoFallbackNotice?.contains("传感器") == true)

        await module.stop()
    }

    @Test("Rapid setSamplingMode toggling never resets or starves active watchdog heartbeat (QA-009 P1-1)")
    func rapidSamplingModeTogglesDoNotStarveHeartbeat() async throws {
        let backend = StabilityTestBackend()
        let helper = StabilityMockHelperClient()

        let module = FormaThermalModule(
            backend: backend,
            helperClient: helper,
            sleepWakeCenter: NotificationCenter(),
            processNotificationCenter: NotificationCenter(),
            popoverSamplingInterval: .milliseconds(200),
            detailWindowSamplingInterval: .milliseconds(150),
            menuBarSamplingInterval: .milliseconds(500),
            activeControlSamplingInterval: .milliseconds(60),
            heartbeatInterval: .milliseconds(70)
        )

        try await module.start()
        try await module.setMode(.fixedRPM(2500))
        #expect(await module.currentSnapshot().mode == .fixedRPM(2500))

        // Toggle SamplingMode every 20ms (< 70ms heartbeatInterval) for ~240ms across all 4 modes.
        // Without heartbeat reuse, every toggle cancels the sleeping heartbeatTask and heartbeatCount stays 0!
        let sequence: [SamplingMode] = [.popoverOpen, .menuBarVisible, .detailWindowOpen, .idle]
        for step in 0..<12 {
            await module.setSamplingMode(sequence[step % sequence.count])
            try await Task.sleep(for: .milliseconds(20))
        }

        let heartbeats = await helper.heartbeatCount
        #expect(heartbeats >= 2)
        #expect(await module.currentSnapshot().mode == .fixedRPM(2500))

        await module.stop()
    }

    @Test("Concurrent user setMode during wake recovery is never clobbered or flagged with false fallback notice (QA-009 P1-2)")
    func concurrentUserModeChangeDuringWakeRecoveryWinsCleanly() async throws {
        let backend = StabilityTestBackend()
        backend.lock.withLock { state in
            state.cpuCelsius = 62.0
            state.currentRPM = 1400
        }
        let helper = StabilityMockHelperClient()
        let sleepCenter = NotificationCenter()

        let module = FormaThermalModule(
            backend: backend,
            helperClient: helper,
            initialSmoothingProfile: .balanced,
            sleepWakeCenter: sleepCenter,
            processNotificationCenter: NotificationCenter(),
            activeControlSamplingInterval: .milliseconds(50),
            heartbeatInterval: .milliseconds(60),
            wakeRecoveryDelay: .milliseconds(20)
        )

        try await module.start()
        try await module.setMode(.fixedRPM(2400))
        #expect(await module.currentSnapshot().mode == .fixedRPM(2400))

        // Enter sleep -> restores auto once (restoreCount == 1)
        sleepCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        try await Task.sleep(for: .milliseconds(45))
        #expect(await helper.restoreCount == 1)
        #expect(await module.currentSnapshot().mode == .systemAuto)

        // Suspend wake recovery inside setFanTargetRPM so user mode switch interleaves right at the Helper write boundary
        await helper.setNextSetTargetDelay(.milliseconds(80))
        sleepCenter.post(name: NSWorkspace.didWakeNotification, object: nil)

        // Wait until wake recovery has cleared the 20ms delay and entered setFanTargetRPM, then user sets a NEW manual RPM
        try await Task.sleep(for: .milliseconds(45))
        try await module.setMode(.fixedRPM(3100))

        // Let the superseded wake recovery finish unwinding
        try await Task.sleep(for: .milliseconds(100))

        let finalSnap = await module.currentSnapshot()
        #expect(finalSnap.mode == .fixedRPM(3100))
        #expect(finalSnap.lastAutoFallbackNotice == nil)
        // Crucial: superseded wake recovery MUST NOT call helperClient.restoreSystemAutoControl() on top of the new mode!
        #expect(await helper.restoreCount == 1)

        await module.stop()
    }

    @Test("Preset switch uses preset-tuned fast-up/gentler-down transition glide, then hands off seamlessly to steady-state ramp")
    func presetModeSwitchGlidesFastUpGentlerDownThenHandsOffToSteadyState() async throws {
        let backend = StabilityTestBackend()
        // At 50°C, 高负载开发 interpolates 0.325 -> 1000 + 3900 * 0.325 = 2267.5 -> quantized 2260 RPM
        backend.lock.withLock { state in
            state.cpuCelsius = 50.0
            state.currentRPM = 1200
        }
        let helper = StabilityMockHelperClient()
        let virtualUptime = OSAllocatedUnfairLock<TimeInterval>(initialState: 5000.0)

        let module = FormaThermalModule(
            backend: backend,
            helperClient: helper,
            initialSmoothingProfile: .balanced,
            sleepWakeCenter: NotificationCenter(),
            processNotificationCenter: NotificationCenter(),
            activeControlSamplingInterval: .seconds(60),
            modeTransitionSamplingInterval: .seconds(60),
            heartbeatInterval: .seconds(60),
            monotonicSeconds: { virtualUptime.withLock { $0 } }
        )

        try await module.start()

        // 1. Switch to 高负载开发 (+400 RPM per 0.5s glide): 1200 -> 1600 -> 2000 -> 2260 (settled!)
        try await module.setMode(.preset("高负载开发"))
        #expect(await helper.writtenTargets == [1600])

        virtualUptime.withLock { $0 += 0.5 }
        _ = try await module.readSnapshot()
        #expect(await helper.writtenTargets == [1600, 2000])

        virtualUptime.withLock { $0 += 0.5 }
        _ = try await module.readSnapshot()
        #expect(await helper.writtenTargets == [1600, 2000, 2260])

        // 2. Now settled in 高负载开发! Temperature rises to 80°C while staying in the SAME preset -> MUST use steady-state ramp!
        // At +0.5s (< steady-state 1.05s write guard): zero write (proves transition exited!).
        await helper.clearWrittenTargets()
        backend.lock.withLock { $0.cpuCelsius = 80.0 }
        virtualUptime.withLock { $0 += 0.5 }
        _ = try await module.readSnapshot()
        #expect(await helper.writtenTargets.isEmpty)

        // At +1.2s total since last write (>= steady-state 1.05s): climbs by steady-state balanced +160 RPM (NOT +400)!
        virtualUptime.withLock { $0 += 0.7 }
        _ = try await module.readSnapshot()
        #expect(await helper.writtenTargets == [2260 + ThermalSmoothingProfile.balanced.maxStepUpRPM])

        // 3. Switch from high physical RPM (4000) to 积极散热 at 48°C (target 1390 RPM) -> descends at -180 RPM/0.5s (gentler than +300 up!)
        await helper.clearWrittenTargets()
        backend.lock.withLock { state in
            state.cpuCelsius = 48.0
            state.currentRPM = 4000
        }
        try await module.setMode(.preset("积极散热"))
        #expect(await helper.writtenTargets == [3820])

        virtualUptime.withLock { $0 += 0.5 }
        _ = try await module.readSnapshot()
        #expect(await helper.writtenTargets == [3820, 3640])

        // 4. Switch from low physical RPM (1200) to 高负载开发 at 74°C (target ~4461 RPM) -> rises at +400 RPM/0.5s!
        await helper.clearWrittenTargets()
        backend.lock.withLock { state in
            state.cpuCelsius = 74.0
            state.currentRPM = 1200
        }
        try await module.setMode(.preset("高负载开发"))
        #expect(await helper.writtenTargets == [1600])

        virtualUptime.withLock { $0 += 0.5 }
        _ = try await module.readSnapshot()
        #expect(await helper.writtenTargets == [1600, 2000])

        await module.stop()
    }

    @Test("Mode transition exits cleanly on direction reversal, 15s timeout cap, and ignores redundant same-preset click")
    func modeTransitionExitsOnDirectionReversalTimeoutAndRedundantClick() async throws {
        let backend = StabilityTestBackend()
        backend.lock.withLock { state in
            state.cpuCelsius = 80.0
            state.currentRPM = 1300
        }
        let helper = StabilityMockHelperClient()
        let virtualUptime = OSAllocatedUnfairLock<TimeInterval>(initialState: 8000.0)

        let module = FormaThermalModule(
            backend: backend,
            helperClient: helper,
            initialSmoothingProfile: .balanced,
            sleepWakeCenter: NotificationCenter(),
            processNotificationCenter: NotificationCenter(),
            activeControlSamplingInterval: .seconds(60),
            modeTransitionSamplingInterval: .seconds(60),
            heartbeatInterval: .seconds(60),
            monotonicSeconds: { virtualUptime.withLock { $0 } }
        )

        try await module.start()

        // 1. Direction reversal mid-transition:
        // Switch to 高负载开发 at 80°C from 1300 RPM -> steps up to 1700, then 2100.
        try await module.setMode(.preset("高负载开发"))
        #expect(await helper.writtenTargets == [1700])
        virtualUptime.withLock { $0 += 0.5 }
        _ = try await module.readSnapshot()
        #expect(await helper.writtenTargets == [1700, 2100])

        // Suddenly drop CPU temp sharply so EMA falls below 2100 RPM's curve target (~48°C -> 1975 < 2100).
        // Let's switch to a quick-cooling custom scenario or feed enough time with cold temp:
        // At 0.5s later, raw=25°C -> EMA with tau=6.5s over 0.5s moves ~7.4% (80 -> 76), still > 2100.
        // Instead, feed 25°C at dt=14s (< 15s timeout! EMA moves ~88% -> ~31.4°C -> target = 1780 < 2100!).
        // Because direction reversed from rampingUp to below 2100, transition MUST exit immediately and use steady-state -95 (NOT -220)!
        await helper.clearWrittenTargets()
        backend.lock.withLock { $0.cpuCelsius = 25.0 }
        virtualUptime.withLock { $0 += 14.0 }
        _ = try await module.readSnapshot()
        #expect(await helper.writtenTargets == [2100 - ThermalSmoothingProfile.balanced.maxStepDownRPM])

        // 2. Timeout cap (15.0s):
        // Switch to 积极散热 from 4900 RPM at 48°C (target 1390) -> Step 0 drops by -180 to 4720.
        await helper.clearWrittenTargets()
        backend.lock.withLock { state in
            state.cpuCelsius = 48.0
            state.currentRPM = 4900
        }
        try await module.setMode(.preset("积极散热"))
        #expect(await helper.writtenTargets == [4720])

        // Advance past 15.0s transition timeout -> transition expires and next tick drops by steady-state -95 (NOT -180)!
        virtualUptime.withLock { $0 += 15.5 }
        _ = try await module.readSnapshot()
        #expect(await helper.writtenTargets == [4720, 4720 - ThermalSmoothingProfile.balanced.maxStepDownRPM])

        // 3. Redundant click on the SAME already-active steady-state preset MUST NOT trigger accelerated transition!
        await helper.clearWrittenTargets()
        backend.lock.withLock { state in
            state.cpuCelsius = 88.0
            state.currentRPM = 1200
        }
        // Re-clicking 积极散热 while already in steady-state 积极散热:
        // Preserves EMA & steady-state limiter (no +300 transition jump!).
        virtualUptime.withLock { $0 += 2.0 }
        try await module.setMode(.preset("积极散热"))
        let redundantWrite = try #require(await helper.writtenTargets.first)
        // Since previous applied target was 4625 (high) and EMA was around 48 -> ~60°C (target ~2248),
        // steady-state drops at most maxStepDownRPM (95) from 4625 -> 4530 (NOT restarting from 1200 or jumping by transition step)!
        #expect(redundantWrite == 4625 - ThermalSmoothingProfile.balanced.maxStepDownRPM)

        // 4. Legacy removed silent preset requests fall back cleanly to systemAuto
        try await module.setMode(.preset("静音均衡"))
        let migratedSnapshot = await module.currentSnapshot()
        #expect(migratedSnapshot.mode == .systemAuto)
        try await module.setMode(.preset("preset.silent_balanced"))
        #expect(await module.currentSnapshot().mode == .systemAuto)

        await module.stop()
    }
}
