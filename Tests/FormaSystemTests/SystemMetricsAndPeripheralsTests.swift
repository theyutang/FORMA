import Darwin
import FormaCore
import FormaSystem
import FormaUI
import Foundation
import IOKit.ps
import Testing

@Suite("EXT-006 Metrics Delta, Counter Wraparound, Battery & Safety Policies")
struct SystemMetricsAndPeripheralsTests {
    @Test("CPU delta calculator rejects boot-cumulative first sample, maps M4 6E+4P cores, and handles UInt32 wraparound")
    func cpuDeltaAndM4CoreMapping() {
        let m4Kinds = CPULoadDeltaCalculator.resolveCoreKinds(
            coreCount: 10,
            explicitKindsByIndex: [:],
            performanceCoreCount: 4,
            efficiencyCoreCount: 6
        )
        #expect(m4Kinds.count == 10)
        #expect(Array(m4Kinds.prefix(6)).allSatisfy { $0 == .efficiency })
        #expect(Array(m4Kinds.suffix(4)).allSatisfy { $0 == .performance })

        let sample0 = (0..<10).map { _ in
            CoreTickSample(user: 50_000, system: 20_000, nice: 0, idle: 130_000)
        }
        // Strictly nil when no previous sample exists (never boot-cumulative average!)
        let coldResult = CPULoadDeltaCalculator.calculate(
            previous: nil,
            current: sample0,
            coreKinds: m4Kinds
        )
        #expect(coldResult.performanceCoreUsage == nil)
        #expect(coldResult.efficiencyCoreUsage == nil)
        #expect(coldResult.totalUsage == nil)

        // Next sample: E-cores (0..<6) at 25% load (+25 active, +75 idle); P-cores (6..<10) at 80% load (+80 active, +20 idle)
        var sample1: [CoreTickSample] = []
        for idx in 0..<10 {
            if idx < 6 {
                sample1.append(CoreTickSample(user: 50_020, system: 20_005, nice: 0, idle: 130_075))
            } else {
                sample1.append(CoreTickSample(user: 50_060, system: 20_020, nice: 0, idle: 130_020))
            }
        }

        let deltaResult = CPULoadDeltaCalculator.calculate(
            previous: sample0,
            current: sample1,
            coreKinds: m4Kinds
        )
        #expect(abs((deltaResult.efficiencyCoreUsage ?? -1) - 0.25) < 0.0001)
        #expect(abs((deltaResult.performanceCoreUsage ?? -1) - 0.80) < 0.0001)
        // Total across 10 cores = (6 * 25 + 4 * 80) / 1000 = 470 / 1000 = 0.47
        #expect(abs((deltaResult.totalUsage ?? -1) - 0.47) < 0.0001)

        // UInt32 tick wraparound across UInt32.max
        let nearMax = [CoreTickSample(user: UInt32.max - 9, system: 100, nice: 0, idle: UInt32.max - 29)]
        let wrapped = [CoreTickSample(user: 10, system: 120, nice: 0, idle: 30)]
        // dUser = 20, dSystem = 20 (active = 40), dIdle = 60 -> total = 100 -> 40%
        let wrapResult = CPULoadDeltaCalculator.calculate(
            previous: nearMax,
            current: wrapped,
            coreKinds: [.performance]
        )
        #expect(abs((wrapResult.performanceCoreUsage ?? -1) - 0.40) < 0.0001)
    }

    @Test("Network calculator filters lo0 and VPN utun tunnels, computes real rates, and handles 32-bit wraparound vs reset")
    func networkFilteringAndWraparound() {
        let upFlag = UInt32(IFF_UP | IFF_RUNNING)
        let loopbackFlag = UInt32(IFF_UP | IFF_LOOPBACK)
        let downFlag: UInt32 = 0

        #expect(NetworkCounterDeltaCalculator.shouldTrackInterface(name: "en0", flags: upFlag) == true)
        #expect(NetworkCounterDeltaCalculator.shouldTrackInterface(name: "en1", flags: upFlag) == true)
        #expect(NetworkCounterDeltaCalculator.shouldTrackInterface(name: "pdp_ip0", flags: upFlag) == true)
        #expect(NetworkCounterDeltaCalculator.shouldTrackInterface(name: "lo0", flags: loopbackFlag) == false)
        #expect(NetworkCounterDeltaCalculator.shouldTrackInterface(name: "lo0", flags: upFlag) == false)
        #expect(NetworkCounterDeltaCalculator.shouldTrackInterface(name: "utun0", flags: upFlag) == false)
        #expect(NetworkCounterDeltaCalculator.shouldTrackInterface(name: "utun8", flags: upFlag) == false)
        #expect(NetworkCounterDeltaCalculator.shouldTrackInterface(name: "awdl0", flags: upFlag) == false)
        #expect(NetworkCounterDeltaCalculator.shouldTrackInterface(name: "llw0", flags: upFlag) == false)
        #expect(NetworkCounterDeltaCalculator.shouldTrackInterface(name: "anpi0", flags: upFlag) == false)
        #expect(NetworkCounterDeltaCalculator.shouldTrackInterface(name: "en0", flags: downFlag) == false)

        // Genuine 32-bit wraparound past 4 GiB (UInt32.max = 4_294_967_295)
        let prevMap: [String: NetworkInterfaceCounters] = [
            "en0": NetworkInterfaceCounters(rxBytes: UInt32.max - 999, txBytes: 5_000_000),
            "en1": NetworkInterfaceCounters(rxBytes: 12_000_000, txBytes: 8_000_000)
        ]
        let currMap: [String: NetworkInterfaceCounters] = [
            // en0 rx wrapped: 1000 + 2000 = 3000 bytes; en0 tx normal: +1000 bytes
            "en0": NetworkInterfaceCounters(rxBytes: 2000, txBytes: 5_001_000),
            // en1 reset to small counter from < 2 GiB (not a 4 GiB wrap): treated as 500 bytes, ZERO 4.29GB spike!
            "en1": NetworkInterfaceCounters(rxBytes: 500, txBytes: 8_001_000),
            // Newly hot-plugged en5: ignored on its first appearance
            "en5": NetworkInterfaceCounters(rxBytes: 99_000_000, txBytes: 44_000_000)
        ]

        let rates = NetworkCounterDeltaCalculator.calculate(
            previous: prevMap,
            current: currMap,
            elapsedSeconds: 2.0
        )
        // Total rx delta = 3000 (en0 wrapped) + 500 (en1 reset) = 3500 bytes over 2.0s = 1750 B/s
        // Total tx delta = 1000 (en0) + 1000 (en1) = 2000 bytes over 2.0s = 1000 B/s
        #expect(rates.downloadBytesPerSec == 1750.0)
        #expect(rates.uploadBytesPerSec == 1000.0)
    }

    @Test("Disk delta calculator tracks per-driver entry IDs safely across external drive unplug and 64-bit wraparound")
    func diskCounterDeltaAndUnplugSafety() {
        let prevDisk: [UInt64: DiskDriverCounters] = [
            0x100: DiskDriverCounters(readBytes: UInt64.max - 499, writeBytes: 10_000),
            0x200: DiskDriverCounters(readBytes: 800_000_000, writeBytes: 400_000_000)
        ]
        // External drive 0x200 unplugged; internal SSD 0x100 wrapped readBytes (+2000) and wrote +6000
        let currDisk: [UInt64: DiskDriverCounters] = [
            0x100: DiskDriverCounters(readBytes: 1500, writeBytes: 16_000)
        ]

        let rates = DiskCounterDeltaCalculator.calculate(
            previous: prevDisk,
            current: currDisk,
            elapsedSeconds: 2.0
        )
        #expect(rates.readBytesPerSec == 1000.0)
        #expect(rates.writeBytesPerSec == 3000.0)
    }

    @Test("Mac mini (hasBattery=false) hides battery UI and returns nil, while MacBook decodes Apple Silicon & mAh health")
    func batteryBoundaryDesktopVsLaptop() {
        let macMiniCap = HardwareCapabilities(
            machineModel: "DesktopMac1,1",
            chipName: "Apple M4",
            macOSVersion: "macOS 27.2.1",
            performanceCoreCount: 4,
            efficiencyCoreCount: 6,
            memoryBytes: 25_769_803_776,
            hasBattery: false,
            fanCount: 1,
            smcEndpointDetected: true,
            ddcServiceProxyDetected: true,
            audioInputAvailable: false,
            audioInputCount: 0,
            audioOutputCount: 3,
            displays: [],
            helperStatus: .notInstalled,
            accessibilityGranted: true
        )
        #expect(macMiniCap.shouldShowBatteryUI == false)
        #expect(!ConsoleSection.visibleSections(for: macMiniCap).contains(.battery))
        #expect(SmartBatteryDecoder.decode(powerSources: [], smartBatteryProperties: nil) == nil)

        // MacBook Pro (Apple Silicon percentage MaxCapacity = 96, DesignCapacity = 6249 mAh)
        let laptopCap = HardwareCapabilities(
            machineModel: "Mac16,1",
            chipName: "Apple M4 Pro",
            macOSVersion: "macOS 27.2.1",
            performanceCoreCount: 10,
            efficiencyCoreCount: 4,
            memoryBytes: 25_769_803_776,
            hasBattery: true,
            fanCount: 2,
            smcEndpointDetected: true,
            ddcServiceProxyDetected: false,
            audioInputAvailable: true,
            audioInputCount: 1,
            audioOutputCount: 2,
            displays: [],
            helperStatus: .notInstalled,
            accessibilityGranted: true
        )
        #expect(laptopCap.shouldShowBatteryUI == true)
        #expect(ConsoleSection.visibleSections(for: laptopCap).contains(.battery))

        let iopsSource: [String: Any] = [
            kIOPSTypeKey as String: kIOPSInternalBatteryType as String,
            kIOPSCurrentCapacityKey as String: 82,
            kIOPSMaxCapacityKey as String: 100,
            kIOPSIsChargingKey as String: true,
            kIOPSPowerSourceStateKey as String: kIOPSACPowerValue as String,
            kIOPSTimeToFullChargeKey as String: 34
        ]
        let appleSiliconSmartProps: [String: Any] = [
            "CycleCount": 118,
            "MaxCapacity": 100,
            "DesignCapacity": 6250,
            "AppleRawMaxCapacity": 6000
        ]
        let decodedAS = SmartBatteryDecoder.decode(
            powerSources: [iopsSource],
            smartBatteryProperties: appleSiliconSmartProps
        )
        #expect(decodedAS?.chargePercent == 82.0)
        #expect(decodedAS?.isCharging == true)
        #expect(decodedAS?.isPluggedIn == true)
        #expect(decodedAS?.cycleCount == 118)
        #expect(decodedAS?.healthPercent == 96.0)
        #expect(decodedAS?.timeRemainingMinutes == 34)

        // Raw mAh fallback health ratio (4500 / 5000 = 90%)
        let rawSmartProps: [String: Any] = [
            "CycleCount": 310,
            "DesignCapacity": 5000,
            "AppleRawMaxCapacity": 4500
        ]
        let decodedRaw = SmartBatteryDecoder.decode(
            powerSources: [iopsSource],
            smartBatteryProperties: rawSmartProps
        )
        #expect(decodedRaw?.healthPercent == 90.0)
    }

    @Test("Bluetooth battery reader merges HID/IOPS sources and honestly marks unreported Bluetooth devices as nil")
    func bluetoothHonestNilAndDeduplication() {
        let records: [BluetoothBatteryReader.RawPeripheralRecord] = [
            .init(
                identifier: "AA-BB-CC",
                name: "Magic Trackpad",
                symbolName: "rectangle.and.hand.point.up.left",
                batteryPercent: 84,
                sourceLabel: "IORegistry HID 实时电量"
            ),
            .init(
                identifier: "Studio BT Speaker",
                name: "Studio BT Speaker",
                symbolName: "hifispeaker.fill",
                batteryPercent: nil,
                sourceLabel: "CoreAudio 蓝牙连接"
            ),
            // Duplicate entry with real battery upgrades nil if another source reports it
            .init(
                identifier: "AirPods Pro",
                name: "AirPods Pro",
                symbolName: "airpodspro",
                batteryPercent: nil,
                sourceLabel: "CoreAudio 蓝牙连接"
            ),
            .init(
                identifier: "AirPods Pro",
                name: "AirPods Pro",
                symbolName: "airpodspro",
                batteryPercent: 91,
                sourceLabel: "IOPS 系统外设电源"
            )
        ]

        let merged = BluetoothBatteryReader.mergeRecords(records)
        #expect(merged.count == 3)

        let trackpad = merged.first { $0.name == "Magic Trackpad" }
        #expect(trackpad?.batteryPercent == 84)

        let onyx = merged.first { $0.name == "Studio BT Speaker" }
        #expect(onyx != nil)
        #expect(onyx?.batteryPercent == nil)
        #expect(onyx?.statusNote.contains("未向系统上报电量") == true)

        let airpods = merged.first { $0.name == "AirPods Pro" }
        #expect(airpods?.batteryPercent == 91)
    }

    @Test("External volume filter excludes root, APFS system volumes, and Xcode CoreDevice/CoreSimulator mounts")
    func externalVolumeFiltering() {
        let candidates: [ExternalVolumeManager.RawVolumeCandidate] = [
            .init(mountPath: "/", name: "Macintosh HD", isInternal: true, isEjectable: false, isRemovable: false, isRootFileSystem: true),
            .init(mountPath: "/System/Volumes/Data", name: "Data", isInternal: true, isEjectable: false, isRemovable: false, isRootFileSystem: false),
            .init(mountPath: "/Users/developer/Library/Developer/CoreDevice/DeviceFS", name: "DeviceFS", isInternal: false, isEjectable: true, isRemovable: true, isRootFileSystem: false),
            .init(mountPath: "/Library/Developer/CoreSimulator/Volumes/iOS_22B", name: "iOS 18.2", isInternal: false, isEjectable: true, isRemovable: true, isRootFileSystem: false),
            .init(mountPath: "/Volumes/Macintosh HD - Backup", name: "Internal Partition", isInternal: true, isEjectable: false, isRemovable: false, isRootFileSystem: false),
            .init(mountPath: "/Volumes/T7 Shield", name: "T7 Shield", uuidString: "UUID-T7", isInternal: false, isEjectable: true, isRemovable: false, isRootFileSystem: false, totalBytes: 1_000_000_000_000, availableBytes: 640_000_000_000, fileSystemName: "APFS")
        ]

        let filtered = ExternalVolumeManager.filterExternalVolumes(candidates)
        #expect(filtered.count == 1)
        #expect(filtered.first?.name == "T7 Shield")
        #expect(filtered.first?.id == "UUID-T7")
        #expect(filtered.first?.isEjectable == true)
    }

    @Test("Port process safety policy blocks PID <= 100, root, other users, self, and TOCTOU PID-reuse name changes")
    func portSafetyValidation() throws {
        let myPID: Int32 = 5500
        let myUID: UInt32 = 501

        // 1. PID <= 100 blocked
        #expect(PortProcessSafetyPolicy.evaluate(pid: 1, userID: 0, currentPID: myPID, currentUID: myUID).isProtected == true)
        #expect(PortProcessSafetyPolicy.evaluate(pid: 99, userID: myUID, currentPID: myPID, currentUID: myUID).isProtected == true)

        // 2. Root or setuid-root blocked
        #expect(PortProcessSafetyPolicy.evaluate(pid: 800, userID: 0, realUserID: myUID, currentPID: myPID, currentUID: myUID).isProtected == true)
        #expect(PortProcessSafetyPolicy.evaluate(pid: 801, userID: myUID, realUserID: 0, currentPID: myPID, currentUID: myUID).isProtected == true)

        // 3. Self PID, other user UID, and macOS /System/ & /usr/libexec/ services (e.g. ControlCenter AirPlay :5000) blocked
        #expect(PortProcessSafetyPolicy.evaluate(pid: myPID, userID: myUID, currentPID: myPID, currentUID: myUID).isProtected == true)
        #expect(PortProcessSafetyPolicy.evaluate(pid: 900, userID: 502, currentPID: myPID, currentUID: myUID).isProtected == true)
        #expect(
            PortProcessSafetyPolicy.evaluate(
                pid: 725,
                userID: myUID,
                executablePath: "/System/Library/CoreServices/ControlCenter.app/Contents/MacOS/ControlCenter",
                currentPID: myPID,
                currentUID: myUID
            ).isProtected == true
        )
        #expect(
            PortProcessSafetyPolicy.evaluate(
                pid: 674,
                userID: myUID,
                executablePath: "/usr/libexec/rapportd",
                currentPID: myPID,
                currentUID: myUID
            ).isProtected == true
        )

        // 4. Legitimate user dev server allowed
        let devVerdict = PortProcessSafetyPolicy.evaluate(pid: 18420, userID: myUID, realUserID: myUID, currentPID: myPID, currentUID: myUID)
        #expect(devVerdict.isProtected == false)

        try PortProcessSafetyPolicy.validateTerminationRequest(
            pid: 18420,
            liveUserID: myUID,
            liveRealUserID: myUID,
            liveProcessName: "node",
            expectedProcessName: "node",
            currentPID: myPID,
            currentUID: myUID
        )

        // 5. TOCTOU PID-reuse mismatch rejected!
        #expect(throws: FormaError.self) {
            try PortProcessSafetyPolicy.validateTerminationRequest(
                pid: 18420,
                liveUserID: myUID,
                liveRealUserID: myUID,
                liveProcessName: "postgres",
                expectedProcessName: "node",
                currentPID: myPID,
                currentUID: myUID
            )
        }
    }

    @Test("THRM-005C: Root volume capacity reads directly via zero-IPC statfs without CacheDelete dependency")
    func rootVolumeCapacityUsesZeroIPCStatfs() {
        let rootCap = LiveSystemHardwareBackend.readRootVolumeCapacity(path: "/")
        #expect(rootCap.totalBytes != nil)
        #expect(rootCap.availableBytes != nil)
        if let avail = rootCap.availableBytes, let total = rootCap.totalBytes {
            #expect(total > 0)
            #expect(avail <= total)
        }

        let invalidCap = LiveSystemHardwareBackend.readRootVolumeCapacity(
            path: "/nonexistent-forma-volume-\(UUID().uuidString)"
        )
        #expect(invalidCap.availableBytes == nil)
        #expect(invalidCap.totalBytes == nil)
    }
}
