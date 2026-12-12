import FormaCore
import SwiftUI

public struct ScenesConsoleDetailView: View {
    @Bindable private var appState: FormaAppState

    public init(appState: FormaAppState) {
        self.appState = appState
    }

    private var snap: SceneStateSnapshot {
        appState.sceneSnapshot
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("智能场景联动")
                        .font(.title2.weight(.semibold))
                    Text("将显示器亮度、音频输出、音量上限、防休眠与风扇模式组合成一键场景或自动规则；切换后可一键还原。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer()

                if snap.canRevertLastScene {
                    Button {
                        appState.revertLastScene()
                    } label: {
                        Label(
                            appState.isRevertingScene
                                ? "还原中…"
                                : "撤销还原前态\(snap.revertTargetSceneName.map { "（「\($0)」）" } ?? "")",
                            systemImage: "arrow.uturn.backward.circle.fill"
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .disabled(!appState.hasSceneController || appState.isRevertingScene)
                }

                Button {
                    appState.sceneEditor.startCreatingNew()
                } label: {
                    Label("新建自定义场景", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!appState.hasSceneController)

                Button {
                    appState.resetBuiltInScenesToDefaults()
                } label: {
                    Label("恢复内置默认", systemImage: "arrow.counterclockwise")
                }
                .buttonStyle(.bordered)
                .disabled(!appState.hasSceneController)
            }

            if let errorMsg = appState.sceneErrorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(errorMsg)
                        .font(.caption)
                    Spacer()
                    Button("关闭") {
                        appState.dismissSceneMessages()
                    }
                    .controlSize(.mini)
                }
                .padding(10)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            if let notice = appState.sceneStatusNotice {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(notice)
                        .font(.caption)
                    Spacer()
                    Button("知道了") {
                        appState.dismissSceneMessages()
                    }
                    .controlSize(.mini)
                }
                .padding(10)
                .background(Color.green.opacity(0.11), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            if appState.sceneEditor.isPresented {
                sceneEditorCard
            }

            if let lastReport = snap.lastExecutionReport {
                executionReportCard(report: lastReport)
            }

            scenesCatalogCard
        }
    }

    // MARK: - Card 1: Transparent Action-Level Execution Receipt

    private func executionReportCard(report: SceneExecutionReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("最近一次联动执行回执", systemImage: "list.clipboard.fill")
                    .font(.headline)

                StatusPill(report.origin.displayName, tone: .neutral)

                Spacer()

                Text(report.executedAt.formatted(date: .omitted, time: .standard))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)

                StatusPill(
                    report.summaryText,
                    tone: (report.hasFailures || report.hasDegradations) ? .warning : .positive
                )
            }

            Text("目标场景：「\(report.sceneName)」· 各子模块动作结果与降级/跳过原因如下：")
                .font(.caption)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(report.actionResults.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: item.action.symbolName)
                            .font(.caption)
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 16)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.action.summaryText)
                                .font(.subheadline.weight(.medium))
                            if let reason = item.outcome.reason, !reason.isEmpty {
                                Text(reason)
                                    .font(.caption2)
                                    .foregroundStyle(item.outcome.isSkipped ? Color.secondary : Color.orange)
                            }
                        }

                        Spacer()

                        StatusPill(
                            item.outcome.badgeText,
                            tone: outcomeTone(item.outcome)
                        )
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .formaSurface(.compactCard, cornerRadius: 14)
    }

    // MARK: - Card 2: Configured Scenes List

    private var scenesCatalogCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("已配置场景列表（\(snap.scenes.count)）", systemImage: "sparkles")
                    .font(.headline)
                Spacer()
                if let active = snap.activeScene {
                    StatusPill("当前激活：\(active.name)", tone: .positive)
                } else {
                    StatusPill("未激活场景", tone: .neutral)
                }
            }

            if snap.scenes.isEmpty {
                Text("暂无场景配置，点击右上角「恢复内置默认」或「新建自定义场景」即可创建。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(snap.scenes) { scene in
                    sceneRowCard(scene: scene)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .formaSurface(.compactCard, cornerRadius: 14)
    }

    private func sceneRowCard(scene: SmartScene) -> some View {
        let isActive = (snap.activeSceneID == scene.id)
        let isExecuting = (appState.isExecutingSceneID == scene.id)
        let isConfirmingDelete = (appState.sceneEditor.pendingDeleteSceneID == scene.id)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Toggle(
                    "",
                    isOn: Binding(
                        get: { scene.isEnabled },
                        set: { appState.setSceneEnabled($0, id: scene.id) }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(!appState.hasSceneController)

                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isActive ? Color.accentColor : Color.accentColor.opacity(0.14))
                        .frame(width: 30, height: 30)
                    Image(systemName: scene.symbolName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isActive ? Color.white : Color.accentColor)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(scene.name)
                            .font(.subheadline.weight(.semibold))
                        StatusPill(scene.isBuiltIn ? "内置" : "自定义", tone: .neutral)
                        if isActive {
                            StatusPill("当前激活", tone: .positive)
                        }
                    }
                    let cooldownLabel = scene.cooldownSeconds.isFinite
                        ? "\(Int(max(scene.cooldownSeconds, 0).rounded()))s"
                        : "—"
                    Text("触发：\(scene.triggers.map(\.summaryText).joined(separator: " / ")) · 冷却 \(cooldownLabel)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    appState.executeScene(id: scene.id)
                } label: {
                    Label(isExecuting ? "执行中…" : "立即执行", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!appState.hasSceneController || appState.isExecutingSceneID != nil || appState.isRevertingScene)

                Button("编辑") {
                    appState.sceneEditor.startEditing(scene)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if !scene.isBuiltIn && !isConfirmingDelete {
                    Button("删除") {
                        appState.requestDeleteScene(scene)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            // Action summary chips
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(scene.actions.enumerated()), id: \.offset) { _, action in
                    HStack(spacing: 6) {
                        Image(systemName: action.symbolName)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .frame(width: 14)
                        Text(action.summaryText)
                            .font(.caption)
                            .foregroundStyle(.primary)
                    }
                }
            }
            .padding(.leading, 48)

            if isConfirmingDelete {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text("确认永久删除自定义场景「\(scene.name)」？")
                        .font(.caption.weight(.medium))
                    Spacer()
                    Button("确认删除") {
                        appState.confirmDeleteScene(id: scene.id)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.small)

                    Button("取消") {
                        appState.cancelDeleteScene()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(8)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .onExitCommand {
                    appState.cancelDeleteScene()
                }
            }
        }
        .padding(12)
        .background(
            isActive ? Color.accentColor.opacity(0.07) : Color.primary.opacity(0.03),
            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(isActive ? Color.accentColor.opacity(0.35) : Color.clear, lineWidth: 1)
        )
    }

    // MARK: - Card 3: Inline Visual Scene Editor

    private var sceneEditorCard: some View {
        @Bindable var editor = appState.sceneEditor
        let runningApps = appState.allRunningRegularApps()
        let outputDevices = appState.audioSnapshot.outputDevices

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(
                    editor.isEditingExisting
                        ? (editor.isBuiltInScene ? "编辑内置场景规则：\(editor.nameDraft)" : "编辑自定义场景")
                        : "新建自定义联动场景",
                    systemImage: "slider.horizontal.2.square.on.square"
                )
                .font(.headline)

                Spacer()

                Button("取消") {
                    editor.cancel()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("保存场景") {
                    appState.saveSceneFromEditor()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            if let valErr = editor.validationError {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.orange)
                    Text(valErr)
                        .font(.caption)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            // Basic Info Row
            HStack(spacing: 14) {
                HStack(spacing: 6) {
                    Text("场景名称")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("例如：夜间剪辑专注", text: $editor.nameDraft)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 190)
                }

                HStack(spacing: 6) {
                    Text("图标")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("图标", selection: $editor.symbolDraft) {
                        ForEach(SceneEditorState.curatedSymbolChoices, id: \.symbol) { choice in
                            Label(choice.label, systemImage: choice.symbol).tag(choice.symbol)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 140)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("触发冷却：\(formatSafeSeconds(editor.cooldownSecondsDraft))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    FormaLiquidSlider(
                        id: "scene-editor-cooldown",
                        value: $editor.cooldownSecondsDraft,
                        in: 0.0...120.0,
                        style: appState.sliderStyle,
                        size: .compact,
                        tracker: appState.sliderInteraction
                    )
                    .frame(width: 130)
                }

                Spacer()
            }

            Divider()

            // Triggers Section
            VStack(alignment: .leading, spacing: 8) {
                Text("触发条件（满足任一项自动生效）")
                    .font(.subheadline.weight(.semibold))

                ForEach(Array(editor.triggersDraft.enumerated()), id: \.offset) { idx, trigger in
                    HStack(spacing: 8) {
                        Image(systemName: trigger.symbolName)
                            .font(.caption)
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 16)
                        Text(trigger.summaryText)
                            .font(.caption.weight(.medium))
                        Spacer()
                        if editor.triggersDraft.count > 1 {
                            Button("移除") {
                                editor.removeTrigger(at: idx)
                            }
                            .controlSize(.mini)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }

                HStack(spacing: 8) {
                    Picker("触发类型", selection: $editor.selectedTriggerKind) {
                        ForEach(SceneTriggerDraftKind.allCases) { kind in
                            Text(kind.displayName).tag(kind)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 175)

                    triggerParameterFields(runningApps: runningApps)

                    Spacer()

                    Button {
                        editor.appendConstructedTrigger()
                    } label: {
                        Label("添加触发条件", systemImage: "plus.circle")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            Divider()

            // Actions Section
            VStack(alignment: .leading, spacing: 8) {
                Text("触发后执行动作（支持撤销还原）")
                    .font(.subheadline.weight(.semibold))

                if editor.actionsDraft.isEmpty {
                    Text("请至少添加 1 项联动动作。")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else {
                    ForEach(Array(editor.actionsDraft.enumerated()), id: \.offset) { idx, action in
                        HStack(spacing: 8) {
                            Image(systemName: action.symbolName)
                                .font(.caption)
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 16)
                            Text(action.summaryText)
                                .font(.caption.weight(.medium))
                            Spacer()
                            Button("移除") {
                                editor.removeAction(at: idx)
                            }
                            .controlSize(.mini)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                }

                HStack(spacing: 8) {
                    Picker("动作类型", selection: $editor.selectedActionKind) {
                        ForEach(SceneActionDraftKind.allCases) { kind in
                            Text(kind.displayName).tag(kind)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 185)

                    actionParameterFields(outputDevices: outputDevices)

                    Spacer()

                    Button {
                        editor.appendConstructedAction()
                    } label: {
                        Label("添加动作", systemImage: "plus.circle.fill")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .formaSurface(.compactCard, cornerRadius: 14)
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func triggerParameterFields(runningApps: [(bundleID: String, name: String)]) -> some View {
        @Bindable var editor = appState.sceneEditor

        switch editor.selectedTriggerKind {
        case .manual:
            Text("随时点击菜单栏或控制台触发")
                .font(.caption2)
                .foregroundStyle(.secondary)

        case .displayConnected, .displayDisconnected:
            TextField("可选显示器名关键字（留空匹配任意外接屏）", text: $editor.triggerDisplayKeyword)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 260)

        case .scheduledTime:
            Stepper("时 \(String(format: "%02d", editor.triggerHour))", value: $editor.triggerHour, in: 0...23)
                .font(.caption.monospacedDigit())
            Stepper("分 \(String(format: "%02d", editor.triggerMinute))", value: $editor.triggerMinute, in: 0...59, step: 5)
                .font(.caption.monospacedDigit())
            Picker("周期", selection: $editor.triggerScheduleScope) {
                ForEach(SceneScheduleScopeOption.allCases) { scope in
                    Text(scope.displayName).tag(scope)
                }
            }
            .labelsHidden()
            .frame(width: 150)

        case .thermalPressure:
            Picker("散热负荷阈值", selection: $editor.triggerThermalThreshold) {
                Text("轻度升温").tag(SystemThermalPressure.fair)
                Text("偏高负荷").tag(SystemThermalPressure.serious)
                Text("过热警戒").tag(SystemThermalPressure.critical)
            }
            .labelsHidden()
            .frame(width: 150)

        case .appLaunched, .appTerminated:
            TextField("选择或输入应用标识（如 Xcode）", text: $editor.triggerAppBundleID)
                .textFieldStyle(.roundedBorder)
                .frame(width: 220)
            if !runningApps.isEmpty {
                Menu("选运行中应用") {
                    ForEach(runningApps, id: \.bundleID) { item in
                        Button("\(item.name) (\(item.bundleID))") {
                            editor.triggerAppBundleID = item.bundleID
                        }
                    }
                }
                .controlSize(.small)
            }
        }
    }

    @ViewBuilder
    private func actionParameterFields(outputDevices: [AudioDeviceInfo]) -> some View {
        @Bindable var editor = appState.sceneEditor

        switch editor.selectedActionKind {
        case .externalBrightness:
            HStack(spacing: 8) {
                FormaLiquidSlider(
                    id: "scene-action-brightness",
                    value: $editor.actionBrightnessRatio,
                    in: 0.0...1.0,
                    style: appState.sliderStyle,
                    size: .compact,
                    leadingSymbol: "sun.max.fill",
                    tracker: appState.sliderInteraction
                )
                .frame(width: 140)
                Text("\(formatSafePercent(editor.actionBrightnessRatio)) 纯硬件")
                    .font(.caption.weight(.semibold).monospacedDigit())
            }

        case .switchAudioOutput:
            HStack(spacing: 6) {
                TextField("设备名关键字（如 Studio Speaker）", text: $editor.actionAudioNameKeyword)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 185)

                Menu("接口：\(editor.actionAudioTransportFilter?.displayName ?? "不限")") {
                    Button("不限接口类型") {
                        editor.actionAudioTransportFilter = nil
                    }
                    Divider()
                    ForEach([AudioTransportKind.bluetooth, .hdmi, .builtIn, .usb, .aggregate, .virtual], id: \.rawValue) { kind in
                        Button(kind.displayName) {
                            editor.actionAudioTransportFilter = kind
                        }
                    }
                }
                .controlSize(.small)

                if editor.actionAudioTransportFilter != nil {
                    Button {
                        editor.actionAudioTransportFilter = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("清除接口类型过滤")
                }

                if !outputDevices.isEmpty {
                    Menu("选当前设备") {
                        ForEach(outputDevices) { dev in
                            Button("\(dev.name)（\(dev.transport.displayName)）") {
                                editor.actionAudioNameKeyword = dev.name
                                editor.actionAudioTransportFilter = dev.transport
                            }
                        }
                    }
                    .controlSize(.small)
                }
            }

        case .setMasterVolume, .capMasterVolume:
            HStack(spacing: 8) {
                FormaLiquidSlider(
                    id: "scene-action-volume",
                    value: $editor.actionVolumeRatio,
                    in: 0.0...1.0,
                    style: appState.sliderStyle,
                    size: .compact,
                    leadingSymbol: "speaker.wave.2.fill",
                    tracker: appState.sliderInteraction
                )
                .frame(width: 140)
                Text(formatSafePercent(editor.actionVolumeRatio))
                    .font(.caption.weight(.semibold).monospacedDigit())
            }

        case .sleepAssertion:
            Picker("防休眠模式", selection: $editor.actionSleepMode) {
                ForEach(SleepAssertionMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .labelsHidden()
            .frame(width: 210)

        case .thermalMode:
            Picker("目标温控", selection: $editor.actionThermalModeSelection) {
                Text("系统自动温控").tag("auto")
                ForEach(appState.thermalCurveEditor.builtInPresets) { preset in
                    Text("预设：\(preset.name)").tag("preset:\(preset.name)")
                }
                ForEach(appState.thermalCurveEditor.customCurves) { custom in
                    Text("自定义：\(custom.name)").tag("custom:\(custom.id)")
                }
            }
            .labelsHidden()
            .frame(width: 190)
        }
    }

    private func outcomeTone(_ outcome: SceneActionOutcome) -> StatusPill.Tone {
        switch outcome {
        case .succeeded:
            return .positive
        case .skipped:
            return .neutral
        case .degraded, .failed:
            return .warning
        }
    }

    private func formatSafeSeconds(_ value: Double) -> String {
        guard value.isFinite else { return "—" }
        return "\(Int(min(max(value, 0.0), 3600.0).rounded()))s"
    }

    private func formatSafePercent(_ ratio: Double) -> String {
        guard ratio.isFinite else { return "—" }
        return "\(Int((min(max(ratio, 0.0), 1.0) * 100.0).rounded()))%"
    }
}
