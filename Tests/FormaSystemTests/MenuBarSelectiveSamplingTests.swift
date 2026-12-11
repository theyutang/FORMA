import FormaCore
import FormaSystem
import Foundation
import os
import Testing

private final class SelectiveAuditBackend: SystemHardwareBackend, Sendable {
    struct State: Sendable {
        var hasBattery: Bool
        var fullSampleCalls = 0
        var networkOnlySampleCalls = 0
        var selectiveSampleCalls = 0
        var recordedMasks: [MenuBarSystemMetricMask] = []
        var bluetoothCalls = 0
        var volumeCalls = 0
        var portScanCalls = 0
        var step: UInt32 = 0
        var currentTime = Date(timeIntervalSince1970: 1_720_000_000)
        var simulatedPowerWatts: Double? = -14.5
    }

    private let lock: OSAllocatedUnfairLock<State>

    init(hasBattery: Bool = false) {
        self.lock = OSAllocatedUnfairLock(initialState: State(hasBattery: hasBattery))
    }

    func snapshot() -> State {
        lock.withLock { $0 }
    }

    func detectHasInternalBattery() -> Bool {
        lock.withLock { $0.hasBattery }
    }

    func sampleRawMetricsAsync(includeBattery: Bool) async -> RawSystemHardwareSample {
        lock.withLock { state in
            state.fullSampleCalls += 1
            state.step += 1
            state.currentTime = state.currentTime.addingTimeInterval(1.0)
            let s = state.step
            return RawSystemHardwareSample(
                coreTicks: [
                    CoreTickSample(user: 1000 + s * 20, system: 500 + s * 10, nice: 0, idle: 4000 + s * 70),
                    CoreTickSample(user: 2000 + s * 40, system: 600 + s * 10, nice: 0, idle: 3000 + s * 50)
                ],
                coreKinds: [.efficiency, .performance],
                gpuUsage: 0.25,
                memoryUsedBytes: 12_884_901_888,
                memoryTotalBytes: 25_769_803_776,
                memoryCompressedBytes: 536_870_912,
                swapUsedBytes: 0,
                swapTotalBytes: 0,
                memoryPressure: .normal,
                networkCounters: [
                    "en0": NetworkInterfaceCounters(rxBytes: s * 100_000, txBytes: s * 25_000)
                ],
                diskCounters: [
                    0x1: DiskDriverCounters(readBytes: UInt64(s) * 200_000, writeBytes: UInt64(s) * 80_000)
                ],
                rootVolumeAvailableBytes: 310_000_000_000,
                rootVolumeTotalBytes: 500_000_000_000,
                battery: includeBattery
                    ? BatterySnapshot(
                        chargePercent: 82,
                        isCharging: false,
                        isPluggedIn: false,
                        powerWatts: state.simulatedPowerWatts
                    )
                    : nil,
                timestamp: state.currentTime
            )
        }
    }

    func sampleNetworkCountersOnlyAsync() async -> NetworkCounterSample {
        lock.withLock { state in
            state.networkOnlySampleCalls += 1
            state.step += 1
            state.currentTime = state.currentTime.addingTimeInterval(1.0)
            let s = state.step
            return NetworkCounterSample(
                counters: ["en0": NetworkInterfaceCounters(rxBytes: s * 150_000, txBytes: s * 40_000)],
                timestamp: state.currentTime
            )
        }
    }

    func sampleSelectiveMetricsAsync(mask: MenuBarSystemMetricMask) async -> SelectiveSystemHardwareSample {
        lock.withLock { state in
            state.selectiveSampleCalls += 1
            state.recordedMasks.append(mask)
            state.step += 1
            state.currentTime = state.currentTime.addingTimeInterval(1.0)
            let s = state.step

            let coreTicks: [CoreTickSample]? = mask.contains(.cpu)
                ? [
                    CoreTickSample(user: 1000 + s * 30, system: 500 + s * 10, nice: 0, idle: 4000 + s * 60),
                    CoreTickSample(user: 2000 + s * 50, system: 600 + s * 10, nice: 0, idle: 3000 + s * 40)
                ]
                : nil
            let coreKinds: [CPUCoreKind]? = mask.contains(.cpu) ? [.efficiency, .performance] : nil
            let memory: SelectiveMemorySample? = mask.contains(.memory)
                ? SelectiveMemorySample(
                    usedBytes: 18_253_611_008,
                    totalBytes: 25_769_803_776,
                    compressedBytes: 1_073_741_824,
                    swapUsedBytes: 268_435_456,
                    swapTotalBytes: 1_073_741_824,
                    pressure: .warning
                )
                : nil
            let gpu: Double? = mask.contains(.gpu) ? 0.64 : nil
            let network: [String: NetworkInterfaceCounters]? = mask.contains(.network)
                ? ["en0": NetworkInterfaceCounters(rxBytes: s * 250_000, txBytes: s * 60_000)]
                : nil
            let disk: [UInt64: DiskDriverCounters]? = mask.contains(.diskIO)
                ? [0x1: DiskDriverCounters(readBytes: UInt64(s) * 512_000, writeBytes: UInt64(s) * 128_000)]
                : nil
            let battery: BatterySnapshot? = mask.contains(.battery) && state.hasBattery
                ? BatterySnapshot(
                    chargePercent: 79,
                    isCharging: false,
                    isPluggedIn: false,
                    powerWatts: state.simulatedPowerWatts
                )
                : nil

            return SelectiveSystemHardwareSample(
                sampledMask: mask,
                coreTicks: coreTicks,
                coreKinds: coreKinds,
                gpuUsage: gpu,
                memory: memory,
                networkCounters: network,
                diskCounters: disk,
                battery: battery,
                timestamp: state.currentTime
            )
        }
    }

    func readBluetoothPeripheralsAsync() async -> [BluetoothPeripheralBatteryInfo] {
        lock.withLock { state in
            state.bluetoothCalls += 1
            return []
        }
    }

    func listExternalVolumesAsync() async -> [ExternalVolumeInfo] {
        lock.withLock { state in
            state.volumeCalls += 1
            return []
        }
    }

    func ejectVolumeAsync(mountPath: String) async throws {}

    func scanListeningPortsAsync() async -> [ListeningPortEntry] {
        lock.withLock { state in
            state.portScanCalls += 1
            return []
        }
    }

    func terminatePortProcessAsync(pid: Int32, expectedProcessName: String?) async throws {}
}

@Suite("FormaSystem MenuBar Selective Bitmask Sampling Tests")
struct MenuBarSelectiveSamplingTests {
    private static func makeIsolatedDefaults() -> UserDefaults {
        let suite = "com.forma.tests.selective.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private static func makeModule(backend: SelectiveAuditBackend) -> FormaSystemModule {
        FormaSystemModule(
            backend: backend,
            ruleStore: AppSleepRuleStore(defaults: makeIsolatedDefaults()),
            workspaceCenter: NotificationCenter(),
            menuBarSamplingInterval: .milliseconds(25),
            warmUpDeltaDelay: .milliseconds(5),
            oneShotDeltaDelay: .milliseconds(5)
        )
    }

    @Test("Empty mask in .menuBarVisible performs strictly zero polling")
    func emptyMaskInMenuBarVisibleTriggersZeroPolling() async throws {
        let backend = SelectiveAuditBackend(hasBattery: false)
        let module = Self.makeModule(backend: backend)
        try await module.start()
        let before = backend.snapshot()

        await module.setMenuBarSystemMetricMask([])
        await module.setSamplingMode(.menuBarVisible)
        try await Task.sleep(for: .milliseconds(90))

        let stats = backend.snapshot()
        #expect(stats.selectiveSampleCalls == 0)
        #expect(stats.fullSampleCalls == before.fullSampleCalls)
        #expect(stats.networkOnlySampleCalls == before.networkOnlySampleCalls)
        #expect(stats.bluetoothCalls == before.bluetoothCalls)
        #expect(stats.volumeCalls == before.volumeCalls)
        #expect(stats.portScanCalls == 0)

        await module.stop()
    }

    @Test("Selective bitmask samples only requested metrics, preserves cached fields, and never triggers heavy scans")
    func selectiveBitmaskPreservesCachedFieldsAndAvoidsHeavyScans() async throws {
        let backend = SelectiveAuditBackend(hasBattery: false)
        let module = Self.makeModule(backend: backend)
        try await module.start()

        // Seed full snapshot baseline
        let baseline = try await module.readMetricsSnapshot()
        #expect(baseline.gpuUsage == 0.25)
        #expect(baseline.rootVolumeAvailableBytes == 310_000_000_000)

        let before = backend.snapshot()

        // Enable ONLY .cpu in .menuBarVisible
        await module.setMenuBarSystemMetricMask([.cpu])
        await module.setSamplingMode(.menuBarVisible)
        try await Task.sleep(for: .milliseconds(80))

        let afterCPU = backend.snapshot()
        #expect(afterCPU.selectiveSampleCalls >= 2)
        #expect(afterCPU.recordedMasks.allSatisfy { $0 == [.cpu] })
        #expect(afterCPU.fullSampleCalls == before.fullSampleCalls)
        #expect(afterCPU.bluetoothCalls == before.bluetoothCalls)
        #expect(afterCPU.volumeCalls == before.volumeCalls)
        #expect(afterCPU.portScanCalls == 0)

        let stateAfterCPU = await module.currentStateSnapshot()
        #expect(stateAfterCPU.metrics.totalCPUUsage != nil)
        // Cached unsampled fields MUST remain intact (not cleared to nil/0)
        #expect(stateAfterCPU.metrics.gpuUsage == 0.25)
        #expect(stateAfterCPU.metrics.memoryUsedBytes == 12_884_901_888)
        #expect(stateAfterCPU.metrics.rootVolumeAvailableBytes == 310_000_000_000)

        // Live-update mask to [.diskIO, .memory] while staying in .menuBarVisible
        await module.setMenuBarSystemMetricMask([.diskIO, .memory])
        try await Task.sleep(for: .milliseconds(80))

        let afterDiskMem = backend.snapshot()
        #expect(afterDiskMem.recordedMasks.contains([.diskIO, .memory]))
        let stateAfterDiskMem = await module.currentStateSnapshot()
        #expect(stateAfterDiskMem.metrics.memoryPressure == .warning)
        #expect(stateAfterDiskMem.metrics.memoryUsedBytes == 18_253_611_008)
        #expect((stateAfterDiskMem.metrics.diskReadBytesPerSec ?? 0) > 0)
        // Previously cached GPU and root volume remain preserved
        #expect(stateAfterDiskMem.metrics.gpuUsage == 0.25)
        #expect(stateAfterDiskMem.metrics.rootVolumeAvailableBytes == 310_000_000_000)

        await module.stop()
    }

    @Test("Mac mini without internal battery strips .battery bit and performs 0 polling when only .battery requested")
    func batteryMaskStrippedOnBatteryLessMacMini() async throws {
        let backend = SelectiveAuditBackend(hasBattery: false)
        let module = Self.makeModule(backend: backend)
        try await module.start()

        await module.setMenuBarSystemMetricMask([.battery])
        await module.setSamplingMode(.menuBarVisible)
        try await Task.sleep(for: .milliseconds(80))
        #expect(backend.snapshot().selectiveSampleCalls == 0)

        await module.setMenuBarSystemMetricMask([.gpu, .battery])
        try await Task.sleep(for: .milliseconds(80))
        let stats = backend.snapshot()
        #expect(stats.selectiveSampleCalls >= 1)
        #expect(stats.recordedMasks.allSatisfy { !$0.contains(.battery) && $0 == [.gpu] })

        await module.stop()
    }

    @Test("Laptop with internal battery samples .battery and populates real powerWatts")
    func laptopSamplesBatteryPowerWatts() async throws {
        let backend = SelectiveAuditBackend(hasBattery: true)
        let module = Self.makeModule(backend: backend)
        try await module.start()

        await module.setMenuBarSystemMetricMask([.battery])
        await module.setSamplingMode(.menuBarVisible)
        try await Task.sleep(for: .milliseconds(80))

        let stats = backend.snapshot()
        #expect(stats.selectiveSampleCalls >= 1)
        #expect(stats.recordedMasks.allSatisfy { $0 == [.battery] })

        let snap = await module.currentStateSnapshot()
        #expect(snap.metrics.battery?.chargePercent == 79)
        #expect(snap.metrics.battery?.powerWatts == -14.5)

        await module.stop()
    }

    @Test("LiveSystemHardwareBackend decodes positive, signed negative, and 64-bit unsigned two's-complement Watts")
    func decodeBatteryPowerWattsHandlesAllIORegistryFormats() {
        let charging = LiveSystemHardwareBackend.decodeBatteryPowerWatts(from: [
            "Voltage": NSNumber(value: 12_500),
            "InstantAmperage": NSNumber(value: 4_000)
        ])
        #expect(charging != nil)
        #expect(abs((charging ?? 0) - 50.0) < 0.01)

        let dischargingSigned = LiveSystemHardwareBackend.decodeBatteryPowerWatts(from: [
            "Voltage": NSNumber(value: 11_400),
            "InstantAmperage": NSNumber(value: -1_500)
        ])
        #expect(dischargingSigned != nil)
        #expect(abs((dischargingSigned ?? 0) - (-17.1)) < 0.01)

        // IORegistry frequently exposes negative 64-bit InstantAmperage as an unsigned two's-complement UInt64
        let rawTwoComplement = UInt64(bitPattern: Int64(-1_200))
        let dischargingUnsigned = LiveSystemHardwareBackend.decodeBatteryPowerWatts(from: [
            "Voltage": NSNumber(value: 12_000),
            "Amperage": NSNumber(value: rawTwoComplement)
        ])
        #expect(dischargingUnsigned != nil)
        #expect(abs((dischargingUnsigned ?? 0) - (-14.4)) < 0.01)

        #expect(LiveSystemHardwareBackend.decodeBatteryPowerWatts(from: nil) == nil)
        #expect(LiveSystemHardwareBackend.decodeBatteryPowerWatts(from: ["Voltage": NSNumber(value: 0)]) == nil)
    }
}
