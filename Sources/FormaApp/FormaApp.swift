import AppKit
import Darwin
import FormaAudio
import FormaAutomation
import FormaCore
import FormaDisplay
import FormaSystem
import FormaThermal
import FormaUI
import Foundation
import SwiftUI

final class FormaAppDelegate: NSObject, NSApplicationDelegate {
    var displayModuleForCLIProbe: FormaDisplayModule?
    var thermalModuleForCLIProbe: FormaThermalModule?
    var systemModuleForCLIProbe: FormaSystemModule?
    var capabilityProbeForCLIProbe: SystemCapabilityProbe?
    var appStateForTermination: FormaAppState?
    var modulesForTermination: [any FormaModule] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--probe-displays") {
            NSApp.setActivationPolicy(.prohibited)
            let module = displayModuleForCLIProbe ?? FormaDisplayModule()
            Task {
                await Self.runDisplayCLIProbeAndExit(using: module)
            }
            return
        }

        if CommandLine.arguments.contains("--probe-thermal") {
            NSApp.setActivationPolicy(.prohibited)
            let module = thermalModuleForCLIProbe ?? FormaThermalModule()
            let capProbe = capabilityProbeForCLIProbe ?? SystemCapabilityProbe()
            Task {
                await Self.runThermalCLIProbeAndExit(using: module, capabilityProbe: capProbe)
            }
            return
        }

        if CommandLine.arguments.contains("--probe-system") {
            NSApp.setActivationPolicy(.prohibited)
            let module = systemModuleForCLIProbe ?? FormaSystemModule()
            let capProbe = capabilityProbeForCLIProbe ?? SystemCapabilityProbe()
            Task {
                await Self.runSystemCLIProbeAndExit(using: module, capabilityProbe: capProbe)
            }
            return
        }

        NSApp.setActivationPolicy(.accessory)
        FormaLogger.app.info("FORMA launched in menu bar accessory mode")
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Guarantee 100% synchronous IOPMAssertion release before any async/RunLoop teardown
        systemModuleForCLIProbe?.releaseAllAssertionsImmediately()
        appStateForTermination?.prepareForSystemTermination()
        let modulesToStop = modulesForTermination
        guard !modulesToStop.isEmpty else { return }

        var finished = false
        Task {
            await withTaskGroup(of: Void.self) { group in
                for module in modulesToStop {
                    group.addTask {
                        await module.stop()
                    }
                }
            }
            await MainActor.run {
                finished = true
            }
        }

        // Concurrently stop all modules and pump main RunLoop (up to 500ms) so CATap/Aggregate teardown is never starved by DDC I2C
        let deadline = Date().addingTimeInterval(0.50)
        while !finished && Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.005))
        }
    }

    private static func runDisplayCLIProbeAndExit(using displayModule: FormaDisplayModule) async -> Never {
        var lines: [String] = []
        let dcpExists = SystemCapabilityProbe.ioServiceExists(className: "DCPAVServiceProxy")
        lines.append("=== FORMA DISP-003 Hardware DDC/CI Probe ===")
        lines.append("DCPAVServiceProxy online: \(dcpExists)")

        let displays = await displayModule.refreshDisplays(forceProbe: true)
        lines.append("Online displays: \(displays.count)")

        for display in displays {
            lines.append("")
            lines.append("Display #\(display.id): \(display.name)")
            lines.append("  BuiltIn: \(display.isBuiltIn) | Main: \(display.isMain)")
            lines.append("  Mode: \(display.pixelResolutionText) (Logical \(display.logicalResolutionText)) @ \(display.refreshRateText ?? "unknown")")
            lines.append("  ControlMode: \(display.controlMode.rawValue) (\(display.controlMode.displayName))")

            if let snapshot = try? await displayModule.readState(for: display.id) {
                lines.append("  Matched IOAVService: \(snapshot.ddcServiceMatched)")
                for entry in snapshot.vcpCapabilities {
                    let status = entry.isSupported ? "SUPPORTED" : "UNSUPPORTED"
                    lines.append("    VCP \(entry.code.hexText) (\(entry.code.displayName)): \(status) | value=\(entry.formattedValueText) | note=\(entry.note)")
                }
            }
        }
        lines.append("")

        writeStandardOutput(lines.joined(separator: "\n"))
        await displayModule.stop()
        Darwin.exit(0)
    }

    private static func runThermalCLIProbeAndExit(
        using thermalModule: FormaThermalModule,
        capabilityProbe: SystemCapabilityProbe
    ) async -> Never {
        try? await thermalModule.start()
        let snapshot = (try? await thermalModule.readSnapshot()) ?? .empty
        let capabilities = await capabilityProbe.probe()

        var lines: [String] = []
        lines.append("=== FORMA THRM-005 Read-Only Thermal & Fan Probe ===")
        lines.append("Machine: \(capabilities.machineModel) · \(capabilities.chipName) (\(capabilities.coreSummaryText))")
        lines.append("AppleSMCKeysEndpoint online: \(capabilities.smcEndpointDetected)")
        lines.append("AppleSMC read connection active: \(snapshot.smcConnected)")
        lines.append("IOHID raw temperature sensors: \(snapshot.iohidSensorCount)")
        lines.append("HardwareCapabilities.fanCount: \(capabilities.fanCount.map(String.init) ?? "nil") (\(capabilities.fanStatusText))")
        lines.append("System Thermal Pressure: \(snapshot.thermalPressure.rawValue) (\(snapshot.thermalPressure.detailText))")
        lines.append("Control Mode: \(snapshot.mode.displayName) | Helper: \(snapshot.helperStatus.displayName)")

        lines.append("")
        lines.append("--- Fans (\(snapshot.fans.count)) ---")
        if snapshot.fans.isEmpty {
            lines.append("  (No active fans reported or SMC restricted)")
        } else {
            for fan in snapshot.fans {
                let targetText = fan.targetRPM.map { "\($0) RPM" } ?? "n/a"
                let rawModeText = fan.rawModeCode.map { String($0) } ?? "n/a"
                let ratioText = String(format: "%.1f%%", fan.utilizationRatio * 100.0)
                lines.append(
                    "  Fan #\(fan.index): current=\(fan.currentRPM) RPM (\(ratioText)) | minSafe(F\(fan.index)Mn)=\(fan.minimumSafeRPM) RPM | maxSafe(F\(fan.index)Mx)=\(fan.maximumSafeRPM) RPM | target(F\(fan.index)Tg)=\(targetText) | rawMode(F\(fan.index)Md)=\(rawModeText)"
                )
            }
        }

        lines.append("")
        lines.append("--- Valid Temperature Sensors (\(snapshot.sensors.count) total) ---")
        for category in ThermalSensorCategory.allCases {
            let group = snapshot.sensors(in: category)
            guard !group.isEmpty else { continue }
            let minVal = snapshot.minimumCelsius(in: category) ?? 0
            let avgVal = snapshot.averageCelsius(in: category) ?? 0
            let maxVal = snapshot.peakCelsius(in: category) ?? 0
            lines.append("")
            lines.append(
                String(
                    format: "[%@] count=%d | min=%.2f°C | avg=%.2f°C | peak=%.2f°C",
                    category.displayName,
                    group.count,
                    minVal,
                    avgVal,
                    maxVal
                )
            )
            for sensor in group {
                let primaryMark = sensor.isPrimaryRepresentative ? "*" : " "
                let sourceBadge = sensor.source.badgeText.padding(toLength: 5, withPad: " ", startingAt: 0)
                let tempText = String(format: "%6.2f°C", sensor.celsius)
                lines.append("  \(primaryMark) [\(sourceBadge)] \(sensor.label) = \(tempText)")
            }
        }
        lines.append("")

        writeStandardOutput(lines.joined(separator: "\n"))
        await thermalModule.stop()
        Darwin.exit(0)
    }

    private static func runSystemCLIProbeAndExit(
        using systemModule: FormaSystemModule,
        capabilityProbe: SystemCapabilityProbe
    ) async -> Never {
        try? await systemModule.start()
        try? await Task.sleep(for: .milliseconds(300))
        let metrics = (try? await systemModule.readMetricsSnapshot()) ?? .empty
        let capabilities = await capabilityProbe.probe()
        let bluetooth = await systemModule.listBluetoothPeripherals()
        let volumes = (try? await systemModule.listExternalVolumes()) ?? []
        let ports = await systemModule.scanListeningPorts()
        let sleepState = await systemModule.sleepAssertionState()

        var lines: [String] = []
        lines.append("=== FORMA EXT-006 Read-Only System, Power & Peripherals Probe ===")
        lines.append("Machine: \(capabilities.machineModel) · \(capabilities.chipName) (\(capabilities.coreSummaryText))")
        lines.append("Built-in Battery (hasBattery): \(capabilities.hasBattery) | Battery UI Hidden: \(!capabilities.shouldShowBatteryUI)")
        lines.append("Sleep Assertion: mode=\(sleepState.effectiveMode.rawValue) | handleActive=\(sleepState.hasActiveAssertionHandle)")

        lines.append("")
        lines.append("--- CPU / GPU / Memory / Swap / I/O ---")
        lines.append(
            "  CPU Delta Usage: total=\(SystemDataFormatter.formatPercentage(metrics.totalCPUUsage)) | P-Cores=\(SystemDataFormatter.formatPercentage(metrics.performanceCoreUsage)) | E-Cores=\(SystemDataFormatter.formatPercentage(metrics.efficiencyCoreUsage))"
        )
        lines.append(
            "  GPU Usage (IOAccelerator): \(metrics.gpuUsage.map { SystemDataFormatter.formatPercentage($0) } ?? "nil (not exposed in current context)")"
        )
        lines.append(
            "  Memory: used=\(SystemDataFormatter.formatBytes(metrics.memoryUsedBytes)) / total=\(SystemDataFormatter.formatBytes(metrics.memoryTotalBytes)) | compressed=\(SystemDataFormatter.formatBytes(metrics.memoryCompressedBytes)) | pressure=\(metrics.memoryPressure.rawValue) (\(metrics.memoryPressure.displayName))"
        )
        lines.append(
            "  Swap: used=\(SystemDataFormatter.formatBytes(metrics.swapUsedBytes)) / total=\(SystemDataFormatter.formatBytes(metrics.swapTotalBytes))"
        )
        lines.append(
            "  Network (physical delta): down=\(SystemDataFormatter.formatTransferRate(metrics.networkDownloadBytesPerSec)) | up=\(SystemDataFormatter.formatTransferRate(metrics.networkUploadBytesPerSec))"
        )
        lines.append(
            "  Disk I/O (delta): read=\(SystemDataFormatter.formatTransferRate(metrics.diskReadBytesPerSec)) | write=\(SystemDataFormatter.formatTransferRate(metrics.diskWriteBytesPerSec))"
        )
        if let rootAvail = metrics.rootVolumeAvailableBytes, let rootTotal = metrics.rootVolumeTotalBytes {
            lines.append(
                "  Root Volume (/): available=\(SystemDataFormatter.formatBytes(rootAvail)) / total=\(SystemDataFormatter.formatBytes(rootTotal))"
            )
        }
        lines.append("  Battery Snapshot: \(metrics.battery.map { "charge=\(Int($0.chargePercent))% health=\($0.healthPercent.map { String(Int($0)) + "%" } ?? "n/a")" } ?? "nil")")

        lines.append("")
        lines.append("--- Bluetooth Peripherals (\(bluetooth.count)) ---")
        if bluetooth.isEmpty {
            lines.append("  (No connected Bluetooth HID or audio peripherals detected)")
        } else {
            for dev in bluetooth {
                let pctText = dev.batteryPercent.map { "\($0)%" } ?? "unreported (nil)"
                lines.append("  - \(dev.name): battery=\(pctText) | note=\(dev.statusNote)")
            }
        }

        lines.append("")
        lines.append("--- Ejectable External Volumes (\(volumes.count)) ---")
        if volumes.isEmpty {
            lines.append("  (No external ejectable volumes mounted)")
        } else {
            for vol in volumes {
                lines.append("  - \(vol.name) (\(vol.mountPath)): \(vol.capacitySummaryText ?? "n/a")")
            }
        }

        lines.append("")
        lines.append("--- Listening Local TCP Ports (\(ports.count)) ---")
        for entry in ports.prefix(15) {
            let guardTag = entry.isProtectedSystemProcess ? "PROTECTED(\(entry.protectionReason ?? ""))" : "USER_TERMINABLE"
            lines.append("  - :\(entry.port) [\(entry.protocolName) \(entry.bindAddress)] \(entry.processName) (pid=\(entry.pid), uid=\(entry.userID)) [\(guardTag)]")
        }
        if ports.count > 15 {
            lines.append("  ... and \(ports.count - 15) more listening endpoints")
        }
        lines.append("")

        writeStandardOutput(lines.joined(separator: "\n"))
        await systemModule.stop()
        Darwin.exit(0)
    }

    private static func writeStandardOutput(_ text: String) {
        if let data = text.data(using: .utf8) {
            try? FileHandle.standardOutput.write(contentsOf: data)
        }
    }
}

actor LiveThermalCurveBridge: ThermalCurveBridging {
    private static let storageKey = "forma.thermal.customCurves.v1"

    private let thermalModule: FormaThermalModule
    nonisolated(unsafe) private let defaults: UserDefaults

    init(thermalModule: FormaThermalModule, defaults: UserDefaults = .standard) {
        self.thermalModule = thermalModule
        self.defaults = defaults
    }

    static func loadPersistedProfiles(from defaults: UserDefaults = .standard) -> [FanCurveProfile] {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([FanCurveProfile].self, from: data)
        else {
            return []
        }
        return decoded
    }

    func builtInPresets() async -> [ThermalCurveDescriptor] {
        FormaThermalModule.builtInPresets.map { Self.makeDescriptor(from: $0, isBuiltIn: true) }
    }

    func customCurves() async -> [ThermalCurveDescriptor] {
        let profiles = await thermalModule.availableCustomCurves()
        return profiles.map { Self.makeDescriptor(from: $0, isBuiltIn: false) }
    }

    func upsertCustomCurve(_ descriptor: ThermalCurveDescriptor) async throws {
        let profile = try FanCurveProfile(
            id: descriptor.id,
            name: descriptor.name,
            sensorCategory: descriptor.sensorCategory,
            points: descriptor.points.map {
                FanCurvePoint(celsius: $0.celsius, speedRatio: $0.speedRatio)
            },
            hysteresisCelsius: descriptor.hysteresisCelsius,
            emergencyThresholdCelsius: descriptor.emergencyThresholdCelsius
        )
        try await thermalModule.upsertCustomCurve(profile)
        let latest = await thermalModule.availableCustomCurves()
        persist(latest)
    }

    func removeCustomCurve(id: String) async throws {
        try await thermalModule.removeCustomCurve(id: id)
        let latest = await thermalModule.availableCustomCurves()
        persist(latest)
    }

    private func persist(_ profiles: [FanCurveProfile]) {
        if let encoded = try? JSONEncoder().encode(profiles) {
            defaults.set(encoded, forKey: Self.storageKey)
        }
    }

    private static func makeDescriptor(from profile: FanCurveProfile, isBuiltIn: Bool) -> ThermalCurveDescriptor {
        ThermalCurveDescriptor(
            id: profile.id,
            name: profile.name,
            isBuiltInPreset: isBuiltIn,
            sensorCategory: profile.sensorCategory,
            points: profile.points.map {
                ThermalCurvePointItem(celsius: $0.celsius, speedRatio: $0.speedRatio)
            },
            hysteresisCelsius: profile.hysteresisCelsius,
            emergencyThresholdCelsius: profile.emergencyThresholdCelsius
        )
    }
}

private struct FormaMenuBarLabelView: View {
    @Bindable var appState: FormaAppState

    var body: some View {
        if appState.needsSleepCountdownMinuteTick {
            TimelineView(.everyMinute) { context in
                renderedLabel(at: context.date)
            }
        } else {
            renderedLabel(at: Date())
        }
    }

    private func renderedLabel(at date: Date) -> some View {
        let snapshot = appState.makeMenuBarRenderSnapshot(now: date)
        let image = MenuBarBrandIconRenderer.renderMultiMetricStatusItemImage(snapshot: snapshot)
        return Image(nsImage: image)
            .renderingMode(image.isTemplate ? .template : .original)
            .accessibilityLabel(MenuBarBrandIconRenderer.accessibilitySummary(for: snapshot))
    }
}

@main
struct FormaApp: App {
    @NSApplicationDelegateAdaptor(FormaAppDelegate.self) private var appDelegate
    private let appState: FormaAppState

    init() {
        let isCLIProbe = CommandLine.arguments.contains("--probe-displays")
            || CommandLine.arguments.contains("--probe-thermal")
            || CommandLine.arguments.contains("--probe-system")
        let eventBus = FormaEventBus()
        let savedCurves = LiveThermalCurveBridge.loadPersistedProfiles()
        let savedSmoothing = UserDefaults.standard.string(forKey: "forma.thermal.smoothingProfile.v1")
            .flatMap(ThermalSmoothingProfile.init(rawValue:)) ?? .balanced
        let savedAggregation = UserDefaults.standard.string(forKey: "forma.thermal.temperatureAggregation.v1")
            .flatMap(ThermalTemperatureAggregation.init(rawValue:)) ?? .average
        let displayModule = FormaDisplayModule(eventBus: eventBus)
        let thermalModule = FormaThermalModule(
            eventBus: eventBus,
            initialCustomCurves: savedCurves,
            initialSmoothingProfile: savedSmoothing,
            initialTemperatureAggregation: savedAggregation
        )
        let audioModule = FormaAudioModule(eventBus: eventBus, displayController: displayModule)
        let systemModule = FormaSystemModule(eventBus: eventBus)
        let automationModule = FormaAutomationModule(
            eventBus: eventBus,
            displayController: displayModule,
            audioController: audioModule,
            thermalController: thermalModule,
            powerController: systemModule
        )
        let curveBridge = LiveThermalCurveBridge(thermalModule: thermalModule)

        var probeDataSource = CapabilityProbeDataSource.live
        probeDataSource.readDisplays = {
            await displayModule.listDisplays()
        }
        probeDataSource.readFanCount = {
            thermalModule.cachedOrProbedFanCount()
        }
        probeDataSource.readHelperStatus = {
            thermalModule.cachedHelperStatus()
        }
        let capabilityProbe = SystemCapabilityProbe(dataSource: probeDataSource)

        let modules: [any FormaModule] = [
            displayModule,
            thermalModule,
            audioModule,
            systemModule,
            automationModule
        ]

        let state = FormaAppState(
            probe: capabilityProbe,
            eventBus: eventBus,
            registeredModules: modules,
            displayController: displayModule,
            audioController: audioModule,
            thermalController: thermalModule,
            systemController: systemModule,
            sceneController: automationModule,
            thermalCurveBridge: curveBridge
        )

        self.appState = state
        self.appDelegate.displayModuleForCLIProbe = displayModule
        self.appDelegate.thermalModuleForCLIProbe = thermalModule
        self.appDelegate.systemModuleForCLIProbe = systemModule
        self.appDelegate.capabilityProbeForCLIProbe = capabilityProbe
        self.appDelegate.appStateForTermination = state
        self.appDelegate.modulesForTermination = modules

        if !isCLIProbe {
            Task {
                try? await displayModule.start()
                try? await thermalModule.start()
                try? await audioModule.start()
                try? await systemModule.start()
                try? await automationModule.start()
                await MainActor.run {
                    state.refreshCapabilities()
                }
            }
        }
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarPopoverView(appState: appState)
        } label: {
            FormaMenuBarLabelView(appState: appState)
        }
        .menuBarExtraStyle(.window)

        Window("FORMA 控制台", id: FormaWindowID.console) {
            MainConsoleView(appState: appState)
        }
        .defaultSize(width: 860, height: 640)
        .commands {
            FormaAppCommands()
        }
    }
}

private struct FormaAppCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("控制台与设置…") {
                openWindow(id: FormaWindowID.console)
                NSApp.activate(ignoringOtherApps: true)
            }
            .keyboardShortcut(",", modifiers: .command)
        }
    }
}
