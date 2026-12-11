import AppKit
import FormaCore
import SwiftUI

public struct MenuBarPopoverView: View {
    @Bindable private var appState: FormaAppState
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(appState: FormaAppState) {
        self.appState = appState
    }

    private var visualStyle: FormaPopoverVisualStyle {
        appState.popoverVisualStyle
    }

    private var increasedContrast: Bool {
        colorSchemeContrast == .increased
    }

    private var subItemBg: Color {
        visualStyle.subItemBackground(colorScheme: colorScheme, reduceTransparency: reduceTransparency)
    }

    private var neutralSelectedBg: Color {
        visualStyle.neutralSelectedBackground(colorScheme: colorScheme, reduceTransparency: reduceTransparency)
    }

    private var neutralSelectedStroke: Color {
        visualStyle.neutralSelectedBorder(colorScheme: colorScheme, increasedContrast: increasedContrast)
    }

    private var displayAccent: Color {
        visualStyle.accentColor(for: .display, colorScheme: colorScheme)
    }

    private var audioAccent: Color {
        visualStyle.accentColor(for: .audio, colorScheme: colorScheme)
    }

    private var systemAccent: Color {
        visualStyle.accentColor(for: .system, colorScheme: colorScheme)
    }

    private var scenesAccent: Color {
        visualStyle.accentColor(for: .scenes, colorScheme: colorScheme)
    }

    private func thermalAccent(for ratio: Double, pressure: SystemThermalPressure) -> Color {
        visualStyle.thermalAccent(utilizationRatio: ratio, pressure: pressure, colorScheme: colorScheme)
    }

    private var maxPopoverScrollHeight: CGFloat {
        let visibleHeight = NSScreen.main?.visibleFrame.height ?? 980
        return min(max(visibleHeight - 210, 420), 660)
    }

    private var resolvedPopoverScrollHeight: CGFloat {
        let cap = maxPopoverScrollHeight
        if appState.popoverContentHeight > 1 {
            return min(max(appState.popoverContentHeight, 80), cap)
        }
        return appState.capabilities == nil ? 100 : cap
    }

    @ViewBuilder
    private var popoverMainContent: some View {
        if let capabilities = appState.capabilities {
            switch appState.selectedLayoutStyle {
            case .controlCenter:
                controlCenterLayout(capabilities: capabilities)
            case .compactCards:
                compactCardsDemo(capabilities: capabilities)
            case .minimalStream:
                minimalStreamDemo(capabilities: capabilities)
            }
        } else {
            probingPlaceholder
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if appState.showVisualStyleSwitcherInPopover {
                visualStyleDemoSwitcher
            }

            if appState.showLayoutDemoSwitcherInPopover {
                demoStyleSwitcher
            }

            // Explicit concrete scroll height avoids MenuBarExtra(.window) collapsing ScrollView idealHeight to 0px.
            // Strictly NEVER wrap ScrollView in ViewThatFits!
            ScrollView(.vertical, showsIndicators: false) {
                popoverMainContent
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.trailing, appState.popoverScrollbarStyle == .microCapsule ? 6 : 0)
                    .background(FormaScrollViewScrollerHider())
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        ceil(proxy.size.height)
                    } action: { newHeight in
                        appState.updatePopoverContentHeight(newHeight)
                    }
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: PopoverScrollMetrics.self) { geo in
                PopoverScrollMetrics(
                    contentHeight: geo.contentSize.height,
                    viewportHeight: geo.containerSize.height,
                    offsetY: geo.contentOffset.y
                )
            } action: { _, nextMetrics in
                appState.popoverScrollState.update(metrics: nextMetrics)
            }
            .overlay(alignment: .trailing) {
                FormaMicroScrollIndicator(
                    state: appState.popoverScrollState,
                    style: appState.popoverScrollbarStyle
                )
            }
            .frame(height: resolvedPopoverScrollHeight)

            footerActions
        }
        .padding(12)
        .frame(width: appState.selectedLayoutStyle.popoverWidth)
        .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: appState.selectedLayoutStyle)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: appState.popoverVisualStyle)
        .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: appState.isAudioOutputListExpanded)
        .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: appState.isAppMixerExpanded)
        .onAppear {
            appState.setPopoverOpen(true)
        }
        .onDisappear {
            appState.setPopoverOpen(false)
        }
    }

    // MARK: - Compact Live Visual Style Switcher (A / B / C)

    private var visualStyleDemoSwitcher: some View {
        HStack(spacing: 5) {
            Image(systemName: "paintpalette.fill")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)

            Text("外观")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)

            HStack(spacing: 3) {
                ForEach(FormaPopoverVisualStyle.allCases) { style in
                    let isSelected = (appState.popoverVisualStyle == style)
                    Button {
                        appState.popoverVisualStyle = style
                    } label: {
                        Text(style.shortLabel)
                            .font(.caption2.weight(isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(
                                isSelected
                                    ? neutralSelectedBg
                                    : Color.clear,
                                in: Capsule()
                            )
                            .overlay(
                                Capsule().strokeBorder(
                                    isSelected
                                        ? neutralSelectedStroke
                                        : Color.clear,
                                    lineWidth: 0.5
                                )
                            )
                    }
                    .buttonStyle(FormaPressableButtonStyle())
                    .help("\(style.fullTitle)：\(style.styleDescription)")
                }
            }
            .padding(2)
            .background(
                reduceTransparency
                    ? Color(nsColor: .controlBackgroundColor)
                    : (colorScheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.05)),
                in: Capsule()
            )

            Spacer(minLength: 2)

            Button {
                appState.showVisualStyleSwitcherInPopover = false
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .contentShape(Circle())
            }
            .buttonStyle(FormaPressableButtonStyle())
            .help("收起外观切换条（随时可在主控制台「菜单栏与布局」重新开启）")
            .accessibilityLabel("收起外观切换条")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
    }

    // MARK: - Optional Demo Switcher (Hidden by Default; Toggleable from Console)

    private var demoStyleSwitcher: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "square.grid.2x2")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text("布局实物 Demo 切换")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(appState.samplingMode.displayName)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Picker("菜单栏布局方案", selection: $appState.selectedLayoutStyle) {
                ForEach(MenuBarLayoutStyle.allCases) { style in
                    Text(style.shortLabel).tag(style)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    // MARK: - Plan A: Native Control Center Style (Finalized & Slimmed Baseline)

    private func controlCenterLayout(capabilities: HardwareCapabilities) -> some View {
        let visibleCards = appState.visiblePopoverCards

        return VStack(alignment: .leading, spacing: 8) {
                if !appState.isAccessibilityPermissionReady || !appState.isThermalHelperPermissionReady {
                    HStack(spacing: 7) {
                        Image(systemName: "exclamationmark.shield.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        Text(
                            !appState.isAccessibilityPermissionReady
                                ? "键盘亮度热键待授权（辅助功能）"
                                : "特权温控助手待批准或连接"
                        )
                        .font(.caption2.weight(.medium))
                        .lineLimit(1)
                        Spacer(minLength: 4)
                        Button("前往授权") {
                            appState.selectedConsoleSection = .permissionsAndAppearance
                            openWindow(id: FormaWindowID.console)
                            NSApp.activate(ignoringOtherApps: true)
                        }
                        .font(.caption2.weight(.semibold))
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .controlSize(.mini)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color.orange.opacity(0.13), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                if visibleCards.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("已隐藏全部弹窗模块卡片", systemImage: "eye.slash")
                            .font(.subheadline.weight(.semibold))
                        Text("可在主控制台「菜单栏与布局」中按需勾选显示并调整上下顺序。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("恢复默认模块卡片") {
                            appState.resetPopoverCardsConfiguration()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .formaSurface(.controlCenterTile, cornerRadius: 15, visualStyle: visualStyle, accent: .neutral)
                } else {
                    ForEach(visibleCards) { card in
                        switch card {
                        case .display:
                            externalDisplayControlTile(capabilities: capabilities)
                        case .audio:
                            audioControlTile(capabilities: capabilities)
                        case .scenes:
                            smartScenesTile()
                        case .thermal:
                            thermalControlTile(capabilities: capabilities)
                        case .system:
                            systemAndSleepTile(capabilities: capabilities)
                        }
                    }
                }
        }
    }

    // MARK: - Card 1: Display Brightness Tile

    @ViewBuilder
    private func externalDisplayControlTile(capabilities: HardwareCapabilities) -> some View {
        if let activeDisplay = appState.activeExternalDisplay(in: capabilities) {
            let snapshot = appState.snapshot(for: activeDisplay.id)
            let effectiveMode = snapshot?.controlMode ?? activeDisplay.controlMode
            let brightnessValue = snapshot?.brightness ?? 1.0
            let isSubZero = snapshot?.isSubZeroDimmingActive == true

            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 7) {
                    Image(systemName: activeDisplay.isBuiltIn ? "laptopcomputer" : "display")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isSubZero ? Color.cyan : displayAccent)
                        .frame(width: 17, height: 17)

                    Text(activeDisplay.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    StatusPill(
                        displayBadgeText(for: effectiveMode, isSubZero: isSubZero),
                        tone: isSubZero ? .warning : controlModeTone(effectiveMode)
                    )
                    .help(displayBadgeHelpText(for: effectiveMode, isSubZero: isSubZero))

                    Text("\(Int((brightnessValue * 100).rounded()))%")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .frame(minWidth: 32, alignment: .trailing)
                }

                if capabilities.externalDisplays.count > 1 {
                    Picker(
                        "外接显示器",
                        selection: Binding(
                            get: { activeDisplay.id },
                            set: { appState.selectedExternalDisplayID = $0 }
                        )
                    ) {
                        ForEach(capabilities.externalDisplays) { ext in
                            Text(ext.name).tag(ext.id)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                }

                FormaLiquidSlider(
                    id: "popover-display-bri-\(activeDisplay.id)",
                    value: Binding(
                        get: { appState.snapshot(for: activeDisplay.id)?.brightness ?? 1.0 },
                        set: { appState.setDisplayBrightness($0, for: activeDisplay.id) }
                    ),
                    in: 0.0...1.0,
                    style: appState.sliderStyle,
                    size: .regular,
                    leadingSymbol: isSubZero ? "sun.min.fill" : "sun.max.fill",
                    trailingSymbol: "sun.max",
                    accentTint: isSubZero ? .cyan : displayAccent,
                    tracker: appState.sliderInteraction,
                    onEditingChanged: { editing in
                        appState.setSliderEditing(editing, field: .brightness, for: activeDisplay.id)
                    }
                )
                .id("popover-display-bri-\(activeDisplay.id)")
                .disabled(!appState.hasDisplayController)
            }
            .padding(10.5)
            .formaSurface(.controlCenterTile, cornerRadius: 15, visualStyle: visualStyle, accent: .display)
        }
    }

    // MARK: - Card 2: Unified Audio & Per-App Mixer Tile

    @ViewBuilder
    private func audioControlTile(capabilities: HardwareCapabilities) -> some View {
        let audioSnap = appState.audioSnapshot
        let outputs = audioSnap.outputDevices
        let activeOutput = audioSnap.defaultOutputDevice ?? outputs.first

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Button {
                    if let activeOutput, activeOutput.canMute {
                        appState.toggleAudioDeviceMute(deviceUID: activeOutput.uid, direction: .output)
                    }
                } label: {
                    Image(systemName: activeOutput.map { speakerHeaderSymbol(for: $0) } ?? "speaker.slash")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle((activeOutput?.isMuted == true) ? Color.orange : audioAccent)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(FormaPressableButtonStyle())
                .disabled(activeOutput?.canMute != true || !appState.hasAudioController)
                .help((activeOutput?.isMuted == true) ? "取消静音" : "静音")

                Text(activeOutput?.name ?? "无可用音频输出")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                if let activeOutput {
                    StatusPill(
                        outputBadgeText(for: activeOutput),
                        tone: outputBadgeTone(for: activeOutput)
                    )
                    .help(outputBadgeHelpText(for: activeOutput))
                    if activeOutput.volumeControl.isControllable {
                        let vol = activeOutput.volume ?? 0.5
                        Text(activeOutput.isMuted ? "静音" : "\(Int((vol * 100).rounded()))%")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(activeOutput.isMuted ? .orange : .primary)
                            .frame(minWidth: 32, alignment: .trailing)
                    }
                } else {
                    StatusPill("离线", tone: .neutral)
                }
            }
            .frame(minHeight: 20)

            if let activeOutput {
                if activeOutput.volumeControl.isControllable {
                    let volumeVal = activeOutput.volume ?? 0.5
                    let isMuted = activeOutput.isMuted

                    FormaLiquidSlider(
                        id: "popover-master-vol-\(activeOutput.uid)",
                        value: Binding(
                            get: {
                                appState.audioSnapshot.outputDevices
                                    .first(where: { $0.uid == activeOutput.uid })?.volume ?? volumeVal
                            },
                            set: {
                                appState.setAudioDeviceVolume($0, deviceUID: activeOutput.uid, direction: .output)
                            }
                        ),
                        in: 0.0...1.0,
                        style: appState.sliderStyle,
                        size: .regular,
                        leadingSymbol: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                        trailingSymbol: "speaker.wave.3.fill",
                        accentTint: audioAccent,
                        isMuted: isMuted,
                        tracker: appState.sliderInteraction,
                        onEditingChanged: { editing in
                            appState.setAudioDeviceSliderEditing(
                                editing,
                                deviceUID: activeOutput.uid,
                                direction: .output
                            )
                        }
                    )
                    .id("popover-master-vol-\(activeOutput.uid)")
                    .disabled(!appState.hasAudioController)
                } else if case let .unsupportedFixedLevel(reason) = activeOutput.volumeControl {
                    Text(reason)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            if outputs.count > 1 {
                audioOutputDevicePickerSection(outputs: outputs, activeOutput: activeOutput)
            }

            if let defaultInput = audioSnap.defaultInputDevice,
               defaultInput.volumeControl.isControllable {
                Divider()
                compactInputMicRow(inputDevice: defaultInput)
            }

            if let errorMsg = appState.audioErrorMessage {
                generalAudioErrorBanner(message: errorMsg)
            }

            if let warningReason = audioSnap.capturePermissionState.warningReason {
                permissionRecoveryBanner(reason: warningReason, compact: true)
            }

            Divider()
            perAppMixerDisclosureSection(appChannels: audioSnap.appChannels, activeTapCount: audioSnap.activeTapCount)
        }
        .padding(10.5)
        .formaSurface(.controlCenterTile, cornerRadius: 15, visualStyle: visualStyle, accent: .audio)
    }

    // MARK: - Card 3: Smart Scenes Quick Tile (AUTO-008B)

    @ViewBuilder
    private func smartScenesTile() -> some View {
        let snap = appState.sceneSnapshot
        let visibleScenes = snap.scenes.filter { $0.isEnabled || $0.isBuiltIn }

        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(snap.activeScene != nil ? scenesAccent : Color.secondary)
                    .frame(width: 17, height: 17)

                Text("快捷场景")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)

                Spacer(minLength: 4)

                if snap.canRevertLastScene {
                    Button {
                        appState.revertLastScene()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.caption2.weight(.semibold))
                            Text(appState.isRevertingScene ? "还原中" : "撤销还原")
                                .font(.caption2.weight(.semibold))
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .foregroundStyle(Color.orange)
                        .background(Color.orange.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(FormaPressableButtonStyle())
                    .disabled(!appState.hasSceneController || appState.isExecutingSceneID != nil || appState.isRevertingScene)
                    .help(snap.revertTargetSceneName.map { "一键还原「\($0)」执行前的硬件状态" } ?? "还原上一场景前态")
                } else if let active = snap.activeScene {
                    StatusPill(active.name, tone: .positive)
                }

                Button {
                    appState.selectedConsoleSection = .scenes
                    openWindow(id: FormaWindowID.console)
                    NSApp.activate(ignoringOtherApps: true)
                } label: {
                    Image(systemName: "chevron.right.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("打开场景联动管理与执行回执明细")
            }

            if visibleScenes.isEmpty {
                Text(appState.hasSceneController ? "暂无可用快捷场景" : "场景引擎未挂载")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 6),
                        GridItem(.flexible(), spacing: 6),
                        GridItem(.flexible(), spacing: 6)
                    ],
                    spacing: 6
                ) {
                    ForEach(visibleScenes.prefix(6)) { scene in
                        let isActive = (snap.activeSceneID == scene.id)
                        let isExecuting = (appState.isExecutingSceneID == scene.id)

                        Button {
                            appState.executeScene(id: scene.id)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 4) {
                                    Image(systemName: scene.symbolName)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(isActive ? Color.white : scenesAccent)
                                    Spacer(minLength: 0)
                                    if isExecuting {
                                        ProgressView()
                                            .controlSize(.mini)
                                    } else if isActive {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.caption2)
                                            .foregroundStyle(Color.white.opacity(0.92))
                                    }
                                }

                                Text(shortSceneTitle(scene.name))
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(isActive ? Color.white : Color.primary)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6.5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                isActive ? scenesAccent : subItemBg,
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                            )
                        }
                        .buttonStyle(FormaPressableButtonStyle())
                        .disabled(!appState.hasSceneController || appState.isExecutingSceneID != nil || appState.isRevertingScene)
                        .help("\(scene.name)：\(scene.actions.map(\.summaryText).joined(separator: " + "))")
                    }
                }
            }

            if let report = snap.lastExecutionReport {
                HStack(spacing: 5) {
                    Image(
                        systemName: (report.hasFailures || report.hasDegradations)
                            ? "info.circle.fill"
                            : "checkmark.circle.fill"
                    )
                    .font(.caption2)
                    .foregroundStyle((report.hasFailures || report.hasDegradations) ? Color.orange : Color.green)

                    Text("\(report.sceneName)：\(report.summaryText)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Spacer(minLength: 0)
                }
            }
        }
        .padding(10.5)
        .formaSurface(.controlCenterTile, cornerRadius: 15, visualStyle: visualStyle, accent: .scenes)
    }

    // MARK: - Card 4: Thermal & Fan Status Tile

    @ViewBuilder
    private func thermalControlTile(capabilities: HardwareCapabilities) -> some View {
        if capabilities.shouldShowThermalUI {
            let snap = appState.thermalSnapshot
            let summaryItems = coreThermalSummaryItems(from: snap)
            let isConfirmedFanless = (capabilities.fanCount == 0 && snap.fans.isEmpty)
            let shouldShowFans = !isConfirmedFanless && !snap.fans.isEmpty
            let showQuickFanControls = shouldShowFans
                && appState.canActivateActiveFanControl
                && appState.showsQuickFanControlsInPopover
            let peakFanRatio = snap.fans.map(\.utilizationRatio).max() ?? 0.0
            let headerThermalColor = thermalAccent(for: peakFanRatio, pressure: snap.thermalPressure)

            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Image(systemName: "thermometer.medium")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(headerThermalColor)
                        .frame(width: 17, height: 17)

                    Text(isConfirmedFanless ? "温控监测" : "温控与风扇")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if snap.mode != .systemAuto && !showQuickFanControls {
                        Button("恢复自动") {
                            appState.applyThermalControlMode(.systemAuto)
                        }
                        .font(.caption2.weight(.medium))
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }

                    StatusPill(
                        "热压力：\(snap.thermalPressure.displayName)",
                        tone: thermalPressureTone(snap.thermalPressure)
                    )

                    Button {
                        appState.selectedConsoleSection = .thermal
                        openWindow(id: FormaWindowID.console)
                        NSApp.activate(ignoringOtherApps: true)
                    } label: {
                        Image(systemName: "chevron.right.circle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("打开温控与风扇详细设置")
                }

                if summaryItems.isEmpty {
                    Text(appState.hasThermalController ? "正在读取本机真实温度探头…" : "只读温度监测就绪")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 5) {
                        ForEach(summaryItems, id: \.label) { item in
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.label)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Text(formatCelsiusShort(item.celsius))
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(celsiusColor(item.celsius))
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4.5)
                            .background(subItemBg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                }

                if shouldShowFans {
                    ForEach(snap.fans) { fan in
                        let fanColor = thermalAccent(for: fan.utilizationRatio, pressure: snap.thermalPressure)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 5) {
                                Image(systemName: "fan.fill")
                                    .font(.caption2)
                                    .foregroundStyle(snap.mode == .systemAuto ? Color.secondary : fanColor)
                                Text(appState.displayTitle(for: snap.mode))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Text("\(fan.currentRPM) RPM")
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(.primary)
                            }

                            FormaThermalProgressBar(
                                progress: fan.utilizationRatio,
                                pressure: snap.thermalPressure,
                                visualStyle: visualStyle,
                                height: 6,
                                accessibilityLabel: "风扇 #\(fan.index + 1) 转速负载",
                                accessibilityValue: "\(fan.currentRPM) RPM，\(Int((fan.utilizationRatio * 100).rounded()))%"
                            )
                        }
                    }

                    if showQuickFanControls, let primaryFan = snap.fans.first {
                        popoverQuickFanControlStrip(snap: snap, primaryFan: primaryFan)
                    }
                }

                if let thermalNotice = appState.activeThermalPopoverBannerMessage {
                    thermalPopoverAlertBanner(message: thermalNotice)
                }
            }
            .padding(10.5)
            .formaSurface(.controlCenterTile, cornerRadius: 15, visualStyle: visualStyle, accent: .thermal)
        }
    }

    @ViewBuilder
    private func popoverQuickFanControlStrip(snap: ThermalSnapshot, primaryFan: FanReading) -> some View {
        let isAuto = (snap.mode == .systemAuto)
        let isSilent = isPopoverPresetActive("静音均衡", id: "preset.silent_balanced", in: snap.mode)
        let isActiveCool = isPopoverPresetActive("积极散热", id: "preset.active_cooling", in: snap.mode)
        let isMaxPerf = isPopoverPresetActive("高负载开发", id: "preset.max_performance", in: snap.mode)
        let isFixed: Bool = {
            if case .fixedRPM = snap.mode { return true }
            return false
        }()

        let minSafe = max(primaryFan.minimumSafeRPM, ThermalCurveDescriptor.absoluteSafeFloorRPM)
        let maxSafe = max(primaryFan.maximumSafeRPM, minSafe + 200)
        let currentFixedDraft = min(max(appState.fixedFanTargetRPM, minSafe), maxSafe)
        let activeThermalTint = thermalAccent(for: primaryFan.utilizationRatio, pressure: snap.thermalPressure)

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                popoverQuickFanButton(title: "自动", isSelected: isAuto, isNeutralSelection: true, activeColor: activeThermalTint) {
                    appState.applyThermalControlMode(.systemAuto)
                }
                popoverQuickFanButton(title: "静音", isSelected: isSilent, isNeutralSelection: false, activeColor: activeThermalTint) {
                    appState.applyThermalControlMode(.preset("静音均衡"))
                }
                popoverQuickFanButton(title: "积极", isSelected: isActiveCool, isNeutralSelection: false, activeColor: activeThermalTint) {
                    appState.applyThermalControlMode(.preset("积极散热"))
                }
                popoverQuickFanButton(title: "高载", isSelected: isMaxPerf, isNeutralSelection: false, activeColor: activeThermalTint) {
                    appState.applyThermalControlMode(.preset("高负载开发"))
                }
                popoverQuickFanButton(title: "定速", isSelected: isFixed, isNeutralSelection: false, activeColor: activeThermalTint) {
                    appState.applyFixedFanRPM(currentFixedDraft)
                }
            }

            if isFixed {
                let draftRatio = Double(currentFixedDraft - minSafe) / Double(max(maxSafe - minSafe, 1))
                let fixedTint = thermalAccent(for: draftRatio, pressure: snap.thermalPressure)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("固定转速目标")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(currentFixedDraft) RPM")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(fixedTint)
                    }

                    FormaLiquidSlider(
                        id: "popover-quick-fixed-fan-rpm",
                        value: Binding(
                            get: { Double(currentFixedDraft) },
                            set: { appState.setFixedFanTargetRPMDraft(Int($0.rounded())) }
                        ),
                        in: Double(minSafe)...Double(maxSafe),
                        style: appState.sliderStyle,
                        size: .compact,
                        leadingSymbol: "fan.fill",
                        accentTint: fixedTint,
                        tracker: appState.sliderInteraction,
                        onEditingChanged: { isEditing in
                            if !isEditing {
                                appState.applyFixedFanRPM(appState.fixedFanTargetRPM)
                            }
                        }
                    )
                }
                .padding(.top, 1)
            }
        }
        .padding(.top, 2)
    }

    private func popoverQuickFanButton(
        title: String,
        isSelected: Bool,
        isNeutralSelection: Bool,
        activeColor: Color,
        action: @escaping () -> Void
    ) -> some View {
        let bgColor: Color = {
            guard isSelected else {
                return subItemBg
            }
            return isNeutralSelection
                ? neutralSelectedBg
                : activeColor
        }()
        let fgColor: Color = (isSelected && !isNeutralSelection) ? Color.white : Color.primary
        let borderColor: Color = (isSelected && isNeutralSelection)
            ? neutralSelectedStroke
            : Color.clear

        return Button(action: action) {
            Text(title)
                .font(.caption2.weight(isSelected ? .semibold : .medium))
                .foregroundStyle(fgColor)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
                .background(bgColor, in: Capsule())
                .overlay(Capsule().strokeBorder(borderColor, lineWidth: 0.6))
        }
        .buttonStyle(FormaPressableButtonStyle())
        .disabled(appState.isApplyingThermalMode)
    }

    private func thermalPopoverAlertBanner(message: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption2)
                .foregroundStyle(.orange)
                .padding(.top, 1)
            Text(message)
                .font(.caption2)
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button {
                appState.dismissThermalPopoverBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 16)
                    .contentShape(Circle())
            }
            .buttonStyle(FormaPressableButtonStyle())
            .help("关闭温控提示")
            .accessibilityLabel("关闭温控提示")
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5.5)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func isPopoverPresetActive(_ name: String, id: String, in mode: ThermalControlMode) -> Bool {
        if case let .preset(key) = mode {
            return key == name || key == id
        }
        return false
    }

    // MARK: - Card 5: System Performance, Anti-Sleep & External Volume Tile

    @ViewBuilder
    private func systemAndSleepTile(capabilities: HardwareCapabilities) -> some View {
        let sysSnap = appState.systemSnapshot
        let sleepState = sysSnap.sleepAssertion
        let metrics = sysSnap.metrics
        let isActiveSleepGuard = sleepState.effectiveMode.isPreventingSleep

        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: isActiveSleepGuard ? sleepState.effectiveMode.symbolName : "cpu")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isActiveSleepGuard ? systemAccent : Color.secondary)
                    .frame(width: 17, height: 17)

                Text("系统与防休眠")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)

                Spacer(minLength: 4)

                sleepStatusBadgeView(sleepState: sleepState)

                Button {
                    appState.selectedConsoleSection = .systemAndPower
                    openWindow(id: FormaWindowID.console)
                    NSApp.activate(ignoringOtherApps: true)
                } label: {
                    Image(systemName: "chevron.right.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("在主控制台查看完整性能看板、蓝牙电量、外接存储与端口速查")
            }

            HStack(spacing: 5) {
                ForEach(SleepAssertionMode.allCases) { mode in
                    let isSelected = sleepState.manualMode == mode
                    let isActiveHighlight = isSelected && mode != .inactive
                    let isNeutralSelected = isSelected && mode == .inactive

                    Button {
                        appState.setSleepAssertion(mode: mode)
                    } label: {
                        Text(mode == .inactive ? "关闭" : mode.shortLabel)
                            .font(.caption2.weight(isSelected ? .semibold : .medium))
                            .foregroundStyle(isActiveHighlight ? Color.white : Color.primary)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4.5)
                            .background(
                                isActiveHighlight
                                    ? systemAccent
                                    : (isNeutralSelected
                                        ? neutralSelectedBg
                                        : subItemBg),
                                in: Capsule()
                            )
                            .overlay(
                                Capsule().strokeBorder(
                                    isNeutralSelected
                                        ? neutralSelectedStroke
                                        : Color.clear,
                                    lineWidth: 0.6
                                )
                            )
                    }
                    .buttonStyle(FormaPressableButtonStyle())
                    .disabled(!appState.hasSystemController)
                }

                Menu {
                    ForEach(SleepAssertionDurationPreset.allCases) { preset in
                        Button {
                            appState.updateSleepDurationPreset(preset)
                        } label: {
                            if appState.selectedSleepDurationPreset == preset {
                                Label(preset.displayName, systemImage: "checkmark")
                            } else {
                                Text(preset.displayName)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "timer")
                            .font(.caption2)
                        Text(appState.selectedSleepDurationPreset.shortLabel)
                            .font(.caption2.weight(.medium).monospacedDigit())
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4.5)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(!appState.hasSystemController)
                .help("设置防休眠持续时长")
            }

            if !sleepState.activeRuleMatchedApps.isEmpty {
                Text("应用联动生效：\(sleepState.activeRuleMatchedApps.joined(separator: "、"))")
                    .font(.caption2)
                    .foregroundStyle(systemAccent)
                    .lineLimit(1)
            }

            HStack(spacing: 5) {
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(capabilities.efficiencyCoreCount > 0 ? "CPU (P / E)" : "CPU 占用")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(cpuGlanceText(metrics: metrics, capabilities: capabilities))
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 7)
                .padding(.vertical, 4.5)
                .background(subItemBg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 1.5) {
                    Text("内存 · \(metrics.memoryPressure.displayName)")
                        .font(.caption2)
                        .foregroundStyle(metrics.memoryPressure.isElevated ? Color.orange : Color.secondary)
                        .lineLimit(1)
                    Text(
                        metrics.memoryTotalBytes > 0
                            ? SystemDataFormatter.formatBytes(metrics.memoryUsedBytes)
                            : "读取中…"
                    )
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 7)
                .padding(.vertical, 4.5)
                .background(subItemBg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                if appState.showsNetworkSpeedInPopover {
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text("↓ \(formatCompactRate(metrics.networkDownloadBytesPerSec))")
                            .font(.caption2.weight(.medium).monospacedDigit())
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text("↑ \(formatCompactRate(metrics.networkUploadBytesPerSec))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4.5)
                    .background(subItemBg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }

            if capabilities.shouldShowBatteryUI, let battery = metrics.battery {
                HStack(spacing: 6) {
                    Image(systemName: battery.isCharging ? "battery.100percent.bolt" : "battery.100percent")
                        .font(.caption2)
                        .foregroundStyle(.green)
                    Text("电量 \(Int(battery.chargePercent.rounded()))%")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                    if let health = battery.healthPercent {
                        Text("· 健康度 \(Int(health.rounded()))%")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }

            if !sysSnap.externalVolumes.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(sysSnap.externalVolumes) { volume in
                        compactVolumeEjectRow(volume: volume)
                    }
                }
            }

            if let sysErr = appState.systemErrorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                    Text(sysErr)
                        .font(.caption2)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    Button {
                        appState.dismissSystemMessages()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                }
                .padding(6)
                .background(Color.orange.opacity(0.11), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
        }
        .padding(10.5)
        .formaSurface(.controlCenterTile, cornerRadius: 15, visualStyle: visualStyle, accent: .system)
    }

    // MARK: - Plan B & Plan C Demo Variants (Respecting visiblePopoverCards)

    private func compactCardsDemo(capabilities: HardwareCapabilities) -> some View {
        let visibleCards = appState.visiblePopoverCards

        return VStack(alignment: .leading, spacing: 8) {
            if visibleCards.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label("已隐藏全部弹窗模块卡片", systemImage: "eye.slash")
                        .font(.caption.weight(.semibold))
                    Button("恢复默认模块卡片") {
                        appState.resetPopoverCardsConfiguration()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .formaSurface(.compactCard, cornerRadius: 12)
            } else {
                ForEach(visibleCards) { card in
                    switch card {
                    case .display:
                        VStack(alignment: .leading, spacing: 6) {
                            sectionHeader("在线显示器（\(capabilities.displays.count)）", systemImage: "display")
                            ForEach(capabilities.displays) { display in
                                let snapshot = appState.snapshot(for: display.id)
                                let mode = snapshot?.controlMode ?? display.controlMode
                                let isSubZero = snapshot?.isSubZeroDimmingActive == true
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack {
                                        Text(display.name)
                                            .font(.caption.weight(.semibold))
                                        Spacer()
                                        StatusPill(
                                            displayBadgeText(for: mode, isSubZero: isSubZero),
                                            tone: isSubZero ? .warning : controlModeTone(mode)
                                        )
                                        .help(displayBadgeHelpText(for: mode, isSubZero: isSubZero))
                                    }
                                    if !display.isBuiltIn && appState.hasDisplayController {
                                        HStack(spacing: 6) {
                                            FormaLiquidSlider(
                                                id: "planb-bri-\(display.id)",
                                                value: Binding(
                                                    get: { appState.snapshot(for: display.id)?.brightness ?? 1.0 },
                                                    set: { appState.setDisplayBrightness($0, for: display.id) }
                                                ),
                                                in: 0.0...1.0,
                                                style: appState.sliderStyle,
                                                size: .compact,
                                                leadingSymbol: "sun.max.fill",
                                                accentTint: isSubZero ? .cyan : displayAccent,
                                                tracker: appState.sliderInteraction,
                                                onEditingChanged: { editing in
                                                    appState.setSliderEditing(editing, field: .brightness, for: display.id)
                                                }
                                            )
                                            .id("planb-bri-\(display.id)")
                                            Text("\(Int(((snapshot?.brightness ?? 1.0) * 100).rounded()))%")
                                                .font(.caption2.monospacedDigit())
                                                .frame(width: 30, alignment: .trailing)
                                        }
                                    }
                                }
                            }
                        }
                        .padding(10)
                        .formaSurface(.compactCard, cornerRadius: 12)

                    case .audio:
                        compactAudioSection(asCard: true)

                    case .scenes:
                        smartScenesTile()

                    case .thermal:
                        if capabilities.shouldShowThermalUI {
                            compactThermalSection(capabilities: capabilities, asCard: true)
                        }

                    case .system:
                        compactSystemAndSleepSection(capabilities: capabilities, asCard: true)
                    }
                }
            }
        }
    }

    private func minimalStreamDemo(capabilities: HardwareCapabilities) -> some View {
        let visibleCards = appState.visiblePopoverCards

        return VStack(alignment: .leading, spacing: 9) {
            if visibleCards.isEmpty {
                HStack {
                    Text("全部模块已隐藏")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("恢复默认") {
                        appState.resetPopoverCardsConfiguration()
                    }
                    .controlSize(.mini)
                }
            } else {
                ForEach(Array(visibleCards.enumerated()), id: \.element.id) { index, card in
                    if index > 0 {
                        Divider()
                    }
                    switch card {
                    case .display:
                        VStack(alignment: .leading, spacing: 5) {
                            Text("显示器")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            ForEach(capabilities.displays) { display in
                                let snapshot = appState.snapshot(for: display.id)
                                if !display.isBuiltIn && appState.hasDisplayController {
                                    HStack(spacing: 6) {
                                        Text(display.name)
                                            .font(.caption.weight(.medium))
                                            .frame(width: 72, alignment: .leading)
                                            .lineLimit(1)
                                        FormaLiquidSlider(
                                            id: "planc-bri-\(display.id)",
                                            value: Binding(
                                                get: { appState.snapshot(for: display.id)?.brightness ?? 1.0 },
                                                set: { appState.setDisplayBrightness($0, for: display.id) }
                                            ),
                                            in: 0.0...1.0,
                                            style: appState.sliderStyle,
                                            size: .compact,
                                            leadingSymbol: "sun.max.fill",
                                            accentTint: displayAccent,
                                            tracker: appState.sliderInteraction,
                                            onEditingChanged: { editing in
                                                appState.setSliderEditing(editing, field: .brightness, for: display.id)
                                            }
                                        )
                                        .id("planc-bri-\(display.id)")
                                        Text("\(Int(((snapshot?.brightness ?? 1.0) * 100).rounded()))%")
                                            .font(.caption2.monospacedDigit())
                                            .frame(width: 30, alignment: .trailing)
                                    }
                                }
                            }
                        }

                    case .audio:
                        compactAudioSection(asCard: false)

                    case .scenes:
                        smartScenesTile()

                    case .thermal:
                        if capabilities.shouldShowThermalUI {
                            compactThermalSection(capabilities: capabilities, asCard: false)
                        }

                    case .system:
                        compactSystemAndSleepSection(capabilities: capabilities, asCard: false)
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - Shared Audio & Mixer Subcomponents

    @ViewBuilder
    private func compactAudioSection(asCard: Bool) -> some View {
        let audioSnap = appState.audioSnapshot
        let activeOut = audioSnap.defaultOutputDevice ?? audioSnap.outputDevices.first

        let content = VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                sectionHeader("音频输出（\(audioSnap.outputDevices.count)）", systemImage: "speaker.wave.2")
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let activeOut {
                    StatusPill(outputBadgeText(for: activeOut), tone: outputBadgeTone(for: activeOut))
                }
            }

            if let activeOut, activeOut.volumeControl.isControllable {
                let vol = activeOut.volume ?? 0.5
                let muted = activeOut.isMuted
                HStack(spacing: 6) {
                    Button {
                        appState.toggleAudioDeviceMute(deviceUID: activeOut.uid, direction: .output)
                    } label: {
                        Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2")
                            .font(.caption2)
                            .foregroundStyle(muted ? .orange : .secondary)
                            .frame(width: 14)
                    }
                    .buttonStyle(.borderless)
                    .disabled(!activeOut.canMute || !appState.hasAudioController)

                    FormaLiquidSlider(
                        id: "compact-master-vol-\(activeOut.uid)",
                        value: Binding(
                            get: {
                                appState.audioSnapshot.outputDevices
                                    .first(where: { $0.uid == activeOut.uid })?.volume ?? vol
                            },
                            set: {
                                appState.setAudioDeviceVolume($0, deviceUID: activeOut.uid, direction: .output)
                            }
                        ),
                        in: 0.0...1.0,
                        style: appState.sliderStyle,
                        size: .compact,
                        leadingSymbol: muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                        accentTint: audioAccent,
                        isMuted: muted,
                        tracker: appState.sliderInteraction,
                        onEditingChanged: { editing in
                            appState.setAudioDeviceSliderEditing(
                                editing,
                                deviceUID: activeOut.uid,
                                direction: .output
                            )
                        }
                    )
                    .id("compact-master-vol-\(activeOut.uid)")
                    .disabled(!appState.hasAudioController)

                    Text(muted ? "静音" : "\(Int((vol * 100).rounded()))%")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(muted ? .orange : .primary)
                        .frame(width: 32, alignment: .trailing)
                }
            }

            if audioSnap.outputDevices.count > 1 {
                audioOutputDevicePickerSection(outputs: audioSnap.outputDevices, activeOutput: activeOut)
            }

            if let defaultInput = audioSnap.defaultInputDevice,
               defaultInput.volumeControl.isControllable {
                compactInputMicRow(inputDevice: defaultInput)
            }

            perAppMixerDisclosureSection(
                appChannels: audioSnap.appChannels,
                activeTapCount: audioSnap.activeTapCount
            )
        }

        if asCard {
            content
                .padding(10)
                .formaSurface(.compactCard, cornerRadius: 12)
        } else {
            content
        }
    }

    private func audioOutputDevicePickerSection(
        outputs: [AudioDeviceInfo],
        activeOutput: AudioDeviceInfo?
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.20)) {
                    appState.isAudioOutputListExpanded.toggle()
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: appState.isAudioOutputListExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 10)

                    Text("切换输出设备")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if let activeOutput, !appState.isAudioOutputListExpanded {
                        Text(activeOutput.name)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    Text("\(outputs.count) 台")
                        .font(.caption2.weight(.medium).monospacedDigit())
                        .foregroundStyle(audioAccent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(audioAccent.opacity(reduceTransparency ? 0.20 : 0.12), in: Capsule())
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 4.5)
                .background(
                    subItemBg,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(FormaPressableButtonStyle())

            if appState.isAudioOutputListExpanded {
                VStack(alignment: .leading, spacing: 3.5) {
                    ForEach(outputs) { device in
                        outputDeviceSwitchRow(device: device)
                    }
                }
                .padding(.top, 1)
                .transition(reduceMotion ? .identity : .opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private func outputDeviceSwitchRow(device: AudioDeviceInfo) -> some View {
        Button {
            appState.selectDefaultOutputDevice(uid: device.uid)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: device.isDefault ? "checkmark.circle.fill" : "circle")
                    .font(.caption)
                    .foregroundStyle(device.isDefault ? audioAccent : Color.secondary)

                Image(systemName: device.transport.symbolName)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(width: 14)

                Text(device.name)
                    .font(.caption.weight(device.isDefault ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if let rate = device.formattedSampleRate {
                    Text(rate)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(
                device.isDefault ? audioAccent.opacity(reduceTransparency ? 0.22 : 0.13) : subItemBg,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(FormaPressableButtonStyle())
        .disabled(!appState.hasAudioController)
    }

    private func perAppMixerDisclosureSection(
        appChannels: [AppAudioChannel],
        activeTapCount: Int
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Button {
                    appState.isAppMixerExpanded.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: appState.isAppMixerExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 10)

                        Text("正在发声的应用")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        if activeTapCount > 0 {
                            StatusPill("\(activeTapCount) 路分流", tone: .positive)
                        } else if !appChannels.isEmpty {
                            StatusPill("\(appChannels.count) 个活跃", tone: .neutral)
                        } else {
                            Text("暂无发声")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(minHeight: 18)
                    .contentShape(Rectangle())
                }
                .buttonStyle(FormaPressableButtonStyle())

                if activeTapCount > 0 {
                    Button("恢复") {
                        appState.resetAllAppChannels()
                    }
                    .font(.caption2)
                    .buttonStyle(.borderless)
                    .help("将全部应用恢复 100% 并卸载所有 CATap 分流")
                }
            }

            if appState.isAppMixerExpanded {
                if appChannels.isEmpty {
                    Text("当前没有正在输出音频的应用；保持 100% 时零挂载零开销。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.top, 2)
                } else {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(appChannels) { channel in
                            perAppChannelRow(channel: channel)
                        }
                    }
                    .padding(.top, 2)
                }
            }
        }
    }

    private func perAppChannelRow(channel: AppAudioChannel) -> some View {
        let gainPct = Int((channel.gain * 100).rounded())

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if let icon = appState.appIcon(for: channel) {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 15, height: 15)
                } else {
                    Image(systemName: "waveform.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 15, height: 15)
                }

                Text(channel.name)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)

                Spacer(minLength: 4)

                Text(channel.isMuted ? "静音" : "\(gainPct)%")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(channel.isMuted ? .orange : (channel.isTapMounted ? Color.accentColor : .secondary))
            }

            HStack(spacing: 6) {
                Button {
                    appState.toggleAppChannelMute(pid: channel.pid)
                } label: {
                    Image(systemName: channel.isMuted ? "speaker.slash.fill" : "speaker.wave.2")
                        .font(.caption2)
                        .foregroundStyle(channel.isMuted ? .orange : .secondary)
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.borderless)
                .help(channel.isMuted ? "取消该应用静音" : "独立静音该应用")

                FormaLiquidSlider(
                    id: "popover-app-gain-\(channel.pid)",
                    value: Binding(
                        get: {
                            appState.audioSnapshot.appChannels
                                .first(where: { $0.pid == channel.pid })?.gain ?? channel.gain
                        },
                        set: { appState.setAppChannelGain($0, pid: channel.pid) }
                    ),
                    in: 0.0...1.0,
                    style: appState.sliderStyle,
                    size: .compact,
                    leadingSymbol: nil,
                    accentTint: audioAccent,
                    isMuted: channel.isMuted,
                    tracker: appState.sliderInteraction,
                    onEditingChanged: { editing in
                        appState.setAppChannelSliderEditing(editing, pid: channel.pid)
                    }
                )
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func compactInputMicRow(inputDevice: AudioDeviceInfo) -> some View {
        let inVol = inputDevice.volume ?? 0.8
        let inMuted = inputDevice.isMuted

        return HStack(spacing: 6) {
            Button {
                appState.toggleAudioDeviceMute(deviceUID: inputDevice.uid, direction: .input)
            } label: {
                Image(systemName: inMuted ? "mic.slash.fill" : "mic.fill")
                    .font(.caption2)
                    .foregroundStyle(inMuted ? .orange : .secondary)
                    .frame(width: 16, height: 16)
            }
            .buttonStyle(.borderless)
            .disabled(!inputDevice.canMute || !appState.hasAudioController)

            FormaLiquidSlider(
                id: "popover-input-mic-\(inputDevice.uid)",
                value: Binding(
                    get: {
                        appState.audioSnapshot.inputDevices
                            .first(where: { $0.uid == inputDevice.uid })?.volume ?? inVol
                    },
                    set: {
                        appState.setAudioDeviceVolume($0, deviceUID: inputDevice.uid, direction: .input)
                    }
                ),
                in: 0.0...1.0,
                style: appState.sliderStyle,
                size: .compact,
                leadingSymbol: nil,
                accentTint: audioAccent,
                isMuted: inMuted,
                tracker: appState.sliderInteraction,
                onEditingChanged: { editing in
                    appState.setAudioDeviceSliderEditing(
                        editing,
                        deviceUID: inputDevice.uid,
                        direction: .input
                    )
                }
            )
            .id("popover-input-mic-\(inputDevice.uid)")
            .disabled(!appState.hasAudioController)

            Text(inMuted ? "静音" : "\(Int((inVol * 100).rounded()))%")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(inMuted ? .orange : .primary)
                .frame(width: 32, alignment: .trailing)
        }
    }

    private func generalAudioErrorBanner(message: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption2)
                .foregroundStyle(.primary)
            Spacer(minLength: 4)
            Button {
                appState.dismissAudioError()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
        }
        .padding(7)
        .background(Color.orange.opacity(0.11), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func permissionRecoveryBanner(reason: String, compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "waveform.badge.exclamationmark")
                    .font(.caption)
                    .foregroundStyle(.orange)
                Text(reason)
                    .font(compact ? .caption2 : .caption)
                    .foregroundStyle(.primary)
                Spacer(minLength: 4)
                Button {
                    appState.dismissCaptureWarningBanner()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
            }

            HStack(spacing: 6) {
                Button("卸载分流恢复原声") {
                    appState.resetAllAppChannels()
                }
                .buttonStyle(.bordered)
                .tint(.orange)
                .controlSize(.mini)

                Button("录音权限设置") {
                    appState.openSystemAudioCaptureSettings()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.13), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    @ViewBuilder
    private func compactThermalSection(capabilities: HardwareCapabilities, asCard: Bool) -> some View {
        let snap = appState.thermalSnapshot
        let summaryItems = coreThermalSummaryItems(from: snap)
        let isConfirmedFanless = (capabilities.fanCount == 0 && snap.fans.isEmpty)
        let shouldShowFans = !isConfirmedFanless && !snap.fans.isEmpty

        let content = VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                sectionHeader(
                    isConfirmedFanless ? "温控监测" : "温控与风扇（\(appState.displayTitle(for: snap.mode))）",
                    systemImage: "thermometer.medium"
                )
                .lineLimit(1)
                Spacer(minLength: 4)
                StatusPill(snap.thermalPressure.displayName, tone: thermalPressureTone(snap.thermalPressure))
            }

            if !summaryItems.isEmpty {
                let summaryLine = summaryItems
                    .map { "\($0.label) \(formatCelsiusShort($0.celsius))" }
                    .joined(separator: " · ")
                Text(summaryLine)
                    .font(.caption.monospacedDigit())
                    .lineLimit(1)
            }

            if shouldShowFans {
                ForEach(snap.fans) { fan in
                    HStack(spacing: 6) {
                        Image(systemName: "fan")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        FormaThermalProgressBar(
                            progress: fan.utilizationRatio,
                            pressure: snap.thermalPressure,
                            visualStyle: visualStyle,
                            height: 5.5,
                            accessibilityLabel: "风扇 #\(fan.index + 1) 转速负载",
                            accessibilityValue: "\(fan.currentRPM) RPM，\(Int((fan.utilizationRatio * 100).rounded()))%"
                        )
                        Text("\(fan.currentRPM) RPM")
                            .font(.caption2.weight(.medium).monospacedDigit())
                            .frame(width: 64, alignment: .trailing)
                    }
                }

                if appState.canActivateActiveFanControl,
                   appState.showsQuickFanControlsInPopover,
                   let primaryFan = snap.fans.first {
                    popoverQuickFanControlStrip(snap: snap, primaryFan: primaryFan)
                }
            }

            if let thermalNotice = appState.activeThermalPopoverBannerMessage {
                thermalPopoverAlertBanner(message: thermalNotice)
            }
        }

        if asCard {
            content
                .padding(10)
                .formaSurface(.compactCard, cornerRadius: 12)
        } else {
            content
        }
    }

    @ViewBuilder
    private func compactSystemAndSleepSection(capabilities: HardwareCapabilities, asCard: Bool) -> some View {
        let sysSnap = appState.systemSnapshot
        let sleepState = sysSnap.sleepAssertion
        let metrics = sysSnap.metrics

        let content = VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                sectionHeader("系统与防休眠", systemImage: "bolt.shield")
                    .lineLimit(1)
                Spacer(minLength: 4)
                sleepStatusBadgeView(sleepState: sleepState)
                Button(sleepState.manualMode.isPreventingSleep ? "关闭" : "防休眠") {
                    appState.toggleQuickSleepAssertion()
                }
                .controlSize(.mini)
                .buttonStyle(.bordered)
                .disabled(!appState.hasSystemController)
            }

            Text(
                "CPU \(cpuGlanceText(metrics: metrics, capabilities: capabilities))"
                + " · 内存 \(metrics.memoryTotalBytes > 0 ? SystemDataFormatter.formatBytes(metrics.memoryUsedBytes) : "—")"
            )
            .font(.caption.monospacedDigit())
            .lineLimit(1)

            if appState.showsNetworkSpeedInPopover {
                Text(
                    "网速 ↓ \(formatCompactRate(metrics.networkDownloadBytesPerSec))"
                    + " · ↑ \(formatCompactRate(metrics.networkUploadBytesPerSec))"
                )
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }

            if !sysSnap.externalVolumes.isEmpty {
                ForEach(sysSnap.externalVolumes) { volume in
                    compactVolumeEjectRow(volume: volume)
                }
            }
        }

        if asCard {
            content
                .padding(10)
                .formaSurface(.compactCard, cornerRadius: 12)
        } else {
            content
        }
    }

    // MARK: - Footer & Shared Helpers

    private var probingPlaceholder: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text("正在只读探测本机硬件能力…")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 80)
    }

    private var footerActions: some View {
        let pillFill = reduceTransparency
            ? Color(nsColor: .controlBackgroundColor)
            : (colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.055))
        let pillStroke: Color = {
            if increasedContrast { return Color.primary.opacity(0.36) }
            if reduceTransparency { return Color.primary.opacity(0.20) }
            return colorScheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.08)
        }()
        let borderWidth: CGFloat = (increasedContrast || reduceTransparency) ? 0.9 : 0.5

        return VStack(spacing: 6) {
            Rectangle()
                .fill(Color.primary.opacity(increasedContrast ? 0.22 : 0.08))
                .frame(height: 0.5)

            HStack(spacing: 6) {
                Button {
                    appState.reprobeDisplays()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 24)
                        .background(pillFill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(pillStroke, lineWidth: borderWidth)
                        )
                }
                .buttonStyle(FormaPressableButtonStyle())
                .help("刷新硬件、显示器与音频状态")
                .accessibilityLabel("刷新硬件状态")
                .disabled(appState.isProbing || appState.isReprobingDisplays)

                Button {
                    appState.selectedConsoleSection = .menuBarAndLayout
                    openWindow(id: FormaWindowID.console)
                    NSApp.activate(ignoringOtherApps: true)
                } label: {
                    Image(systemName: "slider.horizontal.below.rectangle")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 24)
                        .background(pillFill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(pillStroke, lineWidth: borderWidth)
                        )
                }
                .buttonStyle(FormaPressableButtonStyle())
                .help("定制菜单栏多指标监控、卡片排序与外观方案")
                .accessibilityLabel("定制菜单栏与外观")

                Button {
                    if appState.selectedConsoleSection == nil {
                        appState.selectedConsoleSection = .overview
                    }
                    openWindow(id: FormaWindowID.console)
                    NSApp.activate(ignoringOtherApps: true)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "macwindow")
                            .font(.caption.weight(.medium))
                        Text("主控制台")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, minHeight: 24)
                    .background(
                        neutralSelectedBg,
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(neutralSelectedStroke, lineWidth: borderWidth)
                    )
                }
                .buttonStyle(FormaPressableButtonStyle())

                Button {
                    appState.terminateApp()
                } label: {
                    Text("退出")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .background(pillFill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(pillStroke, lineWidth: borderWidth)
                        )
                }
                .buttonStyle(FormaPressableButtonStyle())
            }
        }
    }

    @ViewBuilder
    private func sleepStatusBadgeView(sleepState: SleepAssertionState) -> some View {
        if sleepState.manualMode.isPreventingSleep, sleepState.expiresAt != nil {
            TimelineView(.periodic(from: .now, by: 1.0)) { context in
                let countdown = sleepState.formattedCountdown(from: context.date) ?? "00:00"
                StatusPill("\(sleepState.effectiveMode.shortLabel) · \(countdown)", tone: .positive)
            }
        } else if !sleepState.activeRuleMatchedApps.isEmpty {
            StatusPill("自动防休眠 (\(sleepState.activeRuleMatchedApps.count))", tone: .positive)
        } else if sleepState.effectiveMode.isPreventingSleep {
            StatusPill("\(sleepState.effectiveMode.shortLabel) · 永久", tone: .positive)
        } else {
            StatusPill("原生休眠", tone: .neutral)
        }
    }

    private func compactVolumeEjectRow(volume: ExternalVolumeInfo) -> some View {
        let isEjecting = appState.ejectingVolumePaths.contains(volume.mountPath)
        return HStack(spacing: 6) {
            Image(systemName: "externaldrive.fill")
                .font(.caption2)
                .foregroundStyle(Color.accentColor)
                .frame(width: 14)

            Text(volume.name)
                .font(.caption.weight(.medium))
                .lineLimit(1)

            if let avail = volume.availableBytes {
                Text("余 \(SystemDataFormatter.formatBytes(avail))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button {
                appState.ejectExternalVolume(volume)
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "eject.fill")
                        .font(.caption2)
                    Text(isEjecting ? "推出中" : "推出")
                        .font(.caption2.weight(.medium))
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .disabled(isEjecting || !appState.hasSystemController)
            .help("安全卸载并推出 \(volume.name)")
        }
    }

    private func shortSceneTitle(_ raw: String) -> String {
        if raw.hasSuffix("模式") && raw.count > 4 {
            return String(raw.dropLast(2))
        }
        return raw
    }

    private func coreThermalSummaryItems(from snapshot: ThermalSnapshot) -> [(label: String, celsius: Double)] {
        let useAverage = (appState.thermalTemperatureAggregation == .average)
        let candidates: [(ThermalSensorCategory, String)] = [
            (.cpu, useAverage ? "CPU 均值" : "CPU"),
            (.gpu, "GPU"),
            (.soc, "SoC"),
            (.storage, "SSD")
        ]

        var items: [(label: String, celsius: Double)] = []
        for (cat, title) in candidates {
            let value: Double?
            if useAverage {
                value = snapshot.coreAverageCelsius(in: cat) ?? snapshot.averageCelsius(in: cat) ?? snapshot.peakCelsius(in: cat)
            } else {
                value = snapshot.peakCelsius(in: cat)
            }
            if let value {
                items.append((title, value))
            }
        }
        if items.isEmpty, let boardVal = snapshot.peakCelsius(in: .boardAndPower) {
            items.append(("主板", boardVal))
        }
        return items
    }

    private func thermalPressureTone(_ pressure: SystemThermalPressure) -> StatusPill.Tone {
        switch pressure {
        case .nominal:
            return .positive
        case .fair, .serious, .critical:
            return .warning
        }
    }

    private func formatCelsiusShort(_ celsius: Double) -> String {
        String(format: "%.0f°C", celsius.rounded())
    }

    private func celsiusColor(_ celsius: Double) -> Color {
        if celsius >= 85.0 { return .red }
        if celsius >= 70.0 { return .orange }
        return .primary
    }

    private func cpuGlanceText(metrics: SystemMetricsSnapshot, capabilities: HardwareCapabilities) -> String {
        if capabilities.efficiencyCoreCount > 0 {
            let pText = SystemDataFormatter.formatPercentage(metrics.performanceCoreUsage)
            let eText = SystemDataFormatter.formatPercentage(metrics.efficiencyCoreUsage)
            return "\(pText) / \(eText)"
        }
        return SystemDataFormatter.formatPercentage(metrics.totalCPUUsage ?? metrics.performanceCoreUsage)
    }

    private func formatCompactRate(_ bytesPerSec: Double?) -> String {
        guard let bytesPerSec, bytesPerSec.isFinite, bytesPerSec >= 0 else {
            return "—"
        }
        let mib = 1_048_576.0
        let kib = 1_024.0
        if bytesPerSec >= mib * 10.0 {
            return String(format: "%.0fM/s", bytesPerSec / mib)
        }
        if bytesPerSec >= mib {
            return String(format: "%.1fM/s", bytesPerSec / mib)
        }
        if bytesPerSec >= kib {
            return String(format: "%.0fK/s", bytesPerSec / kib)
        }
        return "0K/s"
    }

    private func speakerHeaderSymbol(for device: AudioDeviceInfo) -> String {
        if device.isMuted {
            return "speaker.slash.fill"
        }
        switch device.transport {
        case .bluetooth:
            return "hifispeaker.and.homepodmini.fill"
        case .hdmi:
            return "tv.and.hifispeaker.fill"
        case .builtIn:
            return "hifispeaker.fill"
        default:
            return "speaker.wave.2.fill"
        }
    }

    private func displayBadgeText(for mode: DisplayControlMode, isSubZero: Bool) -> String {
        if isSubZero {
            return "超暗遮罩"
        }
        return mode.displayName
    }

    private func displayBadgeHelpText(for mode: DisplayControlMode, isSubZero: Bool) -> String {
        if isSubZero {
            return "硬件背光已降至 0%，当前叠加软件超暗遮罩"
        }
        switch mode {
        case .hardwareDDC:
            return "直连显示器硬件背光调节（DDC/CI 协议），画质无损"
        case .nativeApple:
            return "Apple 原生硬件背光控制"
        case .softwareGammaOverlay:
            return "当前显示器不支持硬件背光协议，已降级为软件遮罩调暗"
        case .unprobed:
            return "正在检测显示器硬件控制能力"
        }
    }

    private func outputBadgeText(for device: AudioDeviceInfo) -> String {
        switch device.volumeControl {
        case .nativeCoreAudio:
            return device.transport.displayName
        case .hardwareDDC:
            return "硬件音量"
        case .unsupportedFixedLevel:
            return "不支持调音"
        }
    }

    private func outputBadgeHelpText(for device: AudioDeviceInfo) -> String {
        switch device.volumeControl {
        case .nativeCoreAudio:
            return "通过 macOS 系统原生音频通道调节音量"
        case .hardwareDDC:
            return "直接控制外接显示器内置扬声器的硬件音量（DDC 0x62）"
        case let .unsupportedFixedLevel(reason):
            return reason
        }
    }

    private func outputBadgeTone(for device: AudioDeviceInfo) -> StatusPill.Tone {
        switch device.volumeControl {
        case .nativeCoreAudio, .hardwareDDC:
            return .positive
        case .unsupportedFixedLevel:
            return .warning
        }
    }

    private func controlModeTone(_ mode: DisplayControlMode) -> StatusPill.Tone {
        switch mode {
        case .hardwareDDC, .nativeApple:
            return .positive
        case .softwareGammaOverlay:
            return .warning
        case .unprobed:
            return .neutral
        }
    }

    private func sectionHeader(_ title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
    }
}
