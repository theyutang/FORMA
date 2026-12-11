import AppKit
import ApplicationServices
import CoreAudio
import CoreGraphics
import Darwin
import Foundation
import IOKit
import IOKit.ps

public struct CapabilityProbeDataSource: Sendable {
    public struct CoreTopology: Sendable, Equatable {
        public let performanceCoreCount: Int
        public let efficiencyCoreCount: Int

        public init(performanceCoreCount: Int, efficiencyCoreCount: Int) {
            self.performanceCoreCount = performanceCoreCount
            self.efficiencyCoreCount = efficiencyCoreCount
        }
    }

    public struct AudioSummary: Sendable, Equatable {
        public let inputCount: Int
        public let outputCount: Int

        public init(inputCount: Int, outputCount: Int) {
            self.inputCount = inputCount
            self.outputCount = outputCount
        }
    }

    public var readMachineModel: @Sendable () -> String
    public var readChipName: @Sendable () -> String
    public var readMacOSVersion: @Sendable () -> String
    public var readCoreTopology: @Sendable () -> CoreTopology
    public var readMemoryBytes: @Sendable () -> UInt64
    public var readHasBattery: @Sendable () -> Bool
    public var readFanCount: @Sendable () -> Int?
    public var readSMCEndpointDetected: @Sendable () -> Bool
    public var readDDCServiceProxyDetected: @Sendable () -> Bool
    public var readAudioSummary: @Sendable () -> AudioSummary
    public var readDisplays: @Sendable () async -> [DisplayCapability]
    public var readHelperStatus: @Sendable () -> HelperStatus
    public var readAccessibilityGranted: @Sendable () -> Bool
    public var now: @Sendable () -> Date

    public init(
        readMachineModel: @escaping @Sendable () -> String,
        readChipName: @escaping @Sendable () -> String,
        readMacOSVersion: @escaping @Sendable () -> String,
        readCoreTopology: @escaping @Sendable () -> CoreTopology,
        readMemoryBytes: @escaping @Sendable () -> UInt64,
        readHasBattery: @escaping @Sendable () -> Bool,
        readFanCount: @escaping @Sendable () -> Int?,
        readSMCEndpointDetected: @escaping @Sendable () -> Bool,
        readDDCServiceProxyDetected: @escaping @Sendable () -> Bool,
        readAudioSummary: @escaping @Sendable () -> AudioSummary,
        readDisplays: @escaping @Sendable () async -> [DisplayCapability],
        readHelperStatus: @escaping @Sendable () -> HelperStatus,
        readAccessibilityGranted: @escaping @Sendable () -> Bool,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.readMachineModel = readMachineModel
        self.readChipName = readChipName
        self.readMacOSVersion = readMacOSVersion
        self.readCoreTopology = readCoreTopology
        self.readMemoryBytes = readMemoryBytes
        self.readHasBattery = readHasBattery
        self.readFanCount = readFanCount
        self.readSMCEndpointDetected = readSMCEndpointDetected
        self.readDDCServiceProxyDetected = readDDCServiceProxyDetected
        self.readAudioSummary = readAudioSummary
        self.readDisplays = readDisplays
        self.readHelperStatus = readHelperStatus
        self.readAccessibilityGranted = readAccessibilityGranted
        self.now = now
    }

    public static let live = CapabilityProbeDataSource(
        readMachineModel: { SystemCapabilityProbe.readSysctlString("hw.model") ?? "Unknown Mac" },
        readChipName: { SystemCapabilityProbe.readSysctlString("machdep.cpu.brand_string") ?? "Apple Silicon" },
        readMacOSVersion: { SystemCapabilityProbe.readOperatingSystemVersion() },
        readCoreTopology: { SystemCapabilityProbe.readCoreTopology() },
        readMemoryBytes: { SystemCapabilityProbe.readSysctlUInt64("hw.memsize") ?? ProcessInfo.processInfo.physicalMemory },
        readHasBattery: { SystemCapabilityProbe.liveDetectInternalBattery() },
        readFanCount: { nil },
        readSMCEndpointDetected: { SystemCapabilityProbe.ioServiceExists(className: "AppleSMCKeysEndpoint") },
        readDDCServiceProxyDetected: { SystemCapabilityProbe.ioServiceExists(className: "DCPAVServiceProxy") },
        readAudioSummary: { SystemCapabilityProbe.readAudioDeviceSummary() },
        readDisplays: { await SystemCapabilityProbe.readOnlineDisplays() },
        readHelperStatus: { .notInstalled },
        readAccessibilityGranted: { AXIsProcessTrusted() }
    )
}

public actor SystemCapabilityProbe {
    private let dataSource: CapabilityProbeDataSource

    public init(dataSource: CapabilityProbeDataSource = .live) {
        self.dataSource = dataSource
    }

    public func probe() async -> HardwareCapabilities {
        let machineModel = dataSource.readMachineModel()
        let chipName = dataSource.readChipName()
        let macOSVersion = dataSource.readMacOSVersion()
        let coreTopology = dataSource.readCoreTopology()
        let memoryBytes = dataSource.readMemoryBytes()
        let hasBattery = dataSource.readHasBattery()
        let fanCount = dataSource.readFanCount()
        let smcDetected = dataSource.readSMCEndpointDetected()
        let ddcProxyDetected = dataSource.readDDCServiceProxyDetected()
        let audioSummary = dataSource.readAudioSummary()
        let displays = await dataSource.readDisplays()
        let helperStatus = dataSource.readHelperStatus()
        let accessibilityGranted = dataSource.readAccessibilityGranted()
        let timestamp = dataSource.now()

        let capabilities = HardwareCapabilities(
            machineModel: machineModel,
            chipName: chipName,
            macOSVersion: macOSVersion,
            performanceCoreCount: coreTopology.performanceCoreCount,
            efficiencyCoreCount: coreTopology.efficiencyCoreCount,
            memoryBytes: memoryBytes,
            hasBattery: hasBattery,
            fanCount: fanCount,
            smcEndpointDetected: smcDetected,
            ddcServiceProxyDetected: ddcProxyDetected,
            audioInputAvailable: audioSummary.inputCount > 0,
            audioInputCount: audioSummary.inputCount,
            audioOutputCount: audioSummary.outputCount,
            displays: displays,
            helperStatus: helperStatus,
            accessibilityGranted: accessibilityGranted,
            probedAt: timestamp
        )

        FormaLogger.core.info(
            "Probed hardware: model=\(machineModel, privacy: .public), chip=\(chipName, privacy: .public), battery=\(hasBattery), displays=\(displays.count), audioIn=\(audioSummary.inputCount), audioOut=\(audioSummary.outputCount), ax=\(accessibilityGranted)"
        )

        return capabilities
    }

    // MARK: - Live System Probing Helpers

    public static func detectInternalBattery(
        fromPowerSourceDescriptions descriptions: [[String: String]]
    ) -> Bool {
        descriptions.contains { description in
            description[kIOPSTypeKey] == kIOPSInternalBatteryType
        }
    }

    public static func liveDetectInternalBattery() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else {
            return false
        }

        var descriptions: [[String: String]] = []
        descriptions.reserveCapacity(sources.count)

        for source in sources {
            guard let rawDescription = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any]
            else {
                continue
            }

            var stringMap: [String: String] = [:]
            for (key, value) in rawDescription {
                if let stringValue = value as? String {
                    stringMap[key] = stringValue
                }
            }
            descriptions.append(stringMap)
        }

        return detectInternalBattery(fromPowerSourceDescriptions: descriptions)
    }

    public static func readSysctlString(_ name: String) -> String? {
        var size: size_t = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else {
            return nil
        }

        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else {
            return nil
        }

        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    public static func readSysctlInt(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else {
            return nil
        }
        return Int(value)
    }

    public static func readSysctlUInt64(_ name: String) -> UInt64? {
        var value: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else {
            return nil
        }
        return value
    }

    public static func readOperatingSystemVersion() -> String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }

    public static func readCoreTopology() -> CapabilityProbeDataSource.CoreTopology {
        let perfLevels = readSysctlInt("hw.nperflevels") ?? 0
        var performanceCores = 0
        var efficiencyCores = 0

        if perfLevels > 0 {
            for level in 0..<perfLevels {
                let name = readSysctlString("hw.perflevel\(level).name")?.lowercased() ?? ""
                let count = readSysctlInt("hw.perflevel\(level).physicalcpu") ?? 0
                if name.contains("performance") {
                    performanceCores += count
                } else if name.contains("efficiency") {
                    efficiencyCores += count
                }
            }
        }

        if performanceCores == 0 && efficiencyCores == 0 {
            performanceCores = readSysctlInt("hw.physicalcpu") ?? ProcessInfo.processInfo.processorCount
        }

        return CapabilityProbeDataSource.CoreTopology(
            performanceCoreCount: performanceCores,
            efficiencyCoreCount: efficiencyCores
        )
    }

    public static func ioServiceExists(className: String) -> Bool {
        guard let matching = IOServiceMatching(className) else {
            return false
        }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != IO_OBJECT_NULL else {
            return false
        }
        IOObjectRelease(service)
        return true
    }

    public static func readAudioDeviceSummary() -> CapabilityProbeDataSource.AudioSummary {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        let sizeStatus = AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize
        )
        guard sizeStatus == noErr, dataSize > 0 else {
            return CapabilityProbeDataSource.AudioSummary(inputCount: 0, outputCount: 0)
        }

        let deviceCount = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: deviceCount)
        let readStatus = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &deviceIDs
        )
        guard readStatus == noErr else {
            return CapabilityProbeDataSource.AudioSummary(inputCount: 0, outputCount: 0)
        }

        var inputCount = 0
        var outputCount = 0

        for deviceID in deviceIDs {
            if audioChannelCount(for: deviceID, scope: kAudioObjectPropertyScopeInput) > 0 {
                inputCount += 1
            }
            if audioChannelCount(for: deviceID, scope: kAudioObjectPropertyScopeOutput) > 0 {
                outputCount += 1
            }
        }

        return CapabilityProbeDataSource.AudioSummary(inputCount: inputCount, outputCount: outputCount)
    }

    private static func audioChannelCount(
        for deviceID: AudioDeviceID,
        scope: AudioObjectPropertyScope
    ) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        let sizeStatus = AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize)
        guard sizeStatus == noErr, dataSize > 0 else {
            return 0
        }

        let rawPointer = UnsafeMutableRawPointer.allocate(
            byteCount: Int(dataSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawPointer.deallocate() }

        let readStatus = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, rawPointer)
        guard readStatus == noErr else {
            return 0
        }

        let bufferList = rawPointer.assumingMemoryBound(to: AudioBufferList.self)
        let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
        return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    public static func readOnlineDisplays() async -> [DisplayCapability] {
        let maxDisplays: UInt32 = 16
        var displayIDs = [CGDirectDisplayID](repeating: 0, count: Int(maxDisplays))
        var displayCount: UInt32 = 0

        let status = CGGetOnlineDisplayList(maxDisplays, &displayIDs, &displayCount)
        guard status == .success, displayCount > 0 else {
            return []
        }

        let screenNames = await readAppKitScreenNamesIfAvailable()
        var results: [DisplayCapability] = []
        results.reserveCapacity(Int(displayCount))

        for index in 0..<Int(displayCount) {
            let displayID = displayIDs[index]
            let isBuiltIn = CGDisplayIsBuiltin(displayID) != 0
            let isMain = CGDisplayIsMain(displayID) != 0
            let mode = CGDisplayCopyDisplayMode(displayID)

            let logicalWidth = mode?.width ?? Int(CGDisplayPixelsWide(displayID))
            let logicalHeight = mode?.height ?? Int(CGDisplayPixelsHigh(displayID))
            let pixelWidth = mode?.pixelWidth ?? logicalWidth
            let pixelHeight = mode?.pixelHeight ?? logicalHeight
            let refreshRate = mode?.refreshRate ?? 0

            let fallbackName = isBuiltIn ? "内置显示器" : "外接显示器 #\(displayID)"
            let name = screenNames[displayID] ?? fallbackName
            let controlMode: DisplayControlMode = isBuiltIn ? .nativeApple : .unprobed

            results.append(
                DisplayCapability(
                    id: displayID,
                    name: name,
                    isBuiltIn: isBuiltIn,
                    isMain: isMain,
                    pixelWidth: pixelWidth,
                    pixelHeight: pixelHeight,
                    logicalWidth: logicalWidth,
                    logicalHeight: logicalHeight,
                    refreshRateHz: refreshRate,
                    controlMode: controlMode
                )
            )
        }

        return results.sorted { lhs, rhs in
            if lhs.isMain != rhs.isMain {
                return lhs.isMain
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    @MainActor
    private static func readAppKitScreenNamesIfAvailable() -> [UInt32: String] {
        guard NSApp != nil else {
            return [:]
        }

        var names: [UInt32: String] = [:]
        let screenNumberKey = NSDeviceDescriptionKey("NSScreenNumber")
        for screen in NSScreen.screens {
            if let number = screen.deviceDescription[screenNumberKey] as? NSNumber {
                names[number.uint32Value] = screen.localizedName
            }
        }
        return names
    }
}
