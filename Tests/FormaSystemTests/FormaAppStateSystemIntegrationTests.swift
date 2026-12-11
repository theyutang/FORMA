import FormaCore
import FormaSystem
import FormaUI
import Foundation
import IOKit
import os
import Testing

private final class UIIntegrationMockBackend: SystemHardwareBackend, Sendable {
    struct State: Sendable {
        var sampleTimes: [Date] = []
        var currentTimestamp: Date = Date(timeIntervalSince1970: 1_700_000_000)
        var stepSeconds: TimeInterval = 2.0
        var portScans = 0
        var terminated: [(pid: Int32, expectedName: String?)] = []
        var ejected: [String] = []
        var ports: [ListeningPortEntry] = [
            ListeningPortEntry(
                port: 80,
                protocolName: "TCP",
                bindAddress: "*",
                pid: 1,
                processName: "launchd",
                userID: 0,
                isProtectedSystemProcess: true,
                protectionReason: "系统核心守护进程 (PID <= 100)"
            ),
            ListeningPortEntry(
                port: 5173,
                protocolName: "TCP",
                bindAddress: "127.0.0.1",
                pid: 31200,
                processName: "vite",
                userID: 501,
                isProtectedSystemProcess: false
            ),
            ListeningPortEntry(
                port: 8080,
                protocolName: "TCP6",
                bindAddress: "::1",
                pid: 31500,
                processName: "python3",
                userID: 501,
                isProtectedSystemProcess: false
            )
        ]
        var volumes: [ExternalVolumeInfo] = [
            ExternalVolumeInfo(
                id: "USB-1",
                name: "Kingston DataTraveler",
                mountPath: "/Volumes/Kingston DataTraveler",
                isEjectable: true,
                totalBytes: 64_000_000_000,
                availableBytes: 48_000_000_000,
                fileSystemName: "ExFAT"
            )
        ]
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func snapshot() -> State {
        lock.withLock { $0 }
    }

    func jumpClockForward(seconds: TimeInterval) {
        lock.withLock { $0.currentTimestamp = $0.currentTimestamp.addingTimeInterval(seconds) }
    }

    func detectHasInternalBattery() -> Bool {
        false
    }

    func sampleRawMetricsAsync(includeBattery: Bool) async -> RawSystemHardwareSample {
        lock.withLock { state in
            state.currentTimestamp = state.currentTimestamp.addingTimeInterval(state.stepSeconds)
            state.sampleTimes.append(state.currentTimestamp)
            let idx = UInt32(state.sampleTimes.count)
            let kinds: [CPUCoreKind] = Array(repeating: .efficiency, count: 6) + Array(repeating: .performance, count: 4)
            let ticks = (0..<10).map { core in
                CoreTickSample(
                    user: 1000 + idx * UInt32(core < 6 ? 15 : 40),
                    system: 200 + idx * 5,
                    nice: 0,
                    idle: 5000 + idx * UInt32(core < 6 ? 80 : 55)
                )
            }
            return RawSystemHardwareSample(
                coreTicks: ticks,
                coreKinds: kinds,
                gpuUsage: 0.24,
                memoryUsedBytes: 14_000_000_000,
                memoryTotalBytes: 25_769_803_776,
                memoryCompressedBytes: 1_073_741_824,
                swapUsedBytes: 0,
                swapTotalBytes: 0,
                memoryPressure: .normal,
                networkCounters: ["en0": NetworkInterfaceCounters(rxBytes: idx * 50_000, txBytes: idx * 10_000)],
                diskCounters: [0x10: DiskDriverCounters(readBytes: UInt64(idx) * 100_000, writeBytes: UInt64(idx) * 20_000)],
                rootVolumeAvailableBytes: 300_000_000_000,
                rootVolumeTotalBytes: 500_000_000_000,
                battery: nil,
                timestamp: state.currentTimestamp
            )
        }
    }

    func readBluetoothPeripheralsAsync() async -> [BluetoothPeripheralBatteryInfo] {
        []
    }

    func listExternalVolumesAsync() async -> [ExternalVolumeInfo] {
        lock.withLock { $0.volumes }
    }

    func ejectVolumeAsync(mountPath: String) async throws {
        lock.withLock { state in
            state.ejected.append(mountPath)
            state.volumes.removeAll { $0.mountPath == mountPath }
        }
    }

    func scanListeningPortsAsync() async -> [ListeningPortEntry] {
        lock.withLock { state in
            state.portScans += 1
            return state.ports
        }
    }

    func terminatePortProcessAsync(pid: Int32, expectedProcessName: String?) async throws {
        lock.withLock { state in
            state.terminated.append((pid, expectedProcessName))
            state.ports.removeAll { $0.pid == pid }
        }
    }
}

@Suite("EXT-006 FormaAppState UI Integration & Stale Baseline Warm-Up")
struct FormaAppStateSystemIntegrationTests {
    @Test("Stale baseline (> maxDeltaAgeSeconds) after long .idle resets cleanly without showing 30-minute average")
    func staleBaselineResetsAndWarmsUp() async throws {
        let suiteName = "com.forma.tests.system.stale.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let backend = UIIntegrationMockBackend()
        let module = FormaSystemModule(
            backend: backend,
            ruleStore: AppSleepRuleStore(defaults: defaults),
            popoverSamplingInterval: .milliseconds(200),
            warmUpDeltaDelay: .milliseconds(20),
            maxDeltaAgeSeconds: 10.0
        )

        try await module.start()
        // Simulate 30 minutes passing while .idle
        backend.jumpClockForward(seconds: 1800)

        // Opening popover resets stale baseline first, then warms up after 20ms with fresh 2s step delta
        await module.setSamplingMode(.popoverOpen)
        try await Task.sleep(for: .milliseconds(70))

        let snap = await module.currentStateSnapshot()
        // Expected fresh delta: 50_000 bytes / 2.0s = 25_000 B/s (NOT divided across 1800s!)
        #expect(snap.metrics.networkDownloadBytesPerSec == 25_000.0)
        #expect(snap.metrics.performanceCoreUsage != nil)

        await module.stop()
    }

    @Test("SleepAssertionEvaluator merges manual mode with stronger app rule and formats countdown accurately")
    func priorityMergeAndCountdownFormatting() {
        let baseNow = Date(timeIntervalSince1970: 1_700_000_000)
        let eval = SleepAssertionEvaluator.evaluate(
            manualMode: .preventIdleSleep,
            durationPreset: .minutes30,
            expiresAt: baseNow.addingTimeInterval(1800),
            rules: [
                AppSleepRule(bundleID: "us.zoom.xos", appName: "zoom.us", assertionMode: .preventDisplaySleep, isEnabled: true)
            ],
            runningApps: [
                RunningApplicationSnapshot(pid: 999, bundleID: "us.zoom.xos", localizedName: "zoom.us")
            ],
            now: baseNow
        )

        // App rule (.preventDisplaySleep) outranks manual (.preventIdleSleep)
        #expect(eval.effectiveMode == .preventDisplaySleep)
        #expect(eval.manualMode == .preventIdleSleep)
        #expect(eval.activeRuleMatchedApps == ["zoom.us"])

        let state = SleepAssertionState(
            effectiveMode: eval.effectiveMode,
            manualMode: eval.manualMode,
            durationPreset: .hour1,
            expiresAt: baseNow.addingTimeInterval(3665),
            activeRuleMatchedApps: eval.activeRuleMatchedApps,
            appRules: [],
            hasActiveAssertionHandle: true
        )
        #expect(state.formattedCountdown(from: baseNow) == "1:01:05")
        #expect(state.formattedCountdown(from: baseNow.addingTimeInterval(3600)) == "01:05")
    }

    @Test("FormaAppState coordinates quick anti-sleep toggle, volume eject, and 2-step manual port SIGTERM")
    @MainActor
    func appStatePortsVolumeAndSleepFlow() async throws {
        let suiteName = "com.forma.tests.system.ui.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let backend = UIIntegrationMockBackend()
        let eventBus = FormaEventBus()
        let driver = SleepAssertionDriver(
            createAssertion: { _, _ in 777 },
            releaseAssertion: { _ in kIOReturnSuccess },
            readRunningApplications: { [] }
        )
        let systemModule = FormaSystemModule(
            eventBus: eventBus,
            backend: backend,
            assertionDriver: driver,
            ruleStore: AppSleepRuleStore(defaults: defaults)
        )
        try await systemModule.start()

        let appState = FormaAppState(
            eventBus: eventBus,
            registeredModules: [systemModule],
            systemController: systemModule,
            userDefaults: defaults
        )

        try await Task.sleep(for: .milliseconds(40))
        #expect(appState.systemSnapshot.externalVolumes.count == 1)
        #expect(backend.snapshot().portScans == 0)

        // 1. Quick anti-sleep toggle
        appState.toggleQuickSleepAssertion()
        try await Task.sleep(for: .milliseconds(40))
        #expect(appState.systemSnapshot.sleepAssertion.effectiveMode == .preventDisplaySleep)

        // 2. External volume safe eject
        if let vol = appState.systemSnapshot.externalVolumes.first {
            appState.ejectExternalVolume(vol)
            try await Task.sleep(for: .milliseconds(40))
            #expect(appState.systemSnapshot.externalVolumes.isEmpty)
            #expect(backend.snapshot().ejected == ["/Volumes/Kingston DataTraveler"])
        }

        // 3. Developer ports lazy scan on expand + search filter + protected block + 2-step SIGTERM
        appState.toggleDeveloperPortsExpanded()
        try await Task.sleep(for: .milliseconds(40))
        #expect(backend.snapshot().portScans == 1)
        #expect(appState.listeningPorts.count == 3)

        appState.portSearchQuery = "5173"
        #expect(appState.filteredListeningPorts.count == 1)
        #expect(appState.filteredListeningPorts.first?.processName == "vite")
        appState.portSearchQuery = ""

        // Protected process (launchd PID 1) cannot enter confirmation state
        if let protectedEntry = appState.listeningPorts.first(where: { $0.pid == 1 }) {
            appState.requestTerminatePort(protectedEntry)
            #expect(appState.pendingTerminatePortEntry == nil)
        }

        // User process (vite PID 31200) requires 2-step confirmation
        if let viteEntry = appState.listeningPorts.first(where: { $0.pid == 31200 }) {
            appState.requestTerminatePort(viteEntry)
            #expect(appState.pendingTerminatePortEntry?.pid == 31200)

            appState.cancelTerminatePort()
            #expect(appState.pendingTerminatePortEntry == nil)
            #expect(backend.snapshot().terminated.isEmpty)

            appState.requestTerminatePort(viteEntry)
            appState.confirmTerminatePort(viteEntry)
            try await Task.sleep(for: .milliseconds(320))
            #expect(backend.snapshot().terminated.count == 1)
            #expect(backend.snapshot().terminated.first?.pid == 31200)
            #expect(backend.snapshot().terminated.first?.expectedName == "vite")
            #expect(appState.listeningPorts.count == 2)
        }

        appState.prepareForSystemTermination()
        await systemModule.stop()
    }
}
