import CoreFoundation
import Dispatch
import FormaCore
import Foundation
import os

@_silgen_name("IOHIDEventSystemClientCreate")
private func c_IOHIDEventSystemClientCreate(_ allocator: CFAllocator?) -> Unmanaged<CFTypeRef>?

@_silgen_name("IOHIDEventSystemClientSetMatching")
private func c_IOHIDEventSystemClientSetMatching(_ client: CFTypeRef, _ match: CFDictionary)

@_silgen_name("IOHIDEventSystemClientCopyServices")
private func c_IOHIDEventSystemClientCopyServices(_ client: CFTypeRef) -> Unmanaged<CFArray>?

@_silgen_name("IOHIDServiceClientCopyProperty")
private func c_IOHIDServiceClientCopyProperty(
    _ service: CFTypeRef,
    _ key: CFString
) -> Unmanaged<CFTypeRef>?

/// Exact Apple IOHIDServiceClient.h C ABI:
/// `IOHIDEventRef IOHIDServiceClientCopyEvent(IOHIDServiceClientRef service, int64_t type, CFDictionaryRef matching, IOOptionBits options)`
@_silgen_name("IOHIDServiceClientCopyEvent")
private func c_IOHIDServiceClientCopyEvent(
    _ service: CFTypeRef,
    _ type: Int64,
    _ matching: CFTypeRef?,
    _ options: UInt32
) -> Unmanaged<CFTypeRef>?

@_silgen_name("IOHIDEventGetFloatValue")
private func c_IOHIDEventGetFloatValue(_ event: CFTypeRef, _ field: Int32) -> Double

public struct IOHIDTemperatureSnapshot: Sendable, Equatable {
    public let temperatures: [String: Double]
    public let totalSensorCount: Int

    public init(temperatures: [String: Double], totalSensorCount: Int) {
        self.temperatures = temperatures
        self.totalSensorCount = totalSensorCount
    }
}

private struct CachedHIDTemperatureService {
    let serviceRef: AnyObject
    let productName: String
    let isStorageSensor: Bool
}

private final class HIDQueueMutableState: @unchecked Sendable {
    var clientRef: AnyObject?
    var cachedServices: [CachedHIDTemperatureService]?
}

public final class IOHIDTemperatureReader: Sendable {
    private static let appleVendorUsagePage = 0xFF00
    private static let temperatureSensorUsage = 5
    private static let hidEventTypeTemperature: Int64 = 15
    private static let hidEventFieldTemperatureLevel: Int32 = 0x000F_0000
    private static let queueKey = DispatchSpecificKey<UInt8>()
    private static let queueMarker: UInt8 = 1

    private let ioQueue: DispatchQueue
    private let queueState = HIDQueueMutableState()
    private let closeGenerationLock = OSAllocatedUnfairLock<UInt64>(initialState: 0)

    public init() {
        let queue = DispatchQueue(label: "com.forma.thermal.iohid", qos: .utility)
        queue.setSpecific(key: Self.queueKey, value: Self.queueMarker)
        self.ioQueue = queue
    }

    deinit {
        close()
    }

    public func close() {
        closeGenerationLock.withLock { $0 &+= 1 }
        if DispatchQueue.getSpecific(key: Self.queueKey) == Self.queueMarker {
            queueState.cachedServices = nil
            queueState.clientRef = nil
        } else {
            ioQueue.async { [queueState] in
                queueState.cachedServices = nil
                queueState.clientRef = nil
            }
        }
    }

    public func readTemperatures(storageOnly: Bool = false) -> [String: Double] {
        readSnapshot(storageOnly: storageOnly).temperatures
    }

    public func readSnapshot(storageOnly: Bool = false) -> IOHIDTemperatureSnapshot {
        if DispatchQueue.getSpecific(key: Self.queueKey) == Self.queueMarker {
            return readOnQueue(storageOnly: storageOnly)
        }
        return ioQueue.sync {
            self.readOnQueue(storageOnly: storageOnly)
        }
    }

    private func readOnQueue(storageOnly: Bool) -> IOHIDTemperatureSnapshot {
        let expectedGen = closeGenerationLock.withLock { $0 }

        let services: [CachedHIDTemperatureService]
        if let cached = queueState.cachedServices, !cached.isEmpty {
            services = cached
        } else {
            let clientObject: AnyObject
            if let existing = queueState.clientRef {
                clientObject = existing
            } else {
                guard let created = c_IOHIDEventSystemClientCreate(kCFAllocatorDefault)?.takeRetainedValue() else {
                    return IOHIDTemperatureSnapshot(temperatures: [:], totalSensorCount: 0)
                }
                let matchDict: [String: Int] = [
                    "PrimaryUsagePage": Self.appleVendorUsagePage,
                    "PrimaryUsage": Self.temperatureSensorUsage
                ]
                c_IOHIDEventSystemClientSetMatching(created, matchDict as CFDictionary)
                let obj = created as AnyObject
                queueState.clientRef = obj
                clientObject = obj
            }

            guard let rawServices = c_IOHIDEventSystemClientCopyServices(clientObject as CFTypeRef)?
                .takeRetainedValue() as? [AnyObject]
            else {
                return IOHIDTemperatureSnapshot(temperatures: [:], totalSensorCount: 0)
            }

            var discovered: [CachedHIDTemperatureService] = []
            discovered.reserveCapacity(rawServices.count)

            for service in rawServices {
                if closeGenerationLock.withLock({ $0 }) != expectedGen {
                    queueState.cachedServices = nil
                    queueState.clientRef = nil
                    return IOHIDTemperatureSnapshot(temperatures: [:], totalSensorCount: 0)
                }
                let serviceCF = service as CFTypeRef
                guard let rawProduct = c_IOHIDServiceClientCopyProperty(serviceCF, "Product" as CFString)?
                    .takeRetainedValue() as? String
                else {
                    continue
                }
                let trimmedName = rawProduct.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedName.isEmpty,
                      !ThermalSensorCatalog.isExcludedHIDCalibrationSensor(trimmedName)
                else {
                    continue
                }
                discovered.append(
                    CachedHIDTemperatureService(
                        serviceRef: service,
                        productName: trimmedName,
                        isStorageSensor: ThermalSensorCatalog.isStorageHIDSensorName(trimmedName)
                    )
                )
            }

            queueState.cachedServices = discovered
            services = discovered
        }

        var readings: [String: Double] = [:]
        readings.reserveCapacity(storageOnly ? 2 : services.count)

        for entry in services {
            if closeGenerationLock.withLock({ $0 }) != expectedGen {
                queueState.cachedServices = nil
                queueState.clientRef = nil
                return IOHIDTemperatureSnapshot(temperatures: [:], totalSensorCount: 0)
            }

            // When SMC is online, skip expensive IOHID CopyEvent IPC on all non-storage PMU sensors!
            if storageOnly && !entry.isStorageSensor {
                continue
            }

            guard let event = c_IOHIDServiceClientCopyEvent(
                entry.serviceRef as CFTypeRef,
                Self.hidEventTypeTemperature,
                nil,
                0
            )?.takeRetainedValue() else {
                continue
            }

            let celsius = c_IOHIDEventGetFloatValue(event, Self.hidEventFieldTemperatureLevel)
            guard SMCDataDecoder.isValidCelsius(celsius) else {
                continue
            }
            readings[entry.productName] = celsius
        }

        return IOHIDTemperatureSnapshot(
            temperatures: readings,
            totalSensorCount: services.count
        )
    }
}
