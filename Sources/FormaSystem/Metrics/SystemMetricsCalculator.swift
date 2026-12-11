import Darwin
import FormaCore
import Foundation
import IOKit.ps

public enum CPUCoreKind: String, Codable, Sendable, Equatable {
    case efficiency
    case performance
}

public struct CoreTickSample: Sendable, Equatable {
    public let user: UInt32
    public let system: UInt32
    public let nice: UInt32
    public let idle: UInt32

    public init(user: UInt32, system: UInt32, nice: UInt32, idle: UInt32) {
        self.user = user
        self.system = system
        self.nice = nice
        self.idle = idle
    }
}

public struct CPULoadBreakdown: Sendable, Equatable {
    public let performanceCoreUsage: Double?
    public let efficiencyCoreUsage: Double?
    public let totalUsage: Double?

    public init(
        performanceCoreUsage: Double?,
        efficiencyCoreUsage: Double?,
        totalUsage: Double?
    ) {
        self.performanceCoreUsage = performanceCoreUsage
        self.efficiencyCoreUsage = efficiencyCoreUsage
        self.totalUsage = totalUsage
    }
}

public enum CPULoadDeltaCalculator {
    /// Calculates real instantaneous CPU utilization strictly from the delta between two tick snapshots.
    /// Never falls back to boot-cumulative tick ratios when `previous` is nil.
    public static func calculate(
        previous: [CoreTickSample]?,
        current: [CoreTickSample],
        coreKinds: [CPUCoreKind]
    ) -> CPULoadBreakdown {
        guard let previous,
              !current.isEmpty,
              previous.count == current.count
        else {
            return CPULoadBreakdown(
                performanceCoreUsage: nil,
                efficiencyCoreUsage: nil,
                totalUsage: nil
            )
        }

        var perfActive: UInt64 = 0
        var perfTotal: UInt64 = 0
        var effActive: UInt64 = 0
        var effTotal: UInt64 = 0
        var allActive: UInt64 = 0
        var allTotal: UInt64 = 0

        for index in 0..<current.count {
            let prev = previous[index]
            let curr = current[index]

            let dUser = UInt64(curr.user &- prev.user)
            let dSystem = UInt64(curr.system &- prev.system)
            let dNice = UInt64(curr.nice &- prev.nice)
            let dIdle = UInt64(curr.idle &- prev.idle)

            let active = dUser + dSystem + dNice
            let total = active + dIdle
            guard total > 0 else { continue }

            allActive += active
            allTotal += total

            let kind: CPUCoreKind = index < coreKinds.count ? coreKinds[index] : .performance
            switch kind {
            case .performance:
                perfActive += active
                perfTotal += total
            case .efficiency:
                effActive += active
                effTotal += total
            }
        }

        let pUsage = perfTotal > 0 ? clampUnit(Double(perfActive) / Double(perfTotal)) : nil
        let eUsage = effTotal > 0 ? clampUnit(Double(effActive) / Double(effTotal)) : nil
        let totalUsage = allTotal > 0 ? clampUnit(Double(allActive) / Double(allTotal)) : nil

        return CPULoadBreakdown(
            performanceCoreUsage: pUsage,
            efficiencyCoreUsage: eUsage,
            totalUsage: totalUsage
        )
    }

    /// Resolves Apple Silicon / Intel core kinds by CPU index.
    /// On Apple Silicon (M1–M4), Cluster 0 (`0..<efficiencyCoreCount`, e.g. `cpu0..cpu5` on M4) are Efficiency cores
    /// and higher clusters (`efficiencyCoreCount..<total`, e.g. `cpu6..cpu9` on M4) are Performance cores,
    /// unless overridden by explicit `IODeviceTree` `cluster-type` entries.
    public static func resolveCoreKinds(
        coreCount: Int,
        explicitKindsByIndex: [Int: CPUCoreKind],
        performanceCoreCount: Int,
        efficiencyCoreCount: Int
    ) -> [CPUCoreKind] {
        guard coreCount > 0 else { return [] }

        if explicitKindsByIndex.count == coreCount {
            return (0..<coreCount).map { explicitKindsByIndex[$0] ?? .performance }
        }

        var fallback: [CPUCoreKind] = []
        fallback.reserveCapacity(coreCount)

        if efficiencyCoreCount > 0 && performanceCoreCount > 0 && (efficiencyCoreCount + performanceCoreCount) == coreCount {
            for idx in 0..<coreCount {
                if let explicit = explicitKindsByIndex[idx] {
                    fallback.append(explicit)
                } else if idx < efficiencyCoreCount {
                    fallback.append(.efficiency)
                } else {
                    fallback.append(.performance)
                }
            }
            return fallback
        }

        for idx in 0..<coreCount {
            fallback.append(explicitKindsByIndex[idx] ?? .performance)
        }
        return fallback
    }

    private static func clampUnit(_ value: Double) -> Double {
        min(max(value, 0.0), 1.0)
    }
}

public struct NetworkInterfaceCounters: Sendable, Equatable {
    public let rxBytes: UInt32
    public let txBytes: UInt32

    public init(rxBytes: UInt32, txBytes: UInt32) {
        self.rxBytes = rxBytes
        self.txBytes = txBytes
    }
}

public enum NetworkCounterDeltaCalculator {
    private static let trackedPrefixes = ["en", "pdp_ip", "bond", "vlan"]
    private static let excludedPrefixes = [
        "lo", "utun", "awdl", "llw", "anpi", "bridge",
        "gif", "stf", "pktap", "ipsec", "ap", "nan", "feth"
    ]

    public static func shouldTrackInterface(name: String, flags: UInt32) -> Bool {
        let lower = name.lowercased()
        guard (flags & UInt32(IFF_UP)) != 0 else { return false }
        guard (flags & UInt32(IFF_LOOPBACK)) == 0 else { return false }
        if excludedPrefixes.contains(where: { lower.hasPrefix($0) }) {
            return false
        }
        return trackedPrefixes.contains(where: { lower.hasPrefix($0) })
    }

    private static let maxPlausibleInterfaceBytesPerSec: Double = 1_500_000_000.0 // ~12 Gbps per interface

    public static func calculate(
        previous: [String: NetworkInterfaceCounters]?,
        current: [String: NetworkInterfaceCounters],
        elapsedSeconds: TimeInterval
    ) -> (downloadBytesPerSec: Double?, uploadBytesPerSec: Double?) {
        guard let previous,
              elapsedSeconds.isFinite,
              elapsedSeconds >= 0.02
        else {
            return (nil, nil)
        }

        var totalRxDelta: UInt64 = 0
        var totalTxDelta: UInt64 = 0

        for (ifName, curr) in current {
            guard let prev = previous[ifName] else {
                // Newly appeared interface: establish baseline on next sample instead of counting lifetime total
                continue
            }
            let rxDelta = delta32(
                previous: prev.rxBytes,
                current: curr.rxBytes,
                elapsedSeconds: elapsedSeconds
            )
            let txDelta = delta32(
                previous: prev.txBytes,
                current: curr.txBytes,
                elapsedSeconds: elapsedSeconds
            )
            totalRxDelta &+= rxDelta
            totalTxDelta &+= txDelta
        }

        let downRate = Double(totalRxDelta) / elapsedSeconds
        let upRate = Double(totalTxDelta) / elapsedSeconds
        guard downRate.isFinite, upRate.isFinite else {
            return (nil, nil)
        }
        return (downRate, upRate)
    }

    /// Distinguishes genuine 32-bit `if_data` counter wraparound (`prev >= 0x8000_0000` crossing `UInt32.max`
    /// within plausible physical link speed) from an interface teardown/reset back toward zero.
    public static func delta32(
        previous: UInt32,
        current: UInt32,
        elapsedSeconds: TimeInterval = 1.0
    ) -> UInt64 {
        if current >= previous {
            let forward = UInt64(current - previous)
            if elapsedSeconds.isFinite, elapsedSeconds > 0,
               (Double(forward) / elapsedSeconds) > maxPlausibleInterfaceBytesPerSec * 4.0 {
                return 0
            }
            return forward
        }
        if previous >= 0x8000_0000 {
            let wrapped = UInt64(current &- previous)
            if elapsedSeconds.isFinite, elapsedSeconds > 0,
               (Double(wrapped) / elapsedSeconds) <= maxPlausibleInterfaceBytesPerSec {
                return wrapped
            }
        }
        return UInt64(current)
    }
}

public struct DiskDriverCounters: Sendable, Equatable {
    public let readBytes: UInt64
    public let writeBytes: UInt64

    public init(readBytes: UInt64, writeBytes: UInt64) {
        self.readBytes = readBytes
        self.writeBytes = writeBytes
    }
}

public enum DiskCounterDeltaCalculator {
    private static let maxPlausibleDiskBytesPerSec: Double = 25_000_000_000.0 // 25 GB/s ceiling per block driver

    public static func calculate(
        previous: [UInt64: DiskDriverCounters]?,
        current: [UInt64: DiskDriverCounters],
        elapsedSeconds: TimeInterval
    ) -> (readBytesPerSec: Double?, writeBytesPerSec: Double?) {
        guard let previous,
              elapsedSeconds.isFinite,
              elapsedSeconds >= 0.02
        else {
            return (nil, nil)
        }

        var totalReadDelta: UInt64 = 0
        var totalWriteDelta: UInt64 = 0

        for (entryID, curr) in current {
            guard let prev = previous[entryID] else { continue }
            totalReadDelta &+= delta64(
                previous: prev.readBytes,
                current: curr.readBytes,
                elapsedSeconds: elapsedSeconds
            )
            totalWriteDelta &+= delta64(
                previous: prev.writeBytes,
                current: curr.writeBytes,
                elapsedSeconds: elapsedSeconds
            )
        }

        let readRate = Double(totalReadDelta) / elapsedSeconds
        let writeRate = Double(totalWriteDelta) / elapsedSeconds
        guard readRate.isFinite, writeRate.isFinite else {
            return (nil, nil)
        }
        return (readRate, writeRate)
    }

    public static func delta64(
        previous: UInt64,
        current: UInt64,
        elapsedSeconds: TimeInterval = 1.0
    ) -> UInt64 {
        if current >= previous {
            let forward = current - previous
            if elapsedSeconds.isFinite, elapsedSeconds > 0,
               (Double(forward) / elapsedSeconds) > maxPlausibleDiskBytesPerSec * 4.0 {
                return 0
            }
            return forward
        }
        if previous >= (UInt64.max - 109_951_162_777_600) {
            let wrapped = current &- previous
            if elapsedSeconds.isFinite, elapsedSeconds > 0,
               (Double(wrapped) / elapsedSeconds) <= maxPlausibleDiskBytesPerSec {
                return wrapped
            }
        }
        return current
    }
}

public enum SmartBatteryDecoder {
    public static func decode(
        powerSources: [[String: Any]],
        smartBatteryProperties: [String: Any]?
    ) -> BatterySnapshot? {
        guard let internalSource = powerSources.first(where: {
            ($0[kIOPSTypeKey as String] as? String) == (kIOPSInternalBatteryType as String)
        }) else {
            return nil
        }

        let currentCap = Self.doubleValue(internalSource[kIOPSCurrentCapacityKey as String]) ?? 0.0
        let maxCap = Self.doubleValue(internalSource[kIOPSMaxCapacityKey as String]) ?? 100.0
        let chargePct: Double
        if currentCap.isFinite, maxCap.isFinite, maxCap > 0 {
            let ratio = (currentCap / maxCap) * 100.0
            chargePct = ratio.isFinite ? min(max(ratio, 0.0), 100.0) : 0.0
        } else {
            chargePct = 0.0
        }

        let isCharging = (internalSource[kIOPSIsChargingKey as String] as? Bool) ?? false
        let powerState = internalSource[kIOPSPowerSourceStateKey as String] as? String
        let isPluggedIn = (powerState == (kIOPSACPowerValue as String))

        let timeRemaining: Int?
        if isCharging {
            let toFull = Self.intValue(internalSource[kIOPSTimeToFullChargeKey as String])
            timeRemaining = (toFull ?? -1) >= 0 ? toFull : nil
        } else {
            let toEmpty = Self.intValue(internalSource[kIOPSTimeToEmptyKey as String])
            timeRemaining = (toEmpty ?? -1) >= 0 ? toEmpty : nil
        }

        let sourceLabel: String = isPluggedIn ? (isCharging ? "外接电源充电中" : "外接电源供电") : "电池供电"

        let cycleCount = smartBatteryProperties.flatMap { Self.intValue($0["CycleCount"]) }
            .flatMap { $0 >= 0 ? $0 : nil }

        let healthPercent = Self.resolveHealthPercent(from: smartBatteryProperties)

        return BatterySnapshot(
            chargePercent: chargePct,
            isCharging: isCharging,
            cycleCount: cycleCount,
            healthPercent: healthPercent,
            isPluggedIn: isPluggedIn,
            timeRemainingMinutes: timeRemaining,
            powerSourceText: sourceLabel
        )
    }

    public static func resolveHealthPercent(from properties: [String: Any]?) -> Double? {
        guard let properties else { return nil }
        let designCap = Self.doubleValue(properties["DesignCapacity"])
            .flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let rawMaxCap = (Self.doubleValue(properties["AppleRawMaxCapacity"])
            ?? Self.doubleValue(properties["NominalChargeCapacity"]))
            .flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let maxCap = Self.doubleValue(properties["MaxCapacity"])
            .flatMap { $0.isFinite && $0 > 0 ? $0 : nil }

        // Priority 1: Raw physical mAh capacity ratio (accurate on aged Apple Silicon where MaxCapacity stays 100)
        if let rawMaxCap, let designCap, designCap > 0 {
            return min(max((rawMaxCap / designCap) * 100.0, 0.0), 100.0)
        }

        // Priority 2: Intel mAh MaxCapacity / DesignCapacity when AppleRawMaxCapacity is absent
        if let maxCap, let designCap, designCap > 0, maxCap > 110 {
            return min(max((maxCap / designCap) * 100.0, 0.0), 100.0)
        }

        // Priority 3: Fallback to kernel percentage MaxCapacity (<= 110) only when raw mAh keys are unavailable
        if let maxCap, maxCap <= 110, (designCap == nil || (designCap ?? 0) > 500) {
            return min(max(maxCap, 0.0), 100.0)
        }

        return nil
    }

    private static func intValue(_ raw: Any?) -> Int? {
        if let val = raw as? Int { return val }
        if let num = raw as? NSNumber { return num.intValue }
        return nil
    }

    private static func doubleValue(_ raw: Any?) -> Double? {
        if let val = raw as? Double { return val }
        if let val = raw as? Int { return Double(val) }
        if let num = raw as? NSNumber { return num.doubleValue }
        return nil
    }
}
