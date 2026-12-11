import AppKit
import FormaCore
import FormaThermal
import FormaUI
import Foundation
import IOKit
import os
import Testing

private final class ConfigurableAuditBackend: ThermalHardwareBackend, Sendable {
    struct State: Sendable {
        var isConnectionOpen = false
        var openCount = 0
        var closeCount = 0
        var sampleCount = 0
        var smcConnected = true
        var configuredFanCount: Int? = 1
        var sensors: [ThermalSensorReading] = [
            ThermalSensorReading(
                id: "hid:NAND CH0 temp",
                label: "SSD 闪存控制器 (NAND CH0 temp)",
                celsius: 34.0,
                category: .storage,
                source: .iohid,
                rawKey: "NAND CH0 temp",
                isPrimaryRepresentative: true
            )
        ]
    }

    let lock = OSAllocatedUnfairLock(initialState: State())

    func readFanCount() -> Int? {
        lock.withLock { state in
            guard state.smcConnected else { return nil }
            if !state.isConnectionOpen {
                state.isConnectionOpen = true
                state.openCount += 1
            }
            return state.configuredFanCount
        }
    }

    func sampleRawState() -> RawThermalHardwareSample {
        lock.withLock { state in
            if state.smcConnected && !state.isConnectionOpen {
                state.isConnectionOpen = true
                state.openCount += 1
            }
            state.sampleCount += 1
            let fans: [FanReading] = (state.smcConnected && (state.configuredFanCount ?? 0) > 0)
                ? [FanReading(index: 0, currentRPM: 1700, minimumSafeRPM: 1000, maximumSafeRPM: 4900)]
                : []
            return RawThermalHardwareSample(
                smcConnected: state.smcConnected,
                fanCount: state.smcConnected ? state.configuredFanCount : nil,
                fans: fans,
                sensors: state.sensors,
                iohidSensorCount: state.sensors.count,
                thermalPressure: .nominal
            )
        }
    }

    func close() {
        lock.withLock { state in
            if state.isConnectionOpen {
                state.isConnectionOpen = false
                state.closeCount += 1
            }
        }
    }
}

private actor SlowModeSwitchProbeModule: FormaModule {
    nonisolated let moduleID: FormaModuleID = .thermal
    private(set) var recordedModes: [SamplingMode] = []
    var isEnabled: Bool { true }
    var runtimeState: ModuleRuntimeState { .running }
    var descriptor: FormaModuleDescriptor {
        FormaModuleDescriptor(id: .thermal, state: .running, milestoneTag: "TEST", statusSummary: "test")
    }

    func start() async throws {}
    func stop() async {}

    func setSamplingMode(_ mode: SamplingMode) async {
        if mode == .popoverOpen {
            try? await Task.sleep(for: .milliseconds(45))
        }
        recordedModes.append(mode)
    }
}

@Suite("QA-005 P0, P1 & P2 Regression Suite")
struct QAAudit005RegressionTests {
    @Test("P0-1: Short/empty byte slices and extreme finite floats (3.4e38, 1e20, Int.max) never trigger SIGILL")
    func truncatedBytesAndExtremeDoublesSafety() throws {
        // 1. Empty and truncated byte slices across all SMC formats return nil safely
        for dataType in ["flt ", "sp78", "fpe2", "ioft", "ui8 ", "ui16", "ui32", "si8 ", "si16"] {
            #expect(SMCDataDecoder.decodeDouble(dataType: dataType, bytes: []) == nil)
            if dataType != "ui8 " && dataType != "si8 " {
                #expect(SMCDataDecoder.decodeDouble(dataType: dataType, bytes: [0x42]) == nil)
            }
        }
        #expect(SMCDataDecoder.decodeDouble(dataType: "flt ", bytes: [0x00, 0x01, 0x02]) == nil)
        #expect(SMCDataDecoder.decodeDouble(dataType: "ioft", bytes: [0x01, 0x02, 0x03, 0x04, 0x05]) == nil)
        #expect(SMCDataDecoder.decodeUInt32KeyCount(dataType: "ui32", bytes: [0x00, 0x01]) == nil)

        // 2. Float32 greatestFiniteMagnitude (~3.4028235e38 = [FF FF 7F 7F]) & -3.4e38 ([FF FF 7F FF])
        let maxFltBytes: [UInt8] = [0xFF, 0xFF, 0x7F, 0x7F]
        let decodedHuge = SMCDataDecoder.decodeDouble(dataType: "flt ", bytes: maxFltBytes)
        #expect(decodedHuge != nil && (decodedHuge ?? 0) > 3.0e38)
        #expect(SMCDataDecoder.decodeUInt32KeyCount(dataType: "flt ", bytes: maxFltBytes) == nil)
        #expect(SMCDataDecoder.safeIntInRange(3.4e38, range: 0...100_000) == nil)
        #expect(SMCDataDecoder.safeIntInRange(-3.4e38, range: 0...100_000) == nil)
        #expect(SMCDataDecoder.safeClampedInt(1.0e20, min: 1000, max: Int.max) == Int.max)
        #expect(SMCDataDecoder.safeClampedInt(-1.0e20, min: 1000, max: Int.max) == 1000)

        // 3. ThermalSafetyClamper.clampRatio with 1e20, -1e20, NaN, and maximumSafeRPM == Int.max
        let hugeRatio = try ThermalSafetyClamper.clampRatio(1.0e20, minimumSafeRPM: 1000, maximumSafeRPM: 4900)
        #expect(hugeRatio.effectiveRPM == 4900)
        #expect(hugeRatio.requestedRPM == Int.max)
        #expect(hugeRatio.wasClampedAboveMaximum == true)

        let negHugeRatio = try ThermalSafetyClamper.clampRatio(-1.0e20, minimumSafeRPM: 1000, maximumSafeRPM: 4900)
        #expect(negHugeRatio.effectiveRPM == 1000)
        #expect(negHugeRatio.requestedRPM == Int.min)
        #expect(negHugeRatio.wasClampedBelowMinimum == true)

        let intMaxNan = try ThermalSafetyClamper.clampRatio(.nan, minimumSafeRPM: 1000, maximumSafeRPM: Int.max)
        #expect(intMaxNan.effectiveRPM == Int.max)
        #expect(intMaxNan.requestedRPM == Int.max)

        let intMaxMid = try ThermalSafetyClamper.clampRatio(0.5, minimumSafeRPM: 1000, maximumSafeRPM: Int.max)
        #expect(intMaxMid.effectiveRPM >= 1000 && intMaxMid.effectiveRPM <= Int.max)

        // 4. AppleSMCReadClient receiving corrupt 3.4e38 on fan keys never traps and skips corrupt fan cleanly
        let corruptDriver = SMCDriver(
            openConnection: { (KERN_SUCCESS, 77) },
            closeConnection: { _ in KERN_SUCCESS },
            callReadStruct: { _, req in
                var out = SMCParamStruct()
                let fnumCode = SMCDataDecoder.fourCC("FNum")
                let keyCountCode = SMCDataDecoder.fourCC("#KEY")
                if req.data8 == SMCReadSelector.getKeyInfo {
                    out.keyInfo = SMCKeyInfoData(dataSize: 4, dataType: SMCDataDecoder.fourCC("flt "))
                } else if req.data8 == SMCReadSelector.readKey {
                    if req.key == fnumCode {
                        out.setBytes([0x00, 0x00, 0x80, 0x3F]) // 1.0 fan
                    } else if req.key == keyCountCode {
                        out.setBytes(maxFltBytes) // Corrupt 3.4e38 #KEY count
                    } else {
                        out.setBytes(maxFltBytes) // Corrupt 3.4e38 F0Ac / F0Mn / F0Mx
                    }
                }
                return (KERN_SUCCESS, out)
            }
        )
        let client = AppleSMCReadClient(driver: corruptDriver)
        let snap = client.readSnapshot()
        #expect(snap.isConnected == true)
        #expect(snap.fans.isEmpty == true)
        client.close()
    }

    @Test("P0-2 & P2: NaN emergencyThresholdCelsius never disables thermal protection and hysteresis preserves emergency flag")
    func nanEmergencyThresholdAndHysteresisEmergencyFlag() throws {
        #expect(ThermalSafetyClamper.shouldForceEmergencyMax(celsius: 55.0, emergencyThresholdCelsius: .nan) == true)
        #expect(ThermalSafetyClamper.shouldForceEmergencyMax(celsius: 120.0, emergencyThresholdCelsius: .infinity) == true)

        let nanThresholdCurve = try FanCurveProfile(
            id: "test.nan.emergency",
            name: "NaN 阈值回退",
            points: [
                FanCurvePoint(celsius: 40.0, speedRatio: 0.1),
                FanCurvePoint(celsius: 80.0, speedRatio: 0.8)
            ],
            hysteresisCelsius: .nan,
            emergencyThresholdCelsius: .nan
        )
        #expect(nanThresholdCurve.emergencyThresholdCelsius == ThermalSafetyClamper.defaultEmergencyMaxCelsius)
        #expect(nanThresholdCurve.hysteresisCelsius == 2.0)

        let overTempEval = try nanThresholdCurve.evaluate(
            currentCelsius: 105.0,
            minimumSafeRPM: 1000,
            maximumSafeRPM: 4900
        )
        #expect(overTempEval.triggeredEmergencyProtection == true)
        #expect(overTempEval.target.effectiveRPM == 4900)

        // Overheat cooling hysteresis: 98°C threshold, 2.5°C deadband -> cooling from 99°C to 97°C holds 99°C AND keeps emergency=true
        let curve = try FanCurveProfile(
            id: "test.hysteresis.emergency",
            name: "迟滞满速保持",
            points: [
                FanCurvePoint(celsius: 45.0, speedRatio: 0.1),
                FanCurvePoint(celsius: 85.0, speedRatio: 0.8)
            ],
            hysteresisCelsius: 2.5,
            emergencyThresholdCelsius: 98.0
        )
        let heldEmergency = try curve.evaluate(
            currentCelsius: 97.0,
            previousEffectiveCelsius: 99.0,
            minimumSafeRPM: 1000,
            maximumSafeRPM: 4900
        )
        #expect(heldEmergency.evaluatedCelsius == 99.0)
        #expect(heldEmergency.target.effectiveRPM == 4900)
        #expect(heldEmergency.triggeredEmergencyProtection == true)
    }

    @Test("P1-7: FanCurveProfile custom Codable decoder rejects invalid JSON and normalizes non-monotonic JSON")
    func fanCurveCodableValidation() throws {
        let decoder = JSONDecoder()

        let singlePointJSON = Data("""
        {"id":"bad.1","name":"单点","points":[{"celsius":50,"speedRatio":0.5}]}
        """.utf8)
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(FanCurveProfile.self, from: singlePointJSON)
        }

        let duplicateTempJSON = Data("""
        {"id":"bad.dup","name":"同温点","points":[{"celsius":60,"speedRatio":0.2},{"celsius":60,"speedRatio":0.8}]}
        """.utf8)
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(FanCurveProfile.self, from: duplicateTempJSON)
        }

        let messyJSON = Data("""
        {
          "id": "messy.ok",
          "name": "乱序非单调",
          "sensorCategory": "gpu",
          "points": [
            {"celsius": 80.0, "speedRatio": 0.3},
            {"celsius": 45.0, "speedRatio": 0.6},
            {"celsius": 95.0, "speedRatio": 2.5}
          ],
          "hysteresisCelsius": -5.0,
          "emergencyThresholdCelsius": 50.0
        }
        """.utf8)
        let normalized = try decoder.decode(FanCurveProfile.self, from: messyJSON)
        #expect(normalized.sensorCategory == .gpu)
        #expect(normalized.points[0] == FanCurvePoint(celsius: 45.0, speedRatio: 0.6))
        #expect(normalized.points[1] == FanCurvePoint(celsius: 80.0, speedRatio: 0.6)) // Rectified monotonically
        #expect(normalized.points[2] == FanCurvePoint(celsius: 95.0, speedRatio: 1.0))
        #expect(normalized.hysteresisCelsius == 0.0)
        #expect(normalized.emergencyThresholdCelsius == 85.0)
    }

    @Test("P0-3, P1-4 & P2: Persistent SMC failure reconnects at most once, closes handle, returns offline, never fakes 1000/4900, and enforces flt/sp78/ioft + TpS rules")
    func smcPersistentFailureCapAndRealityFirstRules() {
        struct Counters: Sendable {
            var openCount = 0
            var closeCount = 0
            var readCallCount = 0
            var failAllReads = false
            var omitFanBounds = false
        }
        let counters = OSAllocatedUnfairLock(initialState: Counters())
        let nextConn = OSAllocatedUnfairLock<io_connect_t>(initialState: 200)

        let driver = SMCDriver(
            openConnection: {
                counters.withLock { $0.openCount += 1 }
                let cid = nextConn.withLock { val -> io_connect_t in
                    val += 1
                    return val
                }
                return (KERN_SUCCESS, cid)
            },
            closeConnection: { _ in
                counters.withLock { $0.closeCount += 1 }
                return KERN_SUCCESS
            },
            callReadStruct: { _, req in
                let state = counters.withLock { s -> Counters in
                    s.readCallCount += 1
                    return s
                }
                if state.failAllReads {
                    return (kIOReturnError, SMCParamStruct())
                }

                var out = SMCParamStruct()
                let fnumCode = SMCDataDecoder.fourCC("FNum")
                let f0AcCode = SMCDataDecoder.fourCC("F0Ac")
                let f0MnCode = SMCDataDecoder.fourCC("F0Mn")
                let f0MxCode = SMCDataDecoder.fourCC("F0Mx")
                let keyCountCode = SMCDataDecoder.fourCC("#KEY")
                let tp01Code = SMCDataDecoder.fourCC("Tp01")
                let tui8Code = SMCDataDecoder.fourCC("Tbad")

                switch req.data8 {
                case SMCReadSelector.getKeyFromIndex:
                    out.key = (req.data32 == 0) ? tp01Code : tui8Code
                case SMCReadSelector.getKeyInfo:
                    if req.key == fnumCode {
                        out.keyInfo = SMCKeyInfoData(dataSize: 1, dataType: SMCDataDecoder.fourCC("ui8 "))
                    } else if req.key == keyCountCode {
                        out.keyInfo = SMCKeyInfoData(dataSize: 4, dataType: SMCDataDecoder.fourCC("ui32"))
                    } else if req.key == tui8Code {
                        // Non-temperature integer key starting with 'T' -> must be filtered out by flt/sp78/ioft whitelist
                        out.keyInfo = SMCKeyInfoData(dataSize: 1, dataType: SMCDataDecoder.fourCC("ui8 "))
                    } else if state.omitFanBounds && (req.key == f0MnCode || req.key == f0MxCode) {
                        out.result = 132 // Missing F0Mn/F0Mx
                    } else {
                        out.keyInfo = SMCKeyInfoData(dataSize: 4, dataType: SMCDataDecoder.fourCC("flt "))
                    }
                case SMCReadSelector.readKey:
                    if req.key == fnumCode {
                        out.setBytes([0x01])
                    } else if req.key == keyCountCode {
                        // 50 candidate keys
                        out.setBytes([0x00, 0x00, 0x00, 0x32])
                    } else if req.key == f0AcCode {
                        out.setBytes([0x00, 0xE0, 0xE9, 0x44])
                    } else if req.key == f0MnCode {
                        out.setBytes([0x00, 0x00, 0x7A, 0x44])
                    } else if req.key == f0MxCode {
                        out.setBytes([0x00, 0x20, 0x99, 0x45])
                    } else if req.key == tp01Code {
                        out.setBytes([0xAC, 0x7C, 0x43, 0x42])
                    } else if req.key == tui8Code {
                        out.setBytes([0x2A]) // 42 -> would pass Celsius range if ui8 weren't excluded!
                    }
                default:
                    return (kIOReturnBadArgument, SMCParamStruct())
                }
                return (KERN_SUCCESS, out)
            }
        )

        let client = AppleSMCReadClient(driver: driver)

        // Step A: Missing F0Mn/F0Mx -> skips fan instead of inventing 1000/4900, and excludes 'ui8 ' Tbad key
        counters.withLock { $0.omitFanBounds = true }
        let snapMissingBounds = client.readSnapshot()
        #expect(snapMissingBounds.isConnected == true)
        #expect(snapMissingBounds.fans.isEmpty == true)
        #expect(snapMissingBounds.temperatureValuesByKey["Tp01"] != nil)
        #expect(snapMissingBounds.temperatureValuesByKey["Tbad"] == nil)

        // Step B: Persistent failure across 50 cached keys -> reconnects ONLY ONCE, closes handle, returns isConnected=false!
        counters.withLock { s in
            s.omitFanBounds = false
            s.failAllReads = true
            s.openCount = 0
            s.closeCount = 0
            s.readCallCount = 0
        }
        let failedSnap = client.readSnapshot()
        let afterFail = counters.withLock { $0 }
        #expect(failedSnap.isConnected == false)
        #expect(failedSnap.fans.isEmpty == true)
        #expect(failedSnap.temperatureValuesByKey.isEmpty == true)
        #expect(client.isConnected == false)
        #expect(afterFail.openCount == 1)  // Exactly 1 single reconnect attempt!
        #expect(afterFail.closeCount == 2) // Closed stale conn + closed failed reconnect conn!
        #expect(afterFail.readCallCount == 2)

        // Step C: Verify TpS* classifies as .boardAndPower (not swallowed by CPU 'Tp*')
        let psuReadings = ThermalSensorCatalog.buildUnifiedReadings(
            smcTemperatures: ["TpS0": 36.5, "Tp01": 48.0],
            hidTemperatures: [:]
        )
        #expect(psuReadings.first(where: { $0.rawKey == "TpS0" })?.category == .boardAndPower)
        #expect(psuReadings.first(where: { $0.rawKey == "Tp01" })?.category == .cpu)
    }

    @Test("P1-1: Rapid FormaAppState popover open/close toggles serialize and always settle at .idle")
    @MainActor
    func rapidSamplingModeToggleConvergesToIdle() async throws {
        let suiteName = "com.forma.tests.qa005.sampling.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let slowModule = SlowModeSwitchProbeModule()
        var ds = CapabilityProbeDataSource.live
        ds.readDisplays = { [] }
        let appState = FormaAppState(
            probe: SystemCapabilityProbe(dataSource: ds),
            registeredModules: [slowModule],
            userDefaults: defaults
        )

        // Rapid burst of open -> close -> open -> close while first .popoverOpen is still suspended
        appState.setPopoverOpen(true)
        try await Task.sleep(for: .milliseconds(5))
        appState.setPopoverOpen(false)
        appState.setPopoverOpen(true)
        appState.setPopoverOpen(false)

        try await Task.sleep(for: .milliseconds(120))
        let recorded = await slowModule.recordedModes
        #expect(appState.samplingMode == .idle)
        #expect(recorded.last == .idle)

        appState.prepareForSystemTermination()
    }

    @Test("P1-2 & P1-5: DarkWake secondary sleep never reopens SMC, sleeping cachedOrProbedFanCount stays closed, and start() preserves .degraded/.error")
    func darkWakeGenerationGuardAndDegradedStartupState() async throws {
        // 1. start() preserves .degraded when SMC is offline but IOHID has sensors
        let degradedBackend = ConfigurableAuditBackend()
        degradedBackend.lock.withLock { $0.smcConnected = false }
        let degradedEvents = FormaEventBus()
        let degradedStream = await degradedEvents.subscribe()
        let degradedModule = FormaThermalModule(
            eventBus: degradedEvents,
            backend: degradedBackend,
            sleepWakeCenter: NotificationCenter(),
            processNotificationCenter: NotificationCenter()
        )
        try await degradedModule.start()
        #expect(await degradedModule.runtimeState == .degraded)

        var firstObservedState: ModuleRuntimeState?
        for await event in degradedStream {
            if case let .moduleStateChanged(.thermal, state) = event {
                firstObservedState = state
                break
            }
        }
        #expect(firstObservedState == .degraded)
        await degradedModule.stop()

        // 2. start() preserves .error when both SMC and IOHID return zero data
        let emptyBackend = ConfigurableAuditBackend()
        emptyBackend.lock.withLock { state in
            state.smcConnected = false
            state.sensors = []
        }
        let errorModule = FormaThermalModule(
            backend: emptyBackend,
            sleepWakeCenter: NotificationCenter(),
            processNotificationCenter: NotificationCenter()
        )
        try await errorModule.start()
        #expect(await errorModule.runtimeState == .error)
        await errorModule.stop()

        // 3. DarkWake secondary sleep race + sleeping cachedOrProbedFanCount() never opens SMC
        let sleepCenter = NotificationCenter()
        let activeBackend = ConfigurableAuditBackend()
        let sleepModule = FormaThermalModule(
            backend: activeBackend,
            sleepWakeCenter: sleepCenter,
            processNotificationCenter: NotificationCenter(),
            detailWindowSamplingInterval: .milliseconds(30),
            wakeRecoveryDelay: .milliseconds(50)
        )

        // Fresh uncached module put to sleep before first probe -> cachedOrProbedFanCount() must NOT open SMC
        try await sleepModule.start()
        // Clear cached fan count simulation on a second unstarted-fan module to test uncached path during sleep
        let uncachedBackend = ConfigurableAuditBackend()
        uncachedBackend.lock.withLock { $0.configuredFanCount = nil }
        let uncachedSleepCenter = NotificationCenter()
        let uncachedModule = FormaThermalModule(
            backend: uncachedBackend,
            sleepWakeCenter: uncachedSleepCenter,
            processNotificationCenter: NotificationCenter()
        )
        try await uncachedModule.start()
        uncachedSleepCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        try await Task.sleep(for: .milliseconds(30))
        let opensBeforeProbeDuringSleep = uncachedBackend.lock.withLock { $0.openCount }
        uncachedBackend.lock.withLock { $0.configuredFanCount = 1 }
        #expect(uncachedModule.cachedOrProbedFanCount() == nil)
        #expect(uncachedBackend.lock.withLock { $0.openCount } == opensBeforeProbeDuringSleep)
        #expect(uncachedBackend.lock.withLock { $0.isConnectionOpen } == false)
        await uncachedModule.stop()

        // DarkWake: willSleep -> didWake -> secondary willSleep BEFORE wakeRecovery finishes
        await sleepModule.setSamplingMode(.detailWindowOpen)
        try await Task.sleep(for: .milliseconds(45))
        sleepCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        try await Task.sleep(for: .milliseconds(20))
        #expect(activeBackend.lock.withLock { $0.isConnectionOpen } == false)

        sleepCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        try await Task.sleep(for: .milliseconds(20))
        // Secondary sleep arrives during DarkWake window
        sleepCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        let samplesAtSecondSleep = activeBackend.lock.withLock { $0.sampleCount }

        // Wait well past the 50ms wakeRecoveryDelay -> first wake recovery MUST be rejected!
        try await Task.sleep(for: .milliseconds(110))
        let afterDarkWake = activeBackend.lock.withLock { $0 }
        #expect(afterDarkWake.isConnectionOpen == false)
        #expect(afterDarkWake.sampleCount == samplesAtSecondSleep)

        await sleepModule.stop()
    }
}
