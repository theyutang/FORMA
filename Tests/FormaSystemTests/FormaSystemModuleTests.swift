import AppKit
import FormaCore
import FormaSystem
import FormaUI
import Foundation
import IOKit
import os
import Testing

private final class MockAssertionTracker: Sendable {
    struct State: Sendable {
        var nextID: UInt32 = 500
        var activeIDs: [UInt32: SleepAssertionMode] = [:]
        var createHistory: [(id: UInt32, mode: SleepAssertionMode, reason: String)] = []
        var releaseHistory: [UInt32] = []
        var runningApps: [RunningApplicationSnapshot] = []
        var currentTime: Date = Date(timeIntervalSince1970: 1_700_000_000)
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func snapshot() -> State {
        lock.withLock { $0 }
    }

    func setRunningApps(_ apps: [RunningApplicationSnapshot]) {
        lock.withLock { $0.runningApps = apps }
    }

    func advanceTime(by seconds: TimeInterval) {
        lock.withLock { $0.currentTime = $0.currentTime.addingTimeInterval(seconds) }
    }

    func makeDriver() -> SleepAssertionDriver {
        SleepAssertionDriver(
            createAssertion: { [weak self] mode, reason in
                guard let self else { return 0 }
                return self.lock.withLock { state in
                    let id = state.nextID
                    state.nextID += 1
                    state.activeIDs[id] = mode
                    state.createHistory.append((id, mode, reason))
                    return id
                }
            },
            releaseAssertion: { [weak self] id in
                guard let self else { return kIOReturnSuccess }
                self.lock.withLock { state in
                    state.activeIDs.removeValue(forKey: id)
                    state.releaseHistory.append(id)
                }
                return kIOReturnSuccess
            },
            readRunningApplications: { [weak self] in
                self?.lock.withLock { $0.runningApps } ?? []
            },
            now: { [weak self] in
                self?.lock.withLock { $0.currentTime } ?? Date()
            }
        )
    }
}

private final class MockSystemHardwareBackend: SystemHardwareBackend, Sendable {
    struct State: Sendable {
        var hasBattery: Bool
        var sampleCount = 0
        var portScanCount = 0
        var ejectedPaths: [String] = []
        var terminatedPIDs: [Int32] = []
        var currentTime: Date = Date(timeIntervalSince1970: 1_700_000_000)
        var volumes: [ExternalVolumeInfo] = [
            ExternalVolumeInfo(
                id: "VOL-1",
                name: "Extreme SSD",
                mountPath: "/Volumes/Extreme SSD",
                isEjectable: true,
                totalBytes: 500_000_000_000,
                availableBytes: 320_000_000_000,
                fileSystemName: "APFS"
            )
        ]
        var bluetooth: [BluetoothPeripheralBatteryInfo] = [
            BluetoothPeripheralBatteryInfo(
                id: "studio bt speaker",
                name: "Studio BT Speaker",
                symbolName: "hifispeaker.fill",
                batteryPercent: nil,
                statusNote: "已连接 · 设备未向系统上报电量"
            )
        ]
        var ports: [ListeningPortEntry] = [
            ListeningPortEntry(
                port: 3000,
                protocolName: "TCP",
                bindAddress: "127.0.0.1",
                pid: 24680,
                processName: "node",
                userID: 501,
                isProtectedSystemProcess: false
            )
        ]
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
            state.sampleCount += 1
            state.currentTime = state.currentTime.addingTimeInterval(1.0)
            let step = UInt32(state.sampleCount)
            let kinds: [CPUCoreKind] = Array(repeating: .efficiency, count: 6) + Array(repeating: .performance, count: 4)
            let ticks: [CoreTickSample] = (0..<10).map { idx in
                if idx < 6 {
                    return CoreTickSample(user: 1000 + step * 20, system: 500 + step * 5, nice: 0, idle: 4000 + step * 75)
                }
                return CoreTickSample(user: 2000 + step * 50, system: 800 + step * 10, nice: 0, idle: 3000 + step * 40)
            }
            let batterySnap: BatterySnapshot? = includeBattery
                ? BatterySnapshot(chargePercent: 88, isCharging: false, cycleCount: 45, healthPercent: 99, isPluggedIn: true)
                : nil

            return RawSystemHardwareSample(
                coreTicks: ticks,
                coreKinds: kinds,
                gpuUsage: 0.18,
                memoryUsedBytes: 12_884_901_888,
                memoryTotalBytes: 25_769_803_776,
                memoryCompressedBytes: 536_870_912,
                swapUsedBytes: 0,
                swapTotalBytes: 0,
                memoryPressure: .normal,
                networkCounters: [
                    "en0": NetworkInterfaceCounters(rxBytes: 100_000 + step * 20_480, txBytes: 50_000 + step * 4_096)
                ],
                diskCounters: [
                    0x1: DiskDriverCounters(readBytes: UInt64(step) * 65_536, writeBytes: UInt64(step) * 32_768)
                ],
                rootVolumeAvailableBytes: 360_000_000_000,
                rootVolumeTotalBytes: 500_000_000_000,
                battery: batterySnap,
                timestamp: state.currentTime
            )
        }
    }

    func readBluetoothPeripheralsAsync() async -> [BluetoothPeripheralBatteryInfo] {
        lock.withLock { $0.bluetooth }
    }

    func listExternalVolumesAsync() async -> [ExternalVolumeInfo] {
        lock.withLock { $0.volumes }
    }

    func ejectVolumeAsync(mountPath: String) async throws {
        lock.withLock { state in
            state.ejectedPaths.append(mountPath)
            state.volumes.removeAll { $0.mountPath == mountPath }
        }
    }

    func scanListeningPortsAsync() async -> [ListeningPortEntry] {
        lock.withLock { state in
            state.portScanCount += 1
            return state.ports
        }
    }

    func terminatePortProcessAsync(pid: Int32, expectedProcessName: String?) async throws {
        lock.withLock { state in
            state.terminatedPIDs.append(pid)
            state.ports.removeAll { $0.pid == pid }
        }
    }
}

@Suite("EXT-006 FormaSystemModule Zero-Polling, Assertion Cleanup & App Rules")
struct FormaSystemModuleTests {
    @Test("IOPMAssertion 3-state transitions, stop(), deinit, and emergency termination leave ZERO orphan assertions")
    func assertionLifecycleAndTripleCleanup() async throws {
        let suiteName = "com.forma.tests.system.cleanup.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tracker = MockAssertionTracker()
        let backend = MockSystemHardwareBackend(hasBattery: false)
        let eventBus = FormaEventBus()
        let center = NotificationCenter()

        // 1. Normal transitions + stop() release
        let module = FormaSystemModule(
            eventBus: eventBus,
            backend: backend,
            assertionDriver: tracker.makeDriver(),
            ruleStore: AppSleepRuleStore(defaults: defaults),
            workspaceCenter: center,
            oneShotDeltaDelay: .milliseconds(10)
        )
        try await module.start()
        #expect(tracker.snapshot().activeIDs.isEmpty)

        try await module.setSleepAssertionMode(.preventIdleSleep)
        #expect(tracker.snapshot().activeIDs.count == 1)
        #expect(tracker.snapshot().activeIDs.values.first == .preventIdleSleep)

        // Switching directly to .preventDisplaySleep replaces previous assertion atomically (still 1 active)
        try await module.setSleepAssertionMode(.preventDisplaySleep)
        #expect(tracker.snapshot().activeIDs.count == 1)
        #expect(tracker.snapshot().activeIDs.values.first == .preventDisplaySleep)
        #expect(tracker.snapshot().releaseHistory.count == 1)

        await module.stop()
        #expect(tracker.snapshot().activeIDs.isEmpty)
        #expect(tracker.snapshot().releaseHistory.count == 2)

        // 2. Synchronous emergency release (simulating applicationWillTerminate) + no double-release on stop()
        try await module.start()
        try await module.setSleepAssertionMode(.preventDisplaySleep)
        #expect(tracker.snapshot().activeIDs.count == 1)

        module.releaseAllAssertionsImmediately()
        #expect(tracker.snapshot().activeIDs.isEmpty)
        let releasesAfterEmergency = tracker.snapshot().releaseHistory.count
        await module.stop()
        #expect(tracker.snapshot().releaseHistory.count == releasesAfterEmergency)

        // 3. Actor deinit while holding an active assertion releases synchronously with 0 leaks
        do {
            let ephemeral: FormaSystemModule? = FormaSystemModule(
                backend: backend,
                assertionDriver: tracker.makeDriver(),
                ruleStore: AppSleepRuleStore(defaults: defaults),
                workspaceCenter: center
            )
            try await ephemeral?.start()
            try await ephemeral?.setSleepAssertionMode(.preventIdleSleep)
            #expect(tracker.snapshot().activeIDs.count == 1)
            _ = ephemeral
        }
        #expect(tracker.snapshot().activeIDs.isEmpty)
    }

    @Test("Timed assertion expires on wake/deadline and NSWorkspace app rules auto-acquire/release assertions")
    func timedAssertionAndAppRules() async throws {
        let suiteName = "com.forma.tests.system.rules.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tracker = MockAssertionTracker()
        let backend = MockSystemHardwareBackend(hasBattery: false)
        let center = NotificationCenter()

        let store = AppSleepRuleStore(defaults: defaults)
        let module = FormaSystemModule(
            backend: backend,
            assertionDriver: tracker.makeDriver(),
            ruleStore: store,
            workspaceCenter: center,
            wakeRecoveryDelay: .milliseconds(15)
        )
        try await module.start()

        // Configure app rule for Final Cut Pro
        await module.upsertAppSleepRule(
            AppSleepRule(
                bundleID: "com.apple.FinalCut",
                appName: "Final Cut Pro",
                assertionMode: .preventDisplaySleep,
                isEnabled: true
            )
        )

        // Verify persistence in isolated UserDefaults suite
        let reloadedStore = AppSleepRuleStore(defaults: defaults)
        #expect(reloadedStore.allRules().count == 1)
        #expect(reloadedStore.allRules().first?.bundleID == "com.apple.FinalCut")

        // App not running yet -> no assertion
        #expect(await module.currentSleepAssertionMode() == .inactive)
        #expect(tracker.snapshot().activeIDs.isEmpty)

        // Simulate Final Cut launch via NSWorkspace notification
        tracker.setRunningApps([
            RunningApplicationSnapshot(pid: 8888, bundleID: "com.apple.FinalCut", localizedName: "Final Cut Pro")
        ])
        center.post(name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        try await Task.sleep(for: .milliseconds(40))

        let activeState = await module.sleepAssertionState()
        #expect(activeState.effectiveMode == .preventDisplaySleep)
        #expect(activeState.activeRuleMatchedApps == ["Final Cut Pro"])
        #expect(tracker.snapshot().activeIDs.count == 1)

        // Simulate Final Cut quit -> assertion automatically released!
        tracker.setRunningApps([])
        center.post(name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        try await Task.sleep(for: .milliseconds(40))

        #expect(await module.currentSleepAssertionMode() == .inactive)
        #expect(tracker.snapshot().activeIDs.isEmpty)

        // Timed manual assertion: advance mock clock past 15m and post didWake -> expires immediately!
        try await module.setSleepAssertion(mode: .preventIdleSleep, duration: .minutes15)
        #expect(await module.currentSleepAssertionMode() == .preventIdleSleep)
        #expect(tracker.snapshot().activeIDs.count == 1)

        tracker.advanceTime(by: 16 * 60)
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        try await Task.sleep(for: .milliseconds(45))

        #expect(await module.currentSleepAssertionMode() == .inactive)
        #expect(tracker.snapshot().activeIDs.isEmpty)

        await module.stop()
    }

    @Test("Enforces strict 0 background polling in .idle, samples on demand in popover/console, and never polls ports")
    func zeroIdlePollingAndSleepWake() async throws {
        let suiteName = "com.forma.tests.system.polling.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let backend = MockSystemHardwareBackend(hasBattery: false)
        let center = NotificationCenter()
        let module = FormaSystemModule(
            backend: backend,
            ruleStore: AppSleepRuleStore(defaults: defaults),
            workspaceCenter: center,
            popoverSamplingInterval: .milliseconds(45),
            detailWindowSamplingInterval: .milliseconds(35),
            warmUpDeltaDelay: .milliseconds(15),
            oneShotDeltaDelay: .milliseconds(10),
            wakeRecoveryDelay: .milliseconds(20)
        )

        try await module.start()
        let countAfterStart = backend.snapshot().sampleCount
        #expect(countAfterStart == 1)

        // Stay in .idle for 120ms -> strictly ZERO extra samples and ZERO port scans!
        try await Task.sleep(for: .milliseconds(120))
        #expect(backend.snapshot().sampleCount == countAfterStart)
        #expect(backend.snapshot().portScanCount == 0)

        // Open popover -> samples on demand and computes real P/E & network deltas
        await module.setSamplingMode(.popoverOpen)
        try await Task.sleep(for: .milliseconds(110))
        let countDuringPopover = backend.snapshot().sampleCount
        #expect(countDuringPopover > countAfterStart)

        let snap = await module.currentStateSnapshot()
        #expect(snap.metrics.performanceCoreUsage != nil)
        #expect(snap.metrics.efficiencyCoreUsage != nil)
        #expect(snap.metrics.networkDownloadBytesPerSec != nil)
        #expect(snap.metrics.battery == nil) // Mac mini hasBattery = false -> nil!
        #expect(backend.snapshot().portScanCount == 0) // Port scanner never runs in background!

        // Close popover back to .idle -> immediately halts sampling
        await module.setSamplingMode(.idle)
        try await Task.sleep(for: .milliseconds(25))
        let settledIdleCount = backend.snapshot().sampleCount
        try await Task.sleep(for: .milliseconds(110))
        #expect(backend.snapshot().sampleCount == settledIdleCount)

        // Sleep & Wake while .idle -> stays at 0 polling
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        try await Task.sleep(for: .milliseconds(20))
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        try await Task.sleep(for: .milliseconds(60))
        #expect(backend.snapshot().sampleCount == settledIdleCount)

        await module.stop()
    }

    @Test("Live host read-only probe verifies Apple M4 metrics, memory, and local TCP port scanner without leaks")
    func liveHostReadOnlySanity() async throws {
        let suiteName = "com.forma.tests.system.live.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let module = FormaSystemModule(
            ruleStore: AppSleepRuleStore(defaults: defaults),
            oneShotDeltaDelay: .milliseconds(60)
        )
        try await module.start()
        let metrics = try await module.readMetricsSnapshot()
        #expect(metrics.memoryTotalBytes > 0)
        #expect(metrics.memoryUsedBytes > 0)
        #expect(metrics.totalCPUUsage != nil)

        let ports = await module.scanListeningPorts()
        for entry in ports where entry.pid <= 100 || entry.userID == 0 {
            #expect(entry.isProtectedSystemProcess == true)
        }

        await module.stop()
        #expect(await module.currentSleepAssertionMode() == .inactive)
    }
}
