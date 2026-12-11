import FormaCore
import Foundation

public struct DDCVCPReply: Sendable, Equatable {
    public let vcpCode: UInt8
    public let resultCode: UInt8
    public let vcpType: UInt8
    public let maxValue: UInt16
    public let currentValue: UInt16
    public let checksumMatchedStandardSeed: Bool

    public init(
        vcpCode: UInt8,
        resultCode: UInt8,
        vcpType: UInt8,
        maxValue: UInt16,
        currentValue: UInt16,
        checksumMatchedStandardSeed: Bool = true
    ) {
        self.vcpCode = vcpCode
        self.resultCode = resultCode
        self.vcpType = vcpType
        self.maxValue = maxValue
        self.currentValue = currentValue
        self.checksumMatchedStandardSeed = checksumMatchedStandardSeed
    }

    public func isSupported(isContinuous: Bool) -> Bool {
        guard resultCode == 0 else { return false }
        return isContinuous ? maxValue > 0 : true
    }
}

public enum DDCFrameError: Error, Sendable, Equatable {
    case insufficientLength(Int)
    case blankFrame
    case invalidReplyOpcode(UInt8)
    case mismatchedVCPCode(expected: UInt8, actual: UInt8)
    case checksumMismatch(expected: UInt8, actual: UInt8)
}

public enum DDCProtocol {
    public static let chipAddress: UInt32 = 0x37
    public static let subAddress: UInt32 = 0x51
    public static let readOffset: UInt32 = 0x00
    public static let writeAddressWireByte: UInt8 = 0x6E
    public static let hostReplyAddressSeed: UInt8 = 0x50
    public static let replyLength: Int = 11

    public static func xorChecksum(seed: UInt8, bytes: ArraySlice<UInt8>) -> UInt8 {
        bytes.reduce(seed, ^)
    }

    public static func encodeGetVCP(_ code: UInt8) -> [UInt8] {
        var payload: [UInt8] = [0x82, 0x01, code]
        let seed = writeAddressWireByte ^ UInt8(subAddress)
        let checksum = xorChecksum(seed: seed, bytes: payload[0..<payload.count])
        payload.append(checksum)
        return payload
    }

    public static func encodeSetVCP(_ code: UInt8, value: UInt16) -> [UInt8] {
        let highByte = UInt8((value >> 8) & 0xFF)
        let lowByte = UInt8(value & 0xFF)
        var payload: [UInt8] = [0x84, 0x03, code, highByte, lowByte]
        let seed = writeAddressWireByte ^ UInt8(subAddress)
        let checksum = xorChecksum(seed: seed, bytes: payload[0..<payload.count])
        payload.append(checksum)
        return payload
    }

    public static func decodeGetVCPReply(
        _ bytes: [UInt8],
        expectedCode: UInt8
    ) -> Result<DDCVCPReply, DDCFrameError> {
        guard bytes.count >= replyLength else {
            return .failure(.insufficientLength(bytes.count))
        }

        let frame = Array(bytes.prefix(replyLength))
        let allZero = frame.allSatisfy { $0 == 0x00 }
        let allFF = frame.allSatisfy { $0 == 0xFF }
        if allZero || allFF {
            return .failure(.blankFrame)
        }

        let replyOpcode = frame[2]
        guard replyOpcode == 0x02 else {
            return .failure(.invalidReplyOpcode(replyOpcode))
        }

        let actualCode = frame[4]
        guard actualCode == expectedCode else {
            return .failure(.mismatchedVCPCode(expected: expectedCode, actual: actualCode))
        }

        let receivedChecksum = frame[10]
        let standardChecksum = xorChecksum(seed: hostReplyAddressSeed, bytes: frame[0..<10])
        let quirk6FChecksum = xorChecksum(seed: 0x6F, bytes: frame[0..<10])
        let quirk00Checksum = xorChecksum(seed: 0x00, bytes: frame[0..<10])
        let quirkNoSourceChecksum = xorChecksum(seed: hostReplyAddressSeed, bytes: frame[1..<10])

        let validSeeds: [UInt8] = [
            standardChecksum,
            quirk6FChecksum,
            quirk00Checksum,
            quirkNoSourceChecksum
        ]

        guard validSeeds.contains(receivedChecksum) else {
            return .failure(.checksumMismatch(expected: standardChecksum, actual: receivedChecksum))
        }

        let resultCode = frame[3]
        let vcpType = frame[5]
        let maxValue = (UInt16(frame[6]) << 8) | UInt16(frame[7])
        let currentValue = (UInt16(frame[8]) << 8) | UInt16(frame[9])

        return .success(
            DDCVCPReply(
                vcpCode: actualCode,
                resultCode: resultCode,
                vcpType: vcpType,
                maxValue: maxValue,
                currentValue: currentValue,
                checksumMatchedStandardSeed: receivedChecksum == standardChecksum
            )
        )
    }

    public static func normalizedValue(current: UInt16, max: UInt16) -> Double {
        guard max > 0 else { return 0 }
        let clamped = min(current, max)
        return Double(clamped) / Double(max)
    }

    public static func rawValue(fromNormalized normalized: Double, max: UInt16) -> UInt16 {
        let safeMax = max > 0 ? max : 100
        let clamped = min(Swift.max(normalized, 0.0), 1.0)
        return UInt16((clamped * Double(safeMax)).rounded())
    }
}
