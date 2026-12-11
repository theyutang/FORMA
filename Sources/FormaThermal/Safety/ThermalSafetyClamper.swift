import FormaCore
import Foundation

public struct ClampedFanTarget: Codable, Sendable, Equatable, Hashable {
    public let effectiveRPM: Int
    public let requestedRPM: Int
    public let minimumSafeRPM: Int
    public let maximumSafeRPM: Int
    public let wasClampedBelowMinimum: Bool
    public let wasClampedAboveMaximum: Bool

    public var wasClamped: Bool {
        wasClampedBelowMinimum || wasClampedAboveMaximum
    }

    public init(
        effectiveRPM: Int,
        requestedRPM: Int,
        minimumSafeRPM: Int,
        maximumSafeRPM: Int,
        wasClampedBelowMinimum: Bool,
        wasClampedAboveMaximum: Bool
    ) {
        self.effectiveRPM = effectiveRPM
        self.requestedRPM = requestedRPM
        self.minimumSafeRPM = minimumSafeRPM
        self.maximumSafeRPM = maximumSafeRPM
        self.wasClampedBelowMinimum = wasClampedBelowMinimum
        self.wasClampedAboveMaximum = wasClampedAboveMaximum
    }
}

public enum ThermalSafetyClamper {
    /// Absolute defense-in-depth floor: active fans must never be commanded to stop (0 RPM)
    public static let absoluteHardwareFloorRPM = 500
    public static let defaultEmergencyMaxCelsius: Double = 100.0

    public static func validateHardwareBounds(
        minimumSafeRPM: Int,
        maximumSafeRPM: Int
    ) throws {
        guard minimumSafeRPM >= absoluteHardwareFloorRPM else {
            throw FormaError.invalidParameter(
                "硬件最低安全转速 F0Mn (\(minimumSafeRPM) RPM) 低于绝对安全底线 (\(absoluteHardwareFloorRPM) RPM)，严禁停转风扇"
            )
        }
        guard maximumSafeRPM >= minimumSafeRPM else {
            throw FormaError.invalidParameter(
                "硬件最高转速 F0Mx (\(maximumSafeRPM) RPM) 不得低于最低安全转速 F0Mn (\(minimumSafeRPM) RPM)"
            )
        }
    }

    public static func clamp(
        requestedRPM: Int,
        minimumSafeRPM: Int,
        maximumSafeRPM: Int
    ) throws -> ClampedFanTarget {
        try validateHardwareBounds(minimumSafeRPM: minimumSafeRPM, maximumSafeRPM: maximumSafeRPM)

        if requestedRPM < minimumSafeRPM {
            return ClampedFanTarget(
                effectiveRPM: minimumSafeRPM,
                requestedRPM: requestedRPM,
                minimumSafeRPM: minimumSafeRPM,
                maximumSafeRPM: maximumSafeRPM,
                wasClampedBelowMinimum: true,
                wasClampedAboveMaximum: false
            )
        }

        if requestedRPM > maximumSafeRPM {
            return ClampedFanTarget(
                effectiveRPM: maximumSafeRPM,
                requestedRPM: requestedRPM,
                minimumSafeRPM: minimumSafeRPM,
                maximumSafeRPM: maximumSafeRPM,
                wasClampedBelowMinimum: false,
                wasClampedAboveMaximum: true
            )
        }

        return ClampedFanTarget(
            effectiveRPM: requestedRPM,
            requestedRPM: requestedRPM,
            minimumSafeRPM: minimumSafeRPM,
            maximumSafeRPM: maximumSafeRPM,
            wasClampedBelowMinimum: false,
            wasClampedAboveMaximum: false
        )
    }

    public static func validateStrict(
        requestedRPM: Int,
        minimumSafeRPM: Int,
        maximumSafeRPM: Int
    ) throws -> Int {
        try validateHardwareBounds(minimumSafeRPM: minimumSafeRPM, maximumSafeRPM: maximumSafeRPM)
        guard requestedRPM >= minimumSafeRPM, requestedRPM <= maximumSafeRPM else {
            throw FormaError.safetyClampViolation(
                requestedRPM: requestedRPM,
                minimumSafeRPM: minimumSafeRPM,
                maximumSafeRPM: maximumSafeRPM
            )
        }
        return requestedRPM
    }

    public static func clampRatio(
        _ normalizedSpeed: Double,
        minimumSafeRPM: Int,
        maximumSafeRPM: Int
    ) throws -> ClampedFanTarget {
        try validateHardwareBounds(minimumSafeRPM: minimumSafeRPM, maximumSafeRPM: maximumSafeRPM)

        let minDouble = Double(minimumSafeRPM)
        let span = Double(maximumSafeRPM) - minDouble

        let clampedRPM: Int
        if !normalizedSpeed.isFinite || normalizedSpeed >= 1.0 {
            // NaN / Inf / >= 1.0 maps directly to maximumSafeRPM (overflow-free even when maximumSafeRPM == Int.max)
            clampedRPM = maximumSafeRPM
        } else if normalizedSpeed <= 0.0 {
            clampedRPM = minimumSafeRPM
        } else {
            clampedRPM = SMCDataDecoder.safeClampedInt(
                minDouble + span * normalizedSpeed,
                min: minimumSafeRPM,
                max: maximumSafeRPM
            )
        }

        let unclampedSynthetic: Int
        if !normalizedSpeed.isFinite {
            unclampedSynthetic = maximumSafeRPM < Int.max ? (maximumSafeRPM + 1) : Int.max
        } else {
            unclampedSynthetic = SMCDataDecoder.safeClampedInt(
                minDouble + span * normalizedSpeed,
                min: Int.min,
                max: Int.max
            )
        }

        return ClampedFanTarget(
            effectiveRPM: clampedRPM,
            requestedRPM: unclampedSynthetic,
            minimumSafeRPM: minimumSafeRPM,
            maximumSafeRPM: maximumSafeRPM,
            wasClampedBelowMinimum: normalizedSpeed.isFinite && normalizedSpeed < 0.0,
            wasClampedAboveMaximum: !normalizedSpeed.isFinite || normalizedSpeed > 1.0
        )
    }

    public static func shouldForceEmergencyMax(
        celsius: Double,
        emergencyThresholdCelsius: Double = defaultEmergencyMaxCelsius
    ) -> Bool {
        guard emergencyThresholdCelsius.isFinite else {
            return true
        }
        guard SMCDataDecoder.isValidCelsius(celsius) else {
            return true
        }
        return celsius >= emergencyThresholdCelsius
    }
}
