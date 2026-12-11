import AppKit
import FormaCore
import FormaThermal
import FormaUI
import Foundation
import IOKit
import os
import Testing

private final class MockThermalBackend: ThermalHardwareBackend, Sendable {
    struct State: Sendable {
        var isConnectionOpen = false
        var openCount = 0
        var closeCount = 0
        var sampleCount = 0
        var configuredFanCount: Int? = 1
        var baseRPM = 1870
        var smcConnected = true
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func snapshotCounts() -> State {
        lock.withLock { $0 }
    }

    func setConfiguredFanCount(_ count: Int?) {
        lock.withLock { $0.configuredFanCount = count }
    }

    func readFanCount() -> Int? {
        lock.withLock { state in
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
            let currentSample = state.sampleCount
            let fanCount = state.configuredFanCount ?? 0

            var fans: [FanReading] = []
            if state.smcConnected && fanCount > 0 {
                fans.append(
                    FanReading(
                        index: 0,
                        currentRPM: state.baseRPM + currentSample,
                        minimumSafeRPM: 1000,
                        maximumSafeRPM: 4900,
                        targetRPM: state.baseRPM,
                        rawModeCode: 1
                    )
                )
            }

            let sensors: [ThermalSensorReading] = [
                ThermalSensorReading(
                    id: "smc:Tp01",
                    label: "CPU 性能核探头 01 (Tp01)",
                    celsius: 50.0 + Double(currentSample % 5),
                    category: .cpu,
                    source: .smc,
                    rawKey: "Tp01",
                    isPrimaryRepresentative: true
                ),
                ThermalSensorReading(
                    id: "smc:Tg0D",
                    label: "GPU 图形核探头 0D (Tg0D)",
                    celsius: 45.0,
                    category: .gpu,
                    source: .smc,
                    rawKey: "Tg0D",
                    isPrimaryRepresentative: true
                ),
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

            return RawThermalHardwareSample(
                smcConnected: state.smcConnected,
                fanCount: state.configuredFanCount,
                fans: fans,
                sensors: sensors,
                iohidSensorCount: 1,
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

private final class SimulatedSMCDriverHarness: Sendable {
    struct State: Sendable {
        var nextConnID: io_connect_t = 100
        var activeConnID: io_connect_t = 0
        var openCount = 0
        var closeCount = 0
        var injectNextReadStaleFailure = false
    }

    let lock = OSAllocatedUnfairLock(initialState: State())

    var driver: SMCDriver {
        SMCDriver(
            openConnection: { [lock] in
                lock.withLock { state in
                    state.nextConnID += 1
                    state.activeConnID = state.nextConnID
                    state.openCount += 1
                    return (KERN_SUCCESS, state.activeConnID)
                }
            },
            closeConnection: { [lock] conn in
                lock.withLock { state in
                    if state.activeConnID == conn {
                        state.activeConnID = 0
                    }
                    state.closeCount += 1
                    return KERN_SUCCESS
                }
            },
            callReadStruct: { [lock] conn, req in
                let shouldFail = lock.withLock { state -> Bool in
                    if state.injectNextReadStaleFailure {
                        state.injectNextReadStaleFailure = false
                        return true
                    }
                    return conn == 0 || conn != state.activeConnID
                }
                if shouldFail {
                    return (kIOReturnNotOpen, SMCParamStruct())
                }

                var out = SMCParamStruct()
                out.result = 0
                let fnumCode = SMCDataDecoder.fourCC("FNum")
                let f0AcCode = SMCDataDecoder.fourCC("F0Ac")
                let f0MnCode = SMCDataDecoder.fourCC("F0Mn")
                let f0MxCode = SMCDataDecoder.fourCC("F0Mx")
                let f0TgCode = SMCDataDecoder.fourCC("F0Tg")
                let f0MdCode = SMCDataDecoder.fourCC("F0Md")
                let keyCountCode = SMCDataDecoder.fourCC("#KEY")
                let tp01Code = SMCDataDecoder.fourCC("Tp01")

                switch req.data8 {
                case SMCReadSelector.getKeyFromIndex:
                    out.key = (req.data32 == 0) ? tp01Code : fnumCode
                case SMCReadSelector.getKeyInfo:
                    switch req.key {
                    case fnumCode, f0MdCode:
                        out.keyInfo = SMCKeyInfoData(dataSize: 1, dataType: SMCDataDecoder.fourCC("ui8 "))
                    case keyCountCode:
                        out.keyInfo = SMCKeyInfoData(dataSize: 4, dataType: SMCDataDecoder.fourCC("ui32"))
                    case f0AcCode, f0MnCode, f0MxCode, f0TgCode, tp01Code:
                        out.keyInfo = SMCKeyInfoData(dataSize: 4, dataType: SMCDataDecoder.fourCC("flt "))
                    default:
                        out.result = 132 // key not found
                    }
                case SMCReadSelector.readKey:
                    switch req.key {
                    case fnumCode, f0MdCode:
                        out.setBytes([0x01])
                    case keyCountCode:
                        out.setBytes([0x00, 0x00, 0x00, 0x01])
                    case f0AcCode:
                        out.setBytes([0x00, 0xE0, 0xE9, 0x44]) // 1871.0
                    case f0MnCode:
                        out.setBytes([0x00, 0x00, 0x7A, 0x44]) // 1000.0
                    case f0MxCode:
                        out.setBytes([0x00, 0x20, 0x99, 0x45]) // 4900.0
                    case f0TgCode:
                        out.setBytes([0x00, 0xC0, 0xE9, 0x44]) // 1870.0
                    case tp01Code:
                        out.setBytes([0xAC, 0x7C, 0x43, 0x42]) // 48.87
                    default:
                        out.result = 132
                    }
                default:
                    return (kIOReturnBadArgument, SMCParamStruct())
                }
                return (KERN_SUCCESS, out)
            }
        )
    }
}

@Suite("FormaThermalModule On-Demand Zero-Polling & Sleep/Wake Reconnect")
struct FormaThermalModuleTests {
    @Test("Idle mode performs strictly zero background polling after initial startup probe")
    func idleModeZeroBackgroundPolling() async throws {
        let mockBackend = MockThermalBackend()
        let sleepCenter = NotificationCenter()
        let procCenter = NotificationCenter()

        let module = FormaThermalModule(
            backend: mockBackend,
            sleepWakeCenter: sleepCenter,
            processNotificationCenter: procCenter,
            popoverSamplingInterval: .milliseconds(35),
            detailWindowSamplingInterval: .milliseconds(25),
            wakeRecoveryDelay: .milliseconds(20)
        )

        try await module.start()
        let afterStart = mockBackend.snapshotCounts().sampleCount
        #expect(afterStart == 1)
        #expect(await module.runtimeState == .running)

        // Wait > 4x sampling interval while in .idle: sampleCount MUST NOT increase
        try await Task.sleep(for: .milliseconds(160))
        #expect(mockBackend.snapshotCounts().sampleCount == 1)

        await module.stop()
        #expect(mockBackend.snapshotCounts().isConnectionOpen == false)
    }

    @Test("On-demand sampling activates for popover/console and stops immediately upon returning to .idle")
    func onDemandSamplingLifecycle() async throws {
        let mockBackend = MockThermalBackend()
        let module = FormaThermalModule(
            backend: mockBackend,
            sleepWakeCenter: NotificationCenter(),
            processNotificationCenter: NotificationCenter(),
            popoverSamplingInterval: .milliseconds(40),
            detailWindowSamplingInterval: .milliseconds(30)
        )

        try await module.start()
        #expect(mockBackend.snapshotCounts().sampleCount == 1)

        await module.setSamplingMode(.popoverOpen)
        try await Task.sleep(for: .milliseconds(115))
        let countDuringPopover = mockBackend.snapshotCounts().sampleCount
        #expect(countDuringPopover >= 3)

        await module.setSamplingMode(.detailWindowOpen)
        try await Task.sleep(for: .milliseconds(90))
        let countDuringConsole = mockBackend.snapshotCounts().sampleCount
        #expect(countDuringConsole > countDuringPopover)

        // Return to .idle -> immediately halts timer
        await module.setSamplingMode(.idle)
        try await Task.sleep(for: .milliseconds(20))
        let settledIdleCount = mockBackend.snapshotCounts().sampleCount
        try await Task.sleep(for: .milliseconds(130))
        #expect(mockBackend.snapshotCounts().sampleCount == settledIdleCount)

        await module.stop()
    }

    @Test("Sleep closes AppleSMC handle and wake automatically reconnects when UI is open (and stays 0-polling if .idle)")
    func sleepCloseAndWakeReconnectBehavior() async throws {
        let mockBackend = MockThermalBackend()
        let sleepCenter = NotificationCenter()
        let module = FormaThermalModule(
            backend: mockBackend,
            sleepWakeCenter: sleepCenter,
            processNotificationCenter: NotificationCenter(),
            popoverSamplingInterval: .milliseconds(45),
            detailWindowSamplingInterval: .milliseconds(35),
            wakeRecoveryDelay: .milliseconds(25)
        )

        try await module.start()
        await module.setSamplingMode(.detailWindowOpen)
        try await Task.sleep(for: .milliseconds(60))

        let beforeSleep = mockBackend.snapshotCounts()
        #expect(beforeSleep.isConnectionOpen == true)
        #expect(beforeSleep.openCount == 1)

        // Simulate system sleep -> closes handle & halts sampling
        sleepCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        try await Task.sleep(for: .milliseconds(40))
        let duringSleep = mockBackend.snapshotCounts()
        #expect(duringSleep.isConnectionOpen == false)
        #expect(duringSleep.closeCount == 1)
        let frozenSleepSampleCount = duringSleep.sampleCount
        try await Task.sleep(for: .milliseconds(90))
        #expect(mockBackend.snapshotCounts().sampleCount == frozenSleepSampleCount)

        // Simulate system wake while Console is still open -> must auto-reconnect & resume sampling!
        sleepCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        try await Task.sleep(for: .milliseconds(100))
        let afterWake = mockBackend.snapshotCounts()
        #expect(afterWake.isConnectionOpen == true)
        #expect(afterWake.openCount == 2)
        #expect(afterWake.sampleCount > frozenSleepSampleCount)

        // Now switch to .idle, sleep & wake again -> must NOT start background polling upon wake!
        await module.setSamplingMode(.idle)
        sleepCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        try await Task.sleep(for: .milliseconds(30))
        let idleSleepSamples = mockBackend.snapshotCounts().sampleCount
        sleepCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        try await Task.sleep(for: .milliseconds(100))
        #expect(mockBackend.snapshotCounts().sampleCount == idleSleepSamples)

        await module.stop()
    }

    @Test("AppleSMCReadClient reconnects after close() and self-heals when io_connect_t becomes stale mid-read")
    func appleSMCClientReconnectAndStaleHandleSelfHealing() {
        let harness = SimulatedSMCDriverHarness()
        let client = AppleSMCReadClient(driver: harness.driver)

        let snap1 = client.readSnapshot()
        #expect(snap1.isConnected == true)
        #expect(snap1.fanCount == 1)
        #expect(snap1.fans.first?.currentRPM == 1871)
        #expect(snap1.fans.first?.minimumSafeRPM == 1000)
        #expect(snap1.fans.first?.maximumSafeRPM == 4900)
        #expect(abs((snap1.temperatureValuesByKey["Tp01"] ?? 0) - 48.87) < 0.05)
        #expect(harness.lock.withLock { $0.openCount } == 1)

        // 1. Explicit close() on sleep -> next readSnapshot() on wake automatically reopens connection #2
        client.close()
        #expect(client.isConnected == false)
        #expect(harness.lock.withLock { $0.closeCount } == 1)

        let snapAfterWake = client.readSnapshot()
        #expect(snapAfterWake.isConnected == true)
        #expect(snapAfterWake.fans.first?.currentRPM == 1871)
        #expect(harness.lock.withLock { $0.openCount } == 2)

        // 2. Inject unexpected stale io_connect_t error mid-flight -> client self-heals (closes #2, opens #3, retries)
        harness.lock.withLock { $0.injectNextReadStaleFailure = true }
        let snapHealed = client.readSnapshot()
        #expect(snapHealed.isConnected == true)
        #expect(snapHealed.fans.first?.currentRPM == 1871)
        #expect(abs((snapHealed.temperatureValuesByKey["Tp01"] ?? 0) - 48.87) < 0.05)
        let finalDriverState = harness.lock.withLock { $0 }
        #expect(finalDriverState.closeCount == 2)
        #expect(finalDriverState.openCount == 3)

        client.close()
        #expect(client.isConnected == false)
    }

    @Test("Phase 1 rejects active fan write modes honestly and bridges fanCount into SystemCapabilityProbe & FormaAppState")
    @MainActor
    func phase1WriteRejectionAndAppStateIntegration() async throws {
        let mockBackend = MockThermalBackend()
        let eventBus = FormaEventBus()
        let module = FormaThermalModule(
            eventBus: eventBus,
            backend: mockBackend,
            sleepWakeCenter: NotificationCenter(),
            processNotificationCenter: NotificationCenter()
        )

        try await module.start()

        // Active fan mode switch must fail honestly in Phase 1 (no fake mode switching)
        await #expect(throws: FormaError.self) {
            try await module.setMode(.preset("积极散热"))
        }
        await #expect(throws: FormaError.self) {
            try await module.setMode(.customCurve("自定义"))
        }
        try await module.setMode(.systemAuto)

        // Bridge real fanCount into SystemCapabilityProbe (replacing nil)
        var dataSource = CapabilityProbeDataSource.live
        dataSource.readFanCount = { module.cachedOrProbedFanCount() }
        dataSource.readDisplays = { [] }
        let probe = SystemCapabilityProbe(dataSource: dataSource)
        let caps = await probe.probe()
        #expect(caps.fanCount == 1)
        #expect(caps.fanStatusText == "1 枚主动风扇")

        let appState = FormaAppState(
            probe: probe,
            eventBus: eventBus,
            registeredModules: [module],
            thermalController: module
        )
        try await Task.sleep(for: .milliseconds(40))
        #expect(appState.hasThermalController == true)
        #expect(appState.thermalSnapshot.fans.first?.minimumSafeRPM == 1000)
        #expect(appState.thermalSnapshot.peakCelsius(in: .cpu) != nil)

        appState.toggleThermalCategoryExpanded(.cpu)
        #expect(appState.expandedThermalCategories.contains(.cpu) == true)
        appState.toggleThermalCategoryExpanded(.cpu)
        #expect(appState.expandedThermalCategories.contains(.cpu) == false)

        appState.prepareForSystemTermination()
        await module.stop()
    }
}
