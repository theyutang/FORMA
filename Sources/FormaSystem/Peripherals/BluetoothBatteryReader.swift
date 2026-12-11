import CoreAudio
import FormaCore
import Foundation
import IOKit
import IOKit.ps

public enum BluetoothBatteryReader {
    public struct RawPeripheralRecord: Sendable, Equatable {
        public let identifier: String
        public let name: String
        public let symbolName: String
        public let batteryPercent: Int?
        public let sourceLabel: String

        public init(
            identifier: String,
            name: String,
            symbolName: String,
            batteryPercent: Int?,
            sourceLabel: String
        ) {
            self.identifier = identifier
            self.name = name
            self.symbolName = symbolName
            self.batteryPercent = batteryPercent
            self.sourceLabel = sourceLabel
        }
    }

    /// Merges raw peripheral records from IORegistry HID, IOPS Accessory Sources, and CoreAudio Bluetooth endpoints.
    /// Never fabricates percentages: connected Bluetooth devices that do not report battery level retain `batteryPercent = nil`.
    public static func mergeRecords(_ records: [RawPeripheralRecord]) -> [BluetoothPeripheralBatteryInfo] {
        var mergedByKey: [String: BluetoothPeripheralBatteryInfo] = [:]
        var orderedKeys: [String] = []

        for record in records {
            let trimmedName = record.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty else { continue }

            let normalizedKey = normalizeDedupKey(identifier: record.identifier, name: trimmedName)
            let clampedBattery = record.batteryPercent.flatMap { ($0 >= 0 && $0 <= 100) ? $0 : nil }
            let note = clampedBattery != nil
                ? record.sourceLabel
                : "已连接 · 设备未向系统上报电量"

            let candidate = BluetoothPeripheralBatteryInfo(
                id: normalizedKey,
                name: trimmedName,
                symbolName: record.symbolName,
                batteryPercent: clampedBattery,
                statusNote: note
            )

            if let existing = mergedByKey[normalizedKey] {
                if existing.batteryPercent == nil && candidate.batteryPercent != nil {
                    mergedByKey[normalizedKey] = candidate
                }
            } else {
                orderedKeys.append(normalizedKey)
                mergedByKey[normalizedKey] = candidate
            }
        }

        return orderedKeys.compactMap { mergedByKey[$0] }
    }

    public static func readLivePeripherals() -> [BluetoothPeripheralBatteryInfo] {
        var rawRecords: [RawPeripheralRecord] = []
        rawRecords.append(contentsOf: readIORegistryBluetoothHIDRecords())
        rawRecords.append(contentsOf: readIOPSAccessoryRecords())
        rawRecords.append(contentsOf: readConnectedCoreAudioBluetoothRecords())
        return mergeRecords(rawRecords)
    }

    // MARK: - Live Zero-Permission Sources

    private static func readIORegistryBluetoothHIDRecords() -> [RawPeripheralRecord] {
        let candidateClasses = [
            "AppleDeviceManagementHIDEventService",
            "IOBluetoothHIDDriver",
            "IOHIDEventService"
        ]

        var records: [RawPeripheralRecord] = []
        var visitedEntryIDs = Set<UInt64>()

        for className in candidateClasses {
            guard let matching = IOServiceMatching(className) else { continue }
            var iterator: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
                continue
            }
            defer { IOObjectRelease(iterator) }

            while true {
                let entry = IOIteratorNext(iterator)
                guard entry != IO_OBJECT_NULL else { break }
                defer { IOObjectRelease(entry) }

                var entryID: UInt64 = 0
                if IORegistryEntryGetRegistryEntryID(entry, &entryID) == KERN_SUCCESS {
                    if !visitedEntryIDs.insert(entryID).inserted {
                        continue
                    }
                }

                guard let props = copyProperties(of: entry) else { continue }
                let transport = (props["Transport"] as? String)?.lowercased() ?? ""
                let isBluetooth = transport.contains("bluetooth")
                    || className == "AppleDeviceManagementHIDEventService"
                    || className == "IOBluetoothHIDDriver"
                guard isBluetooth else { continue }

                // Skip disconnected cached entries if explicitly marked disconnected
                if let connected = props["BatteryStatusFlags"] as? Int, connected < 0 {
                    continue
                }

                guard let productName = (props["Product"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !productName.isEmpty
                else {
                    continue
                }

                let serial = (props["SerialNumber"] as? String)
                    ?? (props["DeviceAddress"] as? String)
                    ?? productName
                let batteryPct = extractBatteryPercent(from: props)
                let symbol = inferSymbol(name: productName, properties: props)

                // For generic IOHIDEventService, only include if Bluetooth transport is explicit
                if className == "IOHIDEventService" && !transport.contains("bluetooth") {
                    continue
                }

                records.append(
                    RawPeripheralRecord(
                        identifier: serial,
                        name: productName,
                        symbolName: symbol,
                        batteryPercent: batteryPct,
                        sourceLabel: "IORegistry HID 实时电量"
                    )
                )
            }
        }

        return records
    }

    private static func readIOPSAccessoryRecords() -> [RawPeripheralRecord] {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef]
        else {
            return []
        }

        var records: [RawPeripheralRecord] = []
        for source in list {
            guard let desc = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any] else {
                continue
            }
            let psType = (desc[kIOPSTypeKey as String] as? String) ?? ""
            // Strictly skip internal MacBook battery here
            if psType == (kIOPSInternalBatteryType as String) {
                continue
            }
            let transport = ((desc[kIOPSTransportTypeKey as String] as? String) ?? "").lowercased()
            guard psType == "Accessory Source" || transport.contains("bluetooth") else {
                continue
            }
            guard let name = (desc[kIOPSNameKey as String] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty
            else {
                continue
            }

            let isPresent = (desc[kIOPSIsPresentKey as String] as? Bool) ?? true
            guard isPresent else { continue }

            let curr = (desc[kIOPSCurrentCapacityKey as String] as? NSNumber)?.doubleValue
            let maxCap = (desc[kIOPSMaxCapacityKey as String] as? NSNumber)?.doubleValue
            let pct = computeIOPSBatteryPercent(currentCapacity: curr, maxCapacity: maxCap)

            let hwID = (desc[kIOPSHardwareSerialNumberKey as String] as? String) ?? name
            records.append(
                RawPeripheralRecord(
                    identifier: hwID,
                    name: name,
                    symbolName: inferSymbol(name: name, properties: desc),
                    batteryPercent: pct,
                    sourceLabel: "IOPS 系统外设电源"
                )
            )
        }
        return records
    }

    public static func computeIOPSBatteryPercent(
        currentCapacity: Double?,
        maxCapacity: Double?
    ) -> Int? {
        guard let curr = currentCapacity,
              let maxCap = maxCapacity,
              curr.isFinite,
              maxCap.isFinite,
              curr >= 0,
              maxCap > 0
        else {
            return nil
        }
        let rawPercent = (curr / maxCap) * 100.0
        guard rawPercent.isFinite else {
            return nil
        }
        let clamped = min(max(rawPercent, 0.0), 100.0)
        return Int(clamped.rounded())
    }

    private static func readConnectedCoreAudioBluetoothRecords() -> [RawPeripheralRecord] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize
        ) == noErr, dataSize > 0 else {
            return []
        }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        guard count > 0 else { return [] }
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &deviceIDs
        ) == noErr else {
            return []
        }

        let actualCount = min(deviceIDs.count, Int(dataSize) / MemoryLayout<AudioDeviceID>.size)
        var records: [RawPeripheralRecord] = []
        for deviceID in deviceIDs.prefix(actualCount) where deviceID != 0 {
            var transportAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyTransportType,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var transportType: UInt32 = 0
            var transportSize = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(
                deviceID,
                &transportAddr,
                0,
                nil,
                &transportSize,
                &transportType
            ) == noErr else {
                continue
            }

            let isBT = transportType == kAudioDeviceTransportTypeBluetooth
                || transportType == kAudioDeviceTransportTypeBluetoothLE
            guard isBT else { continue }

            var aliveAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceIsAlive,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var isAlive: UInt32 = 1
            var aliveSize = UInt32(MemoryLayout<UInt32>.size)
            _ = AudioObjectGetPropertyData(deviceID, &aliveAddr, 0, nil, &aliveSize, &isAlive)
            guard isAlive != 0 else { continue }

            guard let name = readAudioStringProperty(
                deviceID: deviceID,
                selector: kAudioObjectPropertyName
            )?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
                continue
            }

            records.append(
                RawPeripheralRecord(
                    identifier: name,
                    name: name,
                    symbolName: inferSymbol(name: name, properties: [:]),
                    batteryPercent: nil,
                    sourceLabel: "CoreAudio 蓝牙连接"
                )
            )
        }
        return records
    }

    // MARK: - Private Helpers

    private static func readAudioStringProperty(
        deviceID: AudioDeviceID,
        selector: AudioObjectPropertySelector
    ) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var unmanagedString: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &unmanagedString) { ptr in
            AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, ptr)
        }
        guard status == noErr, let cfStr = unmanagedString?.takeRetainedValue() else {
            return nil
        }
        return cfStr as String
    }

    private static func copyProperties(of entry: io_registry_entry_t) -> [String: Any]? {
        var unmanagedDict: Unmanaged<CFMutableDictionary>?
        let kr = IORegistryEntryCreateCFProperties(entry, &unmanagedDict, kCFAllocatorDefault, 0)
        guard kr == KERN_SUCCESS, let dict = unmanagedDict?.takeRetainedValue() as? [String: Any] else {
            return nil
        }
        return dict
    }

    private static func extractBatteryPercent(from props: [String: Any]) -> Int? {
        let candidateKeys = [
            "BatteryPercent",
            "BatteryPercentSingle",
            "BatteryPercentCase",
            "BatteryPercentLeft",
            "BatteryPercentRight"
        ]
        var values: [Int] = []
        for key in candidateKeys {
            if let num = props[key] as? NSNumber {
                let rawDouble = num.doubleValue
                guard rawDouble.isFinite else { continue }
                let v = Int(min(max(rawDouble, -1.0), 101.0).rounded())
                if v > 0 && v <= 100 {
                    values.append(v)
                } else if key == "BatteryPercent", v == 0, props["BatteryStatusFlags"] != nil {
                    values.append(0)
                }
            }
        }
        return values.first
    }

    private static func inferSymbol(name: String, properties: [String: Any]) -> String {
        let lower = name.lowercased()
        if lower.contains("keyboard") || lower.contains("键盘") || lower.contains("keychron") || lower.contains("hhkb") {
            return "keyboard"
        }
        if lower.contains("trackpad") || lower.contains("触控板") {
            return "rectangle.and.hand.point.up.left"
        }
        if lower.contains("mouse") || lower.contains("鼠标") || lower.contains("mx master") || lower.contains("mx anywhere") {
            return "computermouse"
        }
        if lower.contains("airpods") || lower.contains("headphone") || lower.contains("buds") || lower.contains("耳机") || lower.contains("wh-") || lower.contains("wf-") {
            return "airpodspro"
        }
        if lower.contains("onyx") || lower.contains("speaker") || lower.contains("音箱") || lower.contains("homepod") || lower.contains("bose") || lower.contains("jbl") {
            return "hifispeaker.fill"
        }
        if lower.contains("controller") || lower.contains("gamepad") || lower.contains("dualsense") || lower.contains("xbox") {
            return "gamecontroller"
        }

        if let usage = (properties["PrimaryUsage"] as? NSNumber)?.intValue,
           let usagePage = (properties["PrimaryUsagePage"] as? NSNumber)?.intValue,
           usagePage == 0x01 {
            if usage == 0x06 { return "keyboard" }
            if usage == 0x02 { return "computermouse" }
            if usage == 0x05 { return "gamecontroller" }
        }
        return "dot.radiowaves.left.and.right"
    }

    private static func normalizeDedupKey(identifier: String, name: String) -> String {
        let cleanName = name
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanName.isEmpty {
            return cleanName
        }
        return identifier.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
