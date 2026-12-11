import FormaCore
import Foundation
import Observation

public struct ThermalCurvePointItem: Codable, Sendable, Equatable, Hashable {
    public var celsius: Double
    /// Normalized `[0.0, 1.0]` fan speed within hardware `[F0Mn, F0Mx]` (`0.0` = `F0Mn`, strictly NEVER `0 RPM`)
    public var speedRatio: Double

    public init(celsius: Double, speedRatio: Double) {
        self.celsius = celsius
        self.speedRatio = speedRatio
    }
}

public struct ThermalCurveDescriptor: Identifiable, Codable, Sendable, Equatable, Hashable {
    public static let absoluteSafeFloorRPM: Int = 500
    public static let defaultEmergencyRedlineCelsius: Double = 105.0

    public let id: String
    public var name: String
    public let isBuiltInPreset: Bool
    public var sensorCategory: ThermalSensorCategory
    public var points: [ThermalCurvePointItem]
    public var hysteresisCelsius: Double
    public var emergencyThresholdCelsius: Double

    public init(
        id: String,
        name: String,
        isBuiltInPreset: Bool = false,
        sensorCategory: ThermalSensorCategory = .cpu,
        points: [ThermalCurvePointItem],
        hysteresisCelsius: Double = 2.0,
        emergencyThresholdCelsius: Double = ThermalCurveDescriptor.defaultEmergencyRedlineCelsius
    ) {
        self.id = id
        self.name = name
        self.isBuiltInPreset = isBuiltInPreset
        self.sensorCategory = sensorCategory
        self.points = Self.sanitizePoints(points)
        self.hysteresisCelsius = hysteresisCelsius.isFinite
            ? min(max(hysteresisCelsius, 0.0), 8.0)
            : 2.0
        self.emergencyThresholdCelsius = emergencyThresholdCelsius.isFinite
            ? min(max(emergencyThresholdCelsius, 85.0), 110.0)
            : Self.defaultEmergencyRedlineCelsius
    }

    public static var builtInPresetsFallback: [ThermalCurveDescriptor] {
        [
            ThermalCurveDescriptor(
                id: "preset.silent_balanced",
                name: "静音均衡",
                isBuiltInPreset: true,
                sensorCategory: .cpu,
                points: [
                    ThermalCurvePointItem(celsius: 52.0, speedRatio: 0.0),
                    ThermalCurvePointItem(celsius: 66.0, speedRatio: 0.22),
                    ThermalCurvePointItem(celsius: 78.0, speedRatio: 0.58),
                    ThermalCurvePointItem(celsius: 90.0, speedRatio: 1.0)
                ],
                hysteresisCelsius: 3.0,
                emergencyThresholdCelsius: 100.0
            ),
            ThermalCurveDescriptor(
                id: "preset.active_cooling",
                name: "积极散热",
                isBuiltInPreset: true,
                sensorCategory: .cpu,
                points: [
                    ThermalCurvePointItem(celsius: 48.0, speedRatio: 0.10),
                    ThermalCurvePointItem(celsius: 60.0, speedRatio: 0.32),
                    ThermalCurvePointItem(celsius: 74.0, speedRatio: 0.70),
                    ThermalCurvePointItem(celsius: 86.0, speedRatio: 1.0)
                ],
                hysteresisCelsius: 2.5,
                emergencyThresholdCelsius: 100.0
            ),
            ThermalCurveDescriptor(
                id: "preset.max_performance",
                name: "高负载开发",
                isBuiltInPreset: true,
                sensorCategory: .cpu,
                points: [
                    ThermalCurvePointItem(celsius: 44.0, speedRatio: 0.20),
                    ThermalCurvePointItem(celsius: 56.0, speedRatio: 0.45),
                    ThermalCurvePointItem(celsius: 68.0, speedRatio: 0.78),
                    ThermalCurvePointItem(celsius: 80.0, speedRatio: 1.0)
                ],
                hysteresisCelsius: 2.5,
                emergencyThresholdCelsius: 100.0
            )
        ]
    }

    public static func makeGuidedCurve(
        id: String,
        name: String,
        sensorCategory: ThermalSensorCategory = .cpu,
        startCelsius: Double,
        fullSpeedCelsius: Double,
        baseSpeedRatio: Double = 0.0,
        hysteresisCelsius: Double = 2.5,
        emergencyThresholdCelsius: Double = 100.0
    ) -> ThermalCurveDescriptor {
        let clampedStart = min(max(startCelsius.isFinite ? startCelsius : 52.0, 32.0), 78.0)
        let clampedFull = min(max(fullSpeedCelsius.isFinite ? fullSpeedCelsius : 88.0, clampedStart + 12.0), 98.0)
        let base = min(max(baseSpeedRatio.isFinite ? baseSpeedRatio : 0.0, 0.0), 0.50)
        let span = clampedFull - clampedStart

        let pts: [ThermalCurvePointItem] = [
            ThermalCurvePointItem(celsius: clampedStart, speedRatio: base),
            ThermalCurvePointItem(
                celsius: (clampedStart + span * 0.35).rounded(),
                speedRatio: base + (1.0 - base) * 0.22
            ),
            ThermalCurvePointItem(
                celsius: (clampedStart + span * 0.70).rounded(),
                speedRatio: base + (1.0 - base) * 0.62
            ),
            ThermalCurvePointItem(celsius: clampedFull, speedRatio: 1.0)
        ]

        return ThermalCurveDescriptor(
            id: id,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "自定义温控曲线" : name,
            isBuiltInPreset: false,
            sensorCategory: sensorCategory,
            points: pts,
            hysteresisCelsius: hysteresisCelsius,
            emergencyThresholdCelsius: emergencyThresholdCelsius
        )
    }

    public var builtInTagline: String {
        switch id {
        case "preset.silent_balanced":
            return "日常安静无声，持续中高载再缓缓提速"
        case "preset.active_cooling":
            return "温和微风循环，日常主力兼顾凉爽与静音"
        case "preset.max_performance":
            return "提前排热压温，适合长时间编译、渲染或 AI 负载"
        default:
            if let first = points.first, let last = points.last {
                return String(format: "%.0f°C 起转 → %.0f°C 满速", first.celsius, last.celsius)
            }
            return "自定义温控策略"
        }
    }

    public var rangeSummaryText: String {
        guard let first = points.first, let last = points.last else { return "" }
        return String(format: "%.0f°C 起转 · %.0f°C 满速", first.celsius, last.celsius)
    }

    public static func sanitizePoints(_ rawPoints: [ThermalCurvePointItem]) -> [ThermalCurvePointItem] {
        let valid = rawPoints.filter { $0.celsius.isFinite && $0.speedRatio.isFinite }
        guard valid.count >= 2 else {
            return [
                ThermalCurvePointItem(celsius: 45.0, speedRatio: 0.10),
                ThermalCurvePointItem(celsius: 85.0, speedRatio: 1.00)
            ]
        }

        let sorted = valid.sorted { $0.celsius < $1.celsius }
        var result: [ThermalCurvePointItem] = []
        result.reserveCapacity(sorted.count)

        var runningMaxRatio = 0.0
        for item in sorted {
            let temp = min(max(item.celsius, 25.0), 108.0)
            let ratio = min(max(item.speedRatio, 0.0), 1.0)
            let monotonicRatio = max(runningMaxRatio, ratio)
            runningMaxRatio = monotonicRatio

            if let last = result.last, abs(last.celsius - temp) < 0.5 {
                result[result.count - 1] = ThermalCurvePointItem(
                    celsius: temp,
                    speedRatio: max(last.speedRatio, monotonicRatio)
                )
            } else {
                result.append(ThermalCurvePointItem(celsius: temp, speedRatio: monotonicRatio))
            }
        }

        if result.count < 2 {
            let first = result.first ?? ThermalCurvePointItem(celsius: 45.0, speedRatio: 0.10)
            let secondTemp = min(first.celsius + 25.0, 100.0)
            return [
                ThermalCurvePointItem(celsius: min(first.celsius, secondTemp - 5.0), speedRatio: first.speedRatio),
                ThermalCurvePointItem(celsius: secondTemp, speedRatio: max(first.speedRatio, 1.0))
            ]
        }
        return result
    }

    public func interpolateSpeedRatio(forCelsius celsius: Double) -> Double {
        guard celsius.isFinite else { return 1.0 }
        if celsius >= emergencyThresholdCelsius {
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
                let delta = high.celsius - low.celsius
                guard delta > 0.0001 else { return high.speedRatio }
                let progress = (celsius - low.celsius) / delta
                return min(max(low.speedRatio + (high.speedRatio - low.speedRatio) * progress, 0.0), 1.0)
            }
        }
        return last.speedRatio
    }

    public func evaluateCoolingHysteresisTemp(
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
        if currentCelsius < previous, (previous - currentCelsius) < hysteresisCelsius {
            return previous
        }
        return currentCelsius
    }

    /// Maps `[0.0, 1.0]` strictly into `[F0Mn, F0Mx]` with an absolute >= 500 RPM floor (NEVER 0 RPM).
    public static func clampedTargetRPM(
        forSpeedRatio ratio: Double,
        minimumSafeRPM: Int,
        maximumSafeRPM: Int
    ) -> Int {
        let safeMin = max(minimumSafeRPM, absoluteSafeFloorRPM)
        let safeMax = max(maximumSafeRPM, safeMin)
        if !ratio.isFinite || ratio >= 1.0 {
            return safeMax
        }
        if ratio <= 0.0 {
            return safeMin
        }
        let mapped = Double(safeMin) + Double(safeMax - safeMin) * ratio
        let rounded = Int(mapped.rounded())
        return min(max(rounded, safeMin), safeMax)
    }

    public func evaluateTargetRPM(
        forCelsius celsius: Double,
        previousEffectiveCelsius: Double? = nil,
        minimumSafeRPM: Int,
        maximumSafeRPM: Int
    ) -> (rpm: Int, ratio: Double, isEmergencyRedline: Bool) {
        if !celsius.isFinite || celsius >= emergencyThresholdCelsius {
            let maxRPM = Self.clampedTargetRPM(
                forSpeedRatio: 1.0,
                minimumSafeRPM: minimumSafeRPM,
                maximumSafeRPM: maximumSafeRPM
            )
            return (maxRPM, 1.0, true)
        }
        let effectiveTemp = evaluateCoolingHysteresisTemp(
            currentCelsius: celsius,
            previousEffectiveCelsius: previousEffectiveCelsius
        )
        if effectiveTemp >= emergencyThresholdCelsius {
            let maxRPM = Self.clampedTargetRPM(
                forSpeedRatio: 1.0,
                minimumSafeRPM: minimumSafeRPM,
                maximumSafeRPM: maximumSafeRPM
            )
            return (maxRPM, 1.0, true)
        }
        let ratio = interpolateSpeedRatio(forCelsius: effectiveTemp)
        let rpm = Self.clampedTargetRPM(
            forSpeedRatio: ratio,
            minimumSafeRPM: minimumSafeRPM,
            maximumSafeRPM: maximumSafeRPM
        )
        return (rpm, ratio, false)
    }
}

public protocol ThermalCurveBridging: Sendable {
    func builtInPresets() async -> [ThermalCurveDescriptor]
    func customCurves() async -> [ThermalCurveDescriptor]
    func upsertCustomCurve(_ descriptor: ThermalCurveDescriptor) async throws
    func removeCustomCurve(id: String) async throws
}

public enum ThermalControlPanelTab: String, CaseIterable, Identifiable, Sendable {
    case systemAuto
    case smartCurve
    case fixedRPM

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .systemAuto:
            return "系统自动"
        case .smartCurve:
            return "智能温控"
        case .fixedRPM:
            return "固定转速"
        }
    }

    public var subtitle: String {
        switch self {
        case .systemAuto:
            return "交由 macOS 原生管理"
        case .smartCurve:
            return "按温度平滑线性调速"
        case .fixedRPM:
            return "按设定转速恒定运行"
        }
    }

    public var symbolName: String {
        switch self {
        case .systemAuto:
            return "apple.logo"
        case .smartCurve:
            return "waveform.path.ecg"
        case .fixedRPM:
            return "gauge.with.needle.fill"
        }
    }
}

public struct FixedRPMPresetSlot: Identifiable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let rpm: Int
    public let ratioPercent: Int

    public init(id: String, title: String, rpm: Int, ratioPercent: Int) {
        self.id = id
        self.title = title
        self.rpm = rpm
        self.ratioPercent = ratioPercent
    }

    /// Generates 5 acoustically practical fixed-speed presets strictly within hardware `[F0Mn, F0Mx]`.
    public static func presets(minimumSafeRPM: Int, maximumSafeRPM: Int) -> [FixedRPMPresetSlot] {
        let safeMin = max(minimumSafeRPM, ThermalCurveDescriptor.absoluteSafeFloorRPM)
        let safeMax = max(maximumSafeRPM, safeMin + 200)
        let span = Double(safeMax - safeMin)

        let defs: [(id: String, title: String, ratio: Double)] = [
            ("quiet", "静音", 0.0),
            ("comfort", "舒适", 0.20),
            ("cool", "凉爽", 0.42),
            ("strong", "强冷", 0.68),
            ("max", "全速", 1.0)
        ]

        return defs.map { def in
            let rawRPM: Int
            if def.ratio <= 0.0 {
                rawRPM = safeMin
            } else if def.ratio >= 1.0 {
                rawRPM = safeMax
            } else {
                let interpolated = Double(safeMin) + span * def.ratio
                let snapped = Int((interpolated / 50.0).rounded()) * 50
                rawRPM = min(max(snapped, safeMin), safeMax)
            }
            return FixedRPMPresetSlot(
                id: def.id,
                title: def.title,
                rpm: rawRPM,
                ratioPercent: Int((def.ratio * 100.0).rounded())
            )
        }
    }
}

@Observable
@MainActor
public final class ThermalCurveEditorState {
    public static let minPointCount = 2
    public static let maxPointCount = 6
    public static let chartMinCelsius: Double = 30.0
    public static let chartMaxCelsius: Double = 110.0

    public var builtInPresets: [ThermalCurveDescriptor] = ThermalCurveDescriptor.builtInPresetsFallback
    public var customCurves: [ThermalCurveDescriptor] = []

    public var selectedPanelTab: ThermalControlPanelTab = .systemAuto
    public var showQuickRangeBuilder: Bool = false
    public var showAdvancedCurveCanvas: Bool = false

    public var guidedStartCelsius: Double = 52.0
    public var guidedFullSpeedCelsius: Double = 88.0
    public var guidedBaseSpeedRatio: Double = 0.0

    public var draftID: String = "custom.default"
    public var draftName: String = "我的静音开发曲线"
    public var isViewingBuiltInPreset: Bool = false
    public var draftSensorCategory: ThermalSensorCategory = .cpu
    public var draftPoints: [ThermalCurvePointItem] = [
        ThermalCurvePointItem(celsius: 52.0, speedRatio: 0.0),
        ThermalCurvePointItem(celsius: 66.0, speedRatio: 0.22),
        ThermalCurvePointItem(celsius: 78.0, speedRatio: 0.58),
        ThermalCurvePointItem(celsius: 90.0, speedRatio: 1.00)
    ]
    public var draftHysteresisCelsius: Double = 2.5
    public var draftEmergencyCelsius: Double = ThermalCurveDescriptor.defaultEmergencyRedlineCelsius

    public var selectedPointIndex: Int = 1
    public var draggingPointIndex: Int?
    public var pendingDeleteCurveID: String?

    public init() {}

    public func syncTabToActiveMode(_ mode: ThermalControlMode) {
        switch mode {
        case .systemAuto:
            selectedPanelTab = .systemAuto
        case .preset, .customCurve:
            selectedPanelTab = .smartCurve
        case .fixedRPM:
            selectedPanelTab = .fixedRPM
        }
    }

    public func setGuidedRange(startCelsius: Double? = nil, fullSpeedCelsius: Double? = nil, baseSpeedRatio: Double? = nil) {
        let nextStart = min(max((startCelsius ?? guidedStartCelsius).rounded(), 34.0), 76.0)
        let rawFull = (fullSpeedCelsius ?? guidedFullSpeedCelsius).rounded()
        let nextFull = min(max(rawFull, nextStart + 12.0), 98.0)
        let nextBase = min(max(baseSpeedRatio ?? guidedBaseSpeedRatio, 0.0), 0.45)

        guidedStartCelsius = nextStart
        guidedFullSpeedCelsius = nextFull
        guidedBaseSpeedRatio = nextBase

        promoteBuiltInToEditableCustomIfNeeded()
        let generated = ThermalCurveDescriptor.makeGuidedCurve(
            id: draftID,
            name: draftName,
            sensorCategory: draftSensorCategory,
            startCelsius: nextStart,
            fullSpeedCelsius: nextFull,
            baseSpeedRatio: nextBase,
            hysteresisCelsius: draftHysteresisCelsius,
            emergencyThresholdCelsius: draftEmergencyCelsius
        )
        draftPoints = generated.points
        selectedPointIndex = min(selectedPointIndex, max(0, draftPoints.count - 1))
    }

    public var currentDescriptorPreview: ThermalCurveDescriptor {
        ThermalCurveDescriptor(
            id: draftID,
            name: draftName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "自定义温控曲线" : draftName,
            isBuiltInPreset: isViewingBuiltInPreset,
            sensorCategory: draftSensorCategory,
            points: draftPoints,
            hysteresisCelsius: draftHysteresisCelsius,
            emergencyThresholdCelsius: draftEmergencyCelsius
        )
    }

    public func loadDescriptor(_ descriptor: ThermalCurveDescriptor) {
        draftID = descriptor.id
        draftName = descriptor.name
        isViewingBuiltInPreset = descriptor.isBuiltInPreset
        draftSensorCategory = descriptor.sensorCategory
        draftPoints = descriptor.points
        draftHysteresisCelsius = descriptor.hysteresisCelsius
        draftEmergencyCelsius = descriptor.emergencyThresholdCelsius
        if let first = descriptor.points.first, let last = descriptor.points.last {
            guidedStartCelsius = first.celsius
            guidedFullSpeedCelsius = max(last.celsius, first.celsius + 12.0)
            guidedBaseSpeedRatio = min(max(first.speedRatio, 0.0), 0.45)
        }
        selectedPointIndex = min(max(0, selectedPointIndex), max(0, draftPoints.count - 1))
        draggingPointIndex = nil
    }

    public func startNewCustomCurve() {
        let index = customCurves.count + 1
        draftID = "custom.\(UUID().uuidString.prefix(8).lowercased())"
        draftName = "自定义曲线 \(index)"
        isViewingBuiltInPreset = false
        draftSensorCategory = .cpu
        draftPoints = [
            ThermalCurvePointItem(celsius: 42.0, speedRatio: 0.0),
            ThermalCurvePointItem(celsius: 60.0, speedRatio: 0.30),
            ThermalCurvePointItem(celsius: 76.0, speedRatio: 0.70),
            ThermalCurvePointItem(celsius: 90.0, speedRatio: 1.0)
        ]
        draftHysteresisCelsius = 2.0
        draftEmergencyCelsius = 105.0
        selectedPointIndex = 1
        draggingPointIndex = nil
    }

    public func promoteBuiltInToEditableCustomIfNeeded() {
        guard isViewingBuiltInPreset else { return }
        draftID = "custom.\(UUID().uuidString.prefix(8).lowercased())"
        draftName = "\(draftName)（自定义副本）"
        isViewingBuiltInPreset = false
    }

    public func setDraftName(_ newName: String) {
        guard newName != draftName else { return }
        if isViewingBuiltInPreset {
            draftID = "custom.\(UUID().uuidString.prefix(8).lowercased())"
            isViewingBuiltInPreset = false
        }
        draftName = newName
    }

    public func setDraftSensorCategory(_ category: ThermalSensorCategory) {
        guard category != draftSensorCategory else { return }
        promoteBuiltInToEditableCustomIfNeeded()
        draftSensorCategory = category
    }

    public func updatePoint(at index: Int, celsius: Double, speedRatio: Double) {
        guard celsius.isFinite, speedRatio.isFinite, draftPoints.indices.contains(index) else { return }
        promoteBuiltInToEditableCustomIfNeeded()

        let minAllowedTemp: Double = index > 0
            ? (draftPoints[index - 1].celsius + 2.0)
            : Self.chartMinCelsius
        let maxCeiling = min(draftEmergencyCelsius - 2.0, Self.chartMaxCelsius - 2.0)
        let maxAllowedTemp: Double = index < (draftPoints.count - 1)
            ? (draftPoints[index + 1].celsius - 2.0)
            : maxCeiling

        let clampedTemp: Double
        if minAllowedTemp <= maxAllowedTemp {
            clampedTemp = (min(max(celsius, minAllowedTemp), maxAllowedTemp) * 2.0).rounded() / 2.0
        } else {
            clampedTemp = draftPoints[index].celsius
        }

        let clampedRatio = min(max(speedRatio, 0.0), 1.0)
        var next = draftPoints
        next[index] = ThermalCurvePointItem(celsius: clampedTemp, speedRatio: clampedRatio)

        // Enforce monotonic non-decreasing curve:
        // Lower preceding points if user dragged below them, and lift trailing points if dragged above them
        if index > 0 {
            for i in stride(from: index - 1, through: 0, by: -1) {
                if next[i].speedRatio > next[i + 1].speedRatio {
                    next[i].speedRatio = next[i + 1].speedRatio
                }
            }
        }
        if index < next.count - 1 {
            for i in (index + 1)..<next.count {
                if next[i].speedRatio < next[i - 1].speedRatio {
                    next[i].speedRatio = next[i - 1].speedRatio
                }
            }
        }

        draftPoints = next
        selectedPointIndex = index
    }

    public func addControlPoint() {
        guard draftPoints.count < Self.maxPointCount else { return }
        promoteBuiltInToEditableCustomIfNeeded()

        // Find largest gap between adjacent points
        var bestInsertAfter = 0
        var widestGap = -1.0
        for i in 0..<(draftPoints.count - 1) {
            let gap = draftPoints[i + 1].celsius - draftPoints[i].celsius
            if gap > widestGap {
                widestGap = gap
                bestInsertAfter = i
            }
        }

        guard widestGap >= 4.0 else { return }
        let left = draftPoints[bestInsertAfter]
        let right = draftPoints[bestInsertAfter + 1]
        let midTemp = ((left.celsius + right.celsius) * 0.5).rounded()
        let midRatio = min(max((left.speedRatio + right.speedRatio) * 0.5, left.speedRatio), right.speedRatio)

        var next = draftPoints
        let insertIdx = bestInsertAfter + 1
        next.insert(ThermalCurvePointItem(celsius: midTemp, speedRatio: midRatio), at: insertIdx)
        draftPoints = next
        selectedPointIndex = insertIdx
    }

    public func removeSelectedPoint() {
        guard draftPoints.count > Self.minPointCount,
              draftPoints.indices.contains(selectedPointIndex)
        else {
            return
        }
        promoteBuiltInToEditableCustomIfNeeded()
        draftPoints.remove(at: selectedPointIndex)
        selectedPointIndex = min(selectedPointIndex, draftPoints.count - 1)
    }

    public func setEmergencyRedline(_ celsius: Double) {
        guard celsius.isFinite else { return }
        promoteBuiltInToEditableCustomIfNeeded()
        let clamped = min(max(celsius.rounded(), 90.0), 108.0)
        draftEmergencyCelsius = clamped

        // Ensure all curve points stay strictly below emergency redline
        var next = draftPoints
        var ceiling = clamped - 2.0
        for idx in stride(from: next.count - 1, through: 0, by: -1) {
            if next[idx].celsius > ceiling {
                next[idx].celsius = max(Self.chartMinCelsius + Double(idx) * 2.0, ceiling)
            }
            ceiling = next[idx].celsius - 2.0
        }
        draftPoints = ThermalCurveDescriptor.sanitizePoints(next)
    }

    public func setHysteresis(_ celsius: Double) {
        guard celsius.isFinite else { return }
        promoteBuiltInToEditableCustomIfNeeded()
        draftHysteresisCelsius = (min(max(celsius, 0.5), 6.0) * 2.0).rounded() / 2.0
    }

    public func buildSaveableCustomDescriptor() -> ThermalCurveDescriptor {
        if isViewingBuiltInPreset {
            promoteBuiltInToEditableCustomIfNeeded()
        }
        let cleanName = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        return ThermalCurveDescriptor(
            id: draftID,
            name: cleanName.isEmpty ? "自定义温控曲线" : cleanName,
            isBuiltInPreset: false,
            sensorCategory: draftSensorCategory,
            points: draftPoints,
            hysteresisCelsius: draftHysteresisCelsius,
            emergencyThresholdCelsius: draftEmergencyCelsius
        )
    }
}
