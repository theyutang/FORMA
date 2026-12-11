import FormaCore
import Foundation
import IOKit.ps
import Testing

@Suite("HardwareCapabilities & SystemCapabilityProbe")
struct HardwareCapabilitiesTests {
    @Test("Mac mini profile hides battery UI and separates external display")
    func macMiniProfile() async {
        let qsnDisplay = DisplayCapability(
            id: 42,
            name: "External 4K Display",
            isBuiltIn: false,
            isMain: true,
            pixelWidth: 3840,
            pixelHeight: 2160,
            logicalWidth: 1920,
            logicalHeight: 1080,
            refreshRateHz: 120.0,
            controlMode: .unprobed
        )

        let probe = SystemCapabilityProbe(
            dataSource: CapabilityProbeDataSource(
                readMachineModel: { "DesktopMac1,1" },
                readChipName: { "Apple M4" },
                readMacOSVersion: { "macOS 27.2.1" },
                readCoreTopology: { .init(performanceCoreCount: 4, efficiencyCoreCount: 6) },
                readMemoryBytes: { 24 * 1_073_741_824 },
                readHasBattery: { false },
                readFanCount: { nil },
                readSMCEndpointDetected: { true },
                readDDCServiceProxyDetected: { true },
                readAudioSummary: { .init(inputCount: 0, outputCount: 3) },
                readDisplays: { [qsnDisplay] },
                readHelperStatus: { .notInstalled },
                readAccessibilityGranted: { false },
                now: { Date(timeIntervalSince1970: 1_700_000_000) }
            )
        )

        let capabilities = await probe.probe()

        #expect(capabilities.machineModel == "DesktopMac1,1")
        #expect(capabilities.chipName == "Apple M4")
        #expect(capabilities.totalCoreCount == 10)
        #expect(capabilities.coreSummaryText == "10 核（4P + 6E）")
        #expect(capabilities.formattedMemory == "24 GB")
        #expect(capabilities.hasBattery == false)
        #expect(capabilities.shouldShowBatteryUI == false)
        #expect(capabilities.shouldShowThermalUI == true)
        #expect(capabilities.fanCount == nil)
        #expect(capabilities.audioInputAvailable == false)
        #expect(capabilities.audioOutputCount == 3)
        #expect(capabilities.externalDisplays == [qsnDisplay])
        #expect(capabilities.builtInDisplays.isEmpty)
        #expect(capabilities.accessibilityGranted == false)
    }

    @Test("MacBook profile enables battery UI and separates built-in vs external display")
    func macBookProfile() async {
        let builtIn = DisplayCapability(
            id: 1,
            name: "Built-in Retina Display",
            isBuiltIn: true,
            isMain: true,
            pixelWidth: 3024,
            pixelHeight: 1964,
            logicalWidth: 1512,
            logicalHeight: 982,
            refreshRateHz: 120.0,
            controlMode: .nativeApple
        )
        let external = DisplayCapability(
            id: 2,
            name: "Studio Display",
            isBuiltIn: false,
            isMain: false,
            pixelWidth: 5120,
            pixelHeight: 2880,
            logicalWidth: 2560,
            logicalHeight: 1440,
            refreshRateHz: 60.0,
            controlMode: .unprobed
        )

        let probe = SystemCapabilityProbe(
            dataSource: CapabilityProbeDataSource(
                readMachineModel: { "Mac16,1" },
                readChipName: { "Apple M4 Pro" },
                readMacOSVersion: { "macOS 27.2.1" },
                readCoreTopology: { .init(performanceCoreCount: 8, efficiencyCoreCount: 4) },
                readMemoryBytes: { 48 * 1_073_741_824 },
                readHasBattery: { true },
                readFanCount: { 1 },
                readSMCEndpointDetected: { true },
                readDDCServiceProxyDetected: { true },
                readAudioSummary: { .init(inputCount: 1, outputCount: 2) },
                readDisplays: { [builtIn, external] },
                readHelperStatus: { .connected },
                readAccessibilityGranted: { true }
            )
        )

        let capabilities = await probe.probe()

        #expect(capabilities.shouldShowBatteryUI == true)
        #expect(capabilities.audioInputAvailable == true)
        #expect(capabilities.builtInDisplays == [builtIn])
        #expect(capabilities.externalDisplays == [external])
        #expect(capabilities.fanStatusText == "1 枚主动风扇")
    }

    @Test("UPS power source is not misclassified as internal Mac battery")
    func upsNotMisclassifiedAsInternalBattery() {
        let upsOnly: [[String: String]] = [
            [kIOPSTypeKey: kIOPSUPSType]
        ]
        let internalBattery: [[String: String]] = [
            [kIOPSTypeKey: kIOPSUPSType],
            [kIOPSTypeKey: kIOPSInternalBatteryType]
        ]

        #expect(SystemCapabilityProbe.detectInternalBattery(fromPowerSourceDescriptions: []) == false)
        #expect(SystemCapabilityProbe.detectInternalBattery(fromPowerSourceDescriptions: upsOnly) == false)
        #expect(SystemCapabilityProbe.detectInternalBattery(fromPowerSourceDescriptions: internalBattery) == true)
    }

    @Test("Live capability probe succeeds on current host machine")
    func liveProbeSucceedsOnHost() async {
        let probe = SystemCapabilityProbe()
        let capabilities = await probe.probe()

        #expect(!capabilities.machineModel.isEmpty)
        #expect(!capabilities.chipName.isEmpty)
        #expect(capabilities.macOSVersion.hasPrefix("macOS "))
        #expect(capabilities.totalCoreCount > 0)
        #expect(capabilities.memoryBytes > 0)
    }
}
