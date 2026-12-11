import FormaCore
import Foundation

public struct ThermalDrivingTemperatureSample: Sendable, Equatable {
    /// Aggregated category temperature (e.g. CPU Core Average or Peak) used to drive fan curves smoothly.
    public let drivingCelsius: Double
    /// True instantaneous hottest temperature across the driving category & whole die — never smoothed away for safety redlines.
    public let instantPeakCelsius: Double
    /// Instantaneous peak specifically inside the requested sensor category (for UI comparison).
    public let categoryInstantPeakCelsius: Double
    /// Number of valid sensors contributing to `drivingCelsius`.
    public let sampleSensorCount: Int

    public init(
        drivingCelsius: Double,
        instantPeakCelsius: Double,
        categoryInstantPeakCelsius: Double,
        sampleSensorCount: Int
    ) {
        self.drivingCelsius = drivingCelsius
        self.instantPeakCelsius = instantPeakCelsius
        self.categoryInstantPeakCelsius = categoryInstantPeakCelsius
        self.sampleSensorCount = sampleSensorCount
    }
}

public struct ThermalTemperatureEMAFilter: Sendable, Equatable {
    public private(set) var smoothedCelsius: Double?
    private var lastUpdateUptime: TimeInterval?

    public init() {}

    public mutating func reset() {
        smoothedCelsius = nil
        lastUpdateUptime = nil
    }

    /// Aggregates sensor readings according to `aggregation` while independently preserving true instantaneous peak for safety.
    public static func aggregate(
        for category: ThermalSensorCategory,
        aggregation: ThermalTemperatureAggregation,
        in sensors: [ThermalSensorReading]
    ) -> ThermalDrivingTemperatureSample? {
        let validAll = sensors.filter { SMCDataDecoder.isValidCelsius($0.celsius) }
        guard let overallPeak = validAll.map(\.celsius).max() else {
            return nil
        }

        let categoryAll = validAll.filter { $0.category == category }
        let effectivePool = categoryAll.isEmpty ? validAll : categoryAll
        let categoryPeak = effectivePool.map(\.celsius).max() ?? overallPeak

        switch aggregation {
        case .peak:
            return ThermalDrivingTemperatureSample(
                drivingCelsius: categoryPeak,
                instantPeakCelsius: max(categoryPeak, overallPeak),
                categoryInstantPeakCelsius: categoryPeak,
                sampleSensorCount: 1
            )

        case .average:
            let primaries = effectivePool.filter(\.isPrimaryRepresentative)
            let preferredPool = primaries.isEmpty ? effectivePool : primaries
            // Exclude Apple's single-point aggregate peak register (`TCMz`) when individual core sensors exist,
            // matching Macs Fan Control's stable "CPU Core Average" behavior.
            let corePool = preferredPool.filter { $0.rawKey != "TCMz" }
            let averagingPool = corePool.isEmpty ? preferredPool : corePool
            let avg = averagingPool.reduce(0.0) { $0 + $1.celsius } / Double(averagingPool.count)
            return ThermalDrivingTemperatureSample(
                drivingCelsius: avg,
                instantPeakCelsius: max(categoryPeak, overallPeak),
                categoryInstantPeakCelsius: categoryPeak,
                sampleSensorCount: averagingPool.count
            )
        }
    }

    @discardableResult
    public mutating func update(
        rawDrivingCelsius: Double,
        atUptime uptime: TimeInterval,
        profile: ThermalSmoothingProfile
    ) -> Double {
        guard rawDrivingCelsius.isFinite else {
            return smoothedCelsius ?? rawDrivingCelsius
        }

        guard let previous = smoothedCelsius, let prevUptime = lastUpdateUptime else {
            smoothedCelsius = rawDrivingCelsius
            lastUpdateUptime = uptime
            return rawDrivingCelsius
        }

        let dt = uptime - prevUptime
        guard dt > 0.001 else {
            return previous
        }

        let boundedDt = min(dt, 15.0)
        let tau = max(profile.emaTimeConstantSeconds, 0.5)
        let alpha = 1.0 - exp(-boundedDt / tau)
        let next = previous + alpha * (rawDrivingCelsius - previous)
        smoothedCelsius = next
        lastUpdateUptime = uptime
        return next
    }
}

public struct FanRampDecision: Sendable, Equatable {
    public let targetRPM: Int
    public let shouldWrite: Bool
    public let isEmergencyBypass: Bool

    public init(targetRPM: Int, shouldWrite: Bool, isEmergencyBypass: Bool) {
        self.targetRPM = targetRPM
        self.shouldWrite = shouldWrite
        self.isEmergencyBypass = isEmergencyBypass
    }
}

public enum FanSpeedRampLimiter {
    /// Applies fixed per-step asymmetric ramp-rate limiting (gentle rise, ~60% slower quiet fall),
    /// fine RPM quantization, write deadband, and write cadence throttling.
    /// Never overdrafts RPM step budget from long steady-state idle intervals.
    /// When `transitionRamp` is provided (briefly after a mode/preset switch), uses the preset's dedicated
    /// glide step caps and faster write guard while still keeping smooth per-step increments.
    /// Emergency over-temperature bypasses all damping immediately.
    public static func computeNextTarget(
        desiredRPM: Int,
        lastAppliedRPM: Int?,
        minimumSafeRPM: Int,
        maximumSafeRPM: Int,
        isEmergency: Bool,
        elapsedSinceLastWrite: TimeInterval?,
        profile: ThermalSmoothingProfile,
        exactTargetGoal: Bool = false,
        transitionRamp: FanModeTransitionRamp? = nil
    ) -> FanRampDecision {
        let safeMin = max(minimumSafeRPM, ThermalSafetyClamper.absoluteHardwareFloorRPM)
        let safeMax = max(maximumSafeRPM, safeMin)
        let clampedDesired = min(max(desiredRPM, safeMin), safeMax)
        let step = max(profile.stepQuantizationRPM, 10)

        // 1. Emergency over-temperature: zero damping, zero delay, jump straight to F0Mx!
        if isEmergency {
            let needsWrite = (lastAppliedRPM != safeMax)
            return FanRampDecision(targetRPM: safeMax, shouldWrite: needsWrite, isEmergencyBypass: true)
        }

        let targetGoal = exactTargetGoal
            ? clampedDesired
            : quantize(
                clampedDesired,
                targetGoal: clampedDesired,
                safeMin: safeMin,
                safeMax: safeMax,
                step: step
            )

        // 2. Cold fallback if no starting RPM reference was supplied
        guard let lastRPM = lastAppliedRPM else {
            return FanRampDecision(targetRPM: targetGoal, shouldWrite: true, isEmergencyBypass: false)
        }

        // 3. Respect minimum write cadence to match asynchronous M4 SMC settle & fan inertia
        let minWriteInterval = transitionRamp?.minWriteIntervalSeconds ?? profile.minWriteIntervalSeconds
        if let elapsed = elapsedSinceLastWrite, elapsed < minWriteInterval {
            return FanRampDecision(targetRPM: lastRPM, shouldWrite: false, isEmergencyBypass: false)
        }

        let goalDelta = targetGoal - lastRPM
        guard goalDelta != 0 else {
            return FanRampDecision(targetRPM: lastRPM, shouldWrite: false, isEmergencyBypass: false)
        }

        let isGoalBoundary = (targetGoal == safeMin || targetGoal == safeMax)

        // 4. Deadband check against goal (skip tiny steady-state ripples unless landing on exact min/max bound or exact fixed RPM)
        if !exactTargetGoal && !isGoalBoundary && abs(goalDelta) < profile.deadbandRPM {
            return FanRampDecision(targetRPM: lastRPM, shouldWrite: false, isEmergencyBypass: false)
        }

        // 5. Fixed per-step asymmetric cap (strictly independent of elapsedSinceLastWrite so long idle never causes sudden jumps)
        let stepUpCap = transitionRamp?.maxStepUpRPM ?? profile.maxStepUpRPM
        let stepDownCap = transitionRamp?.maxStepDownRPM ?? profile.maxStepDownRPM
        let maxAllowedStep = max(1, goalDelta > 0 ? stepUpCap : stepDownCap)
        let rampedRaw: Int
        if goalDelta > 0 {
            rampedRaw = min(targetGoal, lastRPM + maxAllowedStep)
        } else {
            rampedRaw = max(targetGoal, lastRPM - maxAllowedStep)
        }

        let finalRPM = min(max(rampedRaw, safeMin), safeMax)
        if finalRPM == lastRPM {
            return FanRampDecision(targetRPM: lastRPM, shouldWrite: false, isEmergencyBypass: false)
        }

        return FanRampDecision(targetRPM: finalRPM, shouldWrite: true, isEmergencyBypass: false)
    }

    public static func quantize(
        _ rpm: Int,
        targetGoal: Int,
        safeMin: Int,
        safeMax: Int,
        step: Int = 20
    ) -> Int {
        let clamped = min(max(rpm, safeMin), safeMax)
        let effectiveStep = max(step, 1)
        if targetGoal <= safeMin && clamped <= safeMin + effectiveStep / 2 {
            return safeMin
        }
        if targetGoal >= safeMax && clamped >= safeMax - effectiveStep / 2 {
            return safeMax
        }
        let snapped = Int((Double(clamped) / Double(effectiveStep)).rounded()) * effectiveStep
        return min(max(snapped, safeMin), safeMax)
    }
}
