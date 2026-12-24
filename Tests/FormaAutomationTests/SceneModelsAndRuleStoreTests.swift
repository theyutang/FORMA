@testable import FormaAutomation
import FormaCore
import Foundation
import Testing

@Suite("AUTO-008A Scene Models, Codable Contracts & SceneRuleStore")
struct SceneModelsAndRuleStoreTests {
    @Test("All SceneControlling models, triggers, actions, outcomes, and reports round-trip through JSON Codable")
    func codableAndValueSemanticsRoundTrip() throws {
        let triggers: [SceneTrigger] = [
            .manual,
            .displayConnected(nameContains: "External 4K Display"),
            .displayDisconnected(nameContains: nil),
            .scheduledTime(hour: 23, minute: 15, weekdays: SceneWeekday.workdays),
            .thermalPressureAtLeast(.serious),
            .appLaunched(bundleID: "com.apple.dt.Xcode"),
            .appTerminated(bundleID: "com.apple.FinalCut")
        ]

        let actions: [SceneAction] = [
            .setExternalDisplayBrightness(brightness: 0.25, displayNameContains: "External 4K Display"),
            .switchAudioOutput(nameContains: "Studio BT Speaker", transport: .bluetooth),
            .setMasterVolume(0.55),
            .capMasterVolume(maxLevel: 0.30),
            .setSleepAssertion(.preventIdleSleep),
            .setThermalMode(.preset("积极散热"))
        ]

        let scene = SmartScene(
            name: "全覆盖编排场景",
            symbolName: "wand.and.stars",
            isBuiltIn: false,
            isEnabled: true,
            triggers: triggers,
            actions: actions,
            cooldownSeconds: 20.0
        )

        let report = SceneExecutionReport(
            sceneID: scene.id,
            sceneName: scene.name,
            origin: .automatic(.thermalPressureAtLeast(.serious)),
            actionResults: [
                SceneActionResult(action: actions[0], outcome: .succeeded),
                SceneActionResult(action: actions[1], outcome: .skipped(reason: "未连接蓝牙音箱")),
                SceneActionResult(action: actions[5], outcome: .degraded(reason: "无特权 Helper")),
                SceneActionResult(action: actions[2], outcome: .failed(reason: "I/O 超时"))
            ],
            canRevert: true,
            executedAt: Date(timeIntervalSince1970: 1_764_740_123)
        )

        let snapshot = SceneStateSnapshot(
            scenes: [scene],
            activeSceneID: scene.id,
            lastExecutionReport: report,
            canRevertLastScene: true,
            revertTargetSceneName: scene.name,
            updatedAt: Date(timeIntervalSince1970: 1_764_740_123)
        )

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        let encoded = try encoder.encode(snapshot)
        let decoded = try decoder.decode(SceneStateSnapshot.self, from: encoded)

        #expect(decoded == snapshot)
        #expect(decoded.activeScene == scene)
        #expect(decoded.lastExecutionReport?.succeededCount == 1)
        #expect(decoded.lastExecutionReport?.skippedCount == 1)
        #expect(decoded.lastExecutionReport?.degradedCount == 1)
        #expect(decoded.lastExecutionReport?.failedCount == 1)
        #expect(decoded.lastExecutionReport?.hasDegradations == true)
        #expect(decoded.lastExecutionReport?.hasFailures == true)
        #expect(decoded.lastExecutionReport?.isFullySucceeded == false)

        for trigger in triggers {
            #expect(trigger.summaryText.isEmpty == false)
            #expect(trigger.symbolName.isEmpty == false)
        }
        for action in actions {
            #expect(action.summaryText.isEmpty == false)
            #expect(action.symbolName.isEmpty == false)
        }

        #expect(SystemThermalPressure.nominal.isAtLeast(.fair) == false)
        #expect(SystemThermalPressure.serious.isAtLeast(.serious) == true)
        #expect(SystemThermalPressure.critical.isAtLeast(.serious) == true)
    }

    @Test("SceneRuleStore persists CRUD operations in isolated UserDefaults, protects built-ins from deletion, and supports reset")
    func ruleStoreIsolatedPersistenceAndBuiltInProtection() throws {
        let box = IsolatedDefaultsBox()
        let store1 = SceneRuleStore(userDefaults: box.defaults)

        // Zero side-effects on UserDefaults before first mutation
        #expect(box.defaults.data(forKey: SceneRuleStore.scenesDefaultsKey) == nil)

        let initial = store1.allScenes()
        #expect(initial.count == 3)
        #expect(initial.map(\.id) == [
            SmartScene.highLoadDevelopmentID,
            SmartScene.lateNightQuietID,
            SmartScene.externalDesktopReadyID
        ])

        // Built-in scenes cannot be deleted
        #expect(throws: FormaError.self) {
            try store1.delete(id: SmartScene.highLoadDevelopmentID)
        }

        // Built-in scenes CAN be customized by the user
        var editedNight = try #require(store1.scene(for: SmartScene.lateNightQuietID))
        editedNight.name = "深夜阅读静谧"
        editedNight.actions = [
            .setExternalDisplayBrightness(brightness: 0.15, displayNameContains: "External 4K Display"),
            .capMasterVolume(maxLevel: 0.25)
        ]
        let savedNight = try store1.save(editedNight)
        #expect(savedNight.isBuiltIn == true)
        #expect(savedNight.name == "深夜阅读静谧")

        // Create a custom scene
        let customScene = SmartScene(
            name: "  剪辑专注模式  ",
            symbolName: "film",
            isBuiltIn: true, // Attempting to spoof isBuiltIn on non-canonical ID must normalize to false!
            isEnabled: true,
            triggers: [.appLaunched(bundleID: " com.apple.FinalCut ")],
            actions: [.setSleepAssertion(.preventDisplaySleep)],
            cooldownSeconds: 12.0
        )
        let savedCustom = try store1.save(customScene)
        #expect(savedCustom.isBuiltIn == false)
        #expect(savedCustom.name == "剪辑专注模式")
        #expect(savedCustom.triggers == [.appLaunched(bundleID: "com.apple.FinalCut")])

        // Toggle enabled state
        let disabledCustom = try store1.setEnabled(false, for: savedCustom.id)
        #expect(disabledCustom.isEnabled == false)

        // Reload in a brand-new SceneRuleStore bound to the same isolated UserDefaults
        let store2 = SceneRuleStore(userDefaults: box.defaults)
        #expect(store2.allScenes().count == 4)
        #expect(store2.scene(for: SmartScene.lateNightQuietID)?.name == "深夜阅读静谧")
        #expect(store2.scene(for: savedCustom.id)?.isEnabled == false)

        // Reset built-in scenes restores factory built-ins while keeping custom scenes intact
        let afterReset = store2.resetBuiltInScenes()
        #expect(afterReset.count == 4)
        #expect(store2.scene(for: SmartScene.lateNightQuietID)?.name == "深夜静谧模式")
        #expect(store2.scene(for: savedCustom.id)?.name == "剪辑专注模式")

        // Delete custom scene
        try store2.delete(id: savedCustom.id)
        #expect(store2.allScenes().count == 3)
        #expect(store2.scene(for: savedCustom.id) == nil)
    }

    @Test("SceneRuleStore validates invalid parameters and recovers cleanly from corrupted UserDefaults payload")
    func ruleStoreValidationAndCorruptedDataFallback() throws {
        let box = IsolatedDefaultsBox()
        box.defaults.set(Data("not-valid-json".utf8), forKey: SceneRuleStore.scenesDefaultsKey)

        let recoveredStore = SceneRuleStore(userDefaults: box.defaults)
        #expect(recoveredStore.allScenes().count == 3)

        // Empty name rejected
        #expect(throws: FormaError.self) {
            try recoveredStore.save(
                SmartScene(name: "   ", actions: [.setSleepAssertion(.inactive)])
            )
        }

        // Empty actions rejected
        #expect(throws: FormaError.self) {
            try recoveredStore.save(
                SmartScene(name: "空动作场景", actions: [])
            )
        }

        // Invalid schedule hour/minute/weekdays rejected
        #expect(throws: FormaError.self) {
            try recoveredStore.save(
                SmartScene(
                    name: "非法小时",
                    triggers: [.scheduledTime(hour: 24, minute: 0, weekdays: SceneWeekday.everyDay)],
                    actions: [.setSleepAssertion(.inactive)]
                )
            )
        }
        #expect(throws: FormaError.self) {
            try recoveredStore.save(
                SmartScene(
                    name: "空星期",
                    triggers: [.scheduledTime(hour: 22, minute: 0, weekdays: [])],
                    actions: [.setSleepAssertion(.inactive)]
                )
            )
        }

        // Empty bundleID or empty audio selector rejected
        #expect(throws: FormaError.self) {
            try recoveredStore.save(
                SmartScene(
                    name: "空 BundleID",
                    triggers: [.appLaunched(bundleID: "  ")],
                    actions: [.setSleepAssertion(.inactive)]
                )
            )
        }
        #expect(throws: FormaError.self) {
            try recoveredStore.save(
                SmartScene(
                    name: "空音频条件",
                    actions: [.switchAudioOutput(nameContains: nil, transport: nil)]
                )
            )
        }

        // NaN rejected
        #expect(throws: FormaError.self) {
            try recoveredStore.save(
                SmartScene(
                    name: "NaN 亮度",
                    actions: [.setExternalDisplayBrightness(brightness: .nan)]
                )
            )
        }
    }

    @Test("A3.3: SceneRuleStore migrates legacy Chinese preset JSON to ThermalPresetID, silent preset to .systemAuto, and keeps Chinese display text")
    func legacyChinesePresetMigrationAndCanonicalPersistence() throws {
        let box = IsolatedDefaultsBox()

        let legacyBuiltIn = SmartScene(
            id: SmartScene.highLoadDevelopmentID,
            name: "高负载 / 开发模式",
            symbolName: "bolt.shield.fill",
            isBuiltIn: true,
            isEnabled: true,
            triggers: [.manual],
            actions: [
                .setSleepAssertion(.preventIdleSleep),
                .setThermalMode(.preset("积极散热"))
            ],
            cooldownSeconds: 30.0
        )
        let legacyMaxPerf = SmartScene(
            name: "旧高载场景",
            actions: [.setThermalMode(.preset(" 高负载开发 "))]
        )
        let legacySilentChinese = SmartScene(
            name: "旧静音场景-中文",
            actions: [.setThermalMode(.preset("静音均衡"))]
        )
        let legacySilentID = SmartScene(
            name: "旧静音场景-英文ID",
            actions: [.setThermalMode(.preset(ThermalPresetID.legacySilentBalanced))]
        )
        let customKeyScene = SmartScene(
            name: "自定义键场景",
            actions: [.setThermalMode(.preset(" 自定义方案 "))]
        )

        let rawData = try JSONEncoder().encode([
            legacyBuiltIn,
            legacyMaxPerf,
            legacySilentChinese,
            legacySilentID,
            customKeyScene
        ])
        box.defaults.set(rawData, forKey: SceneRuleStore.scenesDefaultsKey)

        let store = SceneRuleStore(userDefaults: box.defaults)

        let migratedBuiltIn = try #require(store.scene(for: SmartScene.highLoadDevelopmentID))
        #expect(migratedBuiltIn.actions == [
            .setSleepAssertion(.preventIdleSleep),
            .setThermalMode(.preset(ThermalPresetID.activeCooling))
        ])
        #expect(migratedBuiltIn.actions[1].summaryText.contains("预设：积极散热"))
        #expect(migratedBuiltIn.actions[1].summaryText.contains("preset.") == false)

        let migratedMaxPerf = try #require(store.scene(for: legacyMaxPerf.id))
        #expect(migratedMaxPerf.actions == [.setThermalMode(.preset(ThermalPresetID.maxPerformance))])
        #expect(migratedMaxPerf.actions[0].summaryText.contains("预设：高负载开发"))

        let migratedSilentCN = try #require(store.scene(for: legacySilentChinese.id))
        #expect(migratedSilentCN.actions == [.setThermalMode(.systemAuto)])
        #expect(migratedSilentCN.actions[0].summaryText.contains("系统自动温控"))

        let migratedSilentEN = try #require(store.scene(for: legacySilentID.id))
        #expect(migratedSilentEN.actions == [.setThermalMode(.systemAuto)])

        let keptCustom = try #require(store.scene(for: customKeyScene.id))
        #expect(keptCustom.actions == [.setThermalMode(.preset("自定义方案"))])

        // Built-in catalog emits canonical ThermalPresetID directly
        #expect(BuiltInScenesCatalog.highLoadDevelopment.actions.contains(.setThermalMode(.preset(ThermalPresetID.activeCooling))))

        // Saving a legacy preset persists canonical English ID to UserDefaults JSON
        let newLegacy = SmartScene(name: "保存归一化", actions: [.setThermalMode(.preset("积极散热"))])
        try store.save(newLegacy)
        let persistedJSON = try #require(box.defaults.data(forKey: SceneRuleStore.scenesDefaultsKey))
        let persistedText = String(decoding: persistedJSON, as: UTF8.self)
        #expect(persistedText.contains(ThermalPresetID.activeCooling))
        #expect(persistedText.contains("\"积极散热\"") == false)
    }

    @Test("FIX-010: SceneActionExecutor normalizes unpersisted in-memory legacy silent and padded Chinese presets")
    func inMemoryPresetNormalizationAndRestoreSystemAuto() async throws {
        // 1. Unpersisted "静音均衡" while currently on active cooling -> maps to .systemAuto and calls restoreSystemAutoControl()
        let thermal1 = MockThermalController(helperConnected: true)
        try await thermal1.setMode(.preset(ThermalPresetID.activeCooling))
        let setCallsBefore1 = await thermal1.setModeCalls.count

        let silentScene = SmartScene(
            name: "内存态静音均衡",
            actions: [.setThermalMode(.preset("静音均衡"))]
        )
        let silentOutput = await SceneActionExecutor.execute(
            scene: silentScene,
            origin: .manual,
            executedAt: Date(timeIntervalSince1970: 1_764_740_100),
            displayController: nil,
            audioController: nil,
            thermalController: thermal1,
            powerController: nil
        )
        #expect(silentOutput.report.actionResults.first?.outcome == .succeeded)
        #expect(await thermal1.restoreAutoCallCount == 1)
        #expect(await thermal1.setModeCalls.count == setCallsBefore1)
        #expect(await thermal1.currentSnapshot().mode == .systemAuto)
        #expect(silentOutput.capturedRevertSnapshot.thermalMode == .preset(ThermalPresetID.activeCooling))

        // 2. Unpersisted padded "  静音均衡  " while already on .systemAuto -> idempotent no-op
        let alreadyAutoOutput = await SceneActionExecutor.execute(
            scene: SmartScene(name: "内存态静音幂等", actions: [.setThermalMode(.preset("  静音均衡  "))]),
            origin: .manual,
            executedAt: Date(timeIntervalSince1970: 1_764_740_101),
            displayController: nil,
            audioController: nil,
            thermalController: thermal1,
            powerController: nil
        )
        #expect(alreadyAutoOutput.report.actionResults.first?.outcome == .succeeded)
        #expect(await thermal1.restoreAutoCallCount == 1)
        #expect(await thermal1.setModeCalls.count == setCallsBefore1)

        // 3. Unpersisted padded "  积极散热  " -> canonical English ID passed to setMode
        let activeCoolOutput = await SceneActionExecutor.execute(
            scene: SmartScene(name: "内存态积极散热", actions: [.setThermalMode(.preset("  积极散热  "))]),
            origin: .manual,
            executedAt: Date(timeIntervalSince1970: 1_764_740_102),
            displayController: nil,
            audioController: nil,
            thermalController: thermal1,
            powerController: nil
        )
        #expect(activeCoolOutput.report.actionResults.first?.outcome == .succeeded)
        #expect(await thermal1.setModeCalls.last == .preset(ThermalPresetID.activeCooling))
        #expect(await thermal1.currentSnapshot().mode == .preset(ThermalPresetID.activeCooling))

        // 4. Re-running padded "  积极散热  " while already on canonical ID -> idempotent no-op
        let setCallsAfterActive = await thermal1.setModeCalls.count
        let redundantOutput = await SceneActionExecutor.execute(
            scene: SmartScene(name: "内存态积极散热幂等", actions: [.setThermalMode(.preset("  积极散热  "))]),
            origin: .manual,
            executedAt: Date(timeIntervalSince1970: 1_764_740_103),
            displayController: nil,
            audioController: nil,
            thermalController: thermal1,
            powerController: nil
        )
        #expect(redundantOutput.report.actionResults.first?.outcome == .succeeded)
        #expect(await thermal1.setModeCalls.count == setCallsAfterActive)
    }
}
