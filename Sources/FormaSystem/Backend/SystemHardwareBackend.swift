import Darwin
import Dispatch
import FormaCore
import Foundation
import IOKit
import IOKit.ps

public struct RawSystemHardwareSample: Sendable, Equatable {
    public let coreTicks: [CoreTickSample]
    public let coreKinds: [CPUCoreKind]
    public let gpuUsage: Double?
    public let memoryUsedBytes: UInt64
    public let memoryTotalBytes: UInt64
    public let memoryCompressedBytes: UInt64
    public let swapUsedBytes: UInt64
    public let swapTotalBytes: UInt64
    public let memoryPressure: SystemMemoryPressureLevel
    public let networkCounters: [String: NetworkInterfaceCounters]
    public let diskCounters: [UInt64: DiskDriverCounters]
    public let rootVolumeAvailableBytes: UInt64?
    public let rootVolumeTotalBytes: UInt64?
    public let battery: BatterySnapshot?
    public let timestamp: Date

    public init(
        coreTicks: [CoreTickSample],
        coreKinds: [CPUCoreKind],
        gpuUsage: Double?,
        memoryUsedBytes: UInt64,
        memoryTotalBytes: UInt64,
        memoryCompressedBytes: UInt64,
        swapUsedBytes: UInt64,
        swapTotalBytes: UInt64,
        memoryPressure: SystemMemoryPressureLevel,
        networkCounters: [String: NetworkInterfaceCounters],
        diskCounters: [UInt64: DiskDriverCounters],
        rootVolumeAvailableBytes: UInt64?,
        rootVolumeTotalBytes: UInt64?,
        battery: BatterySnapshot?,
        timestamp: Date
    ) {
        self.coreTicks = coreTicks
        self.coreKinds = coreKinds
        self.gpuUsage = gpuUsage
        self.memoryUsedBytes = memoryUsedBytes
        self.memoryTotalBytes = memoryTotalBytes
        self.memoryCompressedBytes = memoryCompressedBytes
        self.swapUsedBytes = swapUsedBytes
        self.swapTotalBytes = swapTotalBytes
        self.memoryPressure = memoryPressure
        self.networkCounters = networkCounters
        self.diskCounters = diskCounters
        self.rootVolumeAvailableBytes = rootVolumeAvailableBytes
        self.rootVolumeTotalBytes = rootVolumeTotalBytes
        self.battery = battery
        self.timestamp = timestamp
    }
}

public struct NetworkCounterSample: Sendable, Equatable {
    public let counters: [String: NetworkInterfaceCounters]
    public let timestamp: Date

    public init(
        counters: [String: NetworkInterfaceCounters],
        timestamp: Date
    ) {
        self.counters = counters
        self.timestamp = timestamp
    }
}

public struct SelectiveMemorySample: Sendable, Equatable {
    public let usedBytes: UInt64
    public let totalBytes: UInt64
    public let compressedBytes: UInt64
    public let swapUsedBytes: UInt64
    public let swapTotalBytes: UInt64
    public let pressure: SystemMemoryPressureLevel

    public init(
        usedBytes: UInt64,
        totalBytes: UInt64,
        compressedBytes: UInt64,
        swapUsedBytes: UInt64,
        swapTotalBytes: UInt64,
        pressure: SystemMemoryPressureLevel
    ) {
        self.usedBytes = usedBytes
        self.totalBytes = totalBytes
        self.compressedBytes = compressedBytes
        self.swapUsedBytes = swapUsedBytes
        self.swapTotalBytes = swapTotalBytes
        self.pressure = pressure
    }
}

public struct SelectiveSystemHardwareSample: Sendable, Equatable {
    public let sampledMask: MenuBarSystemMetricMask
    public let coreTicks: [CoreTickSample]?
    public let coreKinds: [CPUCoreKind]?
    public let gpuUsage: Double?
    public let memory: SelectiveMemorySample?
    public let networkCounters: [String: NetworkInterfaceCounters]?
    public let diskCounters: [UInt64: DiskDriverCounters]?
    public let battery: BatterySnapshot?
    public let timestamp: Date

    public init(
        sampledMask: MenuBarSystemMetricMask,
        coreTicks: [CoreTickSample]? = nil,
        coreKinds: [CPUCoreKind]? = nil,
        gpuUsage: Double? = nil,
        memory: SelectiveMemorySample? = nil,
        networkCounters: [String: NetworkInterfaceCounters]? = nil,
        diskCounters: [UInt64: DiskDriverCounters]? = nil,
        battery: BatterySnapshot? = nil,
        timestamp: Date
    ) {
        self.sampledMask = sampledMask
        self.coreTicks = coreTicks
        self.coreKinds = coreKinds
        self.gpuUsage = gpuUsage
        self.memory = memory
        self.networkCounters = networkCounters
        self.diskCounters = diskCounters
        self.battery = battery
        self.timestamp = timestamp
    }
}

public protocol SystemHardwareBackend: Sendable {
    func detectHasInternalBattery() -> Bool
    func sampleRawMetricsAsync(includeBattery: Bool) async -> RawSystemHardwareSample
    func sampleNetworkCountersOnlyAsync() async -> NetworkCounterSample
    func sampleSelectiveMetricsAsync(mask: MenuBarSystemMetricMask) async -> SelectiveSystemHardwareSample
    func readBluetoothPeripheralsAsync() async -> [BluetoothPeripheralBatteryInfo]
    func listExternalVolumesAsync() async -> [ExternalVolumeInfo]
    func ejectVolumeAsync(mountPath: String) async throws
    func scanListeningPortsAsync() async -> [ListeningPortEntry]
    func terminatePortProcessAsync(pid: Int32, expectedProcessName: String?) async throws
}

public extension SystemHardwareBackend {
    func sampleNetworkCountersOnlyAsync() async -> NetworkCounterSample {
        let raw = await sampleRawMetricsAsync(includeBattery: false)
        return NetworkCounterSample(counters: raw.networkCounters, timestamp: raw.timestamp)
    }

    func sampleSelectiveMetricsAsync(mask: MenuBarSystemMetricMask) async -> SelectiveSystemHardwareSample {
        guard !mask.isEmpty else {
            return SelectiveSystemHardwareSample(sampledMask: [], timestamp: Date())
        }
        if mask == [.network] {
            let net = await sampleNetworkCountersOnlyAsync()
            return SelectiveSystemHardwareSample(
                sampledMask: [.network],
                networkCounters: net.counters,
                timestamp: net.timestamp
            )
        }
        let raw = await sampleRawMetricsAsync(includeBattery: mask.contains(.battery))
        return SelectiveSystemHardwareSample(
            sampledMask: mask,
            coreTicks: mask.contains(.cpu) ? raw.coreTicks : nil,
            coreKinds: mask.contains(.cpu) ? raw.coreKinds : nil,
            gpuUsage: mask.contains(.gpu) ? raw.gpuUsage : nil,
            memory: mask.contains(.memory)
                ? SelectiveMemorySample(
                    usedBytes: raw.memoryUsedBytes,
                    totalBytes: raw.memoryTotalBytes,
                    compressedBytes: raw.memoryCompressedBytes,
                    swapUsedBytes: raw.swapUsedBytes,
                    swapTotalBytes: raw.swapTotalBytes,
                    pressure: raw.memoryPressure
                )
                : nil,
            networkCounters: mask.contains(.network) ? raw.networkCounters : nil,
            diskCounters: mask.contains(.diskIO) ? raw.diskCounters : nil,
            battery: mask.contains(.battery) ? raw.battery : nil,
            timestamp: raw.timestamp
        )
    }
}

/// Executes all Mach, sysctl, IOKit, getifaddrs, Volume, and libproc calls on a dedicated serial utility queue.
/// Never blocks `@MainActor` or holds locks across kernel/IOKit traversals.
public final class LiveSystemHardwareBackend: SystemHardwareBackend, @unchecked Sendable {
    private let hardwareQueue = DispatchQueue(label: "com.forma.system.hardware-pipeline", qos: .utility)
    private let now: @Sendable () -> Date

    // Confined strictly to `hardwareQueue`
    private var cachedCoreKinds: [CPUCoreKind]?
    private var cachedTotalMemoryBytes: UInt64?
    private var cachedRootVolumeCapacity: (availableBytes: UInt64?, totalBytes: UInt64?, fetchedAt: Date)?
    private static let rootVolumeCapacityCacheTTL: TimeInterval = 30.0

    public init(now: @escaping @Sendable () -> Date = { Date() }) {
        self.now = now
    }

    public func detectHasInternalBattery() -> Bool {
        SystemCapabilityProbe.liveDetectInternalBattery()
    }

    public func sampleRawMetricsAsync(includeBattery: Bool) async -> RawSystemHardwareSample {
        await withCheckedContinuation { continuation in
            hardwareQueue.async {
                let sample = self.sampleRawMetricsOnQueue(includeBattery: includeBattery)
                continuation.resume(returning: sample)
            }
        }
    }

    public func sampleNetworkCountersOnlyAsync() async -> NetworkCounterSample {
        await withCheckedContinuation { continuation in
            hardwareQueue.async {
                let counters = Self.readNetworkCounters()
                continuation.resume(
                    returning: NetworkCounterSample(
                        counters: counters,
                        timestamp: self.now()
                    )
                )
            }
        }
    }

    public func sampleSelectiveMetricsAsync(mask: MenuBarSystemMetricMask) async -> SelectiveSystemHardwareSample {
        guard !mask.isEmpty else {
            return SelectiveSystemHardwareSample(sampledMask: [], timestamp: self.now())
        }
        return await withCheckedContinuation { continuation in
            hardwareQueue.async {
                let sample = self.sampleSelectiveMetricsOnQueue(mask: mask)
                continuation.resume(returning: sample)
            }
        }
    }

    public func readBluetoothPeripheralsAsync() async -> [BluetoothPeripheralBatteryInfo] {
        await withCheckedContinuation { continuation in
            hardwareQueue.async {
                let list = BluetoothBatteryReader.readLivePeripherals()
                continuation.resume(returning: list)
            }
        }
    }

    public func listExternalVolumesAsync() async -> [ExternalVolumeInfo] {
        await withCheckedContinuation { continuation in
            hardwareQueue.async {
                let volumes = ExternalVolumeManager.listLiveExternalVolumes()
                continuation.resume(returning: volumes)
            }
        }
    }

    public func ejectVolumeAsync(mountPath: String) async throws {
        try await withCheckedThrowingContinuation { continuation in
            hardwareQueue.async {
                do {
                    try ExternalVolumeManager.ejectLiveVolume(mountPath: mountPath)
                    continuation.resume(returning: ())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func scanListeningPortsAsync() async -> [ListeningPortEntry] {
        await withCheckedContinuation { continuation in
            hardwareQueue.async {
                let ports = LocalPortScanner.scanListeningTCPPorts()
                continuation.resume(returning: ports)
            }
        }
    }

    public func terminatePortProcessAsync(pid: Int32, expectedProcessName: String?) async throws {
        try await withCheckedThrowingContinuation { continuation in
            hardwareQueue.async {
                do {
                    try LocalPortScanner.terminateListeningProcess(
                        pid: pid,
                        expectedProcessName: expectedProcessName
                    )
                    continuation.resume(returning: ())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    // MARK: - Serial Queue Hardware Collectors

    private func sampleRawMetricsOnQueue(includeBattery: Bool) -> RawSystemHardwareSample {
        let coreTicks = Self.readCPUTicks()
        let coreKinds: [CPUCoreKind]
        if let cached = cachedCoreKinds, cached.count == coreTicks.count {
            coreKinds = cached
        } else {
            let resolved = Self.probeCPUCoreKinds(coreCount: coreTicks.count)
            cachedCoreKinds = resolved
            coreKinds = resolved
        }

        let totalMem: UInt64
        if let cachedMem = cachedTotalMemoryBytes {
            totalMem = cachedMem
        } else {
            let probedMem = SystemCapabilityProbe.readSysctlUInt64("hw.memsize")
                ?? ProcessInfo.processInfo.physicalMemory
            cachedTotalMemoryBytes = probedMem
            totalMem = probedMem
        }

        let (usedMem, compressedMem) = Self.readVMUsage(totalMemoryBytes: totalMem)
        let (swapUsed, swapTotal) = Self.readSwapUsage()
        let memPressure = Self.readMemoryPressureLevel()
        let gpuUsage = Self.readGPUUtilization()
        let netCounters = Self.readNetworkCounters()
        let diskCounters = Self.readDiskDriverCounters()
        let sampleTimestamp = now()
        let (rootAvail, rootTotal) = readCachedRootVolumeCapacityOnQueue(at: sampleTimestamp)
        let battery = includeBattery ? Self.readBatterySnapshot() : nil

        return RawSystemHardwareSample(
            coreTicks: coreTicks,
            coreKinds: coreKinds,
            gpuUsage: gpuUsage,
            memoryUsedBytes: usedMem,
            memoryTotalBytes: totalMem,
            memoryCompressedBytes: compressedMem,
            swapUsedBytes: swapUsed,
            swapTotalBytes: swapTotal,
            memoryPressure: memPressure,
            networkCounters: netCounters,
            diskCounters: diskCounters,
            rootVolumeAvailableBytes: rootAvail,
            rootVolumeTotalBytes: rootTotal,
            battery: battery,
            timestamp: sampleTimestamp
        )
    }

    /// Executes ONLY the kernel collectors explicitly requested by `mask`.
    /// Never scans Bluetooth peripherals, external volumes, root volume capacity, or listening ports.
    private func sampleSelectiveMetricsOnQueue(mask: MenuBarSystemMetricMask) -> SelectiveSystemHardwareSample {
        var coreTicks: [CoreTickSample]?
        var coreKinds: [CPUCoreKind]?
        if mask.contains(.cpu) {
            let ticks = Self.readCPUTicks()
            coreTicks = ticks
            if let cached = cachedCoreKinds, cached.count == ticks.count {
                coreKinds = cached
            } else {
                let resolved = Self.probeCPUCoreKinds(coreCount: ticks.count)
                cachedCoreKinds = resolved
                coreKinds = resolved
            }
        }

        var memorySample: SelectiveMemorySample?
        if mask.contains(.memory) {
            let totalMem: UInt64
            if let cachedMem = cachedTotalMemoryBytes {
                totalMem = cachedMem
            } else {
                let probedMem = SystemCapabilityProbe.readSysctlUInt64("hw.memsize")
                    ?? ProcessInfo.processInfo.physicalMemory
                cachedTotalMemoryBytes = probedMem
                totalMem = probedMem
            }
            let (usedMem, compressedMem) = Self.readVMUsage(totalMemoryBytes: totalMem)
            let (swapUsed, swapTotal) = Self.readSwapUsage()
            let pressure = Self.readMemoryPressureLevel()
            memorySample = SelectiveMemorySample(
                usedBytes: usedMem,
                totalBytes: totalMem,
                compressedBytes: compressedMem,
                swapUsedBytes: swapUsed,
                swapTotalBytes: swapTotal,
                pressure: pressure
            )
        }

        let gpuUsage: Double? = mask.contains(.gpu) ? Self.readGPUUtilization() : nil
        let networkCounters: [String: NetworkInterfaceCounters]? = mask.contains(.network)
            ? Self.readNetworkCounters()
            : nil
        let diskCounters: [UInt64: DiskDriverCounters]? = mask.contains(.diskIO)
            ? Self.readDiskDriverCounters()
            : nil
        let battery: BatterySnapshot? = mask.contains(.battery) ? Self.readBatterySnapshot() : nil

        return SelectiveSystemHardwareSample(
            sampledMask: mask,
            coreTicks: coreTicks,
            coreKinds: coreKinds,
            gpuUsage: gpuUsage,
            memory: memorySample,
            networkCounters: networkCounters,
            diskCounters: diskCounters,
            battery: battery,
            timestamp: now()
        )
    }

    private func readCachedRootVolumeCapacityOnQueue(at timestamp: Date) -> (availableBytes: UInt64?, totalBytes: UInt64?) {
        if let cached = cachedRootVolumeCapacity,
           timestamp.timeIntervalSince(cached.fetchedAt) >= 0,
           timestamp.timeIntervalSince(cached.fetchedAt) < Self.rootVolumeCapacityCacheTTL {
            return (cached.availableBytes, cached.totalBytes)
        }
        let fresh = Self.readRootVolumeCapacity()
        cachedRootVolumeCapacity = (fresh.availableBytes, fresh.totalBytes, timestamp)
        return fresh
    }

    private static func readCPUTicks() -> [CoreTickSample] {
        var numCPUs: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var numCPUInfo: mach_msg_type_number_t = 0

        let hostPort = mach_host_self()
        defer { mach_port_deallocate(task_self_trap(), hostPort) }

        let kr = host_processor_info(
            hostPort,
            PROCESSOR_CPU_LOAD_INFO,
            &numCPUs,
            &cpuInfo,
            &numCPUInfo
        )
        defer {
            if let allocatedInfo = cpuInfo, numCPUInfo > 0 {
                let byteSize = vm_size_t(Int(numCPUInfo) * MemoryLayout<integer_t>.stride)
                vm_deallocate(task_self_trap(), vm_address_t(bitPattern: allocatedInfo), byteSize)
            }
        }
        guard kr == KERN_SUCCESS, let cpuInfo, numCPUs > 0 else {
            return []
        }

        let availableCount = Int(numCPUInfo)
        var ticks: [CoreTickSample] = []
        ticks.reserveCapacity(Int(numCPUs))
        let stride = Int(CPU_STATE_MAX)

        for core in 0..<Int(numCPUs) {
            let base = core * stride
            guard base + Int(CPU_STATE_IDLE) < availableCount else { break }
            let user = UInt32(bitPattern: cpuInfo[base + Int(CPU_STATE_USER)])
            let system = UInt32(bitPattern: cpuInfo[base + Int(CPU_STATE_SYSTEM)])
            let nice = UInt32(bitPattern: cpuInfo[base + Int(CPU_STATE_NICE)])
            let idle = UInt32(bitPattern: cpuInfo[base + Int(CPU_STATE_IDLE)])
            ticks.append(CoreTickSample(user: user, system: system, nice: nice, idle: idle))
        }
        return ticks
    }

    private static func probeCPUCoreKinds(coreCount: Int) -> [CPUCoreKind] {
        var explicitMap: [Int: CPUCoreKind] = [:]

        let cpusEntry = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus")
        if cpusEntry != IO_OBJECT_NULL {
            defer { IOObjectRelease(cpusEntry) }
            var childIter: io_iterator_t = 0
            if IORegistryEntryGetChildIterator(cpusEntry, kIODeviceTreePlane, &childIter) == KERN_SUCCESS {
                defer { IOObjectRelease(childIter) }
                while true {
                    let child = IOIteratorNext(childIter)
                    guard child != IO_OBJECT_NULL else { break }
                    defer { IOObjectRelease(child) }

                    var nameBuf = [CChar](repeating: 0, count: 128)
                    guard IORegistryEntryGetName(child, &nameBuf) == KERN_SUCCESS else { continue }
                    let nodeName = String(
                        decoding: nameBuf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) },
                        as: UTF8.self
                    )
                    guard nodeName.hasPrefix("cpu") else { continue }
                    let suffix = nodeName.dropFirst(3)
                    guard let parsedIndex = Int(suffix) else { continue }

                    let cpuIndex = readLogicalCPUIndex(from: child) ?? parsedIndex
                    if let ctypeData = IORegistryEntryCreateCFProperty(
                        child,
                        "cluster-type" as CFString,
                        kCFAllocatorDefault,
                        0
                    )?.takeRetainedValue() as? Data,
                       let ctype = String(data: ctypeData, encoding: .utf8)?
                        .trimmingCharacters(in: .controlCharacters)
                        .uppercased() {
                        if ctype.hasPrefix("E") {
                            explicitMap[cpuIndex] = .efficiency
                        } else if ctype.hasPrefix("P") {
                            explicitMap[cpuIndex] = .performance
                        }
                    }
                }
            }
        }

        let topology = SystemCapabilityProbe.readCoreTopology()
        return CPULoadDeltaCalculator.resolveCoreKinds(
            coreCount: coreCount,
            explicitKindsByIndex: explicitMap,
            performanceCoreCount: topology.performanceCoreCount,
            efficiencyCoreCount: topology.efficiencyCoreCount
        )
    }

    private static func readLogicalCPUIndex(from entry: io_registry_entry_t) -> Int? {
        for key in ["logical-cpu-id", "cpu-id"] {
            guard let prop = IORegistryEntryCreateCFProperty(
                entry,
                key as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() else {
                continue
            }
            if let number = prop as? NSNumber {
                let id = number.intValue
                if id >= 0 {
                    return id
                }
            }
            if let data = prop as? Data, data.count >= 4 {
                let id = data.withUnsafeBytes { raw -> Int in
                    Int(raw.loadUnaligned(as: UInt32.self))
                }
                if id >= 0 {
                    return id
                }
            }
        }
        return nil
    }

    private static func readVMUsage(totalMemoryBytes: UInt64) -> (usedBytes: UInt64, compressedBytes: UInt64) {
        let hostPort = mach_host_self()
        defer { mach_port_deallocate(task_self_trap(), hostPort) }

        var pageSize: vm_size_t = 0
        _ = host_page_size(hostPort, &pageSize)
        let pageBytes = UInt64(pageSize > 0 ? pageSize : vm_size_t(getpagesize()))

        var vmStat = vm_statistics64()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size
        )
        let kr = withUnsafeMutablePointer(to: &vmStat) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(hostPort, HOST_VM_INFO64, intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else {
            return (0, 0)
        }

        let internalPages = UInt64(vmStat.internal_page_count)
        let purgeablePages = UInt64(vmStat.purgeable_count)
        let appPages = internalPages > purgeablePages ? (internalPages - purgeablePages) : 0
        let wiredPages = UInt64(vmStat.wire_count)
        let compressedPages = UInt64(vmStat.compressor_page_count)

        let rawUsed = (appPages + wiredPages + compressedPages) * pageBytes
        let clampedUsed = totalMemoryBytes > 0 ? min(rawUsed, totalMemoryBytes) : rawUsed
        let compressedBytes = compressedPages * pageBytes
        return (clampedUsed, compressedBytes)
    }

    private static func readSwapUsage() -> (usedBytes: UInt64, totalBytes: UInt64) {
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 else {
            return (0, 0)
        }
        return (swap.xsu_used, swap.xsu_total)
    }

    private static func readMemoryPressureLevel() -> SystemMemoryPressureLevel {
        if let raw = SystemCapabilityProbe.readSysctlInt("kern.memorystatus_vm_pressure_level") {
            return SystemMemoryPressureLevel(rawKernelLevel: raw)
        }
        return .unknown
    }

    private static func readGPUUtilization() -> Double? {
        guard let matching = IOServiceMatching("IOAccelerator") else {
            return nil
        }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        var maxUtilizationPercent: Double?
        while true {
            let entry = IOIteratorNext(iterator)
            guard entry != IO_OBJECT_NULL else { break }
            defer { IOObjectRelease(entry) }

            guard let stats = IORegistryEntryCreateCFProperty(
                entry,
                "PerformanceStatistics" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? [String: Any] else {
                continue
            }

            let deviceUtil = (stats["Device Utilization %"] as? NSNumber)?.doubleValue
                ?? (stats["GPU Activity(%)"] as? NSNumber)?.doubleValue
            let fallbackUtil: Double? = {
                let renderer = (stats["Renderer Utilization %"] as? NSNumber)?.doubleValue
                let tiler = (stats["Tiler Utilization %"] as? NSNumber)?.doubleValue
                if let renderer, let tiler { return max(renderer, tiler) }
                return renderer ?? tiler
            }()

            if let candidate = deviceUtil ?? fallbackUtil, candidate.isFinite, candidate >= 0 {
                if let existing = maxUtilizationPercent {
                    maxUtilizationPercent = max(existing, candidate)
                } else {
                    maxUtilizationPercent = candidate
                }
            }
        }

        guard let pct = maxUtilizationPercent else { return nil }
        return min(max(pct / 100.0, 0.0), 1.0)
    }

    private static func readNetworkCounters() -> [String: NetworkInterfaceCounters] {
        var firstAddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&firstAddr) == 0, let head = firstAddr else {
            return [:]
        }
        defer { freeifaddrs(head) }

        var counters: [String: NetworkInterfaceCounters] = [:]
        var cursor: UnsafeMutablePointer<ifaddrs>? = head
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            guard let sockaddr = current.pointee.ifa_addr,
                  Int32(sockaddr.pointee.sa_family) == AF_LINK,
                  let cName = current.pointee.ifa_name,
                  let dataPtr = current.pointee.ifa_data
            else {
                continue
            }

            let name = String(cString: cName)
            let flags = current.pointee.ifa_flags
            guard NetworkCounterDeltaCalculator.shouldTrackInterface(name: name, flags: flags) else {
                continue
            }

            let linkData = dataPtr.assumingMemoryBound(to: if_data.self).pointee
            counters[name] = NetworkInterfaceCounters(
                rxBytes: linkData.ifi_ibytes,
                txBytes: linkData.ifi_obytes
            )
        }
        return counters
    }

    private static func readDiskDriverCounters() -> [UInt64: DiskDriverCounters] {
        guard let matching = IOServiceMatching("IOBlockStorageDriver") else {
            return [:]
        }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return [:]
        }
        defer { IOObjectRelease(iterator) }

        var result: [UInt64: DiskDriverCounters] = [:]
        while true {
            let entry = IOIteratorNext(iterator)
            guard entry != IO_OBJECT_NULL else { break }
            defer { IOObjectRelease(entry) }

            var entryID: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(entry, &entryID) == KERN_SUCCESS else {
                continue
            }

            guard let stats = IORegistryEntryCreateCFProperty(
                entry,
                "Statistics" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? [String: Any] else {
                continue
            }

            let readBytes = (stats["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
            let writeBytes = (stats["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
            result[entryID] = DiskDriverCounters(readBytes: readBytes, writeBytes: writeBytes)
        }
        return result
    }

    /// Reads root volume capacity directly via POSIX `statfs` with zero XPC/CacheDelete IPC overhead.
    public static func readRootVolumeCapacity(path: String = "/") -> (availableBytes: UInt64?, totalBytes: UInt64?) {
        var fs = statfs()
        guard statfs(path, &fs) == 0 else {
            return (nil, nil)
        }
        let blockSize = UInt64(fs.f_bsize)
        let (total, totalOverflow) = fs.f_blocks.multipliedReportingOverflow(by: blockSize)
        let (avail, availOverflow) = fs.f_bavail.multipliedReportingOverflow(by: blockSize)
        guard !totalOverflow, !availOverflow, total > 0 else {
            return (nil, nil)
        }
        return (min(avail, total), total)
    }

    private static func readBatterySnapshot() -> BatterySnapshot? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef]
        else {
            return nil
        }

        var descriptions: [[String: Any]] = []
        for src in list {
            if let desc = IOPSGetPowerSourceDescription(blob, src)?.takeUnretainedValue() as? [String: Any] {
                descriptions.append(desc)
            }
        }

        var smartProps: [String: Any]?
        if let matching = IOServiceMatching("AppleSmartBattery") {
            let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
            if service != IO_OBJECT_NULL {
                defer { IOObjectRelease(service) }
                var unmanaged: Unmanaged<CFMutableDictionary>?
                if IORegistryEntryCreateCFProperties(service, &unmanaged, kCFAllocatorDefault, 0) == KERN_SUCCESS {
                    smartProps = unmanaged?.takeRetainedValue() as? [String: Any]
                }
            }
        }

        guard let decoded = SmartBatteryDecoder.decode(
            powerSources: descriptions,
            smartBatteryProperties: smartProps
        ) else {
            return nil
        }

        let powerWatts = Self.decodeBatteryPowerWatts(from: smartProps)
        return BatterySnapshot(
            chargePercent: decoded.chargePercent,
            isCharging: decoded.isCharging,
            cycleCount: decoded.cycleCount,
            healthPercent: decoded.healthPercent,
            isPluggedIn: decoded.isPluggedIn,
            timeRemainingMinutes: decoded.timeRemainingMinutes,
            powerSourceText: decoded.powerSourceText,
            powerWatts: powerWatts
        )
    }

    /// Computes real-time battery pack power in Watts from `AppleSmartBattery` IORegistry properties.
    /// Positive = charging (e.g. `+65W`), Negative = discharging (e.g. `-14W`).
    /// Safely handles 64-bit unsigned two's complement `InstantAmperage` values reported on Apple Silicon.
    public static func decodeBatteryPowerWatts(from smartProps: [String: Any]?) -> Double? {
        guard let smartProps else { return nil }
        guard let voltageMV = readSignedInt64(smartProps["Voltage"]), voltageMV > 0 else {
            return nil
        }
        guard let amperageMA = readSignedInt64(smartProps["InstantAmperage"])
            ?? readSignedInt64(smartProps["Amperage"])
        else {
            return nil
        }
        let watts = (Double(voltageMV) * Double(amperageMA)) / 1_000_000.0
        guard watts.isFinite, abs(watts) <= 500.0 else {
            return nil
        }
        return watts
    }

    private static func readSignedInt64(_ raw: Any?) -> Int64? {
        if let val = raw as? Int64 { return val }
        if let val = raw as? Int { return Int64(val) }
        if let val = raw as? UInt64 { return Int64(bitPattern: val) }
        if let num = raw as? NSNumber {
            return Int64(bitPattern: num.uint64Value)
        }
        return nil
    }
}
