import CoreFoundation
import CoreGraphics
import FormaCore
import Foundation
import IOKit

@_silgen_name("IOAVServiceCreate")
private func c_IOAVServiceCreate(_ allocator: CFAllocator?) -> Unmanaged<CFTypeRef>?

@_silgen_name("IOAVServiceCreateWithService")
private func c_IOAVServiceCreateWithService(
    _ allocator: CFAllocator?,
    _ service: io_service_t
) -> Unmanaged<CFTypeRef>?

@_silgen_name("IOAVServiceReadI2C")
private func c_IOAVServiceReadI2C(
    _ service: CFTypeRef,
    _ chipAddress: UInt32,
    _ offset: UInt32,
    _ outputBuffer: UnsafeMutablePointer<UInt8>,
    _ outputBufferSize: UInt32
) -> IOReturn

@_silgen_name("IOAVServiceWriteI2C")
private func c_IOAVServiceWriteI2C(
    _ service: CFTypeRef,
    _ chipAddress: UInt32,
    _ dataAddress: UInt32,
    _ inputBuffer: UnsafeMutablePointer<UInt8>,
    _ inputBufferSize: UInt32
) -> IOReturn

public protocol DDCTransport: Sendable {
    func refreshServiceMap(externalDisplayIDs: [UInt32]) async
    func hasMatchedService(for displayID: UInt32) async -> Bool
    func readVCP(_ code: VCPFeatureCode, for displayID: UInt32) async throws -> DDCVCPReply
    func writeVCP(_ code: VCPFeatureCode, rawValue: UInt16, for displayID: UInt32) async throws
}

public final class IOAVServiceHandle: @unchecked Sendable {
    public let ref: AnyObject
    public let registryPath: String
    public let externalPipeIndex: Int?

    public init(ref: AnyObject, registryPath: String, externalPipeIndex: Int?) {
        self.ref = ref
        self.registryPath = registryPath
        self.externalPipeIndex = externalPipeIndex
    }
}

public struct FramebufferDescriptor: Sendable {
    public let externalPipeIndex: Int?
    public let vendorID: UInt32?
    public let productID: UInt32?
    public let serialNumber: UInt32?

    public init(
        externalPipeIndex: Int?,
        vendorID: UInt32? = nil,
        productID: UInt32? = nil,
        serialNumber: UInt32? = nil
    ) {
        self.externalPipeIndex = externalPipeIndex
        self.vendorID = vendorID
        self.productID = productID
        self.serialNumber = serialNumber
    }
}

public struct IOAVLowLevelBackend: Sendable {
    public var discoverExternalServices: @Sendable () -> [IOAVServiceHandle]
    public var discoverFramebuffers: @Sendable () -> [FramebufferDescriptor]
    public var createDefaultService: @Sendable () -> IOAVServiceHandle?
    public var writeI2C: @Sendable (IOAVServiceHandle, UInt32, UInt32, [UInt8]) -> IOReturn
    public var readI2C: @Sendable (IOAVServiceHandle, UInt32, UInt32, Int) -> (IOReturn, [UInt8])

    public init(
        discoverExternalServices: @escaping @Sendable () -> [IOAVServiceHandle],
        discoverFramebuffers: @escaping @Sendable () -> [FramebufferDescriptor],
        createDefaultService: @escaping @Sendable () -> IOAVServiceHandle?,
        writeI2C: @escaping @Sendable (IOAVServiceHandle, UInt32, UInt32, [UInt8]) -> IOReturn,
        readI2C: @escaping @Sendable (IOAVServiceHandle, UInt32, UInt32, Int) -> (IOReturn, [UInt8])
    ) {
        self.discoverExternalServices = discoverExternalServices
        self.discoverFramebuffers = discoverFramebuffers
        self.createDefaultService = createDefaultService
        self.writeI2C = writeI2C
        self.readI2C = readI2C
    }

    public static let live = IOAVLowLevelBackend(
        discoverExternalServices: { IOAVServiceTransport.discoverExternalAVServices() },
        discoverFramebuffers: { IOAVServiceTransport.discoverFramebufferDescriptors() },
        createDefaultService: {
            guard let ref = c_IOAVServiceCreate(kCFAllocatorDefault)?.takeRetainedValue() else {
                return nil
            }
            return IOAVServiceHandle(
                ref: ref,
                registryPath: "IOAVServiceCreate(default)",
                externalPipeIndex: 0
            )
        },
        writeI2C: { handle, chipAddress, subAddress, packet in
            var mutablePacket = packet
            return mutablePacket.withUnsafeMutableBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return kIOReturnBadArgument }
                return c_IOAVServiceWriteI2C(
                    handle.ref as CFTypeRef,
                    chipAddress,
                    subAddress,
                    base,
                    UInt32(buffer.count)
                )
            }
        },
        readI2C: { handle, chipAddress, offset, length in
            var replyBytes = [UInt8](repeating: 0, count: length)
            let status = replyBytes.withUnsafeMutableBufferPointer { buffer -> IOReturn in
                guard let base = buffer.baseAddress else { return kIOReturnBadArgument }
                return c_IOAVServiceReadI2C(
                    handle.ref as CFTypeRef,
                    chipAddress,
                    offset,
                    base,
                    UInt32(buffer.count)
                )
            }
            return (status, replyBytes)
        }
    )
}

public actor IOAVServiceTransport: DDCTransport {
    private var serviceByDisplayID: [UInt32: IOAVServiceHandle] = [:]
    private var knownExternalDisplayIDs: [UInt32] = []
    private var lastTransactionAt: [UInt32: ContinuousClock.Instant] = [:]

    private let minInterCommandDelay: Duration
    private let readReplyDelay: Duration
    private let maxAttempts: Int
    private let backend: IOAVLowLevelBackend

    public init(
        minInterCommandDelay: Duration = .milliseconds(50),
        readReplyDelay: Duration = .milliseconds(45),
        maxAttempts: Int = 3,
        backend: IOAVLowLevelBackend = .live
    ) {
        self.minInterCommandDelay = minInterCommandDelay
        self.readReplyDelay = readReplyDelay
        self.maxAttempts = max(1, maxAttempts)
        self.backend = backend
    }

    public static func isStaleServiceError(_ status: IOReturn) -> Bool {
        status == kIOReturnNotReady
            || status == kIOReturnNoDevice
            || status == kIOReturnIPCError
            || status == kIOReturnOffline
            || status == kIOReturnNotAttached
            || status == kIOReturnNotOpen
    }

    public func refreshServiceMap(externalDisplayIDs: [UInt32]) async {
        knownExternalDisplayIDs = externalDisplayIDs
        guard !externalDisplayIDs.isEmpty else {
            serviceByDisplayID.removeAll()
            return
        }

        let candidates = backend.discoverExternalServices()
        let framebuffers = backend.discoverFramebuffers()
        var mapped: [UInt32: IOAVServiceHandle] = [:]
        var usedIndices = Set<Int>()

        // Pass 1: Match CGDirectDisplayID -> Framebuffer EDID IDs -> dispext<N> pipe index
        for displayID in externalDisplayIDs {
            let cgVendor = CGDisplayVendorNumber(displayID)
            let cgModel = CGDisplayModelNumber(displayID)
            let cgSerial = CGDisplaySerialNumber(displayID)

            if let fbMatch = framebuffers.first(where: { fb in
                guard let pipe = fb.externalPipeIndex else { return false }
                let modelMatches = fb.productID == cgModel && cgModel != 0
                let vendorMatches = fb.vendorID == nil || fb.vendorID == cgVendor
                let serialMatches = cgSerial == 0 || fb.serialNumber == nil || fb.serialNumber == cgSerial
                return modelMatches && vendorMatches && serialMatches && pipe >= 0
            }),
               let targetPipe = fbMatch.externalPipeIndex,
               let candidateIndex = candidates.enumerated().first(where: { idx, handle in
                   !usedIndices.contains(idx) && handle.externalPipeIndex == targetPipe
               })?.offset {
                mapped[displayID] = candidates[candidateIndex]
                usedIndices.insert(candidateIndex)
            }
        }

        // Pass 2: Deterministic ordered assignment for remaining external displays and external DCP proxies
        for displayID in externalDisplayIDs where mapped[displayID] == nil {
            if let nextIndex = candidates.indices.first(where: { !usedIndices.contains($0) }) {
                mapped[displayID] = candidates[nextIndex]
                usedIndices.insert(nextIndex)
            }
        }

        // Pass 3: Single external display fallback using default IOAVServiceCreate
        if mapped.isEmpty, externalDisplayIDs.count == 1,
           let defaultHandle = backend.createDefaultService() {
            mapped[externalDisplayIDs[0]] = defaultHandle
        }

        serviceByDisplayID = mapped
        FormaLogger.display.info(
            "Mapped \(mapped.count)/\(externalDisplayIDs.count) external display(s) to IOAVService"
        )
    }

    public func hasMatchedService(for displayID: UInt32) async -> Bool {
        serviceByDisplayID[displayID] != nil
    }

    public func readVCP(_ code: VCPFeatureCode, for displayID: UInt32) async throws -> DDCVCPReply {
        if serviceByDisplayID[displayID] == nil, !knownExternalDisplayIDs.isEmpty {
            await refreshServiceMap(externalDisplayIDs: knownExternalDisplayIDs)
        }
        guard serviceByDisplayID[displayID] != nil else {
            throw FormaError.capabilityUnsupported("显示器 #\(displayID) 未匹配到可用 DCPAVServiceProxy 通道")
        }

        let packet = DDCProtocol.encodeGetVCP(code.rawValue)
        var didRebindOnError = false
        var lastError: FormaError = .hardwareIOFailed(
            component: "DDC",
            code: -1,
            message: "未知 DDC 读取错误"
        )

        for attempt in 0..<maxAttempts {
            try Task.checkCancellation()
            try await waitMinimumSpacing(for: displayID)

            guard let currentHandle = serviceByDisplayID[displayID] else {
                throw lastError
            }

            let writeStatus = backend.writeI2C(
                currentHandle,
                DDCProtocol.chipAddress,
                DDCProtocol.subAddress,
                packet
            )

            if writeStatus != kIOReturnSuccess {
                lastTransactionAt[displayID] = ContinuousClock.now
                lastError = .hardwareIOFailed(
                    component: "DDC-WriteGet(\(code.hexText))",
                    code: writeStatus,
                    message: "IOAVServiceWriteI2C 返回 \(String(format: "0x%08X", UInt32(bitPattern: writeStatus)))"
                )
                if !didRebindOnError, Self.isStaleServiceError(writeStatus) {
                    didRebindOnError = true
                    FormaLogger.display.warning("IOAVService stale on readVCP write (\(writeStatus)); refreshing map")
                    await refreshServiceMap(externalDisplayIDs: rebindTargetIDs(including: displayID))
                }
            } else {
                try await Task.sleep(for: readReplyDelay)

                let (readStatus, replyBytes) = backend.readI2C(
                    currentHandle,
                    DDCProtocol.chipAddress,
                    DDCProtocol.readOffset,
                    DDCProtocol.replyLength
                )
                lastTransactionAt[displayID] = ContinuousClock.now

                if readStatus == kIOReturnSuccess {
                    switch DDCProtocol.decodeGetVCPReply(replyBytes, expectedCode: code.rawValue) {
                    case let .success(reply):
                        return reply
                    case let .failure(frameError):
                        lastError = .hardwareIOFailed(
                            component: "DDC-Decode(\(code.hexText))",
                            code: -2,
                            message: "\(frameError)"
                        )
                    }
                } else {
                    lastError = .hardwareIOFailed(
                        component: "DDC-Read(\(code.hexText))",
                        code: readStatus,
                        message: "IOAVServiceReadI2C 返回 \(String(format: "0x%08X", UInt32(bitPattern: readStatus)))"
                    )
                    if !didRebindOnError, Self.isStaleServiceError(readStatus) {
                        didRebindOnError = true
                        FormaLogger.display.warning("IOAVService stale on readVCP read (\(readStatus)); refreshing map")
                        await refreshServiceMap(externalDisplayIDs: rebindTargetIDs(including: displayID))
                    }
                }
            }

            if attempt + 1 < maxAttempts {
                try await Task.sleep(for: .milliseconds(40 * (attempt + 1)))
            }
        }

        throw lastError
    }

    public func writeVCP(_ code: VCPFeatureCode, rawValue: UInt16, for displayID: UInt32) async throws {
        if serviceByDisplayID[displayID] == nil, !knownExternalDisplayIDs.isEmpty {
            await refreshServiceMap(externalDisplayIDs: knownExternalDisplayIDs)
        }
        guard serviceByDisplayID[displayID] != nil else {
            throw FormaError.capabilityUnsupported("显示器 #\(displayID) 未匹配到可用 DCPAVServiceProxy 通道")
        }

        let packet = DDCProtocol.encodeSetVCP(code.rawValue, value: rawValue)
        var didRebindOnError = false
        var lastStatus: IOReturn = kIOReturnError

        for attempt in 0..<maxAttempts {
            try Task.checkCancellation()
            try await waitMinimumSpacing(for: displayID)

            guard let currentHandle = serviceByDisplayID[displayID] else {
                break
            }

            let status = backend.writeI2C(
                currentHandle,
                DDCProtocol.chipAddress,
                DDCProtocol.subAddress,
                packet
            )
            lastTransactionAt[displayID] = ContinuousClock.now

            if status == kIOReturnSuccess {
                return
            }

            lastStatus = status
            if !didRebindOnError, Self.isStaleServiceError(status) {
                didRebindOnError = true
                FormaLogger.display.warning("IOAVService stale on writeVCP (\(status)); refreshing map")
                await refreshServiceMap(externalDisplayIDs: rebindTargetIDs(including: displayID))
            }

            if attempt + 1 < maxAttempts {
                try await Task.sleep(for: .milliseconds(35 * (attempt + 1)))
            }
        }

        throw FormaError.hardwareIOFailed(
            component: "DDC-Set(\(code.hexText))",
            code: lastStatus,
            message: "IOAVServiceWriteI2C 连续重试失败 (\(String(format: "0x%08X", UInt32(bitPattern: lastStatus))))"
        )
    }

    private func rebindTargetIDs(including displayID: UInt32) -> [UInt32] {
        if knownExternalDisplayIDs.contains(displayID) {
            return knownExternalDisplayIDs
        }
        return knownExternalDisplayIDs + [displayID]
    }

    private func waitMinimumSpacing(for displayID: UInt32) async throws {
        guard let last = lastTransactionAt[displayID] else { return }
        let elapsed = last.duration(to: ContinuousClock.now)
        if elapsed < minInterCommandDelay {
            try await Task.sleep(for: minInterCommandDelay - elapsed)
        }
    }

    // MARK: - IORegistry Discovery Helpers

    static func discoverExternalAVServices() -> [IOAVServiceHandle] {
        guard let matching = IOServiceMatching("DCPAVServiceProxy") else {
            return []
        }

        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }

        var handles: [IOAVServiceHandle] = []
        while case let service = IOIteratorNext(iterator), service != IO_OBJECT_NULL {
            defer { IOObjectRelease(service) }

            let path = registryPath(for: service)
            let location = stringProperty(named: "Location", on: service)
            if location == "Embedded" {
                continue
            }
            if path.contains("disp0:") && !path.contains("dispext") {
                continue
            }

            guard let avRef = c_IOAVServiceCreateWithService(kCFAllocatorDefault, service)?.takeRetainedValue() else {
                continue
            }

            let pipeIndex = parseExternalPipeIndex(from: path)
            handles.append(
                IOAVServiceHandle(
                    ref: avRef,
                    registryPath: path,
                    externalPipeIndex: pipeIndex
                )
            )
        }

        return handles.sorted { lhs, rhs in
            (lhs.externalPipeIndex ?? 99) < (rhs.externalPipeIndex ?? 99)
        }
    }

    static func discoverFramebufferDescriptors() -> [FramebufferDescriptor] {
        let classNames = ["IOMobileFramebufferShim", "AppleCLCD2"]
        var descriptors: [FramebufferDescriptor] = []

        for className in classNames {
            guard let matching = IOServiceMatching(className) else { continue }
            var iterator: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
                continue
            }
            defer { IOObjectRelease(iterator) }

            while case let entry = IOIteratorNext(iterator), entry != IO_OBJECT_NULL {
                defer { IOObjectRelease(entry) }

                var rawProps: Unmanaged<CFMutableDictionary>?
                guard IORegistryEntryCreateCFProperties(entry, &rawProps, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                      let dict = rawProps?.takeRetainedValue() as? [String: Any]
                else {
                    continue
                }

                if let externalFlag = dict["External"] as? Bool, !externalFlag {
                    continue
                }

                let path = registryPath(for: entry)
                let pipeIndex = parseExternalPipeIndex(from: path)

                let displayAttrs = dict["DisplayAttributes"] as? [String: Any]
                let productAttrs = displayAttrs?["ProductAttributes"] as? [String: Any]

                let vendorID = (productAttrs?["LegacyManufacturerID"] as? NSNumber)?.uint32Value
                let productID = (productAttrs?["ProductID"] as? NSNumber)?.uint32Value
                let serialNumber = (productAttrs?["SerialNumber"] as? NSNumber)?.uint32Value

                descriptors.append(
                    FramebufferDescriptor(
                        externalPipeIndex: pipeIndex,
                        vendorID: vendorID,
                        productID: productID,
                        serialNumber: serialNumber
                    )
                )
            }
        }

        return descriptors
    }

    private static func registryPath(for entry: io_registry_entry_t) -> String {
        var buffer = [CChar](repeating: 0, count: 512)
        let result = IORegistryEntryGetPath(entry, kIOServicePlane, &buffer)
        guard result == KERN_SUCCESS else { return "" }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func stringProperty(named key: String, on entry: io_registry_entry_t) -> String? {
        if let value = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String {
            return value
        }
        var parent: io_registry_entry_t = 0
        if IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent) == KERN_SUCCESS, parent != IO_OBJECT_NULL {
            defer { IOObjectRelease(parent) }
            if let value = IORegistryEntryCreateCFProperty(parent, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String {
                return value
            }
        }
        return nil
    }

    static func parseExternalPipeIndex(from path: String) -> Int? {
        guard let range = path.range(of: "dispext") else { return nil }
        let suffix = path[range.upperBound...]
        let digits = suffix.prefix { $0.isNumber }
        guard !digits.isEmpty else { return nil }
        return Int(digits)
    }
}
