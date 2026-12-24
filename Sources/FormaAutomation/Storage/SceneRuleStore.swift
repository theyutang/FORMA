import FormaCore
import Foundation
import os

public final class SceneRuleStore: Sendable {
    public static let scenesDefaultsKey = "forma.automation.smartScenes.v1"

    private struct State: Sendable {
        var scenes: [SmartScene]
    }

    private nonisolated(unsafe) let userDefaults: UserDefaults
    private let lock: OSAllocatedUnfairLock<State>

    public init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults

        let initialScenes: [SmartScene]
        if let rawData = userDefaults.data(forKey: Self.scenesDefaultsKey) {
            do {
                let decoded = try JSONDecoder().decode([SmartScene].self, from: rawData)
                initialScenes = Self.mergeWithCanonicalBuiltIns(decoded)
            } catch {
                FormaLogger.automation.error(
                    "Failed to decode persisted SmartScenes; falling back to built-in defaults: \(error.localizedDescription, privacy: .public)"
                )
                initialScenes = BuiltInScenesCatalog.defaultScenes
            }
        } else {
            initialScenes = BuiltInScenesCatalog.defaultScenes
        }

        self.lock = OSAllocatedUnfairLock(initialState: State(scenes: initialScenes))
    }

    public func allScenes() -> [SmartScene] {
        lock.withLock { $0.scenes }
    }

    public func scene(for id: UUID) -> SmartScene? {
        lock.withLock { state in
            state.scenes.first(where: { $0.id == id })
        }
    }

    @discardableResult
    public func save(_ scene: SmartScene) throws -> SmartScene {
        let normalized = try Self.validateAndNormalize(scene)
        try lock.withLock { state in
            var nextScenes = state.scenes
            if let existingIndex = nextScenes.firstIndex(where: { $0.id == normalized.id }) {
                nextScenes[existingIndex] = normalized
            } else {
                nextScenes.append(normalized)
            }
            let data = try JSONEncoder().encode(nextScenes)
            self.userDefaults.set(data, forKey: Self.scenesDefaultsKey)
            state.scenes = nextScenes
        }
        return normalized
    }

    @discardableResult
    public func setEnabled(_ enabled: Bool, for id: UUID) throws -> SmartScene {
        return try lock.withLock { state -> SmartScene in
            guard let index = state.scenes.firstIndex(where: { $0.id == id }) else {
                throw FormaError.invalidParameter("未找到指定的场景（ID: \(id.uuidString)）")
            }
            var nextScenes = state.scenes
            nextScenes[index].isEnabled = enabled
            let data = try JSONEncoder().encode(nextScenes)
            self.userDefaults.set(data, forKey: Self.scenesDefaultsKey)
            state.scenes = nextScenes
            return nextScenes[index]
        }
    }

    public func delete(id: UUID) throws {
        if SmartScene.builtInSceneIDs.contains(id) {
            throw FormaError.invalidParameter("内置旗舰场景不支持删除，可将其停用或重置为默认配置")
        }

        try lock.withLock { state in
            guard let index = state.scenes.firstIndex(where: { $0.id == id }) else {
                throw FormaError.invalidParameter("未找到要删除的场景（ID: \(id.uuidString)）")
            }
            if state.scenes[index].isBuiltIn {
                throw FormaError.invalidParameter("内置旗舰场景不支持删除，可将其停用或重置为默认配置")
            }
            var nextScenes = state.scenes
            nextScenes.remove(at: index)
            let data = try JSONEncoder().encode(nextScenes)
            self.userDefaults.set(data, forKey: Self.scenesDefaultsKey)
            state.scenes = nextScenes
        }
    }

    @discardableResult
    public func resetBuiltInScenes() -> [SmartScene] {
        let builtInDefaults = BuiltInScenesCatalog.defaultScenes
        return lock.withLock { state -> [SmartScene] in
            let customScenes = state.scenes.filter { !SmartScene.builtInSceneIDs.contains($0.id) && !$0.isBuiltIn }
            let nextScenes = builtInDefaults + customScenes
            if let data = try? JSONEncoder().encode(nextScenes) {
                self.userDefaults.set(data, forKey: Self.scenesDefaultsKey)
                state.scenes = nextScenes
            }
            return state.scenes
        }
    }

    // MARK: - Validation & Persistence Helpers

    public static func validateAndNormalize(_ raw: SmartScene) throws -> SmartScene {
        let trimmedName = raw.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw FormaError.invalidParameter("场景名称不能为空")
        }

        let trimmedSymbol = raw.symbolName.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedSymbol = trimmedSymbol.isEmpty ? "sparkles" : trimmedSymbol

        guard !raw.actions.isEmpty else {
            throw FormaError.invalidParameter("场景至少需要配置一项执行动作")
        }

        guard raw.cooldownSeconds.isFinite && raw.cooldownSeconds >= 0.0 else {
            throw FormaError.invalidParameter("冷却秒数必须为大于或等于 0 的有限数值")
        }
        let normalizedCooldown = raw.cooldownSeconds == 0.0 ? 0.0 : raw.cooldownSeconds

        var normalizedTriggers: [SceneTrigger] = []
        normalizedTriggers.reserveCapacity(max(raw.triggers.count, 1))
        for trigger in raw.triggers {
            normalizedTriggers.append(try validateTrigger(trigger))
        }
        if normalizedTriggers.isEmpty {
            normalizedTriggers = [.manual]
        }

        var normalizedActions: [SceneAction] = []
        normalizedActions.reserveCapacity(raw.actions.count)
        for action in raw.actions {
            normalizedActions.append(try validateAction(action))
        }

        let canonicalBuiltIn = SmartScene.builtInSceneIDs.contains(raw.id)
        return SmartScene(
            id: raw.id,
            name: trimmedName,
            symbolName: normalizedSymbol,
            isBuiltIn: canonicalBuiltIn,
            isEnabled: raw.isEnabled,
            triggers: normalizedTriggers,
            actions: normalizedActions,
            cooldownSeconds: normalizedCooldown
        )
    }

    private static func validateTrigger(_ trigger: SceneTrigger) throws -> SceneTrigger {
        switch trigger {
        case .manual:
            return .manual
        case let .displayConnected(nameContains):
            return .displayConnected(nameContains: cleanOptionalFilter(nameContains))
        case let .displayDisconnected(nameContains):
            return .displayDisconnected(nameContains: cleanOptionalFilter(nameContains))
        case let .scheduledTime(hour, minute, weekdays):
            guard (0...23).contains(hour) else {
                throw FormaError.invalidParameter("定时触发小时必须在 0~23 之间（当前为 \(hour)）")
            }
            guard (0...59).contains(minute) else {
                throw FormaError.invalidParameter("定时触发分钟必须在 0~59 之间（当前为 \(minute)）")
            }
            guard !weekdays.isEmpty else {
                throw FormaError.invalidParameter("定时触发至少需要勾选一天")
            }
            return .scheduledTime(hour: hour, minute: minute, weekdays: weekdays)
        case let .thermalPressureAtLeast(pressure):
            return .thermalPressureAtLeast(pressure)
        case let .appLaunched(bundleID):
            let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw FormaError.invalidParameter("应用启动触发条件的 Bundle ID 不能为空")
            }
            return .appLaunched(bundleID: trimmed)
        case let .appTerminated(bundleID):
            let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw FormaError.invalidParameter("应用退出触发条件的 Bundle ID 不能为空")
            }
            return .appTerminated(bundleID: trimmed)
        }
    }

    private static func validateAction(_ action: SceneAction) throws -> SceneAction {
        switch action {
        case let .setExternalDisplayBrightness(brightness, displayNameContains):
            guard brightness.isFinite else {
                throw FormaError.invalidParameter("外接屏目标亮度参数无效")
            }
            return .setExternalDisplayBrightness(
                brightness: clampUnit(brightness),
                displayNameContains: cleanOptionalFilter(displayNameContains)
            )
        case let .switchAudioOutput(nameContains, transport):
            let cleanedName = cleanOptionalFilter(nameContains)
            guard cleanedName != nil || transport != nil else {
                throw FormaError.invalidParameter("切换音频输出设备必须指定设备名称关键字或传输接口类型")
            }
            return .switchAudioOutput(nameContains: cleanedName, transport: transport)
        case let .setMasterVolume(level):
            guard level.isFinite else {
                throw FormaError.invalidParameter("主音量目标值无效")
            }
            return .setMasterVolume(clampUnit(level))
        case let .capMasterVolume(maxLevel):
            guard maxLevel.isFinite else {
                throw FormaError.invalidParameter("主音量限幅上限无效")
            }
            return .capMasterVolume(maxLevel: clampUnit(maxLevel))
        case let .setSleepAssertion(mode):
            return .setSleepAssertion(mode)
        case let .setThermalMode(mode):
            switch mode {
            case .systemAuto:
                return .setThermalMode(.systemAuto)
            case let .preset(name):
                guard let cleaned = cleanOptionalFilter(name) else {
                    throw FormaError.invalidParameter("温控预设名称不能为空")
                }
                if ThermalPresetID.isLegacySilentPreset(cleaned) {
                    return .setThermalMode(.systemAuto)
                }
                return .setThermalMode(.preset(ThermalPresetID.canonicalID(for: cleaned)))
            case let .customCurve(name):
                guard let cleaned = cleanOptionalFilter(name) else {
                    throw FormaError.invalidParameter("自定义温控曲线名称不能为空")
                }
                return .setThermalMode(.customCurve(cleaned))
            case let .fixedRPM(rpm):
                guard rpm >= 500 && rpm <= 15_000 else {
                    throw FormaError.invalidParameter("固定风扇转速须位于安全范围 500 ~ 15000 RPM 内")
                }
                return .setThermalMode(.fixedRPM(rpm))
            }
        }
    }

    private static func mergeWithCanonicalBuiltIns(_ decoded: [SmartScene]) -> [SmartScene] {
        var seenIDs = Set<UUID>()
        var sanitizedPersisted: [SmartScene] = []
        sanitizedPersisted.reserveCapacity(decoded.count)

        for candidate in decoded {
            guard !seenIDs.contains(candidate.id) else { continue }
            if let valid = try? validateAndNormalize(candidate) {
                seenIDs.insert(valid.id)
                sanitizedPersisted.append(valid)
            }
        }

        var missingBuiltIns: [SmartScene] = []
        for builtIn in BuiltInScenesCatalog.defaultScenes where !seenIDs.contains(builtIn.id) {
            missingBuiltIns.append(builtIn)
        }

        if missingBuiltIns.isEmpty {
            return sanitizedPersisted
        }
        return missingBuiltIns + sanitizedPersisted
    }

    private static func cleanOptionalFilter(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func clampUnit(_ value: Double) -> Double {
        guard value.isFinite else { return 0.0 }
        if value <= 0.0 { return 0.0 }
        if value >= 1.0 { return 1.0 }
        return value
    }
}
