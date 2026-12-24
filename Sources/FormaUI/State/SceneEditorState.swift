import FormaCore
import Foundation
import Observation

public enum SceneTriggerDraftKind: String, CaseIterable, Identifiable, Sendable {
    case manual
    case displayConnected
    case displayDisconnected
    case scheduledTime
    case thermalPressure
    case appLaunched
    case appTerminated

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .manual:
            return "手动一键触发"
        case .displayConnected:
            return "外接显示器接入"
        case .displayDisconnected:
            return "外接显示器断开"
        case .scheduledTime:
            return "每日/工作日定时触发"
        case .thermalPressure:
            return "系统热压力达到阈值"
        case .appLaunched:
            return "指定应用启动时"
        case .appTerminated:
            return "指定应用退出时"
        }
    }
}

public enum SceneScheduleScopeOption: String, CaseIterable, Identifiable, Sendable {
    case everyDay
    case workdays
    case weekends

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .everyDay:
            return "每天"
        case .workdays:
            return "工作日（周一至周五）"
        case .weekends:
            return "周末（周六、周日）"
        }
    }

    public var weekdays: Set<SceneWeekday> {
        switch self {
        case .everyDay:
            return SceneWeekday.everyDay
        case .workdays:
            return SceneWeekday.workdays
        case .weekends:
            return SceneWeekday.weekends
        }
    }
}

public enum SceneActionDraftKind: String, CaseIterable, Identifiable, Sendable {
    case externalBrightness
    case switchAudioOutput
    case setMasterVolume
    case capMasterVolume
    case sleepAssertion
    case thermalMode

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .externalBrightness:
            return "设置外接屏纯硬件亮度"
        case .switchAudioOutput:
            return "切换默认音频输出设备"
        case .setMasterVolume:
            return "设置主音量百分比"
        case .capMasterVolume:
            return "限制主音量最高上限"
        case .sleepAssertion:
            return "切换电源防休眠策略"
        case .thermalMode:
            return "切换温控与风扇模式"
        }
    }
}

@Observable
@MainActor
public final class SceneEditorState {
    public static let curatedSymbolChoices: [(symbol: String, label: String)] = [
        ("sparkles", "星光联动"),
        ("bolt.shield.fill", "高能开发"),
        ("moon.stars.fill", "深夜静谧"),
        ("display.2", "外接桌面"),
        ("headphones", "专注音频"),
        ("film.fill", "影音观影"),
        ("fan.fill", "散热优先"),
        ("cup.and.saucer.fill", "防休眠常亮")
    ]

    public var isPresented = false
    public var isEditingExisting = false
    public var editingSceneID: UUID = UUID()
    public var isBuiltInScene = false

    public var nameDraft: String = ""
    public var symbolDraft: String = "sparkles"
    public var isEnabledDraft: Bool = true
    public var cooldownSecondsDraft: Double = 15.0
    public var triggersDraft: [SceneTrigger] = [.manual]
    public var actionsDraft: [SceneAction] = []

    // Draft composer for adding a new Trigger
    public var selectedTriggerKind: SceneTriggerDraftKind = .displayConnected
    public var triggerDisplayKeyword: String = ""
    public var triggerHour: Int = 23
    public var triggerMinute: Int = 0
    public var triggerScheduleScope: SceneScheduleScopeOption = .everyDay
    public var triggerThermalThreshold: SystemThermalPressure = .serious
    public var triggerAppBundleID: String = ""

    // Draft composer for adding a new Action
    public var selectedActionKind: SceneActionDraftKind = .externalBrightness
    public var actionBrightnessRatio: Double = 0.60
    public var actionDisplayKeyword: String = ""
    public var actionAudioNameKeyword: String = ""
    public var actionAudioTransportFilter: AudioTransportKind? = nil
    public var actionVolumeRatio: Double = 0.35
    public var actionSleepMode: SleepAssertionMode = .preventIdleSleep
    public var actionThermalModeSelection: String = "preset:\(ThermalPresetID.activeCooling)"

    public var pendingDeleteSceneID: UUID?
    public var validationError: String?

    public init() {}

    public func startCreatingNew() {
        editingSceneID = UUID()
        isEditingExisting = false
        isBuiltInScene = false
        nameDraft = "自定义联动场景"
        symbolDraft = "sparkles"
        isEnabledDraft = true
        cooldownSecondsDraft = 15.0
        triggersDraft = [.manual]
        actionsDraft = [
            .setExternalDisplayBrightness(brightness: 0.60, displayNameContains: nil)
        ]
        validationError = nil
        pendingDeleteSceneID = nil
        isPresented = true
    }

    public func startEditing(_ scene: SmartScene) {
        editingSceneID = scene.id
        isEditingExisting = true
        isBuiltInScene = scene.isBuiltIn
        nameDraft = scene.name
        symbolDraft = scene.symbolName
        isEnabledDraft = scene.isEnabled
        cooldownSecondsDraft = min(max(scene.cooldownSeconds, 0.0), 300.0)
        triggersDraft = scene.triggers.isEmpty ? [.manual] : scene.triggers
        actionsDraft = scene.actions.map(Self.normalizeThermalActionPresetID)
        actionThermalModeSelection = Self.normalizeThermalModeSelection(actionThermalModeSelection)
        validationError = nil
        pendingDeleteSceneID = nil
        isPresented = true
    }

    public func cancel() {
        isPresented = false
        validationError = nil
    }

    public func appendConstructedTrigger() {
        validationError = nil
        let built: SceneTrigger

        switch selectedTriggerKind {
        case .manual:
            built = .manual
        case .displayConnected:
            let kw = triggerDisplayKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
            built = .displayConnected(nameContains: kw.isEmpty ? nil : kw)
        case .displayDisconnected:
            let kw = triggerDisplayKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
            built = .displayDisconnected(nameContains: kw.isEmpty ? nil : kw)
        case .scheduledTime:
            guard (0...23).contains(triggerHour),
                  (0...59).contains(triggerMinute),
                  !triggerScheduleScope.weekdays.isEmpty
            else {
                validationError = "定时触发时间必须在 00:00 ~ 23:59 之间且至少包含 1 个有效星期"
                return
            }
            built = .scheduledTime(
                hour: triggerHour,
                minute: triggerMinute,
                weekdays: triggerScheduleScope.weekdays
            )
        case .thermalPressure:
            guard triggerThermalThreshold != .nominal else {
                validationError = "热压力触发阈值不能设为「正常」，请至少选择「微温」及以上"
                return
            }
            built = .thermalPressureAtLeast(triggerThermalThreshold)
        case .appLaunched:
            let bid = triggerAppBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !bid.isEmpty else {
                validationError = "请输入或选择要监听启动的应用 Bundle ID"
                return
            }
            built = .appLaunched(bundleID: bid)
        case .appTerminated:
            let bid = triggerAppBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !bid.isEmpty else {
                validationError = "请输入或选择要监听退出的应用 Bundle ID"
                return
            }
            built = .appTerminated(bundleID: bid)
        }

        if !triggersDraft.contains(built) {
            triggersDraft.append(built)
        }
    }

    public func removeTrigger(at index: Int) {
        guard triggersDraft.indices.contains(index) else { return }
        triggersDraft.remove(at: index)
        if triggersDraft.isEmpty {
            triggersDraft = [.manual]
        }
    }

    public func appendConstructedAction() {
        validationError = nil
        let built: SceneAction

        switch selectedActionKind {
        case .externalBrightness:
            guard actionBrightnessRatio.isFinite, (0.0...1.0).contains(actionBrightnessRatio) else {
                validationError = "外接屏纯硬件亮度数值必须在 0% ~ 100% 范围内"
                return
            }
            let kw = actionDisplayKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
            built = .setExternalDisplayBrightness(
                brightness: actionBrightnessRatio,
                displayNameContains: kw.isEmpty ? nil : kw
            )
        case .switchAudioOutput:
            let kw = actionAudioNameKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !kw.isEmpty || actionAudioTransportFilter != nil else {
                validationError = "切换音频输出动作需至少指定设备关键字或接口类型"
                return
            }
            built = .switchAudioOutput(
                nameContains: kw.isEmpty ? nil : kw,
                transport: actionAudioTransportFilter
            )
            // P2-1: Reset transport filter after appending so subsequent manual keyword entries don't inherit stale transport
            actionAudioTransportFilter = nil
        case .setMasterVolume:
            guard actionVolumeRatio.isFinite, (0.0...1.0).contains(actionVolumeRatio) else {
                validationError = "主音量百分比必须在 0% ~ 100% 范围内"
                return
            }
            built = .setMasterVolume(actionVolumeRatio)
        case .capMasterVolume:
            guard actionVolumeRatio.isFinite, (0.0...1.0).contains(actionVolumeRatio) else {
                validationError = "主音量最高上限必须在 0% ~ 100% 范围内"
                return
            }
            built = .capMasterVolume(maxLevel: actionVolumeRatio)
        case .sleepAssertion:
            built = .setSleepAssertion(actionSleepMode)
        case .thermalMode:
            built = .setThermalMode(resolveSelectedThermalMode())
        }

        actionsDraft.append(built)
    }

    public func removeAction(at index: Int) {
        guard actionsDraft.indices.contains(index) else { return }
        actionsDraft.remove(at: index)
    }

    public func buildValidatedScene() throws -> SmartScene {
        let trimmedName = nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw FormaError.invalidParameter("场景名称不能为空")
        }
        guard cooldownSecondsDraft.isFinite,
              cooldownSecondsDraft >= 0.0,
              cooldownSecondsDraft <= 3600.0
        else {
            throw FormaError.invalidParameter("场景冷却时间必须为 0 ~ 3600 秒之间的有限非负数值")
        }
        guard !triggersDraft.isEmpty else {
            throw FormaError.invalidParameter("场景至少需要保留 1 个触发条件")
        }
        for trigger in triggersDraft {
            try Self.validateTrigger(trigger)
        }

        guard !actionsDraft.isEmpty else {
            throw FormaError.invalidParameter("场景至少需要配置 1 个执行动作")
        }
        for action in actionsDraft {
            try Self.validateAction(action)
        }

        return SmartScene(
            id: editingSceneID,
            name: trimmedName,
            symbolName: symbolDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "sparkles" : symbolDraft,
            isBuiltIn: isBuiltInScene,
            isEnabled: isEnabledDraft,
            triggers: triggersDraft,
            actions: actionsDraft,
            cooldownSeconds: cooldownSecondsDraft
        )
    }

    private static func validateTrigger(_ trigger: SceneTrigger) throws {
        switch trigger {
        case .manual, .displayConnected, .displayDisconnected:
            return
        case let .scheduledTime(hour, minute, weekdays):
            guard (0...23).contains(hour), (0...59).contains(minute) else {
                throw FormaError.invalidParameter("定时触发时间越界（须满足 00:00 ~ 23:59）")
            }
            guard !weekdays.isEmpty else {
                throw FormaError.invalidParameter("定时触发至少需要包含 1 个有效星期")
            }
        case let .thermalPressureAtLeast(pressure):
            guard pressure != .nominal else {
                throw FormaError.invalidParameter("热压力触发阈值不能为「正常」")
            }
        case let .appLaunched(bundleID), let .appTerminated(bundleID):
            guard !bundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw FormaError.invalidParameter("应用生命周期触发器的 Bundle ID 不能为空")
            }
        }
    }

    private static func validateAction(_ action: SceneAction) throws {
        switch action {
        case let .setExternalDisplayBrightness(brightness, _):
            guard brightness.isFinite, (0.0...1.0).contains(brightness) else {
                throw FormaError.invalidParameter("外接屏纯硬件亮度数值无效（须为 0% ~ 100%）")
            }
        case let .switchAudioOutput(nameContains, transport):
            let hasKeyword = !(nameContains?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            guard hasKeyword || transport != nil else {
                throw FormaError.invalidParameter("切换音频输出动作必须指定设备名关键字或接口类型")
            }
        case let .setMasterVolume(level):
            guard level.isFinite, (0.0...1.0).contains(level) else {
                throw FormaError.invalidParameter("主音量数值无效（须为 0% ~ 100%）")
            }
        case let .capMasterVolume(maxLevel):
            guard maxLevel.isFinite, (0.0...1.0).contains(maxLevel) else {
                throw FormaError.invalidParameter("主音量限幅数值无效（须为 0% ~ 100%）")
            }
        case .setSleepAssertion:
            return
        case let .setThermalMode(mode):
            switch mode {
            case .systemAuto:
                return
            case let .preset(name), let .customCurve(name):
                guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw FormaError.invalidParameter("目标温控方案名称不能为空")
                }
            case let .fixedRPM(rpm):
                guard rpm >= 500 && rpm <= 15_000 else {
                    throw FormaError.invalidParameter("固定风扇转速须位于安全范围 500 ~ 15000 RPM 内")
                }
            }
        }
    }

    private func resolveSelectedThermalMode() -> ThermalControlMode {
        let normalizedSelection = Self.normalizeThermalModeSelection(actionThermalModeSelection)
        if normalizedSelection == "auto" {
            return .systemAuto
        }
        if normalizedSelection.hasPrefix("preset:") {
            let key = String(normalizedSelection.dropFirst("preset:".count))
            return .preset(key)
        }
        if normalizedSelection.hasPrefix("custom:") {
            let key = String(normalizedSelection.dropFirst("custom:".count))
            return .customCurve(key)
        }
        return .preset(ThermalPresetID.activeCooling)
    }

    private static func normalizeThermalModeSelection(_ rawSelection: String) -> String {
        guard rawSelection.hasPrefix("preset:") else {
            return rawSelection
        }
        let rawKey = String(rawSelection.dropFirst("preset:".count))
        if ThermalPresetID.isLegacySilentPreset(rawKey) {
            return "auto"
        }
        let canonical = ThermalPresetID.canonicalID(for: rawKey)
        return canonical.isEmpty ? "preset:\(ThermalPresetID.activeCooling)" : "preset:\(canonical)"
    }

    private static func normalizeThermalActionPresetID(_ action: SceneAction) -> SceneAction {
        guard case let .setThermalMode(.preset(rawKey)) = action else {
            return action
        }
        if ThermalPresetID.isLegacySilentPreset(rawKey) {
            return .setThermalMode(.systemAuto)
        }
        return .setThermalMode(.preset(ThermalPresetID.canonicalID(for: rawKey)))
    }
}
