import Foundation

public enum SMCDataDecoder {
    public static let minimumValidCelsius: Double = 5.0
    public static let maximumValidCelsius: Double = 125.0
    public static let supportedTemperatureDataTypes: Set<String> = ["flt ", "sp78", "ioft"]

    /// Greatest IEEE-754 `Double` strictly less than `2^63`, safe for lossless `Int(double)` conversion without `SIGILL`.
    private static let maxExactIntConvertibleDouble: Double = Double(Int.max).nextDown
    private static let minExactIntConvertibleDouble: Double = Double(Int.min)

    public static func fourCC(_ text: String) -> UInt32 {
        var result: UInt32 = 0
        var count = 0
        for byte in text.utf8.prefix(4) {
            result = (result << 8) | UInt32(byte)
            count += 1
        }
        while count < 4 {
            result = (result << 8) | 0x20
            count += 1
        }
        return result
    }

    public static func fourCCString(_ code: UInt32) -> String {
        let bytes: [UInt8] = [
            UInt8((code >> 24) & 0xFF),
            UInt8((code >> 16) & 0xFF),
            UInt8((code >> 8) & 0xFF),
            UInt8(code & 0xFF)
        ]
        if bytes.allSatisfy({ $0 >= 0x20 && $0 <= 0x7E }),
           let ascii = String(bytes: bytes, encoding: .ascii) {
            return ascii
        }
        return String(format: "0x%08X", code)
    }

    public static func isSupportedTemperatureDataType(_ dataType: String) -> Bool {
        supportedTemperatureDataTypes.contains(dataType)
    }

    /// Safely clamps any `Double` (including `3.4e38`, `1e20`, `-1e20`, `NaN`, `±Inf`) into `[minBound, maxBound]`
    /// without ever triggering Swift's `Double -> Int` overflow trap (`SIGILL`), even when `maxBound == Int.max`.
    public static func safeClampedInt(_ value: Double, min minBound: Int, max maxBound: Int) -> Int {
        let effectiveMax = Swift.max(minBound, maxBound)
        guard value.isFinite else {
            return effectiveMax
        }

        let rounded = value.rounded()
        if rounded >= maxExactIntConvertibleDouble {
            return effectiveMax
        }
        if rounded <= minExactIntConvertibleDouble {
            return minBound
        }

        let converted = Int(rounded)
        if converted < minBound {
            return minBound
        }
        if converted > effectiveMax {
            return effectiveMax
        }
        return converted
    }

    /// Validates that `value` is finite and within `range` (allowing rounding tolerance `< 0.5`) before converting to `Int`.
    /// Rejects corrupt extreme floats such as `3.4e38` or negative numbers with `nil` instead of trapping or fabricating bounds.
    public static func safeIntInRange(_ value: Double, range: ClosedRange<Int>) -> Int? {
        guard value.isFinite else { return nil }
        let rounded = value.rounded()
        let lowerDouble = Double(range.lowerBound)
        let upperDouble = (range.upperBound == Int.max)
            ? maxExactIntConvertibleDouble
            : Double(range.upperBound)

        guard rounded >= lowerDouble,
              rounded <= upperDouble,
              rounded <= maxExactIntConvertibleDouble,
              rounded >= minExactIntConvertibleDouble
        else {
            return nil
        }

        let converted = Int(rounded)
        return range.contains(converted) ? converted : nil
    }

    public static func decodeDouble(dataType: String, bytes: [UInt8]) -> Double? {
        switch dataType {
        case "flt ":
            guard bytes.count >= 4 else { return nil }
            let bits = UInt32(bytes[0])
                | (UInt32(bytes[1]) << 8)
                | (UInt32(bytes[2]) << 16)
                | (UInt32(bytes[3]) << 24)
            let value = Float(bitPattern: bits)
            guard value.isFinite else { return nil }
            return Double(value)

        case "sp78":
            guard bytes.count >= 2 else { return nil }
            let raw = Int16(bitPattern: (UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
            return Double(raw) / 256.0

        case "fpe2":
            guard bytes.count >= 2 else { return nil }
            let raw = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
            return Double(raw) / 4.0

        case "ioft":
            guard bytes.count >= 8 else { return nil }
            var raw: UInt64 = 0
            for idx in 0..<8 {
                raw |= UInt64(bytes[idx]) << (idx * 8)
            }
            return Double(Int64(bitPattern: raw)) / 65536.0

        case "ui8 ", "hex_", "flag":
            guard bytes.count >= 1 else { return nil }
            return Double(bytes[0])

        case "ui16":
            guard bytes.count >= 2 else { return nil }
            let raw = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
            return Double(raw)

        case "ui32":
            guard bytes.count >= 4 else { return nil }
            let raw = (UInt32(bytes[0]) << 24)
                | (UInt32(bytes[1]) << 16)
                | (UInt32(bytes[2]) << 8)
                | UInt32(bytes[3])
            return Double(raw)

        case "si8 ":
            guard bytes.count >= 1 else { return nil }
            return Double(Int8(bitPattern: bytes[0]))

        case "si16":
            guard bytes.count >= 2 else { return nil }
            let raw = Int16(bitPattern: (UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
            return Double(raw)

        default:
            return nil
        }
    }

    public static func decodeUInt32KeyCount(dataType: String, bytes: [UInt8]) -> Int? {
        if bytes.count >= 4, dataType == "ui32" {
            let bigEndian = Int(
                (UInt32(bytes[0]) << 24)
                    | (UInt32(bytes[1]) << 16)
                    | (UInt32(bytes[2]) << 8)
                    | UInt32(bytes[3])
            )
            if bigEndian > 0 && bigEndian <= 32_768 {
                return bigEndian
            }
            let littleEndian = Int(
                UInt32(bytes[0])
                    | (UInt32(bytes[1]) << 8)
                    | (UInt32(bytes[2]) << 16)
                    | (UInt32(bytes[3]) << 24)
            )
            if littleEndian > 0 && littleEndian <= 32_768 {
                return littleEndian
            }
        }

        if let decoded = decodeDouble(dataType: dataType, bytes: bytes),
           let safeCount = safeIntInRange(decoded, range: 1...32_768) {
            return safeCount
        }
        return nil
    }

    public static func isValidCelsius(_ value: Double) -> Bool {
        value.isFinite && value > minimumValidCelsius && value < maximumValidCelsius
    }

    /// Encodes a numeric value into raw AppleSMC write bytes matching the target key's `dataType` and `dataSize`.
    /// Used exclusively by `FormaThermalHelper` for `F{i}Md` (`ui8 `), `F{i}Tg` (`flt ` / `fpe2`), and legacy `Ftst` (`ui8 `).
    public static func encodeWriteBytes(value: Double, dataType: String, dataSize: UInt32) -> [UInt8]? {
        guard value.isFinite else { return nil }
        switch dataType {
        case "flt ":
            guard dataSize == 4 else { return nil }
            let floatVal = Float(value)
            guard floatVal.isFinite else { return nil }
            let bits = floatVal.bitPattern
            return [
                UInt8(bits & 0xFF),
                UInt8((bits >> 8) & 0xFF),
                UInt8((bits >> 16) & 0xFF),
                UInt8((bits >> 24) & 0xFF)
            ]

        case "fpe2":
            guard dataSize == 2 else { return nil }
            guard let scaled = safeIntInRange(value * 4.0, range: 0...Int(UInt16.max)) else {
                return nil
            }
            let raw = UInt16(scaled)
            return [
                UInt8((raw >> 8) & 0xFF),
                UInt8(raw & 0xFF)
            ]

        case "ui8 ", "flag", "hex_":
            guard dataSize == 1,
                  let byteInt = safeIntInRange(value, range: 0...Int(UInt8.max))
            else {
                return nil
            }
            return [UInt8(byteInt)]

        case "ui16":
            guard dataSize == 2,
                  let wordInt = safeIntInRange(value, range: 0...Int(UInt16.max))
            else {
                return nil
            }
            let raw = UInt16(wordInt)
            return [
                UInt8((raw >> 8) & 0xFF),
                UInt8(raw & 0xFF)
            ]

        default:
            return nil
        }
    }
}
