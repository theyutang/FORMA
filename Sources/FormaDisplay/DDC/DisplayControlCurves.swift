import FormaCore
import Foundation

public enum HybridBrightnessMapping {
    public static let subZeroSplitThreshold: Double = 0.25
    public static let minAllowedVisibility: Double = DisplayHotkeyConfiguration.minSubZeroVisibility
    public static let maxAllowedVisibility: Double = DisplayHotkeyConfiguration.maxSubZeroVisibility
    public static let defaultMinimumVisibility: Double = DisplayHotkeyConfiguration.defaultSubZeroVisibility
    public static let maxSafeOverlayOpacity: Double = 1.0 - minAllowedVisibility // 0.85 max darkening (15% min visibility)

    public struct SplitResult: Sendable, Equatable {
        public let clampedSlider: Double
        public let hardwareRaw: UInt16
        public let hardwareNormalized: Double
        public let isSubZero: Bool
        public let softwareOverlayOpacity: Double

        public init(
            clampedSlider: Double,
            hardwareRaw: UInt16,
            hardwareNormalized: Double,
            isSubZero: Bool,
            softwareOverlayOpacity: Double
        ) {
            self.clampedSlider = clampedSlider
            self.hardwareRaw = hardwareRaw
            self.hardwareNormalized = hardwareNormalized
            self.isSubZero = isSubZero
            self.softwareOverlayOpacity = softwareOverlayOpacity
        }
    }

    public static func evaluate(
        sliderValue: Double,
        maxHardwareRaw: UInt16,
        subZeroEnabled: Bool,
        minimumVisibility: Double = defaultMinimumVisibility
    ) -> SplitResult {
        let safeMax = maxHardwareRaw > 0 ? maxHardwareRaw : 100
        let clamped = min(max(sliderValue, 0.0), 1.0)

        guard subZeroEnabled else {
            let raw = DDCProtocol.rawValue(fromNormalized: clamped, max: safeMax)
            return SplitResult(
                clampedSlider: clamped,
                hardwareRaw: raw,
                hardwareNormalized: clamped,
                isSubZero: false,
                softwareOverlayOpacity: 0.0
            )
        }

        if clamped >= subZeroSplitThreshold {
            let upperSpan = 1.0 - subZeroSplitThreshold
            let hwNorm = min(max((clamped - subZeroSplitThreshold) / upperSpan, 0.0), 1.0)
            let raw = DDCProtocol.rawValue(fromNormalized: hwNorm, max: safeMax)
            return SplitResult(
                clampedSlider: clamped,
                hardwareRaw: raw,
                hardwareNormalized: hwNorm,
                isSubZero: false,
                softwareOverlayOpacity: 0.0
            )
        }

        let safeMinVisibility = DisplayHotkeyConfiguration.clampVisibility(minimumVisibility)
        let maxDarkeningOpacity = 1.0 - safeMinVisibility
        let depth = min(max((subZeroSplitThreshold - clamped) / subZeroSplitThreshold, 0.0), 1.0)
        let opacity = depth * maxDarkeningOpacity

        return SplitResult(
            clampedSlider: clamped,
            hardwareRaw: 0,
            hardwareNormalized: 0.0,
            isSubZero: true,
            softwareOverlayOpacity: opacity
        )
    }

    public static func sliderValue(
        fromHardwareCurrent current: UInt16,
        max: UInt16,
        subZeroEnabled: Bool
    ) -> Double {
        let hwNorm = DDCProtocol.normalizedValue(current: current, max: max)
        guard subZeroEnabled else { return hwNorm }
        return subZeroSplitThreshold + ((1.0 - subZeroSplitThreshold) * hwNorm)
    }

    public static func remapSliderWhenTogglingSubZero(
        currentSlider: Double,
        wasSubZeroEnabled: Bool,
        nextSubZeroEnabled: Bool
    ) -> Double {
        let clamped = min(max(currentSlider, 0.0), 1.0)
        guard wasSubZeroEnabled != nextSubZeroEnabled else { return clamped }

        if wasSubZeroEnabled && !nextSubZeroEnabled {
            if clamped <= subZeroSplitThreshold {
                return 0.0
            }
            return min(max((clamped - subZeroSplitThreshold) / (1.0 - subZeroSplitThreshold), 0.0), 1.0)
        } else {
            return subZeroSplitThreshold + ((1.0 - subZeroSplitThreshold) * clamped)
        }
    }
}

public enum HardwareVolumeMapping {
    public static func rawValue(fromNormalized sliderValue: Double, max: UInt16) -> UInt16 {
        let safeMax = max > 0 ? max : 100
        let clamped = min(Swift.max(sliderValue, 0.0), 1.0)

        if clamped <= 0.001 {
            return 0
        }
        if clamped >= 0.999 {
            return safeMax
        }

        let scaled = Int((clamped * Double(safeMax)).rounded())
        return UInt16(min(Int(safeMax), Swift.max(1, scaled)))
    }

    public static func normalizedValue(current: UInt16, max: UInt16) -> Double {
        DDCProtocol.normalizedValue(current: current, max: max)
    }
}
