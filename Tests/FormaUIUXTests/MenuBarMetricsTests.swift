import AppKit
import FormaCore
import FormaUI
import Foundation
import Testing

// MARK: - Test Doubles

private actor SpySystemModule: FormaModule, PowerAndSystemControlling {
    nonisolated let moduleID: FormaModuleID = .system
    private(set) var recordedModes: [SamplingMode] = []
    private(set) var recordedMasks: [MenuBarSystemMetricMask] = []
    private var snapshotValue: SystemStateSnapshot

    init(snapshot: SystemStateSnapshot = .empty) {
        self.snapshotValue = snapshot
    }

    var isEnabled: Bool { true }
    var runtimeState: ModuleRuntimeState { .running }
    var descriptor: FormaModuleDescriptor {
        FormaModuleDescriptor(id: .system, state: .running, milestoneTag: "TEST", statusSummary: "OK")
    }

    func start() async throws {}
    func stop() async {}

    func setSamplingMode(_ mode: SamplingMode) async {
        recordedModes.append(mode)
    }

    func setMenuBarSystemMetricMask(_ mask: MenuBarSystemMetricMask) async {
        recordedMasks.append(mask)
    }

    func readMetricsSnapshot() async throws -> SystemMetricsSnapshot {
        snapshotValue.metrics
    }

    func currentSleepAssertionMode() async -> SleepAssertionMode {
        snapshotValue.sleepAssertion.effectiveMode
    }

    func setSleepAssertionMode(_ mode: SleepAssertionMode) async throws {}
    func listExternalVolumes() async throws -> [ExternalVolumeInfo] { [] }
    func ejectVolume(mountPath: String) async throws {}

    func currentStateSnapshot() async -> SystemStateSnapshot {
        snapshotValue
    }
}

private actor SpyThermalModule: FormaModule, ThermalControlling {
    nonisolated let moduleID: FormaModuleID = .thermal
    private(set) var recordedModes: [SamplingMode] = []
    private let snapshotValue: ThermalSnapshot

    init(snapshot: ThermalSnapshot = .empty) {
        self.snapshotValue = snapshot
    }

    var isEnabled: Bool { true }
    var runtimeState: ModuleRuntimeState { .running }
    var descriptor: FormaModuleDescriptor {
        FormaModuleDescriptor(id: .thermal, state: .running, milestoneTag: "TEST", statusSummary: "OK")
    }

    func start() async throws {}
    func stop() async {}

    func setSamplingMode(_ mode: SamplingMode) async {
        recordedModes.append(mode)
    }

    func readSnapshot() async throws -> ThermalSnapshot {
        snapshotValue
    }

    func currentSnapshot() async -> ThermalSnapshot {
        snapshotValue
    }

    func setMode(_ mode: ThermalControlMode) async throws {}
    func restoreSystemAutoControl() async throws {}
    func helperStatus() async -> HelperStatus { .notInstalled }
}

private actor PassiveSpyModule: FormaModule {
    nonisolated let moduleID: FormaModuleID
    private(set) var recordedModes: [SamplingMode] = []

    init(id: FormaModuleID) {
        self.moduleID = id
    }

    var isEnabled: Bool { true }
    var runtimeState: ModuleRuntimeState { .running }
    var descriptor: FormaModuleDescriptor {
        FormaModuleDescriptor(id: moduleID, state: .running, milestoneTag: "TEST", statusSummary: "OK")
    }

    func start() async throws {}
    func stop() async {}

    func setSamplingMode(_ mode: SamplingMode) async {
        recordedModes.append(mode)
    }
}

@Suite("FORMA UIUX-007C Multi-Metric Menu Bar Tests")
struct MenuBarMetricsTests {
    private static func makeIsolatedDefaults() -> UserDefaults {
        let suite = "com.forma.tests.menubar.metrics.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private static func makeCapabilitiesProbe(
        hasBattery: Bool,
        fanCount: Int?
    ) -> SystemCapabilityProbe {
        var source = CapabilityProbeDataSource.live
        source.readMachineModel = { hasBattery ? "LaptopMac1,1" : "DesktopMac1,1" }
        source.readChipName = { "Apple M4" }
        source.readMacOSVersion = { "27.2.1" }
        source.readCoreTopology = { .init(performanceCoreCount: 4, efficiencyCoreCount: 6) }
        source.readMemoryBytes = { 25_769_803_776 }
        source.readHasBattery = { hasBattery }
        source.readFanCount = { fanCount }
        source.readDisplays = { [] }
        source.readAudioSummary = { .init(inputCount: 0, outputCount: 2) }
        source.readSMCEndpointDetected = { true }
        source.readDDCServiceProxyDetected = { true }
        source.readAccessibilityGranted = { true }
        source.readHelperStatus = { .notInstalled }
        return SystemCapabilityProbe(dataSource: source)
    }

    @MainActor
    @Test("Per-module effectiveSamplingMode routing & bitmask dispatch (including sleepGuardBadge 0 polling)")
    func perModuleSamplingRoutingAndBitmaskDispatch() async throws {
        let defaults = Self.makeIsolatedDefaults()
        let sysSpy = SpySystemModule(
            snapshot: SystemStateSnapshot(
                metrics: .empty,
                sleepAssertion: SleepAssertionState(
                    effectiveMode: .preventDisplaySleep,
                    manualMode: .preventDisplaySleep,
                    durationPreset: .hour1,
                    expiresAt: Date().addingTimeInterval(2400),
                    hasActiveAssertionHandle: true
                )
            )
        )
        let thrmSpy = SpyThermalModule()
        let dispSpy = PassiveSpyModule(id: .display)

        let state = FormaAppState(
            probe: Self.makeCapabilitiesProbe(hasBattery: false, fanCount: 1),
            registeredModules: [dispSpy, thrmSpy, sysSpy],
            thermalController: thrmSpy,
            systemController: sysSpy,
            userDefaults: defaults
        )

        // All metrics off -> strictly .idle
        #expect(state.enabledMenuBarMetrics.isEmpty)
        #expect(state.samplingMode == .idle)
        #expect(state.effectiveSamplingMode(for: .system) == .idle)
        #expect(state.effectiveSamplingMode(for: .thermal) == .idle)
        #expect(state.effectiveMenuBarSystemMetricMask.isEmpty)

        // Enable ONLY sleepGuardBadge -> strictly 0 polling across ALL modules!
        state.setMenuBarMetricEnabled(true, for: .sleepGuardBadge)
        #expect(state.samplingMode == .idle)
        #expect(state.effectiveSamplingMode(for: .system) == .idle)
        #expect(state.effectiveSamplingMode(for: .thermal) == .idle)
        #expect(state.effectiveMenuBarSystemMetricMask.isEmpty)

        // Enable networkSpeed -> ONLY .system enters .menuBarVisible with [.network]
        state.setMenuBarMetricEnabled(true, for: .networkSpeed)
        for _ in 0..<30 {
            if await sysSpy.recordedMasks.last == [.network],
               await sysSpy.recordedModes.last == .menuBarVisible,
               await thrmSpy.recordedModes.last == .idle {
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(state.samplingMode == .menuBarVisible)
        #expect(state.effectiveSamplingMode(for: .system) == .menuBarVisible)
        #expect(state.effectiveSamplingMode(for: .thermal) == .idle)
        #expect(state.effectiveSamplingMode(for: .display) == .idle)
        #expect(state.effectiveMenuBarSystemMetricMask == [.network])
        #expect(await sysSpy.recordedMasks.last == [.network])
        #expect(await sysSpy.recordedModes.last == .menuBarVisible)
        #expect(await thrmSpy.recordedModes.last == .idle)

        // Add cpuAndGPU -> mask expands to [.network, .cpu, .gpu], thermal still .idle
        state.setMenuBarMetricEnabled(true, for: .cpuAndGPU)
        for _ in 0..<30 {
            if await sysSpy.recordedMasks.last == [.network, .cpu, .gpu] {
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(state.effectiveMenuBarSystemMetricMask == [.network, .cpu, .gpu])
        #expect(await sysSpy.recordedMasks.last == [.network, .cpu, .gpu])
        #expect(state.effectiveSamplingMode(for: .thermal) == .idle)

        // Add thermalAndFan -> .thermal enters .menuBarVisible
        state.setMenuBarMetricEnabled(true, for: .thermalAndFan)
        for _ in 0..<30 {
            if await thrmSpy.recordedModes.last == .menuBarVisible {
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(state.effectiveSamplingMode(for: .thermal) == .menuBarVisible)
        #expect(await thrmSpy.recordedModes.last == .menuBarVisible)

        // Disable thermalAndFan -> .thermal falls back to .idle
        state.setMenuBarMetricEnabled(false, for: .thermalAndFan)
        for _ in 0..<30 {
            if await thrmSpy.recordedModes.last == .idle {
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(state.effectiveSamplingMode(for: .thermal) == .idle)
        #expect(await thrmSpy.recordedModes.last == .idle)

        // Disable remaining system metrics -> .system falls back to .idle & empty mask
        state.setMenuBarMetricEnabled(false, for: .networkSpeed)
        state.setMenuBarMetricEnabled(false, for: .cpuAndGPU)
        for _ in 0..<30 {
            if await sysSpy.recordedMasks.last == [],
               await sysSpy.recordedModes.last == .idle {
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(state.samplingMode == .idle)
        #expect(state.effectiveSamplingMode(for: .system) == .idle)
        #expect(await sysSpy.recordedMasks.last == [])
        #expect(await sysSpy.recordedModes.last == .idle)
    }

    @MainActor
    @Test("Lossless migration from legacy single-metric network speed UserDefaults")
    func losslessLegacyNetworkSpeedMigration() {
        let defaultsA = Self.makeIsolatedDefaults()
        defaultsA.set(true, forKey: "forma.menuBar.networkSpeed.enabled")
        defaultsA.set(NetworkSpeedDisplayLocation.menuBarOnly.rawValue, forKey: "forma.menuBar.networkSpeed.location")
        defaultsA.set(MenuBarNetworkSpeedStyle.singleLineHorizontal.rawValue, forKey: "forma.menuBar.networkSpeed.style")

        let stateA = FormaAppState(
            systemController: SpySystemModule(),
            userDefaults: defaultsA
        )
        #expect(stateA.enabledMenuBarMetrics == [.networkSpeed])
        #expect(stateA.menuBarMetricsLayoutStyle == .singleLineLarge)
        #expect(stateA.showsNetworkSpeedInMenuBar == true)
        #expect(stateA.showsNetworkSpeedInPopover == false)

        // Turning off .networkSpeed in menu bar updates legacy prefs cleanly
        stateA.setMenuBarMetricEnabled(false, for: .networkSpeed)
        #expect(stateA.showsNetworkSpeedInMenuBar == false)
        #expect(stateA.showsNetworkSpeedInPopover == false)

        // Legacy popoverOnly should NOT auto-enable menu bar network speed
        let defaultsB = Self.makeIsolatedDefaults()
        defaultsB.set(true, forKey: "forma.menuBar.networkSpeed.enabled")
        defaultsB.set(NetworkSpeedDisplayLocation.popoverOnly.rawValue, forKey: "forma.menuBar.networkSpeed.location")
        defaultsB.set(MenuBarNetworkSpeedStyle.compactTwoLine.rawValue, forKey: "forma.menuBar.networkSpeed.style")

        let stateB = FormaAppState(
            systemController: SpySystemModule(),
            userDefaults: defaultsB
        )
        #expect(stateB.enabledMenuBarMetrics.isEmpty)
        #expect(stateB.menuBarMetricsLayoutStyle == .minimalTwoLine)
        #expect(stateB.showsNetworkSpeedInMenuBar == false)
        #expect(stateB.showsNetworkSpeedInPopover == true)
        #expect(stateB.samplingMode == .idle)
    }

    @MainActor
    @Test("3 layout styles respect 24pt HIG height ceiling and guarantee 0pt horizontal jitter across extreme values")
    func threeStylesHeightsAndFixedSlotWidthZeroJitter() {
        let items: [MenuBarMetricItem] = [
            .networkSpeed,
            .cpuAndGPU,
            .cpuAndMemory,
            .thermalAndFan,
            .diskIO
        ]

        for style in MenuBarMetricsLayoutStyle.allCases {
            let lowSnapshot = MenuBarMetricsRenderSnapshot(
                iconStyle: .monochromeTemplate,
                layoutStyle: style,
                orderedEnabledItems: items,
                memoryUnit: .gigabytes,
                fanUnit: .rpm,
                hasBattery: false,
                hasFans: true,
                networkUploadBytesPerSec: 0,
                networkDownloadBytesPerSec: 0,
                diskReadBytesPerSec: 0,
                diskWriteBytesPerSec: 0,
                cpuUsageRatio: 0.0,
                gpuUsageRatio: 0.0,
                memoryUsedBytes: 107_374_182,
                memoryTotalBytes: 25_769_803_776,
                memoryPressure: .normal,
                cpuTemperatureCelsius: 34.0,
                fanCurrentRPM: 1000
            )
            let highSnapshot = MenuBarMetricsRenderSnapshot(
                iconStyle: .monochromeTemplate,
                layoutStyle: style,
                orderedEnabledItems: items,
                memoryUnit: .gigabytes,
                fanUnit: .rpm,
                hasBattery: false,
                hasFans: true,
                networkUploadBytesPerSec: 2_000_000_000_000,
                networkDownloadBytesPerSec: 2_000_000_000_000,
                diskReadBytesPerSec: 6_500_000_000,
                diskWriteBytesPerSec: 5_400_000_000,
                cpuUsageRatio: 1.0,
                gpuUsageRatio: 1.0,
                memoryUsedBytes: 25_769_803_776,
                memoryTotalBytes: 25_769_803_776,
                memoryPressure: .critical,
                cpuTemperatureCelsius: 104.0,
                fanCurrentRPM: 4900
            )

            let lowImg = MenuBarBrandIconRenderer.renderMultiMetricStatusItemImage(snapshot: lowSnapshot)
            let highImg = MenuBarBrandIconRenderer.renderMultiMetricStatusItemImage(snapshot: highSnapshot)

            #expect(lowImg.size.height <= 24)
            #expect(lowImg.size.height == style.canvasHeight)
            #expect(lowImg.size == highImg.size)
        }
    }

    @MainActor
    @Test("Smart isTemplate fallback stays true at rest, switches to false on alerts, and Style B quantizes micro-gauge cache")
    func smartTemplateFallbackAndStyleBQuantization() {
        let calm = MenuBarMetricsRenderSnapshot(
            iconStyle: .monochromeTemplate,
            layoutStyle: .miniGaugeTwoLine,
            orderedEnabledItems: [.cpuAndMemory, .thermalAndFan],
            useSemanticAlertColors: true,
            hasFans: true,
            cpuUsageRatio: 0.41,
            memoryUsedBytes: 12_000_000_000,
            memoryTotalBytes: 25_769_803_776,
            memoryPressure: .normal,
            cpuTemperatureCelsius: 52.0,
            fanCurrentRPM: 1200
        )
        let calmImg = MenuBarBrandIconRenderer.renderMultiMetricStatusItemImage(snapshot: calm)
        #expect(calmImg.isTemplate == true)

        // Style B 5% bucket quantization: 0.41 -> 8, 0.414 -> 8 (same formatted percent 41% & same bucket => cache hit)
        let calmMinorJitter = MenuBarMetricsRenderSnapshot(
            iconStyle: .monochromeTemplate,
            layoutStyle: .miniGaugeTwoLine,
            orderedEnabledItems: [.cpuAndMemory, .thermalAndFan],
            useSemanticAlertColors: true,
            hasFans: true,
            cpuUsageRatio: 0.414,
            memoryUsedBytes: 12_000_000_000,
            memoryTotalBytes: 25_769_803_776,
            memoryPressure: .normal,
            cpuTemperatureCelsius: 52.0,
            fanCurrentRPM: 1200
        )
        #expect(MenuBarBrandIconRenderer.quantizeGaugeRatio(0.41) == MenuBarBrandIconRenderer.quantizeGaugeRatio(0.414))
        let calmImg2 = MenuBarBrandIconRenderer.renderMultiMetricStatusItemImage(snapshot: calmMinorJitter)
        #expect(calmImg === calmImg2)

        // Memory pressure warning -> switches to non-template for dynamic systemOrange
        let memAlert = MenuBarMetricsRenderSnapshot(
            iconStyle: .monochromeTemplate,
            layoutStyle: .miniGaugeTwoLine,
            orderedEnabledItems: [.cpuAndMemory, .thermalAndFan],
            useSemanticAlertColors: true,
            hasFans: true,
            cpuUsageRatio: 0.41,
            memoryUsedBytes: 22_000_000_000,
            memoryTotalBytes: 25_769_803_776,
            memoryPressure: .warning,
            cpuTemperatureCelsius: 52.0,
            fanCurrentRPM: 1200
        )
        #expect(MenuBarBrandIconRenderer.renderMultiMetricStatusItemImage(snapshot: memAlert).isTemplate == false)

        // Temperature >= 85°C -> switches to non-template for dynamic systemOrange/systemRed
        let hotAlert = MenuBarMetricsRenderSnapshot(
            iconStyle: .monochromeTemplate,
            layoutStyle: .minimalTwoLine,
            orderedEnabledItems: [.cpuTemperature],
            useSemanticAlertColors: true,
            cpuTemperatureCelsius: 88.0
        )
        #expect(MenuBarBrandIconRenderer.renderMultiMetricStatusItemImage(snapshot: hotAlert).isTemplate == false)

        // Semantic alert colors disabled -> stays pure monochrome template even at 95°C
        let hotMonoOnly = MenuBarMetricsRenderSnapshot(
            iconStyle: .monochromeTemplate,
            layoutStyle: .minimalTwoLine,
            orderedEnabledItems: [.cpuTemperature],
            useSemanticAlertColors: false,
            cpuTemperatureCelsius: 95.0
        )
        #expect(MenuBarBrandIconRenderer.renderMultiMetricStatusItemImage(snapshot: hotMonoOnly).isTemplate == true)

        // Active sleep guard badge with semantic colors -> non-template dynamic systemBlue
        let activeSleep = MenuBarMetricsRenderSnapshot(
            iconStyle: .monochromeTemplate,
            layoutStyle: .minimalTwoLine,
            orderedEnabledItems: [.sleepGuardBadge],
            useSemanticAlertColors: true,
            sleepGuardActive: true,
            sleepGuardCountdownText: "42m"
        )
        #expect(MenuBarBrandIconRenderer.renderMultiMetricStatusItemImage(snapshot: activeSleep).isTemplate == false)

        // QA-009 P1-4: Style B high CPU/GPU load (>= 80% orange, >= 92% red) MUST trigger non-template semantic rendering,
        // while staying pure template below 80%, in Style A, when semantic colors are off, or for 100% full battery.
        let styleBLoadCalm = MenuBarMetricsRenderSnapshot(
            iconStyle: .monochromeTemplate,
            layoutStyle: .miniGaugeTwoLine,
            orderedEnabledItems: [.cpuAndGPU],
            useSemanticAlertColors: true,
            cpuUsageRatio: 0.79,
            gpuUsageRatio: 0.65
        )
        #expect(MenuBarBrandIconRenderer.shouldUseTemplateRendering(for: styleBLoadCalm) == true)
        #expect(MenuBarBrandIconRenderer.renderMultiMetricStatusItemImage(snapshot: styleBLoadCalm).isTemplate == true)

        let styleBCPUWarn = MenuBarMetricsRenderSnapshot(
            iconStyle: .monochromeTemplate,
            layoutStyle: .miniGaugeTwoLine,
            orderedEnabledItems: [.cpuAndGPU],
            useSemanticAlertColors: true,
            cpuUsageRatio: 0.80,
            gpuUsageRatio: 0.40
        )
        #expect(MenuBarBrandIconRenderer.shouldUseTemplateRendering(for: styleBCPUWarn) == false)
        #expect(MenuBarBrandIconRenderer.renderMultiMetricStatusItemImage(snapshot: styleBCPUWarn).isTemplate == false)

        let styleBGPUCrit = MenuBarMetricsRenderSnapshot(
            iconStyle: .monochromeTemplate,
            layoutStyle: .miniGaugeTwoLine,
            orderedEnabledItems: [.gpuUsage],
            useSemanticAlertColors: true,
            gpuUsageRatio: 0.92
        )
        #expect(MenuBarBrandIconRenderer.shouldUseTemplateRendering(for: styleBGPUCrit) == false)
        #expect(MenuBarBrandIconRenderer.renderMultiMetricStatusItemImage(snapshot: styleBGPUCrit).isTemplate == false)

        let styleAHighCPU = MenuBarMetricsRenderSnapshot(
            iconStyle: .monochromeTemplate,
            layoutStyle: .minimalTwoLine,
            orderedEnabledItems: [.cpuAndGPU],
            useSemanticAlertColors: true,
            cpuUsageRatio: 0.95,
            gpuUsageRatio: 0.95
        )
        #expect(MenuBarBrandIconRenderer.shouldUseTemplateRendering(for: styleAHighCPU) == true)

        let styleBFullBattery = MenuBarMetricsRenderSnapshot(
            iconStyle: .monochromeTemplate,
            layoutStyle: .miniGaugeTwoLine,
            orderedEnabledItems: [.batteryPower],
            useSemanticAlertColors: true,
            hasBattery: true,
            batteryChargePercent: 100,
            batteryPowerWatts: 0,
            batteryIsPluggedIn: true,
            batteryIsCharging: false
        )
        #expect(MenuBarBrandIconRenderer.shouldUseTemplateRendering(for: styleBFullBattery) == true)
    }

    @MainActor
    @Test("Anti-vanishing brand icon guarantee when hideBrandIconWhenMetricsVisible is enabled")
    func antiVanishingBrandIconGuarantee() {
        let allOff = MenuBarMetricsRenderSnapshot(
            orderedEnabledItems: [],
            hideBrandIconWhenMetricsVisible: true
        )
        #expect(MenuBarBrandIconRenderer.shouldDrawBrandIcon(for: allOff) == true)
        #expect(MenuBarBrandIconRenderer.renderMultiMetricStatusItemImage(snapshot: allOff).size == NSSize(width: 18, height: 18))

        let inactiveSleepOnly = MenuBarMetricsRenderSnapshot(
            orderedEnabledItems: [.sleepGuardBadge],
            hideBrandIconWhenMetricsVisible: true,
            sleepGuardActive: false
        )
        #expect(MenuBarBrandIconRenderer.shouldDrawBrandIcon(for: inactiveSleepOnly) == true)
        #expect(MenuBarBrandIconRenderer.renderMultiMetricStatusItemImage(snapshot: inactiveSleepOnly).size == NSSize(width: 18, height: 18))

        let activeMetric = MenuBarMetricsRenderSnapshot(
            layoutStyle: .minimalTwoLine,
            orderedEnabledItems: [.cpuUsage],
            hideBrandIconWhenMetricsVisible: true,
            cpuUsageRatio: 0.25
        )
        #expect(MenuBarBrandIconRenderer.shouldDrawBrandIcon(for: activeMetric) == false)
        #expect(MenuBarBrandIconRenderer.renderMultiMetricStatusItemImage(snapshot: activeMetric).size.width == 32)
    }

    @MainActor
    @Test("Timed sleep guard countdown never gets stuck at 0m once now >= expiresAt")
    func timedSleepGuardExpiryBoundary() async throws {
        let now = Date(timeIntervalSince1970: 1_730_000_000)
        #expect(MenuBarMetricValueFormatter.formatSleepCountdown(expiresAt: now.addingTimeInterval(30), now: now) == "<1m")
        #expect(MenuBarMetricValueFormatter.formatSleepCountdown(expiresAt: now.addingTimeInterval(42 * 60), now: now) == "42m")
        #expect(MenuBarMetricValueFormatter.formatSleepCountdown(expiresAt: now, now: now) == nil)
        #expect(MenuBarMetricValueFormatter.formatSleepCountdown(expiresAt: now.addingTimeInterval(-10), now: now) == nil)

        // Manual-only expired timed assertion -> cleanly becomes inactive (0pt)
        let expiredManualSys = SpySystemModule(
            snapshot: SystemStateSnapshot(
                metrics: .empty,
                sleepAssertion: SleepAssertionState(
                    effectiveMode: .preventDisplaySleep,
                    manualMode: .preventDisplaySleep,
                    durationPreset: .minutes15,
                    expiresAt: now,
                    activeRuleMatchedApps: [],
                    hasActiveAssertionHandle: true
                )
            )
        )
        let stateManual = FormaAppState(
            systemController: expiredManualSys,
            userDefaults: Self.makeIsolatedDefaults()
        )
        stateManual.setMenuBarMetricEnabled(true, for: .sleepGuardBadge)
        for _ in 0..<25 where stateManual.systemSnapshot.sleepAssertion.effectiveMode != .preventDisplaySleep {
            try await Task.sleep(for: .milliseconds(10))
        }

        let snapBefore = stateManual.makeMenuBarRenderSnapshot(now: now.addingTimeInterval(-120))
        #expect(snapBefore.sleepGuardActive == true)
        #expect(snapBefore.sleepGuardCountdownText == "2m")

        let snapAtExpiry = stateManual.makeMenuBarRenderSnapshot(now: now)
        #expect(snapAtExpiry.sleepGuardActive == false)
        #expect(snapAtExpiry.sleepGuardCountdownText == nil)

        // Expired manual assertion WITH still-matched app rule -> stays active icon-only (no stale 0m)
        let expiredWithRuleSys = SpySystemModule(
            snapshot: SystemStateSnapshot(
                metrics: .empty,
                sleepAssertion: SleepAssertionState(
                    effectiveMode: .preventDisplaySleep,
                    manualMode: .preventDisplaySleep,
                    durationPreset: .minutes15,
                    expiresAt: now,
                    activeRuleMatchedApps: ["Xcode"],
                    appRules: [AppSleepRule(bundleID: "com.apple.dt.Xcode", appName: "Xcode", assertionMode: .preventIdleSleep, isEnabled: true)],
                    hasActiveAssertionHandle: true
                )
            )
        )
        let stateRule = FormaAppState(
            systemController: expiredWithRuleSys,
            userDefaults: Self.makeIsolatedDefaults()
        )
        stateRule.setMenuBarMetricEnabled(true, for: .sleepGuardBadge)
        for _ in 0..<25 where stateRule.systemSnapshot.sleepAssertion.effectiveMode != .preventDisplaySleep {
            try await Task.sleep(for: .milliseconds(10))
        }

        let snapRule = stateRule.makeMenuBarRenderSnapshot(now: now.addingTimeInterval(5))
        #expect(snapRule.sleepGuardActive == true)
        #expect(snapRule.sleepGuardCountdownText == nil)
        #expect(snapRule.sleepGuardPreventsDisplay == false)
    }

    @MainActor
    @Test("Mac mini no-battery filtering, fanless filtering, overlap warning dedupe, and >220pt width warning")
    func hardwareCapabilityFilteringOverlapAndWidthWarning() async throws {
        // Mac mini: hasBattery == false, fanCount == 1
        let miniState = FormaAppState(
            probe: Self.makeCapabilitiesProbe(hasBattery: false, fanCount: 1),
            systemController: SpySystemModule(),
            userDefaults: Self.makeIsolatedDefaults()
        )
        miniState.refreshCapabilities()
        try await Task.sleep(for: .milliseconds(50))

        #expect(miniState.menuBarHasBattery == false)
        #expect(!miniState.availableMenuBarMetricItems.contains(.batteryPower))
        miniState.setMenuBarMetricEnabled(true, for: .batteryPower)
        #expect(!miniState.enabledMenuBarMetrics.contains(.batteryPower))
        #expect(!miniState.effectiveMenuBarSystemMetricMask.contains(.battery))

        // Overlap detection + one-click dedupe
        miniState.setMenuBarMetricEnabled(true, for: .cpuAndGPU)
        miniState.setMenuBarMetricEnabled(true, for: .cpuUsage)
        #expect(!miniState.menuBarMetricOverlapWarnings.isEmpty)
        miniState.deduplicateOverlappingMenuBarMetrics()
        #expect(miniState.enabledMenuBarMetrics.contains(.cpuAndGPU))
        #expect(!miniState.enabledMenuBarMetrics.contains(.cpuUsage))
        #expect(miniState.menuBarMetricOverlapWarnings.isEmpty)

        // Width soft warning (> 220pt) in Style C
        miniState.applyMenuBarMetricsPreset(.proDeveloper)
        miniState.menuBarMetricsLayoutStyle = .singleLineLarge
        #expect(miniState.estimatedMenuBarTotalWidth > FormaAppState.menuBarWidthSoftWarningThreshold)
        #expect(miniState.isMenuBarWidthWarningActive == true)

        // Fanless MacBook Air: hasBattery == true, fanCount == 0
        let fanlessState = FormaAppState(
            probe: Self.makeCapabilitiesProbe(hasBattery: true, fanCount: 0),
            thermalController: SpyThermalModule(),
            systemController: SpySystemModule(),
            userDefaults: Self.makeIsolatedDefaults()
        )
        fanlessState.refreshCapabilities()
        try await Task.sleep(for: .milliseconds(50))

        #expect(fanlessState.menuBarHasBattery == true)
        #expect(fanlessState.menuBarHasFans == false)
        #expect(fanlessState.availableMenuBarMetricItems.contains(.batteryPower))
        #expect(!fanlessState.availableMenuBarMetricItems.contains(.fanSpeed))
        #expect(
            MenuBarBrandIconRenderer.slotWidth(
                for: .thermalAndFan,
                layoutStyle: .minimalTwoLine,
                memoryUnit: .percent,
                fanUnit: .compactK,
                hasFans: false,
                sleepGuardActive: false,
                hasSleepCountdown: false
            ) == 36
        )
    }

    @MainActor
    @Test("Monochrome A2 logo stays visible on dark and light menu bars when semantic alert turns off template mode")
    func monochromeBrandIconAdaptsWhenSemanticAlertDisablesTemplateMode() {
        let warningSnapshot = MenuBarMetricsRenderSnapshot(
            iconStyle: .monochromeTemplate,
            layoutStyle: .minimalTwoLine,
            orderedEnabledItems: [.memoryUsage],
            hideBrandIconWhenMetricsVisible: false,
            useSemanticAlertColors: true,
            memoryUsedBytes: 18 * 1_073_741_824,
            memoryTotalBytes: 24 * 1_073_741_824,
            memoryPressure: .warning
        )
        #expect(MenuBarBrandIconRenderer.shouldDrawBrandIcon(for: warningSnapshot) == true)
        #expect(MenuBarBrandIconRenderer.shouldUseTemplateRendering(for: warningSnapshot) == false)

        let darkPreview = MenuBarBrandIconRenderer.renderSimulatedMultiMetricPreviewImage(
            snapshot: warningSnapshot,
            isDarkMenuBar: true
        )
        let lightPreview = MenuBarBrandIconRenderer.renderSimulatedMultiMetricPreviewImage(
            snapshot: warningSnapshot,
            isDarkMenuBar: false
        )

        guard let darkRep = darkPreview.representations.first as? NSBitmapImageRep,
              let lightRep = lightPreview.representations.first as? NSBitmapImageRep
        else {
            Issue.record("Expected bitmap representations for simulated menu bar previews")
            return
        }

        // Sample inside the left 18x18pt (36x36px @2x) A2 brand logo region
        var brightDarkLogoPixels = 0
        var darkLightLogoPixels = 0
        for px in 4..<32 {
            for py in 4..<32 {
                if let cDark = darkRep.colorAt(x: px, y: py)?.usingColorSpace(.sRGB),
                   cDark.alphaComponent > 0.80,
                   cDark.redComponent > 0.80,
                   cDark.greenComponent > 0.80,
                   cDark.blueComponent > 0.80 {
                    brightDarkLogoPixels += 1
                }
                if let cLight = lightRep.colorAt(x: px, y: py)?.usingColorSpace(.sRGB),
                   cLight.alphaComponent > 0.80,
                   cLight.redComponent < 0.20,
                   cLight.greenComponent < 0.20,
                   cLight.blueComponent < 0.20 {
                    darkLightLogoPixels += 1
                }
            }
        }

        #expect(brightDarkLogoPixels > 100)
        #expect(darkLightLogoPixels > 100)
    }
}
