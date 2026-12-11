import FormaCore
import Foundation

public enum ThermalSensorCatalog {
    // Verified on Apple Silicon M-series (e.g. Apple M4): instantaneous core sensors mapped directly to SMC ftP*/ftE*/ftG*
    private static let primaryCPUSMCKeys: Set<String> = [
        "TCMz", "TCMb",
        "Tp01", "Tp05", "Tp09", "Tp0D", "Tp0V", "Tp0Y", "Tp0b", "Tp0e", "Tp1B", "Tp1F", "Tp1R",
        "Te05", "Te09", "Te0H", "Te0S",
        "TC0P", "TC0D", "TC0E", "TC0F"
    ]

    private static let primaryGPUSMCKeys: Set<String> = [
        "Tg0D", "Tg0H", "Tg0L", "Tg0P", "Tg0V", "Tg0Y", "Tg0e", "Tg0k", "Tg0n",
        "TG0P", "TG0D"
    ]

    private static let primarySoCSMCKeys: Set<String> = [
        "TIED", "TSCD", "TfC0", "TfC1", "TPDX", "TRDX", "TR1d", "Ts02", "Ts0M", "Ts0U"
    ]

    /// Excludes static factory calibration constants & non-temperature filter coefficients verified on M4:
    /// - `TR0Z`: mirrors PMU `tcal` static calibration constant (fixed 51.82°C)
    /// - `Ta0[0-9A-Z]`: M4 fan thermal filter alpha constants (fixed 0.00 / 6.20), while preserving real airflow key `Ta0p`
    public static func isExcludedSMCCalibrationKey(_ key: String) -> Bool {
        if key == "TR0Z" {
            return true
        }
        if key.count == 4, key.hasPrefix("Ta0") {
            let fourth = key.utf8[key.utf8.index(key.utf8.startIndex, offsetBy: 3)]
            let isUppercaseOrDigit = (fourth >= 0x30 && fourth <= 0x39) || (fourth >= 0x41 && fourth <= 0x5A)
            if isUppercaseOrDigit {
                return true
            }
        }
        return false
    }

    /// Excludes static PMU factory calibration constants (`PMU tcal`, `PMU2 tcal` fixed at 51.82°C)
    public static func isExcludedHIDCalibrationSensor(_ productName: String) -> Bool {
        productName.localizedCaseInsensitiveContains("tcal")
    }

    public static func isStorageHIDSensorName(_ productName: String) -> Bool {
        let lower = productName.lowercased()
        return lower.contains("nand") || lower.contains("ssd")
    }

    public static func buildUnifiedReadings(
        smcTemperatures: [String: Double],
        hidTemperatures: [String: Double]
    ) -> [ThermalSensorReading] {
        var results: [ThermalSensorReading] = []
        results.reserveCapacity(smcTemperatures.count + hidTemperatures.count)

        let hasSMCTemperatures = !smcTemperatures.isEmpty

        for (key, celsius) in smcTemperatures {
            guard SMCDataDecoder.isValidCelsius(celsius),
                  !isExcludedSMCCalibrationKey(key)
            else {
                continue
            }
            let spec = classifySMCKey(key)
            results.append(
                ThermalSensorReading(
                    id: "smc:\(key)",
                    label: spec.label,
                    celsius: celsius,
                    category: spec.category,
                    source: .smc,
                    rawKey: key,
                    isPrimaryRepresentative: spec.isPrimary
                )
            )
        }

        for (product, celsius) in hidTemperatures {
            guard SMCDataDecoder.isValidCelsius(celsius),
                  !isExcludedHIDCalibrationSensor(product)
            else {
                continue
            }
            guard let spec = classifyHIDSensor(product, smcActive: hasSMCTemperatures) else {
                continue
            }
            results.append(
                ThermalSensorReading(
                    id: "hid:\(product)",
                    label: spec.label,
                    celsius: celsius,
                    category: spec.category,
                    source: .iohid,
                    rawKey: product,
                    isPrimaryRepresentative: spec.isPrimary
                )
            )
        }

        results.sort { lhs, rhs in
            if lhs.category != rhs.category {
                return categorySortRank(lhs.category) < categorySortRank(rhs.category)
            }
            if lhs.isPrimaryRepresentative != rhs.isPrimaryRepresentative {
                return lhs.isPrimaryRepresentative
            }
            return (lhs.rawKey ?? lhs.id).localizedStandardCompare(rhs.rawKey ?? rhs.id) == .orderedAscending
        }

        return results
    }

    private struct SensorSpec {
        let category: ThermalSensorCategory
        let label: String
        let isPrimary: Bool
    }

    private static func classifySMCKey(_ key: String) -> SensorSpec {
        // Internal PSU keys (TPS* / TpS*) must be checked BEFORE generic CPU P-core prefix 'Tp*'
        if key.hasPrefix("TPS") || key.hasPrefix("TpS") {
            return SensorSpec(category: .boardAndPower, label: "内置电源模块 (\(key))", isPrimary: true)
        }

        // 1. CPU Performance / Efficiency / Cluster Max
        if key == "TCMz" {
            return SensorSpec(category: .cpu, label: "CPU 峰值核心簇 (TCMz)", isPrimary: true)
        }
        if key == "TCMb" {
            return SensorSpec(category: .cpu, label: "CPU 集群热偶 (TCMb)", isPrimary: true)
        }
        if key.hasPrefix("Tp") {
            let suffix = String(key.dropFirst(2))
            return SensorSpec(
                category: .cpu,
                label: "CPU 性能核探头 \(suffix) (\(key))",
                isPrimary: primaryCPUSMCKeys.contains(key)
            )
        }
        if key.hasPrefix("Te") {
            let suffix = String(key.dropFirst(2))
            return SensorSpec(
                category: .cpu,
                label: "CPU 能效核探头 \(suffix) (\(key))",
                isPrimary: primaryCPUSMCKeys.contains(key)
            )
        }
        if key.hasPrefix("TC") || key.hasPrefix("Tc") {
            return SensorSpec(
                category: .cpu,
                label: "CPU 核心探头 (\(key))",
                isPrimary: primaryCPUSMCKeys.contains(key)
            )
        }

        // 2. GPU Cores
        if key.hasPrefix("Tg") || key.hasPrefix("TG") {
            let suffix = String(key.dropFirst(2))
            return SensorSpec(
                category: .gpu,
                label: "GPU 图形核探头 \(suffix) (\(key))",
                isPrimary: primaryGPUSMCKeys.contains(key)
            )
        }

        // 3. SSD / NAND Flash
        if key.hasPrefix("TH") || key.hasPrefix("TN") {
            let suffix = String(key.dropFirst(2))
            return SensorSpec(
                category: .storage,
                label: "SSD 闪存颗粒 \(suffix) (\(key))",
                isPrimary: true
            )
        }

        // 4. Mainboard, Internal PSU, VRM, Wireless & Airflow
        if key.hasPrefix("Tm") || key.hasPrefix("TM0") {
            return SensorSpec(category: .boardAndPower, label: "主机板测温点 (\(key))", isPrimary: true)
        }
        if key == "TMVR" || key == "TUVR" {
            return SensorSpec(category: .boardAndPower, label: "核心供电稳压 VRM (\(key))", isPrimary: true)
        }
        if key == "TVA0" {
            return SensorSpec(category: .boardAndPower, label: "进风环境参考 (\(key))", isPrimary: true)
        }
        if key.hasPrefix("TV") {
            return SensorSpec(category: .boardAndPower, label: "主板供电相 (\(key))", isPrimary: true)
        }
        if key.hasPrefix("TW") {
            return SensorSpec(category: .boardAndPower, label: "无线网络模块 Wi-Fi/BT (\(key))", isPrimary: true)
        }
        if key.hasPrefix("TT") {
            return SensorSpec(category: .boardAndPower, label: "雷雳 / 接口桥接区 (\(key))", isPrimary: true)
        }
        if key == "Ta0p" || key == "TaLP" || key == "TaSP" || key.hasPrefix("TA") {
            return SensorSpec(category: .boardAndPower, label: "机身内部风道 (\(key))", isPrimary: true)
        }
        if key.hasPrefix("TB") {
            return SensorSpec(category: .boardAndPower, label: "供电与主板区 (\(key))", isPrimary: true)
        }

        // 5. SoC Die, SLC Cache, Package Die & Unified Memory
        if key == "TIED" {
            return SensorSpec(category: .soc, label: "SoC 互联裸片 (TIED)", isPrimary: true)
        }
        if key == "TSCD" {
            return SensorSpec(category: .soc, label: "SoC 系统控制裸片 (TSCD)", isPrimary: true)
        }
        if key.hasPrefix("TfC") {
            return SensorSpec(category: .soc, label: "SoC 系统缓存 SLC (\(key))", isPrimary: true)
        }
        if key == "TPDX" {
            return SensorSpec(category: .soc, label: "SoC 封装峰值 (TPDX)", isPrimary: true)
        }
        if key.hasPrefix("TPD") {
            return SensorSpec(category: .soc, label: "SoC 封装探头 (\(key))", isPrimary: false)
        }
        if key == "TRDX" {
            return SensorSpec(category: .soc, label: "统一内存裸片峰值 (TRDX)", isPrimary: true)
        }
        if key.hasPrefix("TRD") {
            return SensorSpec(category: .soc, label: "统一内存裸片 (\(key))", isPrimary: false)
        }
        if key.hasPrefix("TR") && key.hasSuffix("d") {
            return SensorSpec(
                category: .soc,
                label: "PMU 电源管理裸片 (\(key))",
                isPrimary: primarySoCSMCKeys.contains(key)
            )
        }
        if key.hasPrefix("Ts") {
            return SensorSpec(
                category: .soc,
                label: "SoC 内部矩阵探头 (\(key))",
                isPrimary: primarySoCSMCKeys.contains(key)
            )
        }

        return SensorSpec(category: .soc, label: "SoC 传感器 (\(key))", isPrimary: false)
    }

    private static func classifyHIDSensor(_ product: String, smcActive: Bool) -> SensorSpec? {
        let lower = product.lowercased()

        // Always include direct ANS/NAND storage channel sensors from IOHID
        if lower.contains("nand") || lower.contains("ssd") {
            return SensorSpec(
                category: .storage,
                label: "SSD 闪存控制器 (\(product))",
                isPrimary: true
            )
        }

        // Named Apple Silicon MTR sensors (e.g. pACC / eACC / GPU / ANE / SOC when exposed via HID)
        if lower.contains("pacc") {
            guard !smcActive else { return nil }
            return SensorSpec(category: .cpu, label: "CPU 性能核 (\(product))", isPrimary: true)
        }
        if lower.contains("eacc") {
            guard !smcActive else { return nil }
            return SensorSpec(category: .cpu, label: "CPU 能效核 (\(product))", isPrimary: true)
        }
        if lower.contains("gpu") {
            guard !smcActive else { return nil }
            return SensorSpec(category: .gpu, label: "GPU 核心 (\(product))", isPrimary: true)
        }
        if lower.contains("ane") || lower.contains("soc") {
            guard !smcActive else { return nil }
            return SensorSpec(category: .soc, label: "SoC / 神经网络引擎 (\(product))", isPrimary: true)
        }

        // Generic PMU tdie* / tdev* on M4: avoid duplicating SMC Tp*/TR*d when SMC is online,
        // but seamlessly activate as zero-privilege fallback if SMC cannot be opened!
        guard !smcActive else {
            return nil
        }

        if lower.hasPrefix("pmu tdie") {
            let isFirstFew = product == "PMU tdie1" || product == "PMU tdie2" || product == "PMU tdie6" || product == "PMU tdie8"
            return SensorSpec(category: .cpu, label: "核心裸片二极管 (\(product))", isPrimary: isFirstFew)
        }
        if lower.hasPrefix("pmu2 tdie") {
            let isPrimary = product == "PMU2 tdie1" || product == "PMU2 tdie2"
            return SensorSpec(category: .soc, label: "SoC 辅助裸片 (\(product))", isPrimary: isPrimary)
        }
        if lower.contains("tdev") {
            return SensorSpec(category: .boardAndPower, label: "主板与供电热敏点 (\(product))", isPrimary: true)
        }

        return SensorSpec(category: .soc, label: "HID 温度探头 (\(product))", isPrimary: true)
    }

    private static func categorySortRank(_ category: ThermalSensorCategory) -> Int {
        switch category {
        case .cpu:
            return 0
        case .gpu:
            return 1
        case .soc:
            return 2
        case .storage:
            return 3
        case .boardAndPower:
            return 4
        }
    }
}
