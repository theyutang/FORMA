import FormaCore
import FormaThermal
import Foundation
import Testing

@Suite("Phase 2 Safety Clamper & Fan Curve Mathematical Models")
struct ThermalSafetyAndCurveTests {
    private let m4MinRPM = 1000
    private let m4MaxRPM = 4900

    @Test("ThermalSafetyClamper strictly enforces [F0Mn, F0Mx] and never allows 0 RPM or < F0Mn")
    func clamperEnforcesHardBounds() throws {
        // Attempting 0 RPM or negative or below F0Mn must clamp strictly to F0Mn (1000 RPM)
        for unsafeLow in [-1200, 0, 1, 500, 999] {
            let clamped = try ThermalSafetyClamper.clamp(
                requestedRPM: unsafeLow,
                minimumSafeRPM: m4MinRPM,
                maximumSafeRPM: m4MaxRPM
            )
            #expect(clamped.effectiveRPM == m4MinRPM)
            #expect(clamped.wasClampedBelowMinimum == true)
            #expect(clamped.wasClampedAboveMaximum == false)
        }

        // Above F0Mx must clamp strictly to F0Mx (4900 RPM)
        let clampedHigh = try ThermalSafetyClamper.clamp(
            requestedRPM: 7500,
            minimumSafeRPM: m4MinRPM,
            maximumSafeRPM: m4MaxRPM
        )
        #expect(clampedHigh.effectiveRPM == m4MaxRPM)
        #expect(clampedHigh.wasClampedBelowMinimum == false)
        #expect(clampedHigh.wasClampedAboveMaximum == true)

        // Valid in-range RPM passes untouched
        let normal = try ThermalSafetyClamper.clamp(
            requestedRPM: 2450,
            minimumSafeRPM: m4MinRPM,
            maximumSafeRPM: m4MaxRPM
        )
        #expect(normal.effectiveRPM == 2450)
        #expect(normal.wasClamped == false)
    }

    @Test("ThermalSafetyClamper strict validation throws safetyClampViolation and rejects corrupt hardware bounds")
    func strictValidationAndBoundsSanity() {
        #expect(throws: FormaError.safetyClampViolation(
            requestedRPM: 0,
            minimumSafeRPM: m4MinRPM,
            maximumSafeRPM: m4MaxRPM
        )) {
            _ = try ThermalSafetyClamper.validateStrict(
                requestedRPM: 0,
                minimumSafeRPM: m4MinRPM,
                maximumSafeRPM: m4MaxRPM
            )
        }

        #expect(throws: FormaError.self) {
            _ = try ThermalSafetyClamper.clamp(
                requestedRPM: 1500,
                minimumSafeRPM: 0,
                maximumSafeRPM: 4900
            )
        }

        #expect(throws: FormaError.self) {
            _ = try ThermalSafetyClamper.clamp(
                requestedRPM: 1500,
                minimumSafeRPM: 3000,
                maximumSafeRPM: 2000
            )
        }
    }

    @Test("Ratio clamping maps 0% to F0Mn (never 0 RPM) and defaults NaN/Inf conservatively to F0Mx")
    func ratioClampingAndEmergencyCheck() throws {
        let zeroPct = try ThermalSafetyClamper.clampRatio(0.0, minimumSafeRPM: m4MinRPM, maximumSafeRPM: m4MaxRPM)
        #expect(zeroPct.effectiveRPM == 1000)

        let halfPct = try ThermalSafetyClamper.clampRatio(0.5, minimumSafeRPM: m4MinRPM, maximumSafeRPM: m4MaxRPM)
        #expect(halfPct.effectiveRPM == 2950)

        let negPct = try ThermalSafetyClamper.clampRatio(-0.3, minimumSafeRPM: m4MinRPM, maximumSafeRPM: m4MaxRPM)
        #expect(negPct.effectiveRPM == 1000)
        #expect(negPct.wasClampedBelowMinimum == true)

        let nanPct = try ThermalSafetyClamper.clampRatio(.nan, minimumSafeRPM: m4MinRPM, maximumSafeRPM: m4MaxRPM)
        #expect(nanPct.effectiveRPM == 4900)
        #expect(nanPct.wasClampedAboveMaximum == true)

        #expect(ThermalSafetyClamper.shouldForceEmergencyMax(celsius: 0.0) == true)
        #expect(ThermalSafetyClamper.shouldForceEmergencyMax(celsius: .nan) == true)
        #expect(ThermalSafetyClamper.shouldForceEmergencyMax(celsius: 100.0) == true)
        #expect(ThermalSafetyClamper.shouldForceEmergencyMax(celsius: 72.0) == false)
    }

    @Test("FanCurveProfile enforces monotonic points, linear interpolation, cooling hysteresis, and emergency max")
    func fanCurveInterpolationAndHysteresis() throws {
        // Unsorted points with a non-monotonic dip at 70°C get sorted and rectified monotonically
        let curve = try FanCurveProfile(
            id: "test.curve",
            name: "测试曲线",
            points: [
                FanCurvePoint(celsius: 80.0, speedRatio: 1.0),
                FanCurvePoint(celsius: 40.0, speedRatio: 0.0),
                FanCurvePoint(celsius: 70.0, speedRatio: 0.30), // Dip below 60°C's 0.50 -> rectified to 0.50
                FanCurvePoint(celsius: 60.0, speedRatio: 0.50)
            ],
            hysteresisCelsius: 2.0,
            emergencyThresholdCelsius: 98.0
        )

        #expect(curve.points.count == 4)
        #expect(curve.points[0].celsius == 40.0 && curve.points[0].speedRatio == 0.0)
        #expect(curve.points[1].celsius == 60.0 && curve.points[1].speedRatio == 0.50)
        #expect(curve.points[2].celsius == 70.0 && curve.points[2].speedRatio == 0.50)
        #expect(curve.points[3].celsius == 80.0 && curve.points[3].speedRatio == 1.0)

        // Midpoint between 40°C (0.0) and 60°C (0.50) -> 50°C = 0.25 -> 1000 + 3900 * 0.25 = 1975 RPM
        let midEval = try curve.evaluate(
            currentCelsius: 50.0,
            minimumSafeRPM: m4MinRPM,
            maximumSafeRPM: m4MaxRPM
        )
        #expect(abs(midEval.interpolatedRatio - 0.25) < 0.0001)
        #expect(midEval.target.effectiveRPM == 1975)
        #expect(midEval.triggeredEmergencyProtection == false)

        // Cooling hysteresis: cooling from 60.0°C to 58.8°C (delta 1.2°C < 2.0°C deadband) holds 60.0°C (0.50 -> 2950 RPM)
        let heldEval = try curve.evaluate(
            currentCelsius: 58.8,
            previousEffectiveCelsius: 60.0,
            minimumSafeRPM: m4MinRPM,
            maximumSafeRPM: m4MaxRPM
        )
        #expect(heldEval.evaluatedCelsius == 60.0)
        #expect(heldEval.target.effectiveRPM == 2950)

        // Cooling past hysteresis deadband (57.5°C, delta 2.5°C >= 2.0°C) updates normally
        let droppedEval = try curve.evaluate(
            currentCelsius: 57.5,
            previousEffectiveCelsius: 60.0,
            minimumSafeRPM: m4MinRPM,
            maximumSafeRPM: m4MaxRPM
        )
        #expect(droppedEval.evaluatedCelsius == 57.5)
        #expect(droppedEval.target.effectiveRPM < 2950)
        #expect(droppedEval.target.effectiveRPM >= m4MinRPM)

        // Over-temperature or sensor failure triggers 100% F0Mx emergency cooling
        let emergencyEval = try curve.evaluate(
            currentCelsius: 99.0,
            minimumSafeRPM: m4MinRPM,
            maximumSafeRPM: m4MaxRPM
        )
        #expect(emergencyEval.triggeredEmergencyProtection == true)
        #expect(emergencyEval.target.effectiveRPM == m4MaxRPM)

        // Built-in Phase 2 presets always produce safe [F0Mn, F0Mx] outputs across full temperature sweep
        for preset in [FanCurveProfile.silentBalanced, .activeCooling, .maxPerformance] {
            for temp in stride(from: 25.0, through: 105.0, by: 10.0) {
                let eval = try preset.evaluate(
                    currentCelsius: temp,
                    minimumSafeRPM: m4MinRPM,
                    maximumSafeRPM: m4MaxRPM
                )
                #expect(eval.target.effectiveRPM >= m4MinRPM)
                #expect(eval.target.effectiveRPM <= m4MaxRPM)
            }
        }
    }

    @Test("CPU Core Average aggregation filters M4 TCMz spikes, EMA + asymmetric ramp limiter eliminates hunting, and emergency overtemp bypasses damping")
    func coreAverageEmaRampLimiterAndEmergencyBypass() throws {
        // Simulate real M4 Mac mini sensors: 10 calm cores ~46-48°C + one brief TCMz spike at 71.8°C
        let spikedSensors: [ThermalSensorReading] = [
            ThermalSensorReading(id: "smc:TCMz", label: "CPU 峰值核心簇 (TCMz)", celsius: 71.8, category: .cpu, source: .smc, rawKey: "TCMz", isPrimaryRepresentative: true),
            ThermalSensorReading(id: "smc:Tp01", label: "CPU P1", celsius: 48.0, category: .cpu, source: .smc, rawKey: "Tp01", isPrimaryRepresentative: true),
            ThermalSensorReading(id: "smc:Tp05", label: "CPU P2", celsius: 46.5, category: .cpu, source: .smc, rawKey: "Tp05", isPrimaryRepresentative: true),
            ThermalSensorReading(id: "smc:Tp09", label: "CPU P3", celsius: 47.0, category: .cpu, source: .smc, rawKey: "Tp09", isPrimaryRepresentative: true),
            ThermalSensorReading(id: "smc:Te05", label: "CPU E1", celsius: 45.5, category: .cpu, source: .smc, rawKey: "Te05", isPrimaryRepresentative: true)
        ]

        // 1. Core Average excludes TCMz (avg = 46.75°C) while preserving true instant peak (71.8°C) for safety!
        let avgSample = try #require(ThermalTemperatureEMAFilter.aggregate(for: .cpu, aggregation: .average, in: spikedSensors))
        #expect(abs(avgSample.drivingCelsius - 46.75) < 0.01)
        #expect(abs(avgSample.instantPeakCelsius - 71.8) < 0.01)
        #expect(avgSample.sampleSensorCount == 4)

        let peakSample = try #require(ThermalTemperatureEMAFilter.aggregate(for: .cpu, aggregation: .peak, in: spikedSensors))
        #expect(abs(peakSample.drivingCelsius - 71.8) < 0.01)

        // 2. EMA smoothing dampens rapid oscillating spikes (50°C <-> 72°C every 2s)
        var ema = ThermalTemperatureEMAFilter()
        let t0 = ema.update(rawDrivingCelsius: 50.0, atUptime: 100.0, profile: .balanced)
        #expect(t0 == 50.0)
        let t1 = ema.update(rawDrivingCelsius: 72.0, atUptime: 102.0, profile: .balanced)
        // With tau=9s and dt=2s, alpha ~0.20 -> smoothed jumps only ~4.4°C instead of +22°C!
        #expect(t1 > 54.0 && t1 < 58.0)

        // Gentle profile dampens even more strongly than responsive
        var gentleEMA = ThermalTemperatureEMAFilter()
        _ = gentleEMA.update(rawDrivingCelsius: 50.0, atUptime: 100.0, profile: .gentle)
        let g1 = gentleEMA.update(rawDrivingCelsius: 72.0, atUptime: 102.0, profile: .gentle)
        var responsiveEMA = ThermalTemperatureEMAFilter()
        _ = responsiveEMA.update(rawDrivingCelsius: 50.0, atUptime: 100.0, profile: .responsive)
        let r1 = responsiveEMA.update(rawDrivingCelsius: 72.0, atUptime: 102.0, profile: .responsive)
        #expect(g1 < t1 && t1 < r1)

        // 3. Fixed per-step asymmetric ramp limiter: strictly capped even after 60s idle (never overdrafts!)
        let climb = FanSpeedRampLimiter.computeNextTarget(
            desiredRPM: 3600,
            lastAppliedRPM: 1500,
            minimumSafeRPM: m4MinRPM,
            maximumSafeRPM: m4MaxRPM,
            isEmergency: false,
            elapsedSinceLastWrite: 60.0,
            profile: .balanced
        )
        #expect(climb.shouldWrite == true)
        #expect(climb.targetRPM == 1500 + ThermalSmoothingProfile.balanced.maxStepUpRPM) // fixed maxStepUpRPM, zero idle overdraft!

        let fall = FanSpeedRampLimiter.computeNextTarget(
            desiredRPM: 1500,
            lastAppliedRPM: 3000,
            minimumSafeRPM: m4MinRPM,
            maximumSafeRPM: m4MaxRPM,
            isEmergency: false,
            elapsedSinceLastWrite: 60.0,
            profile: .balanced
        )
        #expect(fall.shouldWrite == true)
        #expect(fall.targetRPM == 3000 - ThermalSmoothingProfile.balanced.maxStepDownRPM) // fixed maxStepDownRPM (~60% gentler), zero idle overdraft!

        // Tiny ripple within 30 RPM deadband -> zero write!
        let ripple = FanSpeedRampLimiter.computeNextTarget(
            desiredRPM: 2120,
            lastAppliedRPM: 2100,
            minimumSafeRPM: m4MinRPM,
            maximumSafeRPM: m4MaxRPM,
            isEmergency: false,
            elapsedSinceLastWrite: 4.0,
            profile: .balanced
        )
        #expect(ripple.shouldWrite == false)

        // Cadence throttle: too soon (< 1.35s) -> skip write
        let tooSoon = FanSpeedRampLimiter.computeNextTarget(
            desiredRPM: 3500,
            lastAppliedRPM: 2100,
            minimumSafeRPM: m4MinRPM,
            maximumSafeRPM: m4MaxRPM,
            isEmergency: false,
            elapsedSinceLastWrite: 0.8,
            profile: .balanced
        )
        #expect(tooSoon.shouldWrite == false)

        // 4. Emergency over-temperature bypasses cadence, ramp rate, and deadband immediately -> straight to F0Mx (4900)!
        let emergency = FanSpeedRampLimiter.computeNextTarget(
            desiredRPM: 1200,
            lastAppliedRPM: 1200,
            minimumSafeRPM: m4MinRPM,
            maximumSafeRPM: m4MaxRPM,
            isEmergency: true,
            elapsedSinceLastWrite: 0.2,
            profile: .gentle
        )
        #expect(emergency.shouldWrite == true)
        #expect(emergency.isEmergencyBypass == true)
        #expect(emergency.targetRPM == m4MaxRPM)

        // 5. Guided beginner curve generator produces strictly monotonic 4-point curve
        let guided = try FanCurveProfile.makeGuidedCurve(
            id: "guided.test",
            name: "简易测试",
            startCelsius: 52.0,
            fullSpeedCelsius: 88.0,
            baseSpeedRatio: 0.1
        )
        #expect(guided.points.count == 4)
        #expect(guided.points.first?.celsius == 52.0)
        #expect(guided.points.last?.celsius == 88.0)
        #expect(guided.points.last?.speedRatio == 1.0)
        for idx in 1..<guided.points.count {
            #expect(guided.points[idx].celsius > guided.points[idx - 1].celsius)
            #expect(guided.points[idx].speedRatio >= guided.points[idx - 1].speedRatio)
        }
    }

    @Test("FanModeTransitionRamp defines preset-tuned asymmetric glides, maps custom curves, and decodes legacy JSON")
    func modeTransitionRampProfilesAndLimiterBehavior() throws {
        // 1. Built-in presets carry distinct ordered transition ramps (up faster than down, silent < active < max)
        let silent = try #require(FanCurveProfile.silentBalanced.transitionRamp)
        let active = try #require(FanCurveProfile.activeCooling.transitionRamp)
        let maxPerf = try #require(FanCurveProfile.maxPerformance.transitionRamp)

        #expect(silent.maxStepUpRPM == 200 && silent.maxStepDownRPM == 120)
        #expect(active.maxStepUpRPM == 300 && active.maxStepDownRPM == 180)
        #expect(maxPerf.maxStepUpRPM == 400 && maxPerf.maxStepDownRPM == 220)
        #expect(silent.maxStepUpRPM < active.maxStepUpRPM && active.maxStepUpRPM < maxPerf.maxStepUpRPM)
        #expect(silent.maxStepDownRPM < silent.maxStepUpRPM)
        #expect(active.maxStepDownRPM < active.maxStepUpRPM)
        #expect(maxPerf.maxStepDownRPM < maxPerf.maxStepUpRPM)
        #expect(silent.minWriteIntervalSeconds < 0.5)
        #expect(silent.maxDurationSeconds == 15.0)

        // 2. Custom curves without explicit transitionRamp follow user's global smoothing profile
        let custom = try FanCurveProfile.makeGuidedCurve(
            id: "custom.transition.map",
            name: "自定义",
            startCelsius: 50.0,
            fullSpeedCelsius: 86.0
        )
        #expect(custom.transitionRamp == nil)
        #expect(custom.resolvedTransitionRamp(fallbackSmoothingProfile: .gentle) == .silentBalanced)
        #expect(custom.resolvedTransitionRamp(fallbackSmoothingProfile: .balanced) == .activeCooling)
        #expect(custom.resolvedTransitionRamp(fallbackSmoothingProfile: .responsive) == .maxPerformance)

        // 3. Backward-compatible JSON decoding without `transitionRamp` key
        let legacyJSON = Data("""
        {
          "id": "legacy.curve",
          "name": "旧版曲线",
          "sensorCategory": "cpu",
          "points": [
            {"celsius": 50, "speedRatio": 0.0},
            {"celsius": 85, "speedRatio": 1.0}
          ],
          "hysteresisCelsius": 2.5,
          "emergencyThresholdCelsius": 100
        }
        """.utf8)
        let decoded = try JSONDecoder().decode(FanCurveProfile.self, from: legacyJSON)
        #expect(decoded.transitionRamp == nil)
        #expect(decoded.resolvedTransitionRamp(fallbackSmoothingProfile: .balanced) == .activeCooling)

        // 4. FanSpeedRampLimiter uses transition step caps & 0.42s write guard when transitionRamp is active
        let tooEarly = FanSpeedRampLimiter.computeNextTarget(
            desiredRPM: 3600,
            lastAppliedRPM: 1400,
            minimumSafeRPM: m4MinRPM,
            maximumSafeRPM: m4MaxRPM,
            isEmergency: false,
            elapsedSinceLastWrite: 0.30,
            profile: .balanced,
            transitionRamp: .activeCooling
        )
        #expect(tooEarly.shouldWrite == false)

        let transitionUp = FanSpeedRampLimiter.computeNextTarget(
            desiredRPM: 3600,
            lastAppliedRPM: 1400,
            minimumSafeRPM: m4MinRPM,
            maximumSafeRPM: m4MaxRPM,
            isEmergency: false,
            elapsedSinceLastWrite: 0.50,
            profile: .balanced,
            transitionRamp: .activeCooling
        )
        #expect(transitionUp.shouldWrite == true)
        #expect(transitionUp.targetRPM == 1700) // +300 transition step

        let transitionDown = FanSpeedRampLimiter.computeNextTarget(
            desiredRPM: 1200,
            lastAppliedRPM: 3000,
            minimumSafeRPM: m4MinRPM,
            maximumSafeRPM: m4MaxRPM,
            isEmergency: false,
            elapsedSinceLastWrite: 0.50,
            profile: .balanced,
            transitionRamp: .activeCooling
        )
        #expect(transitionDown.shouldWrite == true)
        #expect(transitionDown.targetRPM == 2820) // -180 gentler down step
    }
}
