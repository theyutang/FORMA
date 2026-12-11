import FormaCore
import FormaThermal
import Foundation
import Testing

@Suite("SMC Read-Only Struct, Data Decoder & M4 Sensor Catalog")
struct SMCDataDecoderTests {
    @Test("SMCParamStruct matches exact 80-byte AppleSMC kernel ABI layout and read-only selector whitelist")
    func smcStructLayoutAndReadOnlySelectors() {
        #expect(MemoryLayout<SMCParamStruct>.size == SMCParamStruct.expectedByteSize)
        #expect(MemoryLayout<SMCParamStruct>.offset(of: \.key) == 0)
        #expect(MemoryLayout<SMCParamStruct>.offset(of: \.vers) == 4)
        #expect(MemoryLayout<SMCParamStruct>.offset(of: \.pLimitData) == 12)
        #expect(MemoryLayout<SMCParamStruct>.offset(of: \.keyInfo) == 28)
        #expect(MemoryLayout<SMCParamStruct>.offset(of: \.result) == 40)
        #expect(MemoryLayout<SMCParamStruct>.offset(of: \.status) == 41)
        #expect(MemoryLayout<SMCParamStruct>.offset(of: \.data8) == 42)
        #expect(MemoryLayout<SMCParamStruct>.offset(of: \.data32) == 44)
        #expect(MemoryLayout<SMCParamStruct>.offset(of: \.bytes) == 48)

        #expect(SMCReadSelector.isAllowedReadSubcommand(SMCReadSelector.readKey) == true)
        #expect(SMCReadSelector.isAllowedReadSubcommand(SMCReadSelector.getKeyFromIndex) == true)
        #expect(SMCReadSelector.isAllowedReadSubcommand(SMCReadSelector.getKeyInfo) == true)
        // Any non-read subcommand must be strictly rejected by the read-only guard
        for disallowed: UInt8 in [0, 1, 2, 3, 4, 6, 7, 10, 11, 255] {
            #expect(SMCReadSelector.isAllowedReadSubcommand(disallowed) == false)
        }
    }

    @Test("FourCC encoding and decoding round-trips SMC keys and data types")
    func fourCCRoundTrip() {
        for key in ["FNum", "F0Ac", "F0Mn", "F0Mx", "Tp0f", "#KEY", "flt ", "ui8 "] {
            let code = SMCDataDecoder.fourCC(key)
            #expect(SMCDataDecoder.fourCCString(code) == key)
        }
        // Short strings pad trailing spaces to 4 characters
        #expect(SMCDataDecoder.fourCCString(SMCDataDecoder.fourCC("flt")) == "flt ")
    }

    @Test("Decodes real Mac mini M4 SMC flt, sp78, fpe2, ioft, and integer formats accurately")
    func decodesAllSMCNumericFormats() {
        // Apple M4 captured little-endian IEEE 754 'flt ' samples
        let f0Ac = SMCDataDecoder.decodeDouble(dataType: "flt ", bytes: [0x00, 0xE0, 0xE9, 0x44])
        let f0Mn = SMCDataDecoder.decodeDouble(dataType: "flt ", bytes: [0x00, 0x00, 0x7A, 0x44])
        let f0Mx = SMCDataDecoder.decodeDouble(dataType: "flt ", bytes: [0x00, 0x20, 0x99, 0x45])
        let tp0f = SMCDataDecoder.decodeDouble(dataType: "flt ", bytes: [0x00, 0x60, 0x61, 0x42])

        #expect(f0Ac == 1871.0)
        #expect(f0Mn == 1000.0)
        #expect(f0Mx == 4900.0)
        #expect(abs((tp0f ?? 0) - 56.34375) < 0.001)

        // Reject NaN / Infinity in 'flt '
        #expect(SMCDataDecoder.decodeDouble(dataType: "flt ", bytes: [0x00, 0x00, 0xC0, 0x7F]) == nil)
        #expect(SMCDataDecoder.decodeDouble(dataType: "flt ", bytes: [0x00, 0x00, 0x80, 0x7F]) == nil)

        // 'sp78' signed 7.8 big-endian fixed point (e.g. 42.5°C = 0x2A80, -4.5°C = 0xFB80)
        #expect(SMCDataDecoder.decodeDouble(dataType: "sp78", bytes: [0x2A, 0x80]) == 42.5)
        #expect(SMCDataDecoder.decodeDouble(dataType: "sp78", bytes: [0xFB, 0x80]) == -4.5)

        // 'fpe2' unsigned 14.2 big-endian fixed point (e.g. 2000.5 RPM = 8002 = 0x1F42)
        #expect(SMCDataDecoder.decodeDouble(dataType: "fpe2", bytes: [0x1F, 0x42]) == 2000.5)

        // 'ioft' 8-byte little-endian signed 48.16 fixed point (M4 TR1d sample: [56 D5 24 00 00 00 00 00] ≈ 36.83°C)
        let tr1d = SMCDataDecoder.decodeDouble(
            dataType: "ioft",
            bytes: [0x56, 0xD5, 0x24, 0x00, 0x00, 0x00, 0x00, 0x00]
        )
        #expect(abs((tr1d ?? 0) - 36.8333) < 0.01)

        // Unsigned / signed integers & #KEY count
        #expect(SMCDataDecoder.decodeDouble(dataType: "ui8 ", bytes: [0x01]) == 1.0)
        #expect(SMCDataDecoder.decodeDouble(dataType: "ui16", bytes: [0x07, 0xD0]) == 2000.0)
        #expect(SMCDataDecoder.decodeUInt32KeyCount(dataType: "ui32", bytes: [0x00, 0x00, 0x05, 0x59]) == 1369)
        #expect(SMCDataDecoder.decodeDouble(dataType: "si8 ", bytes: [0xFE]) == -2.0)
        #expect(SMCDataDecoder.decodeDouble(dataType: "si16", bytes: [0xFF, 0xEC]) == -20.0)
    }

    @Test("Filters invalid temperatures (<= 5°C or >= 125°C) and excludes M4 static calibration keys while keeping Ta0p")
    func filtersInvalidReadingsAndCalibrationConstants() {
        #expect(SMCDataDecoder.isValidCelsius(0.0) == false)
        #expect(SMCDataDecoder.isValidCelsius(5.0) == false)
        #expect(SMCDataDecoder.isValidCelsius(5.01) == true)
        #expect(SMCDataDecoder.isValidCelsius(52.4) == true)
        #expect(SMCDataDecoder.isValidCelsius(124.99) == true)
        #expect(SMCDataDecoder.isValidCelsius(125.0) == false)
        #expect(SMCDataDecoder.isValidCelsius(255.0) == false)
        #expect(SMCDataDecoder.isValidCelsius(.nan) == false)
        #expect(SMCDataDecoder.isValidCelsius(.infinity) == false)

        let smcMap: [String: Double] = [
            "TCMz": 56.34,
            "Tp01": 48.87,
            "Te05": 47.89,
            "Tg0D": 45.46,
            "TIED": 42.89,
            "TH0a": 34.71,
            "Tm0p": 37.16,
            "TPSP": 36.73,
            "Ta0p": 42.62,   // Real internal airflow sensor -> MUST keep
            "Ta01": 6.20,    // M4 filter alpha constant -> MUST exclude
            "Ta0P": 6.20,    // M4 filter alpha constant -> MUST exclude
            "TR0Z": 51.82,   // Static PMU tcal mirror -> MUST exclude
            "Tz11": 0.00,    // Placeholder 0°C -> MUST exclude
            "ftR1": 255.0    // Sentinel 255 -> MUST exclude
        ]

        let hidMap: [String: Double] = [
            "NAND CH0 temp": 34.00,
            "PMU tcal": 51.82,    // Static calibration -> MUST exclude
            "PMU2 tcal": 51.82,   // Static calibration -> MUST exclude
            "PMU tdie1": 52.44    // Deduplicated when SMC is active
        ]

        let unified = ThermalSensorCatalog.buildUnifiedReadings(
            smcTemperatures: smcMap,
            hidTemperatures: hidMap
        )

        let rawKeys = Set(unified.compactMap(\.rawKey))
        #expect(rawKeys.contains("TCMz"))
        #expect(rawKeys.contains("Tp01"))
        #expect(rawKeys.contains("Te05"))
        #expect(rawKeys.contains("Tg0D"))
        #expect(rawKeys.contains("TIED"))
        #expect(rawKeys.contains("TH0a"))
        #expect(rawKeys.contains("Tm0p"))
        #expect(rawKeys.contains("TPSP"))
        #expect(rawKeys.contains("Ta0p"))
        #expect(rawKeys.contains("NAND CH0 temp"))

        #expect(!rawKeys.contains("Ta01"))
        #expect(!rawKeys.contains("Ta0P"))
        #expect(!rawKeys.contains("TR0Z"))
        #expect(!rawKeys.contains("Tz11"))
        #expect(!rawKeys.contains("PMU tcal"))
        #expect(!rawKeys.contains("PMU2 tcal"))
        #expect(!rawKeys.contains("PMU tdie1"))

        // When SMC is offline (empty), IOHID PMU tdie* / tdev* seamlessly activate as zero-privilege fallback
        let fallbackReadings = ThermalSensorCatalog.buildUnifiedReadings(
            smcTemperatures: [:],
            hidTemperatures: [
                "PMU tdie1": 52.44,
                "PMU tdev1": 46.31,
                "NAND CH0 temp": 34.00,
                "PMU tcal": 51.82
            ]
        )
        #expect(fallbackReadings.count == 3)
        #expect(fallbackReadings.contains { $0.category == .cpu && $0.rawKey == "PMU tdie1" })
        #expect(fallbackReadings.contains { $0.category == .boardAndPower && $0.rawKey == "PMU tdev1" })
        #expect(fallbackReadings.contains { $0.category == .storage && $0.rawKey == "NAND CH0 temp" })
    }
}
