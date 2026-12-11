import FormaCore
import Foundation

public struct FanCurvePoint: Codable, Sendable, Equatable, Hashable {
    public let celsius: Double
    /// Normalized `[0.0, 1.0]` fan speed within `[F{i}Mn, F{i}Mx]` (`0.0` = `F{i}Mn`, never `0 RPM`)
    public let speedRatio: Double

    public init(celsius: Double, speedRatio: Double) {
        self.celsius = celsius
        self.speedRatio = speedRatio
    }
}

public struct FanCurveEvaluation: Codable, Sendable, Equatable, Hashable {
    public let target: ClampedFanTarget
    public let evaluatedCelsius: Double
    public let interpolatedRatio: Double
    public let triggeredEmergencyProtection: Bool

    public init(
        target: ClampedFanTarget,
        evaluatedCelsius: Double,
        interpolatedRatio: Double,
        triggeredEmergencyProtection: Bool
    ) {
        self.target = target
        self.evaluatedCelsius = evaluatedCelsius
        self.interpolatedRatio = interpolatedRatio
        self.triggeredEmergencyProtection = triggeredEmergencyProtection
    }
}

/// Controls the brief, silky transition glide immediately after switching to a curve or preset mode.
/// Once the fan settles onto the curve's target RPM (or reverses direction / hits `maxDurationSeconds`),
/// normal steady-state EMA + slow asymmetric ramping takes over seamlessly.
public struct FanModeTransitionRamp: Codable, Sendable, Equatable, Hashable {
    /// Maximum RPM increase per transition tick (~0.5s) when switching to a higher-speed preset.
    public let maxStepUpRPM: Int
    /// Maximum RPM decrease per transition tick (~0.5s) when switching to a quieter preset (gentler than rise).
    public let maxStepDownRPM: Int
    /// Minimum write interval guard during transition (strictly below the 0.5s transition sampling cadence).
    public let minWriteIntervalSeconds: TimeInterval
    /// Hard upper bound duration for a transition glide before unconditionally handing back to steady-state ramping.
    public let maxDurationSeconds: TimeInterval

    public init(
        maxStepUpRPM: Int,
        maxStepDownRPM: Int,
        minWriteIntervalSeconds: TimeInterval = 0.42,
        maxDurationSeconds: TimeInterval = 15.0
    ) {
        let safeUp = max(min(maxStepUpRPM, 800), 40)
        let safeDown = max(min(maxStepDownRPM, safeUp), 20)
        let safeInterval = minWriteIntervalSeconds.isFinite
            ? min(max(minWriteIntervalSeconds, 0.25), 1.0)
            : 0.42
        let safeDuration = maxDurationSeconds.isFinite
            ? min(max(maxDurationSeconds, 3.0), 30.0)
            : 15.0
        self.maxStepUpRPM = safeUp
        self.maxStepDownRPM = safeDown
        self.minWriteIntervalSeconds = safeInterval
        self.maxDurationSeconds = safeDuration
    }

    /// Calmer, acoustically restrained glide (~400 RPM/s up, ~240 RPM/s down @ 0.5s tick).
    public static let silentBalanced = FanModeTransitionRamp(
        maxStepUpRPM: 200,
        maxStepDownRPM: 120
    )

    /// Balanced, crisp glide (~600 RPM/s up, ~360 RPM/s down @ 0.5s tick).
    public static let activeCooling = FanModeTransitionRamp(
        maxStepUpRPM: 300,
        maxStepDownRPM: 180
    )

    /// Decisive, performance-oriented glide (~800 RPM/s up, ~440 RPM/s down @ 0.5s tick).
    public static let maxPerformance = FanModeTransitionRamp(
        maxStepUpRPM: 400,
        maxStepDownRPM: 220
    )

    /// Maps the user's global smoothing profile onto a matching transition ramp for custom curves.
    public static func forSmoothingProfile(_ profile: ThermalSmoothingProfile) -> FanModeTransitionRamp {
        switch profile {
        case .gentle:
            return .silentBalanced
        case .balanced:
            return .activeCooling
        case .responsive:
            return .maxPerformance
        }
    }
}

public struct FanCurveProfile: Identifiable, Codable, Sendable, Equatable, Hashable {
    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case sensorCategory
        case points
        case hysteresisCelsius
        case emergencyThresholdCelsius
        case transitionRamp
    }

    public let id: String
    public let name: String
    public let sensorCategory: ThermalSensorCategory
    public let points: [FanCurvePoint]
    public let hysteresisCelsius: Double
    public let emergencyThresholdCelsius: Double
    public let transitionRamp: FanModeTransitionRamp?

    public init(
        id: String,
        name: String,
        sensorCategory: ThermalSensorCategory = .cpu,
        points: [FanCurvePoint],
        hysteresisCelsius: Double = 2.0,
        emergencyThresholdCelsius: Double = ThermalSafetyClamper.defaultEmergencyMaxCelsius,
        transitionRamp: FanModeTransitionRamp? = nil
    ) throws {
        let validFinitePoints = points.filter { $0.celsius.isFinite && $0.speedRatio.isFinite }
        guard validFinitePoints.count >= 2 else {
            throw FormaError.invalidParameter("温控曲线至少需要 2 个有效控制点")
        }

        let sorted = validFinitePoints.sorted { $0.celsius < $1.celsius }
        var sanitized: [FanCurvePoint] = []
        sanitized.reserveCapacity(sorted.count)

        var runningMaxRatio = 0.0
        for point in sorted {
            let clampedTemp = min(max(point.celsius, 20.0), 110.0)
            let clampedRatio = min(max(point.speedRatio, 0.0), 1.0)
            let monotonicRatio = max(runningMaxRatio, clampedRatio)
            runningMaxRatio = monotonicRatio

            if let last = sanitized.last, abs(last.celsius - clampedTemp) < 0.001 {
                sanitized[sanitized.count - 1] = FanCurvePoint(
                    celsius: clampedTemp,
                    speedRatio: max(last.speedRatio, monotonicRatio)
                )
            } else {
                sanitized.append(FanCurvePoint(celsius: clampedTemp, speedRatio: monotonicRatio))
            }
        }

        guard sanitized.count >= 2 else {
            throw FormaError.invalidParameter("温控曲线至少需要 2 个不同温度节点的控制点")
        }

        let sanitizedHysteresis = hysteresisCelsius.isFinite
            ? min(max(hysteresisCelsius, 0.0), 8.0)
            : 2.0
        let sanitizedEmergency = emergencyThresholdCelsius.isFinite
            ? min(max(emergencyThresholdCelsius, 85.0), 110.0)
            : ThermalSafetyClamper.defaultEmergencyMaxCelsius

        self.id = id
        self.name = name
        self.sensorCategory = sensorCategory
        self.points = sanitized
        self.hysteresisCelsius = sanitizedHysteresis
        self.emergencyThresholdCelsius = sanitizedEmergency
        self.transitionRamp = transitionRamp
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(String.self, forKey: .id)
        let name = try container.decode(String.self, forKey: .name)
        let sensorCategory = try container.decodeIfPresent(ThermalSensorCategory.self, forKey: .sensorCategory) ?? .cpu
        let points = try container.decode([FanCurvePoint].self, forKey: .points)
        let hysteresis = try container.decodeIfPresent(Double.self, forKey: .hysteresisCelsius) ?? 2.0
        let emergency = try container.decodeIfPresent(Double.self, forKey: .emergencyThresholdCelsius)
            ?? ThermalSafetyClamper.defaultEmergencyMaxCelsius
        let transitionRamp = try container.decodeIfPresent(FanModeTransitionRamp.self, forKey: .transitionRamp)

        do {
            try self.init(
                id: id,
                name: name,
                sensorCategory: sensorCategory,
                points: points,
                hysteresisCelsius: hysteresis,
                emergencyThresholdCelsius: emergency,
                transitionRamp: transitionRamp
            )
        } catch {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: decoder.codingPath,
                    debugDescription: error.localizedDescription,
                    underlyingError: error
                )
            )
        }
    }

    /// Resolves the mode-switch transition ramp: uses preset's dedicated ramp when defined,
    /// otherwise aligns with the user's selected smoothing profile.
    public func resolvedTransitionRamp(fallbackSmoothingProfile: ThermalSmoothingProfile) -> FanModeTransitionRamp {
        transitionRamp ?? .forSmoothingProfile(fallbackSmoothingProfile)
    }

    public func effectiveTemperature(
        currentCelsius: Double,
        previousEffectiveCelsius: Double?
    ) -> Double {
        guard let previous = previousEffectiveCelsius,
              previous.isFinite,
              currentCelsius.isFinite,
              hysteresisCelsius > 0
        else {
            return currentCelsius
        }

        // Cooling down within the hysteresis deadband holds the previous effective temperature to prevent fan hunting
        if currentCelsius < previous, (previous - currentCelsius) < hysteresisCelsius {
            return previous
        }
        return currentCelsius
    }

    public func interpolateSpeedRatio(forCelsius celsius: Double) -> Double {
        if ThermalSafetyClamper.shouldForceEmergencyMax(
            celsius: celsius,
            emergencyThresholdCelsius: emergencyThresholdCelsius
        ) {
            return 1.0
        }

        guard let first = points.first, let last = points.last else {
            return 1.0
        }

        if celsius <= first.celsius {
            return first.speedRatio
        }
        if celsius >= last.celsius {
            return last.speedRatio
        }

        for idx in 0..<(points.count - 1) {
            let low = points[idx]
            let high = points[idx + 1]
            if celsius >= low.celsius && celsius <= high.celsius {
                let deltaTemp = high.celsius - low.celsius
                guard deltaTemp > 0.0001 else {
                    return high.speedRatio
                }
                let progress = (celsius - low.celsius) / deltaTemp
                let ratio = low.speedRatio + (high.speedRatio - low.speedRatio) * progress
                return min(max(ratio, 0.0), 1.0)
            }
        }

        return last.speedRatio
    }

    public func evaluate(
        currentCelsius: Double,
        previousEffectiveCelsius: Double? = nil,
        minimumSafeRPM: Int,
        maximumSafeRPM: Int
    ) throws -> FanCurveEvaluation {
        if ThermalSafetyClamper.shouldForceEmergencyMax(
            celsius: currentCelsius,
            emergencyThresholdCelsius: emergencyThresholdCelsius
        ) {
            let emergencyTarget = try ThermalSafetyClamper.clamp(
                requestedRPM: maximumSafeRPM,
                minimumSafeRPM: minimumSafeRPM,
                maximumSafeRPM: maximumSafeRPM
            )
            return FanCurveEvaluation(
                target: emergencyTarget,
                evaluatedCelsius: currentCelsius,
                interpolatedRatio: 1.0,
                triggeredEmergencyProtection: true
            )
        }

        let effectiveTemp = effectiveTemperature(
            currentCelsius: currentCelsius,
            previousEffectiveCelsius: previousEffectiveCelsius
        )

        // Maintain triggeredEmergencyProtection == true while cooling hysteresis still holds effectiveTemp >= emergencyThreshold
        if ThermalSafetyClamper.shouldForceEmergencyMax(
            celsius: effectiveTemp,
            emergencyThresholdCelsius: emergencyThresholdCelsius
        ) {
            let emergencyTarget = try ThermalSafetyClamper.clamp(
                requestedRPM: maximumSafeRPM,
                minimumSafeRPM: minimumSafeRPM,
                maximumSafeRPM: maximumSafeRPM
            )
            return FanCurveEvaluation(
                target: emergencyTarget,
                evaluatedCelsius: effectiveTemp,
                interpolatedRatio: 1.0,
                triggeredEmergencyProtection: true
            )
        }

        let ratio = interpolateSpeedRatio(forCelsius: effectiveTemp)
        let clampedTarget = try ThermalSafetyClamper.clampRatio(
            ratio,
            minimumSafeRPM: minimumSafeRPM,
            maximumSafeRPM: maximumSafeRPM
        )

        return FanCurveEvaluation(
            target: clampedTarget,
            evaluatedCelsius: effectiveTemp,
            interpolatedRatio: ratio,
            triggeredEmergencyProtection: false
        )
    }

    // MARK: - Reference Presets Calibrated for Smooth Core-Average Control

    /// Generates an acoustically smooth 4-point curve from simple user-friendly start/full-speed bounds.
    /// Lower third rises gently for quiet everyday use; upper span ramps linearly to keep heavy loads cool.
    public static func makeGuidedCurve(
        id: String,
        name: String,
        sensorCategory: ThermalSensorCategory = .cpu,
        startCelsius: Double,
        fullSpeedCelsius: Double,
        baseSpeedRatio: Double = 0.0,
        hysteresisCelsius: Double = 2.5,
        emergencyThresholdCelsius: Double = ThermalSafetyClamper.defaultEmergencyMaxCelsius
    ) throws -> FanCurveProfile {
        let clampedStart = min(max(startCelsius.isFinite ? startCelsius : 50.0, 32.0), 78.0)
        let clampedFull = min(max(fullSpeedCelsius.isFinite ? fullSpeedCelsius : 88.0, clampedStart + 12.0), 98.0)
        let baseRatio = min(max(baseSpeedRatio.isFinite ? baseSpeedRatio : 0.0, 0.0), 0.50)
        let span = clampedFull - clampedStart

        let p0 = FanCurvePoint(celsius: clampedStart, speedRatio: baseRatio)
        let p1 = FanCurvePoint(
            celsius: (clampedStart + span * 0.35).rounded(),
            speedRatio: baseRatio + (1.0 - baseRatio) * 0.22
        )
        let p2 = FanCurvePoint(
            celsius: (clampedStart + span * 0.70).rounded(),
            speedRatio: baseRatio + (1.0 - baseRatio) * 0.62
        )
        let p3 = FanCurvePoint(celsius: clampedFull, speedRatio: 1.0)

        return try FanCurveProfile(
            id: id,
            name: name,
            sensorCategory: sensorCategory,
            points: [p0, p1, p2, p3],
            hysteresisCelsius: hysteresisCelsius,
            emergencyThresholdCelsius: emergencyThresholdCelsius
        )
    }

    public static var silentBalanced: FanCurveProfile {
        try! FanCurveProfile(
            id: "preset.silent_balanced",
            name: "静音均衡",
            sensorCategory: .cpu,
            points: [
                FanCurvePoint(celsius: 52.0, speedRatio: 0.0),
                FanCurvePoint(celsius: 66.0, speedRatio: 0.22),
                FanCurvePoint(celsius: 78.0, speedRatio: 0.58),
                FanCurvePoint(celsius: 90.0, speedRatio: 1.0)
            ],
            hysteresisCelsius: 3.0,
            transitionRamp: .silentBalanced
        )
    }

    public static var activeCooling: FanCurveProfile {
        try! FanCurveProfile(
            id: "preset.active_cooling",
            name: "积极散热",
            sensorCategory: .cpu,
            points: [
                FanCurvePoint(celsius: 48.0, speedRatio: 0.10),
                FanCurvePoint(celsius: 60.0, speedRatio: 0.32),
                FanCurvePoint(celsius: 74.0, speedRatio: 0.70),
                FanCurvePoint(celsius: 86.0, speedRatio: 1.0)
            ],
            hysteresisCelsius: 2.5,
            transitionRamp: .activeCooling
        )
    }

    public static var maxPerformance: FanCurveProfile {
        try! FanCurveProfile(
            id: "preset.max_performance",
            name: "高负载开发",
            sensorCategory: .cpu,
            points: [
                FanCurvePoint(celsius: 44.0, speedRatio: 0.20),
                FanCurvePoint(celsius: 56.0, speedRatio: 0.45),
                FanCurvePoint(celsius: 68.0, speedRatio: 0.78),
                FanCurvePoint(celsius: 80.0, speedRatio: 1.0)
            ],
            hysteresisCelsius: 2.5,
            transitionRamp: .maxPerformance
        )
    }
}
