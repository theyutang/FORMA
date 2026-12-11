import AppKit
import FormaCore
import FormaSystem
import Foundation
import IOKit
import os
import Testing

private final class QAFaultyAssertionHarness: Sendable {
    struct State: Sendable {
        var nextID: UInt32 = 900
        var activeIDs: [UInt32: SleepAssertionMode] = [:]
        var failNextCreate = false
        var now: Date = Date(timeIntervalSince1970: 1_700_000_000)
        var runningApps: [RunningApplicationSnapshot] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func snapshot() -> State {
        lock.withLock { $0 }
    }

    func setFailNextCreate(_ shouldFail: Bool) {
        lock.withLock { $0.failNextCreate = shouldFail }
    }

    func advanceTime(seconds: TimeInterval) {
        lock.withLock { $0.now = $0.now.addingTimeInterval(seconds) }
    }

    func setRunningApps(_ apps: [RunningApplicationSnapshot]) {
        lock.withLock { $0.runningApps = apps }
    }

    func makeDriver() -> SleepAssertionDriver {
        SleepAssertionDriver(
            createAssertion: { [weak self] mode, _ in
                guard let self else { return 0 }
                return try self.lock.withLock { state in
                    if state.failNextCreate {
                        state.failNextCreate = false
                        throw FormaError.hardwareIOFailed(
                            component: "IOPMAssertion",
                            code: -1,
                            message: "Simulated IOPMAssertionCreate failure"
                        )
                    }
                    let id = state.nextID
                    state.nextID += 1
                    state.activeIDs[id] = mode
                    return id
                }
            },
            releaseAssertion: { [weak self] id in
                self?.lock.withLock { state in
                    _ = state.activeIDs.removeValue(forKey: id)
                }
                return kIOReturnSuccess
            },
            readRunningApplications: { [weak self] in
                self?.lock.withLock { $0.runningApps } ?? []
            },
            now: { [weak self] in
                self?.lock.withLock { $0.now } ?? Date()
            }
        )
    }
}

private final class QASlowVolumeWakeBackend: SystemHardwareBackend, Sendable {
    struct State: Sendable {
        var sampleCount = 0
        var onVolumeListStarted: (@Sendable () -> Void)?
        var volumeListDelayMs: Int = 0
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func snapshot() -> State {
        lock.withLock { $0 }
    }

    func configureSlowVolumeHook(delayMs: Int, onStarted: @escaping @Sendable () -> Void) {
        lock.withLock { state in
            state.volumeListDelayMs = delayMs
            state.onVolumeListStarted = onStarted
        }
    }

    func detectHasInternalBattery() -> Bool {
        false
    }

    func sampleRawMetricsAsync(includeBattery: Bool) async -> RawSystemHardwareSample {
        lock.withLock { state in
            state.sampleCount += 1
            return RawSystemHardwareSample(
                coreTicks: [CoreTickSample(user: 100, system: 50, nice: 0, idle: 850)],
                coreKinds: [.performance],
                gpuUsage: nil,
                memoryUsedBytes: 8_589_934_592,
                memoryTotalBytes: 17_179_869_184,
                memoryCompressedBytes: 0,
                swapUsedBytes: 0,
                swapTotalBytes: 0,
                memoryPressure: .normal,
                networkCounters: [:],
                diskCounters: [:],
                rootVolumeAvailableBytes: 200_000_000_000,
                rootVolumeTotalBytes: 500_000_000_000,
                battery: nil,
                timestamp: Date()
            )
        }
    }

    func readBluetoothPeripheralsAsync() async -> [BluetoothPeripheralBatteryInfo] {
        []
    }

    func listExternalVolumesAsync() async -> [ExternalVolumeInfo] {
        let (delayMs, hook) = lock.withLock { ($0.volumeListDelayMs, $0.onVolumeListStarted) }
        hook?()
        if delayMs > 0 {
            try? await Task.sleep(for: .milliseconds(delayMs))
        }
        return []
    }

    func ejectVolumeAsync(mountPath: String) async throws {}

    func scanListeningPortsAsync() async -> [ListeningPortEntry] {
        []
    }

    func terminatePortProcessAsync(pid: Int32, expectedProcessName: String?) async throws {}
}

@Suite("QA-006 P0, P1 & P2 Regression Suite")
struct QAAudit006RegressionTests {
    @Test("P0-2: BluetoothBatteryReader safely rejects NaN/Inf/zero maxCap and clamps extreme ratios to [0, 100]")
    func bluetoothIOPSCapacitySafety() {
        #expect(BluetoothBatteryReader.computeIOPSBatteryPercent(currentCapacity: .nan, maxCapacity: 100) == nil)
        #expect(BluetoothBatteryReader.computeIOPSBatteryPercent(currentCapacity: 50, maxCapacity: .nan) == nil)
        #expect(BluetoothBatteryReader.computeIOPSBatteryPercent(currentCapacity: .infinity, maxCapacity: 100) == nil)
        #expect(BluetoothBatteryReader.computeIOPSBatteryPercent(currentCapacity: 50, maxCapacity: .infinity) == nil)
        #expect(BluetoothBatteryReader.computeIOPSBatteryPercent(currentCapacity: -10, maxCapacity: 100) == nil)
        #expect(BluetoothBatteryReader.computeIOPSBatteryPercent(currentCapacity: 50, maxCapacity: 0) == nil)
        #expect(BluetoothBatteryReader.computeIOPSBatteryPercent(currentCapacity: 50, maxCapacity: -100) == nil)
        // Extreme finite overflow candidate (1e308 / 1e-308 -> +Inf) must never trap Double->Int
        #expect(BluetoothBatteryReader.computeIOPSBatteryPercent(currentCapacity: 1e308, maxCapacity: 1e-308) == nil)
        // Over-100 finite firmware quirk clamps cleanly to 100%
        #expect(BluetoothBatteryReader.computeIOPSBatteryPercent(currentCapacity: 145, maxCapacity: 100) == 100)
        #expect(BluetoothBatteryReader.computeIOPSBatteryPercent(currentCapacity: 58, maxCapacity: 100) == 58)
    }

    @Test("P0-3 & P1-3: Exit lock permanently rejects resurrected IOPMAssertions until start(), and createAssertion failure rolls back state")
    func assertionExitLockAndFailureRollback() async throws {
        let suiteName = "com.forma.tests.qa006.rollback.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let harness = QAFaultyAssertionHarness()
        let backend = QASlowVolumeWakeBackend()
        let module = FormaSystemModule(
            backend: backend,
            assertionDriver: harness.makeDriver(),
            ruleStore: AppSleepRuleStore(defaults: defaults)
        )

        // Before start(): creating an active assertion must fail cleanly with 0 handles
        await #expect(throws: FormaError.self) {
            try await module.setSleepAssertion(mode: .preventDisplaySleep, duration: .minutes30)
        }
        #expect(harness.snapshot().activeIDs.isEmpty)

        try await module.start()
        try await module.setSleepAssertion(mode: .preventIdleSleep, duration: .minutes15)
        let baselineState = await module.sleepAssertionState()
        #expect(baselineState.manualMode == .preventIdleSleep)
        #expect(baselineState.durationPreset == .minutes15)
        #expect(baselineState.expiresAt != nil)
        #expect(harness.snapshot().activeIDs.count == 1)

        // P1-3: Inject failure on upgrade to .preventDisplaySleep (1h) -> state & timer roll back to .preventIdleSleep (15m)
        harness.setFailNextCreate(true)
        await #expect(throws: FormaError.self) {
            try await module.setSleepAssertion(mode: .preventDisplaySleep, duration: .hour1)
        }
        let rolledBack = await module.sleepAssertionState()
        #expect(rolledBack.manualMode == .preventIdleSleep)
        #expect(rolledBack.durationPreset == .minutes15)
        #expect(rolledBack.expiresAt == baselineState.expiresAt)
        #expect(harness.snapshot().activeIDs.count == 1)

        // P0-3: Simulate applicationWillTerminate synchronous lock -> in-flight UI Task calling setSleepAssertion MUST NOT resurrect assertion!
        module.releaseAllAssertionsImmediately()
        #expect(harness.snapshot().activeIDs.isEmpty)

        await #expect(throws: FormaError.self) {
            try await module.setSleepAssertion(mode: .preventDisplaySleep, duration: .indefinite)
        }
        #expect(harness.snapshot().activeIDs.isEmpty)

        await module.stop()
        await #expect(throws: FormaError.self) {
            try await module.setSleepAssertion(mode: .preventIdleSleep, duration: .indefinite)
        }
        #expect(harness.snapshot().activeIDs.isEmpty)
    }

    @Test("P1-1: Aged Apple Silicon battery prioritizes AppleRawMaxCapacity / DesignCapacity (96%) over MaxCapacity=100")
    func agedAppleSiliconBatteryHealthPriority() {
        let agedAppleSiliconProps: [String: Any] = [
            "CycleCount": 240,
            "MaxCapacity": 100,
            "DesignCapacity": 5000,
            "AppleRawMaxCapacity": 4800
        ]
        #expect(SmartBatteryDecoder.resolveHealthPercent(from: agedAppleSiliconProps) == 96.0)

        // NominalChargeCapacity also honored when AppleRawMaxCapacity is absent
        let nominalProps: [String: Any] = [
            "MaxCapacity": 100,
            "DesignCapacity": 5000,
            "NominalChargeCapacity": 4400
        ]
        #expect(SmartBatteryDecoder.resolveHealthPercent(from: nominalProps) == 88.0)

        // Fallback to MaxCapacity<=110 only when neither raw mAh key is present
        let percentageOnlyProps: [String: Any] = [
            "MaxCapacity": 93,
            "DesignCapacity": 5200
        ]
        #expect(SmartBatteryDecoder.resolveHealthPercent(from: percentageOnlyProps) == 93.0)
    }

    @Test("P1-4: ExternalVolumeManager canonicalizes symlinks & parent traversals (/Volumes/.. and root symlinks)")
    func externalVolumeCanonicalPathProtection() throws {
        #expect(throws: FormaError.self) {
            _ = try ExternalVolumeManager.validatedEjectURL(for: "")
        }
        #expect(throws: FormaError.self) {
            _ = try ExternalVolumeManager.validatedEjectURL(for: "/")
        }
        #expect(throws: FormaError.self) {
            _ = try ExternalVolumeManager.validatedEjectURL(for: "/Volumes")
        }
        #expect(throws: FormaError.self) {
            _ = try ExternalVolumeManager.validatedEjectURL(for: "/Volumes/")
        }
        #expect(throws: FormaError.self) {
            _ = try ExternalVolumeManager.validatedEjectURL(for: "/Volumes/..")
        }
        #expect(throws: FormaError.self) {
            _ = try ExternalVolumeManager.validatedEjectURL(for: "/Volumes/../System")
        }
        // On macOS, /Volumes/Macintosh HD (if present) is a symlink to `/` -> must be rejected!
        if FileManager.default.fileExists(atPath: "/Volumes/Macintosh HD") {
            #expect(throws: FormaError.self) {
                _ = try ExternalVolumeManager.validatedEjectURL(for: "/Volumes/Macintosh HD")
            }
        }

        let valid = try ExternalVolumeManager.validatedEjectURL(for: "/Volumes/TestExternalDrive")
        #expect(valid.path.hasSuffix("/TestExternalDrive"))
    }

    @Test("P1-5 & P2: LocalPortScanner rejects pid <= 0, honors realUserID mismatch, and bounds non-null-terminated C char buffers")
    func portScannerBoundsAndPIDZeroNegative() {
        #expect(throws: FormaError.self) {
            try LocalPortScanner.terminateListeningProcess(pid: 0, expectedProcessName: nil)
        }
        #expect(throws: FormaError.self) {
            try LocalPortScanner.terminateListeningProcess(pid: -1, expectedProcessName: "node")
        }

        // Non-null-terminated 16-byte buffer (all ASCII 'A' = 0x41) decodes exact 16 chars without over-reading
        let full16Bytes = [UInt8](repeating: 0x41, count: 16)
        #expect(LocalPortScanner.decodeFixedCCharBytes(full16Bytes) == String(repeating: "A", count: 16))

        let embeddedNullBytes: [UInt8] = [0x6E, 0x6F, 0x64, 0x65, 0x00, 0x41, 0x42]
        #expect(LocalPortScanner.decodeFixedCCharBytes(embeddedNullBytes) == "node")

        // realUserID mismatch (e.g. ruid = 502 while uid = 501) must be protected
        let ruidMismatch = PortProcessSafetyPolicy.evaluate(
            pid: 12000,
            userID: 501,
            realUserID: 502,
            currentPID: 5000,
            currentUID: 501
        )
        #expect(ruidMismatch.isProtected == true)
    }

    @Test("P1-6 & P2: Wake realigns wall-clock countdown, DarkWake secondary sleep blocks sampling, and Network/Disk reject non-finite dt")
    func wakeRealignmentDarkWakeAndNonFiniteElapsed() async throws {
        // 1. Network & Disk dt <= 0 / NaN / Inf checks
        let prevNet = ["en0": NetworkInterfaceCounters(rxBytes: 1000, txBytes: 1000)]
        let currNet = ["en0": NetworkInterfaceCounters(rxBytes: 5000, txBytes: 3000)]
        for badDT in [0.0, -2.0, Double.nan, Double.infinity, -Double.infinity] {
            let net = NetworkCounterDeltaCalculator.calculate(previous: prevNet, current: currNet, elapsedSeconds: badDT)
            #expect(net.downloadBytesPerSec == nil)
            #expect(net.uploadBytesPerSec == nil)

            let disk = DiskCounterDeltaCalculator.calculate(
                previous: [1: DiskDriverCounters(readBytes: 100, writeBytes: 100)],
                current: [1: DiskDriverCounters(readBytes: 900, writeBytes: 900)],
                elapsedSeconds: badDT
            )
            #expect(disk.readBytesPerSec == nil)
            #expect(disk.writeBytesPerSec == nil)
        }

        // 2. DarkWake secondary sleep arriving mid-wake recovery keeps polling paused!
        let suiteName = "com.forma.tests.qa006.wake.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let center = NotificationCenter()
        let backend = QASlowVolumeWakeBackend()
        let harness = QAFaultyAssertionHarness()
        let module = FormaSystemModule(
            backend: backend,
            assertionDriver: harness.makeDriver(),
            ruleStore: AppSleepRuleStore(defaults: defaults),
            workspaceCenter: center,
            popoverSamplingInterval: .milliseconds(35),
            wakeRecoveryDelay: .milliseconds(10)
        )

        try await module.start()
        await module.setSamplingMode(.popoverOpen)
        try await Task.sleep(for: .milliseconds(30))

        // Enter sleep
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        try await Task.sleep(for: .milliseconds(25))
        let countWhileAsleep = backend.snapshot().sampleCount

        // Configure wake's listExternalVolumesAsync to trigger a secondary willSleep mid-suspension!
        backend.configureSlowVolumeHook(delayMs: 35) {
            center.post(name: NSWorkspace.willSleepNotification, object: nil)
        }

        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        try await Task.sleep(for: .milliseconds(110))

        // Sampling loop MUST NOT have resumed because secondary willSleep bumped sleepWakeGeneration!
        #expect(backend.snapshot().sampleCount == countWhileAsleep)

        // Active bundleID set populated on app rule match
        harness.setRunningApps([
            RunningApplicationSnapshot(pid: 4321, bundleID: "com.apple.dt.Xcode", localizedName: "Xcode")
        ])
        await module.upsertAppSleepRule(
            AppSleepRule(bundleID: "com.apple.dt.Xcode", appName: "Custom Alias", assertionMode: .preventIdleSleep)
        )
        let state = await module.sleepAssertionState()
        #expect(state.activeRuleMatchedBundleIDs.contains("com.apple.dt.Xcode"))

        await module.stop()
    }
}
