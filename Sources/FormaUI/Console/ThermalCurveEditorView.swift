import FormaCore
import SwiftUI

public struct ThermalControlAndCurveSectionView: View {
    @Bindable private var appState: FormaAppState
    private let isConfirmedFanless: Bool

    public init(appState: FormaAppState, isConfirmedFanless: Bool) {
        self.appState = appState
        self.isConfirmedFanless = isConfirmedFanless
    }

    private var snap: ThermalSnapshot {
        appState.thermalSnapshot
    }

    private var primaryFan: FanReading? {
        snap.fans.first
    }

    private var safeMinRPM: Int {
        max(primaryFan?.minimumSafeRPM ?? 1000, ThermalCurveDescriptor.absoluteSafeFloorRPM)
    }

    private var safeMaxRPM: Int {
        max(primaryFan?.maximumSafeRPM ?? 4900, safeMinRPM + 500)
    }

    private var activeCategory: ThermalSensorCategory {
        appState.thermalCurveEditor.draftSensorCategory
    }

    /// Raw aggregated temperature (core average or instant peak) according to the active setting.
    private var liveCategoryAggregatedCelsius: Double? {
        switch appState.thermalTemperatureAggregation {
        case .average:
            return snap.coreAverageCelsius(in: activeCategory) ?? snap.averageCelsius(in: activeCategory)
        case .peak:
            return snap.peakCelsius(in: activeCategory)
        }
    }

    /// True instantaneous hottest probe in the selected category (always shown transparently for comparison).
    private var liveCategoryPeakCelsius: Double? {
        snap.peakCelsius(in: activeCategory) ?? snap.overallPeakSensor?.celsius
    }

    /// Smoothed EMA driving temperature reported directly by `FormaThermalModule` when available.
    private var effectiveDrivingCelsius: Double? {
        if let smoothed = snap.smoothedDrivingCelsius,
           smoothed.isFinite,
           activeCategory == .cpu || isSmartCurveActive {
            return smoothed
        }
        return liveCategoryAggregatedCelsius ?? liveCategoryPeakCelsius
    }

    private var isSmartCurveActive: Bool {
        switch snap.mode {
        case .preset, .customCurve:
            return true
        case .systemAuto, .fixedRPM:
            return false
        }
    }

    private var isFixedRPMActive: Bool {
        if case .fixedRPM = snap.mode {
            return true
        }
        return false
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let errorMsg = appState.thermalErrorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(errorMsg)
                        .font(.caption)
                    Spacer()
                    Button("关闭") {
                        appState.dismissThermalMessages()
                    }
                    .controlSize(.mini)
                }
                .padding(10)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            if let notice = appState.thermalStatusNotice {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(notice)
                        .font(.caption)
                    Spacer()
                    Button("知道了") {
                        appState.dismissThermalMessages()
                    }
                    .controlSize(.mini)
                }
                .padding(10)
                .background(Color.green.opacity(0.11), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            privilegedHelperCard

            if !isConfirmedFanless {
                fanControlWorkspaceCard
            }
        }
    }

    // MARK: - Card A: Privileged Helper Status (Compact when Ready, Guided when Setup Needed)

    private var privilegedHelperCard: some View {
        let status = snap.helperStatus
        let helperReady = (status == .connected || status == .registeredDisconnected)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label(
                    helperReady ? "特权温控助手已就绪" : "特权温控助手（SMAppService 独立守护进程）",
                    systemImage: "lock.shield.fill"
                )
                .font(helperReady ? .subheadline.weight(.semibold) : .headline)

                StatusPill(
                    helperBadgeTitle(for: status),
                    tone: helperBadgeTone(for: status)
                )

                Spacer()

                if helperReady && snap.mode != .systemAuto {
                    Button("立即恢复系统自动") {
                        appState.applyThermalControlMode(.systemAuto)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Button {
                    appState.refreshThermalHelperStatus()
                } label: {
                    Label("刷新状态", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!appState.hasThermalController)
            }

            if !helperReady {
                Text(helperDetailedExplanation(for: status))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    if status == .notInstalled || status == .unsupported {
                        Button {
                            appState.registerThermalPrivilegedHelper()
                        } label: {
                            Label(
                                appState.isRegisteringThermalHelper ? "正在请求注册…" : "注册特权温控助手",
                                systemImage: "key.radiowaves.forward.fill"
                            )
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(!appState.hasThermalController || appState.isRegisteringThermalHelper || isConfirmedFanless)
                    }

                    if status == .requiresApproval {
                        Button {
                            appState.openSystemLoginItemsSettings()
                        } label: {
                            Label("打开「登录项与扩展」批准后台服务", systemImage: "gearshape.2.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .controlSize(.small)
                    }

                    Spacer()

                    StatusPill("当前：只读监测模式（禁写 SMC）", tone: .neutral)
                }
            } else {
                Text("看门狗每 2 秒保活；退出、休眠或核心温度触及保护红线时 100% 自动写回原生 SMC 温控。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(helperReady ? 12 : 16)
        .formaSurface(.compactCard, cornerRadius: 14)
    }

    // MARK: - Card B: Scientific 3-Mode Fan Control Workspace

    private var fanControlWorkspaceCard: some View {
        let editor = appState.thermalCurveEditor
        let canControl = appState.canActivateActiveFanControl

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Label("风扇控速模式", systemImage: "fan.fill")
                        .font(.headline)
                    Text("三选一快速上手：日常推荐「智能温控（CPU 核心平均 + 均衡线性）」，或按需锁定「固定转速」。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                StatusPill(
                    appState.displayTitle(for: snap.mode),
                    tone: snap.mode == .systemAuto ? .neutral : .positive
                )
            }

            // 1. Primary 3-Mode Selector Cards (System Auto / Smart Curve / Fixed RPM)
            HStack(spacing: 10) {
                ForEach(ThermalControlPanelTab.allCases) { tab in
                    let isSelectedTab = (editor.selectedPanelTab == tab)
                    let isTabRunning = isPanelTabRunning(tab)

                    Button {
                        editor.selectedPanelTab = tab
                        if tab == .systemAuto && snap.mode != .systemAuto {
                            appState.applyThermalControlMode(.systemAuto)
                        }
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: tab.symbolName)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(isSelectedTab ? Color.accentColor : Color.secondary)
                                .frame(width: 24, height: 24)
                                .background(
                                    (isSelectedTab ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05)),
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                )

                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 5) {
                                    Text(tab.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(Color.primary)
                                    if isTabRunning {
                                        Circle()
                                            .fill(Color.green)
                                            .frame(width: 6, height: 6)
                                    }
                                }
                                Text(tab.subtitle)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            isSelectedTab ? Color.accentColor.opacity(0.11) : Color.primary.opacity(0.035),
                            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(
                                    isSelectedTab ? Color.accentColor.opacity(0.65) : Color.primary.opacity(0.07),
                                    lineWidth: isSelectedTab ? 1.2 : 0.6
                                )
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider()

            // 2. Focused Mode Body
            switch editor.selectedPanelTab {
            case .systemAuto:
                systemAutoModeBody
            case .smartCurve:
                smartCurveModeBody(canControl: canControl)
            case .fixedRPM:
                fixedRPMModeBody(canControl: canControl)
            }
        }
        .padding(16)
        .formaSurface(.compactCard, cornerRadius: 14)
    }

    // MARK: - Mode 1: System Auto

    private var systemAutoModeBody: some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.seal.fill")
                .font(.title3)
                .foregroundStyle(.green)

            VStack(alignment: .leading, spacing: 3) {
                Text(snap.mode == .systemAuto ? "当前由 macOS 原生 SMC 全权温控" : "切换回 macOS 原生自动温控")
                    .font(.subheadline.weight(.semibold))
                Text("主进程与特权助手均不干预风扇转速，窗口关闭后保持 0 后台轮询与 0 额外功耗。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if snap.mode != .systemAuto {
                Button("立即切回系统自动") {
                    appState.applyThermalControlMode(.systemAuto)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(appState.isApplyingThermalMode)
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - Mode 2: Fixed RPM (Constant Speed)

    private func fixedRPMModeBody(canControl: Bool) -> some View {
        let presets = FixedRPMPresetSlot.presets(minimumSafeRPM: safeMinRPM, maximumSafeRPM: safeMaxRPM)
        let selectedRPM = min(max(appState.fixedFanTargetRPM, safeMinRPM), safeMaxRPM)
        let span = max(safeMaxRPM - safeMinRPM, 1)
        let selectedPct = Int((Double(selectedRPM - safeMinRPM) / Double(span) * 100.0).rounded())

        let activeFixedRPM: Int? = {
            if case let .fixedRPM(rpm) = snap.mode { return rpm }
            return nil
        }()

        return VStack(alignment: .leading, spacing: 14) {
            // Live Fixed Target Header
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("设定目标转速（50 RPM 步进对齐）")
                        .font(.subheadline.weight(.semibold))
                    Text(
                        activeFixedRPM == selectedRPM
                            ? "已按设定转速恒定运行，稳态零重复写入。"
                            : "点选下方快捷档位或拖动滑块即可按固定转速运行。"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Spacer()

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(selectedRPM) RPM")
                        .font(.title2.weight(.bold).monospacedDigit())
                        .foregroundStyle(isFixedRPMActive ? Color.accentColor : Color.primary)
                    Text("(\(selectedPct)%)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            // 5 Quick Fixed Speed Presets (1-Click Apply)
            HStack(spacing: 8) {
                ForEach(presets) { slot in
                    let isSelected = abs(selectedRPM - slot.rpm) <= 25
                    let isActive = activeFixedRPM.map { abs($0 - slot.rpm) <= 25 } ?? false

                    Button {
                        if canControl {
                            appState.applyFixedFanRPM(slot.rpm)
                        } else {
                            appState.setFixedFanTargetRPMDraft(slot.rpm)
                        }
                    } label: {
                        VStack(spacing: 2) {
                            Text(slot.title)
                                .font(.caption.weight(.semibold))
                            Text("\(slot.rpm)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(isActive ? Color.white.opacity(0.9) : Color.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .foregroundStyle(isActive ? Color.white : Color.primary)
                        .background(
                            isActive
                                ? Color.accentColor
                                : (isSelected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05)),
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(
                                    isSelected && !isActive ? Color.accentColor.opacity(0.6) : Color.clear,
                                    lineWidth: 1
                                )
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(appState.isApplyingThermalMode)
                }
            }

            // Smooth Liquid RPM Slider (Release-to-Apply when Fixed Mode is already active)
            VStack(alignment: .leading, spacing: 6) {
                FormaLiquidSlider(
                    id: "thermal-fixed-rpm-slider",
                    value: Binding(
                        get: { Double(selectedRPM) },
                        set: { appState.setFixedFanTargetRPMDraft(Int($0.rounded())) }
                    ),
                    in: Double(safeMinRPM)...Double(safeMaxRPM),
                    style: appState.sliderStyle,
                    size: .regular,
                    leadingSymbol: "fan.fill",
                    tracker: appState.sliderInteraction,
                    onEditingChanged: { isEditing in
                        if !isEditing && canControl && isFixedRPMActive {
                            appState.applyFixedFanRPM(appState.fixedFanTargetRPM)
                        }
                    }
                )

                HStack {
                    Text("安全下限 \(safeMinRPM) RPM (F0Mn)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let currentRPM = primaryFan?.currentRPM {
                        Text("当前实测 \(currentRPM) RPM")
                            .font(.caption2.weight(.medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("最高转速 \(safeMaxRPM) RPM (F0Mx)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            // Action + Hardware Safety Guarantee Bar
            HStack(spacing: 10) {
                Button {
                    appState.applyFixedFanRPM(selectedRPM)
                } label: {
                    Label(
                        canControl
                            ? (activeFixedRPM == selectedRPM ? "当前已锁定 \(selectedRPM) RPM" : "按 \(selectedRPM) RPM 固定转速运行")
                            : "只读监测模式（特权助手未就绪）",
                        systemImage: canControl ? "gauge.with.needle.fill" : "lock.fill"
                    )
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!canControl || appState.isApplyingThermalMode || activeFixedRPM == selectedRPM)

                Spacer()

                Label(
                    "核心热点 ≥ 100°C 自动全速兜底保护，绝不停转",
                    systemImage: "checkmark.shield.fill"
                )
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Mode 3: Smart Curve (1-Click Presets + Core Average + 3-Tier Smoothing + Progressive Customization)

    private func smartCurveModeBody(canControl: Bool) -> some View {
        @Bindable var editor = appState.thermalCurveEditor
        let previewProfile = editor.currentDescriptorPreview
        let drivingTemp = effectiveDrivingCelsius
        let instantPeak = liveCategoryPeakCelsius

        return VStack(alignment: .leading, spacing: 14) {
            // Step 1: 1-Click Built-in Scenario Preset Cards
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("一步选方案（点击直接生效）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let drivingTemp {
                        let eval = previewProfile.evaluateTargetRPM(
                            forCelsius: drivingTemp,
                            minimumSafeRPM: safeMinRPM,
                            maximumSafeRPM: safeMaxRPM
                        )
                        StatusPill(
                            String(
                                format: "%@ %@ %.1f°C → 目标 %d RPM",
                                activeCategory.shortLabel,
                                appState.thermalTemperatureAggregation.shortLabel,
                                drivingTemp,
                                eval.rpm
                            ),
                            tone: eval.isEmergencyRedline ? .warning : .positive
                        )
                    }
                }

                HStack(spacing: 9) {
                    ForEach(editor.builtInPresets) { preset in
                        let isModeActive = isPresetModeActive(preset)
                        let isLoaded = (editor.draftID == preset.id)

                        Button {
                            editor.loadDescriptor(preset)
                            if canControl {
                                appState.applyThermalControlMode(.preset(preset.name))
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 5) {
                                    Image(systemName: isModeActive ? "checkmark.circle.fill" : presetSymbol(for: preset.id))
                                        .font(.caption)
                                        .foregroundStyle(isModeActive ? Color.white : Color.accentColor)
                                    Text(preset.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(isModeActive ? Color.white : Color.primary)
                                    Spacer(minLength: 0)
                                }

                                Text(preset.rangeSummaryText)
                                    .font(.caption2.weight(.medium).monospacedDigit())
                                    .foregroundStyle(isModeActive ? Color.white.opacity(0.92) : Color.secondary)

                                Text(preset.builtInTagline)
                                    .font(.caption2)
                                    .foregroundStyle(isModeActive ? Color.white.opacity(0.84) : Color.secondary)
                                    .lineLimit(2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                isModeActive
                                    ? Color.accentColor
                                    : (isLoaded ? Color.accentColor.opacity(0.11) : Color.primary.opacity(0.04)),
                                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .strokeBorder(
                                        isLoaded && !isModeActive ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.06),
                                        lineWidth: isLoaded && !isModeActive ? 1.1 : 0.6
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(appState.isApplyingThermalMode)
                    }
                }

                // Saved Custom Curves (1-Click Activate)
                if !editor.customCurves.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            Text("我的自定义方案")
                                .font(.caption2)
                                .foregroundStyle(.secondary)

                            ForEach(editor.customCurves) { custom in
                                let isModeActive = isCustomModeActive(custom)
                                let isLoaded = (editor.draftID == custom.id)
                                Button {
                                    editor.loadDescriptor(custom)
                                    if canControl {
                                        appState.applyThermalControlMode(.customCurve(custom.id))
                                    }
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: isModeActive ? "checkmark.circle.fill" : "slider.horizontal.3")
                                            .font(.caption2)
                                        Text("\(custom.name)（\(custom.rangeSummaryText)）")
                                            .font(.caption.weight(isLoaded ? .semibold : .medium))
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .foregroundStyle(isModeActive ? Color.white : Color.primary)
                                    .background(
                                        isModeActive
                                            ? Color.accentColor
                                            : (isLoaded ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05)),
                                        in: Capsule()
                                    )
                                }
                                .buttonStyle(.plain)
                                .disabled(appState.isApplyingThermalMode)
                            }
                        }
                    }
                }
            }

            // Step 2: Scientific Control Tuning (Core Average vs Peak + 3-Tier Smoothness Profile)
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 14) {
                    // 2A. Driving Temperature Aggregation (CPU Core Average Recommended)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Image(systemName: "thermometer.variable")
                                .font(.caption)
                                .foregroundStyle(Color.accentColor)
                            Text("温控参考点")
                                .font(.caption.weight(.semibold))
                        }

                        Picker(
                            "温控参考点",
                            selection: Binding(
                                get: { appState.thermalTemperatureAggregation },
                                set: { appState.setThermalTemperatureAggregation($0) }
                            )
                        ) {
                            ForEach(ThermalTemperatureAggregation.allCases) { agg in
                                Text(agg.displayName).tag(agg)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()

                        Text(appState.thermalTemperatureAggregation.detailText)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    // 2B. 3-Tier Smoothing / Acoustic Response (Option B)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Image(systemName: "waveform.path")
                                .font(.caption)
                                .foregroundStyle(Color.accentColor)
                            Text("转速响应手感")
                                .font(.caption.weight(.semibold))
                        }

                        Picker(
                            "转速响应手感",
                            selection: Binding(
                                get: { appState.thermalSmoothingProfile },
                                set: { appState.setThermalSmoothingProfile($0) }
                            )
                        ) {
                            ForEach(ThermalSmoothingProfile.allCases) { profile in
                                Text(profile.displayName).tag(profile)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()

                        Text(appState.thermalSmoothingProfile.shortSummary)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                // Live Transparent Telemetry Strip: Smoothed Driving vs Instant Hotspot
                if drivingTemp != nil || instantPeak != nil {
                    Divider()
                    HStack(spacing: 14) {
                        if let drivingTemp {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(Color.green)
                                    .frame(width: 6, height: 6)
                                Text("平滑驱动温度：")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Text(String(format: "%.1f°C", drivingTemp))
                                    .font(.caption.weight(.semibold).monospacedDigit())
                            }
                        }

                        if let rawAvg = snap.coreAverageCelsius(in: activeCategory) {
                            Text(String(format: "实时%@均值 %.1f°C", activeCategory.shortLabel, rawAvg))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }

                        if let instantPeak {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(Color.orange.opacity(0.8))
                                    .frame(width: 6, height: 6)
                                Text(String(format: "瞬时最高热点 %.1f°C（仅作过温红线兜底）", instantPeak))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(12)
            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 11, style: .continuous))

            // Step 3: Progressive Disclosure — Guided 3-Second Range Customizer (No Curve Drawing Needed!)
            DisclosureGroup(
                isExpanded: Binding(
                    get: { editor.showQuickRangeBuilder },
                    set: { editor.showQuickRangeBuilder = $0 }
                )
            ) {
                quickRangeBuilderBody(canControl: canControl)
                    .padding(.top, 10)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "slider.horizontal.below.rectangle")
                        .foregroundStyle(Color.accentColor)
                    Text("快速自定义调速区间（选定起转温度与满速温度，自动生成平滑曲线）")
                        .font(.caption.weight(.semibold))
                    Spacer()
                }
            }
            .padding(11)
            .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            // Step 4: Progressive Disclosure — Advanced Multi-Point Curve Canvas
            DisclosureGroup(
                isExpanded: Binding(
                    get: { editor.showAdvancedCurveCanvas },
                    set: { editor.showAdvancedCurveCanvas = $0 }
                )
            ) {
                advancedMultiPointEditorBody(
                    previewProfile: previewProfile,
                    drivingCelsius: drivingTemp,
                    instantPeakCelsius: instantPeak,
                    canControl: canControl
                )
                .padding(.top, 10)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chart.xyaxis.line")
                        .foregroundStyle(.secondary)
                    Text("高级：多点温控曲线画布、降温滞回与红线精调")
                        .font(.caption.weight(.semibold))
                    Spacer()
                }
            }
            .padding(11)
            .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    // MARK: - Guided Quick Customizer (Beginner-Friendly Start / Full-Speed Range)

    private func quickRangeBuilderBody(canControl: Bool) -> some View {
        let editor = appState.thermalCurveEditor
        let baseRPM = ThermalCurveDescriptor.clampedTargetRPM(
            forSpeedRatio: editor.guidedBaseSpeedRatio,
            minimumSafeRPM: safeMinRPM,
            maximumSafeRPM: safeMaxRPM
        )

        return VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 14) {
                HStack(spacing: 6) {
                    Text("方案名称")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField(
                        "例如：夜间静音",
                        text: Binding(
                            get: { editor.draftName },
                            set: { editor.setDraftName($0) }
                        )
                    )
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 180)
                }

                HStack(spacing: 6) {
                    Text("监测传感器组")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker(
                        "监测传感器组",
                        selection: Binding(
                            get: { editor.draftSensorCategory },
                            set: { editor.setDraftSensorCategory($0) }
                        )
                    ) {
                        ForEach([ThermalSensorCategory.cpu, .gpu, .soc, .storage]) { cat in
                            Text("\(cat.shortLabel)（\(appState.thermalTemperatureAggregation.shortLabel)）").tag(cat)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 155)
                }

                Spacer()

                Button {
                    editor.startNewCustomCurve()
                    editor.showQuickRangeBuilder = true
                } label: {
                    Label("新建空白方案", systemImage: "plus")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            HStack(spacing: 16) {
                // Start ramping temperature
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("开始提速温度（低于此值保持基础安静风速）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(String(format: "%.0f°C", editor.guidedStartCelsius))
                            .font(.caption.weight(.semibold).monospacedDigit())
                    }
                    FormaLiquidSlider(
                        id: "thermal-guided-start-temp",
                        value: Binding(
                            get: { editor.guidedStartCelsius },
                            set: { editor.setGuidedRange(startCelsius: $0) }
                        ),
                        in: 34.0...76.0,
                        style: appState.sliderStyle,
                        size: .compact,
                        leadingSymbol: "thermometer.low",
                        tracker: appState.sliderInteraction
                    )
                }

                // Full speed temperature
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("全速散热温度（达到此值拉满 \(safeMaxRPM) RPM）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(String(format: "%.0f°C", editor.guidedFullSpeedCelsius))
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.orange)
                    }
                    FormaLiquidSlider(
                        id: "thermal-guided-full-temp",
                        value: Binding(
                            get: { editor.guidedFullSpeedCelsius },
                            set: { editor.setGuidedRange(fullSpeedCelsius: $0) }
                        ),
                        in: max(editor.guidedStartCelsius + 12.0, 50.0)...98.0,
                        style: appState.sliderStyle,
                        size: .compact,
                        leadingSymbol: "thermometer.high",
                        accentTint: .orange,
                        tracker: appState.sliderInteraction
                    )
                }
            }

            // Base speed below start temperature
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("低载基础转速（未达起转温度时的最低底速，设为 0% 最安静）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "%d RPM（%.0f%%）", baseRPM, editor.guidedBaseSpeedRatio * 100.0))
                        .font(.caption.weight(.semibold).monospacedDigit())
                }
                FormaLiquidSlider(
                    id: "thermal-guided-base-speed",
                    value: Binding(
                        get: { editor.guidedBaseSpeedRatio },
                        set: { editor.setGuidedRange(baseSpeedRatio: $0) }
                    ),
                    in: 0.0...0.45,
                    style: appState.sliderStyle,
                    size: .compact,
                    leadingSymbol: "wind",
                    tracker: appState.sliderInteraction
                )
            }

            HStack(spacing: 10) {
                Button {
                    appState.saveCurrentDraftCustomCurve(andActivate: true)
                } label: {
                    Label(
                        canControl ? "保存并立即启用此方案" : "只读模式（请先就绪特权助手）",
                        systemImage: canControl ? "bolt.fill" : "lock.fill"
                    )
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!canControl || appState.isApplyingThermalMode)

                Button("仅保存草稿") {
                    appState.saveCurrentDraftCustomCurve(andActivate: false)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()
            }
        }
    }

    // MARK: - Advanced Multi-Point Curve Canvas & Fine Parameters

    private func advancedMultiPointEditorBody(
        previewProfile: ThermalCurveDescriptor,
        drivingCelsius: Double?,
        instantPeakCelsius: Double?,
        canControl: Bool
    ) -> some View {
        let editor = appState.thermalCurveEditor

        return VStack(alignment: .leading, spacing: 12) {
            curveCanvasView(
                previewProfile: previewProfile,
                drivingCelsius: drivingCelsius,
                instantPeakCelsius: instantPeakCelsius
            )

            // Selected Point Readout & Node Controls
            HStack(spacing: 10) {
                if editor.draftPoints.indices.contains(editor.selectedPointIndex) {
                    let pt = editor.draftPoints[editor.selectedPointIndex]
                    let ptRPM = ThermalCurveDescriptor.clampedTargetRPM(
                        forSpeedRatio: pt.speedRatio,
                        minimumSafeRPM: safeMinRPM,
                        maximumSafeRPM: safeMaxRPM
                    )
                    Text(
                        String(
                            format: "选中节点 #%d：%.1f°C → %d RPM（%.0f%%）",
                            editor.selectedPointIndex + 1,
                            pt.celsius,
                            ptRPM,
                            pt.speedRatio * 100.0
                        )
                    )
                    .font(.caption.weight(.semibold).monospacedDigit())
                }

                Spacer()

                Button {
                    editor.addControlPoint()
                } label: {
                    Label("新增节点", systemImage: "plus.circle")
                }
                .controlSize(.small)
                .disabled(editor.draftPoints.count >= ThermalCurveEditorState.maxPointCount)

                Button {
                    editor.removeSelectedPoint()
                } label: {
                    Label("删除节点", systemImage: "minus.circle")
                }
                .controlSize(.small)
                .disabled(editor.draftPoints.count <= ThermalCurveEditorState.minPointCount)
            }

            HStack(spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("降温滞回防抖死区")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(String(format: "%.1f°C", editor.draftHysteresisCelsius))
                            .font(.caption.weight(.semibold).monospacedDigit())
                    }
                    FormaLiquidSlider(
                        id: "thermal-curve-hysteresis",
                        value: Binding(
                            get: { editor.draftHysteresisCelsius },
                            set: { editor.setHysteresis($0) }
                        ),
                        in: 0.5...6.0,
                        style: appState.sliderStyle,
                        size: .compact,
                        leadingSymbol: "arrow.left.and.right",
                        tracker: appState.sliderInteraction
                    )
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("超温紧急满速红线（盯死瞬时峰值）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(String(format: "%.0f°C 红线", editor.draftEmergencyCelsius))
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.red)
                    }
                    FormaLiquidSlider(
                        id: "thermal-curve-emergency",
                        value: Binding(
                            get: { editor.draftEmergencyCelsius },
                            set: { editor.setEmergencyRedline($0) }
                        ),
                        in: 90.0...108.0,
                        style: appState.sliderStyle,
                        size: .compact,
                        leadingSymbol: "flame.fill",
                        accentTint: .red,
                        tracker: appState.sliderInteraction
                    )
                }
            }

            // Save / Activate / Delete Bar
            HStack(spacing: 10) {
                if editor.isViewingBuiltInPreset {
                    Button("另存为可调自定义副本") {
                        editor.promoteBuiltInToEditableCustomIfNeeded()
                        appState.saveCurrentDraftCustomCurve(andActivate: false)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else {
                    Button {
                        appState.saveCurrentDraftCustomCurve(andActivate: false)
                    } label: {
                        Label("保存自定义曲线", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        appState.saveCurrentDraftCustomCurve(andActivate: true)
                    } label: {
                        Label(
                            canControl ? "保存并立即下发曲线" : "只读监测模式",
                            systemImage: canControl ? "bolt.fill" : "lock.fill"
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(!canControl || appState.isApplyingThermalMode)

                    if editor.customCurves.contains(where: { $0.id == editor.draftID }) {
                        if editor.pendingDeleteCurveID == editor.draftID {
                            Button("确认删除此曲线") {
                                appState.deleteCustomThermalCurve(id: editor.draftID)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                            .controlSize(.small)

                            Button("取消") {
                                editor.pendingDeleteCurveID = nil
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        } else {
                            Button("删除曲线") {
                                editor.pendingDeleteCurveID = editor.draftID
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }

                Spacer()
            }
        }
    }

    // MARK: - Interactive Multi-Point Curve Canvas (Dual Line: Smoothed Driving + Instant Peak)

    private func curveCanvasView(
        previewProfile: ThermalCurveDescriptor,
        drivingCelsius: Double?,
        instantPeakCelsius: Double?
    ) -> some View {
        let editor = appState.thermalCurveEditor
        let minTemp = ThermalCurveEditorState.chartMinCelsius
        let maxTemp = ThermalCurveEditorState.chartMaxCelsius
        let tempSpan = maxTemp - minTemp

        return GeometryReader { geo in
            let leftPad: CGFloat = 68
            let rightPad: CGFloat = 18
            let topPad: CGFloat = 18
            let bottomPad: CGFloat = 26
            let plotW = max(geo.size.width - leftPad - rightPad, 120)
            let plotH = max(geo.size.height - topPad - bottomPad, 110)

            let xForTemp: (Double) -> CGFloat = { temp in
                let progress = min(max((temp - minTemp) / tempSpan, 0.0), 1.0)
                return leftPad + CGFloat(progress) * plotW
            }
            let yForRatio: (Double) -> CGFloat = { ratio in
                let clamped = min(max(ratio, 0.0), 1.0)
                return topPad + CGFloat(1.0 - clamped) * plotH
            }

            ZStack(alignment: .topLeading) {
                Canvas { context, _ in
                    // 1. Horizontal RPM grid lines (strictly within [F0Mn, F0Mx] — NEVER 0 RPM!)
                    for step in 0...4 {
                        let ratio = Double(step) * 0.25
                        let y = yForRatio(ratio)
                        var gridPath = Path()
                        gridPath.move(to: CGPoint(x: leftPad, y: y))
                        gridPath.addLine(to: CGPoint(x: leftPad + plotW, y: y))
                        context.stroke(
                            gridPath,
                            with: .color(Color.primary.opacity(step == 0 || step == 4 ? 0.18 : 0.08)),
                            lineWidth: step == 0 ? 1.0 : 0.6
                        )

                        let rpmVal = ThermalCurveDescriptor.clampedTargetRPM(
                            forSpeedRatio: ratio,
                            minimumSafeRPM: safeMinRPM,
                            maximumSafeRPM: safeMaxRPM
                        )
                        let labelStr = step == 0 ? "\(rpmVal) (F0Mn)" : "\(rpmVal)"
                        context.draw(
                            Text(labelStr)
                                .font(.system(size: 9.5, weight: step == 0 ? .semibold : .regular).monospacedDigit())
                                .foregroundStyle(Color.secondary),
                            at: CGPoint(x: leftPad - 6, y: y),
                            anchor: .trailing
                        )
                    }

                    // 2. Vertical Temperature grid lines
                    for tempInt in stride(from: 30, through: 110, by: 10) {
                        let x = xForTemp(Double(tempInt))
                        var vGrid = Path()
                        vGrid.move(to: CGPoint(x: x, y: topPad))
                        vGrid.addLine(to: CGPoint(x: x, y: topPad + plotH))
                        context.stroke(vGrid, with: .color(Color.primary.opacity(0.07)), lineWidth: 0.6)

                        context.draw(
                            Text("\(tempInt)°C")
                                .font(.system(size: 9.5).monospacedDigit())
                                .foregroundStyle(Color.secondary),
                            at: CGPoint(x: x, y: topPad + plotH + 13),
                            anchor: .center
                        )
                    }

                    // 3. Cooling Hysteresis Deadband Shaded Ribbon
                    let hyst = previewProfile.hysteresisCelsius
                    if hyst > 0.1, previewProfile.points.count >= 2 {
                        var ribbon = Path()
                        let sampleTemps = stride(from: minTemp, through: previewProfile.emergencyThresholdCelsius, by: 1.0)
                        var forwardPts: [CGPoint] = []
                        var coolingPts: [CGPoint] = []
                        for t in sampleTemps {
                            let r = previewProfile.interpolateSpeedRatio(forCelsius: t)
                            forwardPts.append(CGPoint(x: xForTemp(t), y: yForRatio(r)))
                            let cooledT = max(minTemp, t - hyst)
                            coolingPts.append(CGPoint(x: xForTemp(cooledT), y: yForRatio(r)))
                        }
                        if let first = forwardPts.first {
                            ribbon.move(to: first)
                            for p in forwardPts.dropFirst() { ribbon.addLine(to: p) }
                            for p in coolingPts.reversed() { ribbon.addLine(to: p) }
                            ribbon.closeSubpath()
                            context.fill(ribbon, with: .color(Color.cyan.opacity(0.14)))
                        }
                    }

                    // 4. Emergency Redline Zone
                    let redX = xForTemp(previewProfile.emergencyThresholdCelsius)
                    let redZoneRect = CGRect(
                        x: redX,
                        y: topPad,
                        width: max(0, leftPad + plotW - redX),
                        height: plotH
                    )
                    context.fill(Path(redZoneRect), with: .color(Color.red.opacity(0.08)))

                    var redLine = Path()
                    redLine.move(to: CGPoint(x: redX, y: topPad))
                    redLine.addLine(to: CGPoint(x: redX, y: topPad + plotH))
                    context.stroke(
                        redLine,
                        with: .color(Color.red.opacity(0.85)),
                        style: StrokeStyle(lineWidth: 1.4, dash: [4, 3])
                    )
                    context.draw(
                        Text(String(format: "%.0f°C 强制满速红线", previewProfile.emergencyThresholdCelsius))
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(Color.red),
                        at: CGPoint(x: max(leftPad + 44, redX - 4), y: topPad + 9),
                        anchor: .trailing
                    )

                    // 5. Main Curve Area & Polyline
                    var curveLine = Path()
                    var areaPath = Path()
                    let pts = previewProfile.points
                    if let first = pts.first, let last = pts.last {
                        let startPt = CGPoint(x: leftPad, y: yForRatio(first.speedRatio))
                        curveLine.move(to: startPt)
                        areaPath.move(to: CGPoint(x: leftPad, y: topPad + plotH))
                        areaPath.addLine(to: startPt)

                        for p in pts {
                            let cg = CGPoint(x: xForTemp(p.celsius), y: yForRatio(p.speedRatio))
                            curveLine.addLine(to: cg)
                            areaPath.addLine(to: cg)
                        }

                        if last.celsius < previewProfile.emergencyThresholdCelsius {
                            let preRed = CGPoint(x: redX, y: yForRatio(last.speedRatio))
                            curveLine.addLine(to: preRed)
                            areaPath.addLine(to: preRed)
                        }
                        let topRed = CGPoint(x: redX, y: yForRatio(1.0))
                        let endMax = CGPoint(x: leftPad + plotW, y: yForRatio(1.0))
                        curveLine.addLine(to: topRed)
                        curveLine.addLine(to: endMax)

                        areaPath.addLine(to: topRed)
                        areaPath.addLine(to: endMax)
                        areaPath.addLine(to: CGPoint(x: leftPad + plotW, y: topPad + plotH))
                        areaPath.closeSubpath()

                        context.fill(
                            areaPath,
                            with: .linearGradient(
                                Gradient(colors: [Color.accentColor.opacity(0.24), Color.accentColor.opacity(0.03)]),
                                startPoint: CGPoint(x: leftPad, y: topPad),
                                endPoint: CGPoint(x: leftPad, y: topPad + plotH)
                            )
                        )
                        context.stroke(
                            curveLine,
                            with: .color(Color.accentColor),
                            style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round)
                        )
                    }

                    // 6A. Instantaneous Peak Temperature Subtle Reference Line (Orange Dashed)
                    if let instantPeakCelsius,
                       drivingCelsius == nil || abs(instantPeakCelsius - (drivingCelsius ?? 0)) >= 1.5 {
                        let peakX = xForTemp(instantPeakCelsius)
                        var peakLine = Path()
                        peakLine.move(to: CGPoint(x: peakX, y: topPad))
                        peakLine.addLine(to: CGPoint(x: peakX, y: topPad + plotH))
                        context.stroke(
                            peakLine,
                            with: .color(Color.orange.opacity(0.45)),
                            style: StrokeStyle(lineWidth: 1.0, dash: [2, 3])
                        )
                    }

                    // 6B. Smoothed Driving Temperature Crosshair (Green Solid + Marker)
                    if let drivingCelsius {
                        let liveX = xForTemp(drivingCelsius)
                        let eval = previewProfile.evaluateTargetRPM(
                            forCelsius: drivingCelsius,
                            minimumSafeRPM: safeMinRPM,
                            maximumSafeRPM: safeMaxRPM
                        )
                        let liveY = yForRatio(eval.ratio)

                        var liveLine = Path()
                        liveLine.move(to: CGPoint(x: liveX, y: topPad))
                        liveLine.addLine(to: CGPoint(x: liveX, y: topPad + plotH))
                        context.stroke(
                            liveLine,
                            with: .color(Color.green.opacity(0.85)),
                            style: StrokeStyle(lineWidth: 1.3, dash: [3, 2])
                        )

                        let markerRect = CGRect(x: liveX - 4.5, y: liveY - 4.5, width: 9, height: 9)
                        context.fill(Path(ellipseIn: markerRect), with: .color(Color.green))
                    }
                }

                // 7. Draggable Control Node Handles
                ForEach(Array(editor.draftPoints.enumerated()), id: \.offset) { idx, point in
                    let cx = xForTemp(point.celsius)
                    let cy = yForRatio(point.speedRatio)
                    let isSelected = (editor.selectedPointIndex == idx)
                    let isDragging = (editor.draggingPointIndex == idx)

                    Circle()
                        .fill(isSelected ? Color.accentColor : Color.white)
                        .frame(width: isDragging ? 16 : 13, height: isDragging ? 16 : 13)
                        .overlay(
                            Circle()
                                .strokeBorder(isSelected ? Color.white : Color.accentColor, lineWidth: 2.2)
                        )
                        .shadow(color: .black.opacity(0.24), radius: 3, y: 1)
                        .position(x: cx, y: cy)
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { gesture in
                                    editor.draggingPointIndex = idx
                                    editor.selectedPointIndex = idx
                                    let rawTemp = minTemp + Double((gesture.location.x - leftPad) / plotW) * tempSpan
                                    let rawRatio = 1.0 - Double((gesture.location.y - topPad) / plotH)
                                    editor.updatePoint(at: idx, celsius: rawTemp, speedRatio: rawRatio)
                                }
                                .onEnded { _ in
                                    editor.draggingPointIndex = nil
                                }
                        )
                }
            }
        }
        .frame(height: 224)
        .padding(8)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
    }

    // MARK: - Helpers

    private func isPanelTabRunning(_ tab: ThermalControlPanelTab) -> Bool {
        switch (tab, snap.mode) {
        case (.systemAuto, .systemAuto):
            return true
        case (.smartCurve, .preset), (.smartCurve, .customCurve):
            return true
        case (.fixedRPM, .fixedRPM):
            return true
        default:
            return false
        }
    }

    private func presetSymbol(for presetID: String) -> String {
        switch presetID {
        case "preset.silent_balanced":
            return "leaf.fill"
        case "preset.active_cooling":
            return "wind"
        case "preset.max_performance":
            return "flame.fill"
        default:
            return "chart.line.uptrend.xyaxis"
        }
    }

    private func isPresetModeActive(_ preset: ThermalCurveDescriptor) -> Bool {
        if case let .preset(key) = snap.mode {
            return key == preset.id || key == preset.name
        }
        return false
    }

    private func isCustomModeActive(_ custom: ThermalCurveDescriptor) -> Bool {
        if case let .customCurve(key) = snap.mode {
            return key == custom.id || key == custom.name
        }
        return false
    }

    private func helperBadgeTitle(for status: HelperStatus) -> String {
        switch status {
        case .connected:
            return "已连接 · 看门狗护航中"
        case .registeredDisconnected:
            return "已注册就绪（按需连接）"
        case .requiresApproval:
            return "等待系统设置批准"
        case .notInstalled:
            return "未注册（只读监测模式）"
        case .unsupported:
            return "当前签名环境未内嵌守护进程"
        }
    }

    private func helperBadgeTone(for status: HelperStatus) -> StatusPill.Tone {
        switch status {
        case .connected, .registeredDisconnected:
            return .positive
        case .requiresApproval:
            return .warning
        case .notInstalled, .unsupported:
            return .neutral
        }
    }

    private func helperDetailedExplanation(for status: HelperStatus) -> String {
        switch status {
        case .connected:
            return "SMAppService 特权温控守护进程已通过双向代码签名鉴权建立 XPC 连接，每 2s 发送保活心跳；若主程序退出、休眠或传感器异常将 100% 自动写回原生 SMC 自动控制。"
        case .registeredDisconnected:
            return "特权温控守护进程已在系统注册就绪（当前处于原生自动温控，保持零 XPC 常驻连接）；切换预设、曲线或固定转速时将自动建立鉴权会话。"
        case .requiresApproval:
            return "守护进程已提交注册，但需您在「系统设置 → 通用 → 登录项与扩展」中批准 FORMA 后台权限；批准前严格保持只读监测模式。"
        case .notInstalled:
            return "主进程严禁直接写 SMC。当前尚未注册 SMAppService 特权温控助手，处于 100% 安全的只读监测模式；点击下方按钮完成注册后即可启用智能温控与固定转速。"
        case .unsupported:
            return "当前运行包未包含签名 LaunchDaemon 守护进程载体，已自动锁定为只读监测模式，绝不提供无效的假调速。"
        }
    }
}
