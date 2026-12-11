import FormaCore
import SwiftUI

public enum ConsoleSection: String, Identifiable, Hashable, Sendable {
    case overview
    case menuBarAndLayout
    case display
    case thermal
    case audio
    case systemAndPower
    case battery
    case scenes
    case permissionsAndAppearance

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .overview:
            return "总览与体检"
        case .menuBarAndLayout:
            return "菜单栏与布局"
        case .display:
            return "显示器"
        case .thermal:
            return "温控与风扇"
        case .audio:
            return "音频"
        case .systemAndPower:
            return "系统与电源"
        case .battery:
            return "电池健康"
        case .scenes:
            return "场景联动"
        case .permissionsAndAppearance:
            return "权限与安全"
        }
    }

    public var symbolName: String {
        switch self {
        case .overview:
            return "gauge.with.dots.needle.bottom.50percent"
        case .menuBarAndLayout:
            return "menubar.rectangle"
        case .display:
            return "display"
        case .thermal:
            return "fan"
        case .audio:
            return "speaker.wave.2"
        case .systemAndPower:
            return "cpu"
        case .battery:
            return "battery.100percent"
        case .scenes:
            return "sparkles"
        case .permissionsAndAppearance:
            return "checkmark.shield"
        }
    }

    public static func visibleSections(for capabilities: HardwareCapabilities?) -> [ConsoleSection] {
        var sections: [ConsoleSection] = [.overview, .menuBarAndLayout, .display]

        if capabilities?.shouldShowThermalUI ?? true {
            sections.append(.thermal)
        }

        sections.append(.audio)
        sections.append(.systemAndPower)

        if capabilities?.shouldShowBatteryUI == true {
            sections.append(.battery)
        }

        sections.append(.scenes)
        sections.append(.permissionsAndAppearance)
        return sections
    }
}

public struct MainConsoleView: View {
    @Bindable private var appState: FormaAppState

    public init(appState: FormaAppState) {
        self.appState = appState
    }

    private var visibleSections: [ConsoleSection] {
        ConsoleSection.visibleSections(for: appState.capabilities)
    }

    public var body: some View {
        NavigationSplitView {
            List(visibleSections, selection: $appState.selectedConsoleSection) { section in
                Label(section.title, systemImage: section.symbolName)
                    .tag(section)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 185, ideal: 210, max: 250)
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let capabilities = appState.capabilities {
                        detailContent(for: appState.selectedConsoleSection ?? .overview, capabilities: capabilities)
                    } else {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("正在读取本机硬件能力…")
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 240)
                    }
                }
                .padding(20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        appState.reprobeDisplays()
                    } label: {
                        Label("刷新体检与 DDC", systemImage: "arrow.clockwise")
                    }
                    .disabled(appState.isProbing || appState.isReprobingDisplays)
                }
            }
        }
        .frame(minWidth: 740, minHeight: 520)
        .onAppear {
            appState.setConsoleOpen(true)
        }
        .onDisappear {
            appState.setConsoleOpen(false)
        }
        .onChange(of: visibleSections) { _, nextSections in
            if let current = appState.selectedConsoleSection, !nextSections.contains(current) {
                appState.selectedConsoleSection = .overview
            }
        }
    }

    @ViewBuilder
    private func detailContent(
        for section: ConsoleSection,
        capabilities: HardwareCapabilities
    ) -> some View {
        switch section {
        case .overview:
            overviewDetail(capabilities: capabilities)
        case .menuBarAndLayout:
            MenuBarLayoutConsoleView(appState: appState)
        case .display:
            displayDetail(capabilities: capabilities)
        case .thermal:
            thermalDetail(capabilities: capabilities)
        case .audio:
            audioDetail(capabilities: capabilities)
        case .systemAndPower:
            systemAndPowerDetail(capabilities: capabilities)
        case .battery:
            batteryDetail(capabilities: capabilities)
        case .scenes:
            ScenesConsoleDetailView(appState: appState)
        case .permissionsAndAppearance:
            permissionsAndAppearanceDetail(capabilities: capabilities)
        }
    }

    // MARK: - Overview

    private func overviewDetail(capabilities: HardwareCapabilities) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            pageHeader(
                title: "硬件能力总览",
                subtitle: "实时探测本机硬件通道、权限就绪状态与模块运行概况。"
            )

            detailCard(title: "主机基线", symbol: capabilities.hasBattery ? "laptopcomputer" : "macmini") {
                infoRow("机型", capabilities.machineModel)
                infoRow("芯片", capabilities.chipName)
                infoRow("CPU 拓扑", capabilities.coreSummaryText)
                infoRow("统一内存", capabilities.formattedMemory)
                infoRow("系统版本", capabilities.macOSVersion)
                infoRow(
                    "供电形态",
                    capabilities.hasBattery ? "内置电池" : "桌面主机（无电池）"
                )
            }

            detailCard(title: "通道与权限", symbol: "stethoscope") {
                infoRow(
                    "AppleSMC",
                    capabilities.smcEndpointDetected ? "在线" : "未探测到"
                )
                infoRow("主动散热风扇", capabilities.fanStatusText)
                infoRow(
                    "外接显示器 DDC",
                    capabilities.ddcServiceProxyDetected ? "通道在线（外接 \(capabilities.externalDisplays.count) 台）" : "未探测到"
                )
                infoRow(
                    "音频接口",
                    "输出 \(capabilities.audioOutputCount) 路 · 输入 \(capabilities.audioInputCount) 路"
                )
                infoRow("辅助功能权限", capabilities.accessibilityGranted ? "已授权" : "未授权")
                infoRow("特权温控助手", capabilities.helperStatus.displayName)
                infoRow("当前采样模式", appState.samplingMode.displayName)
            }

            detailCard(title: "模块状态", symbol: "shippingbox") {
                ForEach(appState.modules) { module in
                    HStack {
                        Label(module.displayName, systemImage: module.symbolName)
                            .font(.body.weight(.medium))
                        Spacer()
                        Text(module.statusSummary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        StatusPill(
                            module.state.badgeText,
                            tone: module.state == .running ? .positive : (module.state == .degraded ? .warning : .neutral)
                        )
                    }
                    .padding(.vertical, 1.5)
                }
            }
        }
    }

    // MARK: - Display Page (DISP-003)

    private func displayDetail(capabilities: HardwareCapabilities) -> some View {
        let activeExternal = appState.activeExternalDisplay(in: capabilities)
        let activeSnapshot = activeExternal.flatMap { appState.snapshot(for: $0.id) }
        let anyVolumeSupported = capabilities.externalDisplays.contains {
            appState.snapshot(for: $0.id)?.supportsHardwareVolume == true
        }
        let hkStatus = appState.hotkeyStatus

        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                pageHeader(
                    title: "外接显示器 DDC/CI 控制与热键",
                    subtitle: "默认 100% 纯硬件 DDC/CI 直通控制，不支持的硬件能力如实标注。"
                )
                Spacer()
                Button {
                    appState.reprobeDisplays()
                } label: {
                    Label(
                        appState.isReprobingDisplays ? "探测中…" : "重新实测 DDC 能力",
                        systemImage: "bolt.horizontal.circle"
                    )
                }
                .disabled(appState.isReprobingDisplays || appState.isProbing)
            }

            if let errorMsg = appState.displayErrorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(errorMsg)
                        .font(.caption)
                    Spacer()
                }
                .padding(10)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            // Card 1: Real Hardware Display Controls
            detailCard(title: "外接显示器实时控制", symbol: "display") {
                if capabilities.externalDisplays.isEmpty {
                    Text("当前未探测到外接显示器。")
                        .foregroundStyle(.secondary)
                } else {
                    if capabilities.externalDisplays.count > 1 {
                        Picker(
                            "目标外接显示器",
                            selection: Binding(
                                get: { activeExternal?.id ?? capabilities.externalDisplays[0].id },
                                set: { appState.selectedExternalDisplayID = $0 }
                            )
                        ) {
                            ForEach(capabilities.externalDisplays) { ext in
                                Text(ext.name).tag(ext.id)
                            }
                        }
                        .pickerStyle(.segmented)
                    }

                    if let display = activeExternal {
                        let mode = activeSnapshot?.controlMode ?? display.controlMode
                        let isSubZero = activeSnapshot?.isSubZeroDimmingActive == true

                        HStack(spacing: 8) {
                            Text(display.name)
                                .font(.title3.weight(.semibold))
                            if display.isMain {
                                StatusPill("主显示器", tone: .positive)
                            }
                            StatusPill("ID #\(display.id)", tone: .neutral)
                            Spacer()
                            if isSubZero {
                                StatusPill("硬件 0% + 软件超暗", tone: .warning)
                            } else {
                                StatusPill(
                                    mode.displayName,
                                    tone: mode == .hardwareDDC ? .positive : (mode == .softwareGammaOverlay ? .warning : .neutral)
                                )
                            }
                        }

                        Text(
                            "\(display.pixelResolutionText)"
                            + (display.isHiDPI ? " · HiDPI \(display.logicalResolutionText)" : "")
                            + (display.refreshRateText.map { " · \($0)" } ?? "")
                        )
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)

                        Divider()

                        // 1. Brightness (Pure Hardware DDC 0x10 by default, optional sub-zero software darkening)
                        let brightness = activeSnapshot?.brightness ?? 1.0
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Label(
                                    mode == .hardwareDDC
                                        ? (isSubZero ? "亮度（当前：硬件 0% + 软件超暗）" : "硬件背光亮度 (VCP 0x10)")
                                        : "软件遮罩调光兜底（硬件不支持 0x10）",
                                    systemImage: isSubZero ? "sun.min.fill" : "sun.max.fill"
                                )
                                .font(.subheadline.weight(.medium))
                                Spacer()
                                if let hwRaw = activeSnapshot?.hardwareBrightnessRaw, mode == .hardwareDDC {
                                    Text("DDC 原始值 \(hwRaw)")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                Text("\(Int((brightness * 100).rounded()))%")
                                    .font(.subheadline.weight(.semibold).monospacedDigit())
                            }

                            FormaLiquidSlider(
                                id: "console-display-bri-\(display.id)",
                                value: Binding(
                                    get: { appState.snapshot(for: display.id)?.brightness ?? 1.0 },
                                    set: { appState.setDisplayBrightness($0, for: display.id) }
                                ),
                                in: 0.0...1.0,
                                style: appState.sliderStyle,
                                size: .regular,
                                leadingSymbol: isSubZero ? "sun.min.fill" : "sun.max.fill",
                                trailingSymbol: "sun.max",
                                accentTint: isSubZero ? .cyan : nil,
                                tracker: appState.sliderInteraction,
                                onEditingChanged: { editing in
                                    appState.setSliderEditing(editing, field: .brightness, for: display.id)
                                }
                            )

                            if mode == .hardwareDDC {
                                Toggle(
                                    isOn: Binding(
                                        get: { appState.hotkeyConfiguration.allowSubZeroSoftwareDimming },
                                        set: { appState.setAllowSubZeroSoftwareDimming($0) }
                                    )
                                ) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("允许低于硬件下限的软件超暗（视觉压暗）")
                                            .font(.caption.weight(.medium))
                                        Text("硬件背光达 0% 后，仅通过软件遮罩降低观感亮度，非硬件背光继续下探；默认关闭以保持 100% 纯硬件 DDC 调光。")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.top, 2)

                                if appState.hotkeyConfiguration.allowSubZeroSoftwareDimming {
                                    let minVis = appState.hotkeyConfiguration.subZeroMinimumVisibility
                                    let minVisPercent = Int((minVis * 100).rounded())
                                    let maxDarkenPercent = 100 - minVisPercent

                                    VStack(alignment: .leading, spacing: 5) {
                                        HStack {
                                            Text("超暗最低保留可视度")
                                                .font(.caption.weight(.medium))
                                            Spacer()
                                            Text("保留 \(minVisPercent)%（最高遮罩压暗 \(maxDarkenPercent)%）")
                                                .font(.caption.monospacedDigit())
                                                .foregroundStyle(.secondary)
                                        }

                                        HStack(spacing: 8) {
                                            Text("15%")
                                                .font(.caption2.monospacedDigit())
                                                .foregroundStyle(.secondary)
                                            FormaLiquidSlider(
                                                id: "console-display-subzero-vis",
                                                value: Binding(
                                                    get: { appState.hotkeyConfiguration.subZeroMinimumVisibility },
                                                    set: { appState.setSubZeroMinimumVisibility($0) }
                                                ),
                                                in: DisplayHotkeyConfiguration.minSubZeroVisibility...DisplayHotkeyConfiguration.maxSubZeroVisibility,
                                                style: appState.sliderStyle,
                                                size: .compact,
                                                leadingSymbol: "sun.min.fill",
                                                accentTint: .cyan,
                                                tracker: appState.sliderInteraction
                                            )
                                            Text("60%")
                                                .font(.caption2.monospacedDigit())
                                                .foregroundStyle(.secondary)
                                        }

                                        Text("说明：遮罩方式下系统鼠标指针保持原亮度，便于暗处定位界面与按钮。")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(10)
                                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                }
                            }
                        }

                        Divider()

                        // 2. Pure Hardware Speaker Volume (0x62) & Hardware Mute (0x8D)
                        if activeSnapshot?.supportsHardwareVolume == true {
                            let volume = activeSnapshot?.volume ?? 0.5
                            let isMuted = activeSnapshot?.isMuted ?? false
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Label("显示器硬件音量 (VCP 0x62)", systemImage: "speaker.wave.2.fill")
                                        .font(.subheadline.weight(.medium))
                                    if let muteNote = activeSnapshot?.muteStrategyNote {
                                        StatusPill(muteNote, tone: .neutral)
                                    }
                                    Spacer()
                                    Button(isMuted ? "取消静音" : "静音") {
                                        appState.toggleDisplayMute(for: display.id)
                                    }
                                    .controlSize(.small)
                                    Text(isMuted ? "已静音" : "\(Int((volume * 100).rounded()))%")
                                        .font(.subheadline.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(isMuted ? .orange : .primary)
                                        .frame(width: 48, alignment: .trailing)
                                }
                                FormaLiquidSlider(
                                    id: "console-display-vol-\(display.id)",
                                    value: Binding(
                                        get: { appState.snapshot(for: display.id)?.volume ?? 0.5 },
                                        set: { appState.setDisplayVolume($0, for: display.id) }
                                    ),
                                    in: 0.0...1.0,
                                    style: appState.sliderStyle,
                                    size: .regular,
                                    leadingSymbol: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                                    trailingSymbol: "speaker.wave.3.fill",
                                    isMuted: isMuted,
                                    tracker: appState.sliderInteraction,
                                    onEditingChanged: { editing in
                                        appState.setSliderEditing(editing, field: .volume, for: display.id)
                                    }
                                )
                                if activeSnapshot?.supportsHardwareMuteCode == true {
                                    Text("纯硬件直通：拖至 0% 时同步触发 VCP 0x8D=1 彻底静音，上调时同步恢复 0x8D=2。")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        } else {
                            HStack {
                                Label("显示器硬件音量 (VCP 0x62)", systemImage: "speaker.slash")
                                    .foregroundStyle(.secondary)
                                Spacer()
                                StatusPill("不支持硬件音量（由系统音频管理）", tone: .neutral)
                            }
                        }

                        Divider()

                        // 4. Input Source (0x60) with 2-step safe switch
                        if activeSnapshot?.supportsInputSourceSwitch == true {
                            let currentInputText = activeSnapshot?.inputSource.map {
                                DisplayInputSourcePreset.label(for: $0)
                            } ?? "未知"

                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Label("视频输入源切换 (VCP 0x60)", systemImage: "cable.connector.horizontal")
                                        .font(.subheadline.weight(.medium))
                                    Spacer()
                                    Text("当前：\(currentInputText)")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }

                                HStack(spacing: 10) {
                                    Picker(
                                        "目标端口",
                                        selection: Binding(
                                            get: { appState.selectedInputSourceDraft(for: display.id) },
                                            set: { appState.setInputSourceDraft($0, for: display.id) }
                                        )
                                    ) {
                                        ForEach(DisplayInputSourcePreset.allCases) { preset in
                                            Text(preset.displayName).tag(preset.rawValue)
                                        }
                                    }
                                    .labelsHidden()
                                    .frame(maxWidth: 240)

                                    Button("确认切换输入源") {
                                        appState.confirmSwitchInputSource(for: display.id)
                                    }
                                    .buttonStyle(.bordered)
                                }

                                Text("提示：若切往未接信号的接口，显示器将无信号黑屏，届时需用显示器物理按键切回当前端口。")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            HStack {
                                Label("视频输入源切换 (VCP 0x60)", systemImage: "cable.connector.horizontal")
                                    .foregroundStyle(.secondary)
                                Spacer()
                                StatusPill("显示器固件不支持", tone: .neutral)
                            }
                        }
                    }
                }
            }

            // Card 2: Probed VCP Matrix
            detailCard(title: "实测 DDC/CI VCP 能力明细", symbol: "cable.connector") {
                infoRow(
                    "DCPAVServiceProxy 硬件节点",
                    capabilities.ddcServiceProxyDetected ? "在线" : "未探测到"
                )
                if let snap = activeSnapshot {
                    infoRow(
                        "当前屏幕 IOAVService 绑定",
                        snap.ddcServiceMatched ? "已绑定硬件 I2C 通道" : "未绑定（软件降级）"
                    )
                    Divider()

                    let visibleEntries = snap.vcpCapabilities.filter { $0.code != .contrast }
                    if visibleEntries.isEmpty {
                        Text("尚未生成 VCP 探测记录，请点击右上角「重新实测 DDC 能力」。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(visibleEntries) { entry in
                            HStack(spacing: 10) {
                                Text(entry.code.hexText)
                                    .font(.caption.weight(.semibold).monospaced())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(entry.code.displayName)
                                        .font(.subheadline.weight(.medium))
                                    Text(entry.note)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                Text(entry.formattedValueText)
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)

                                StatusPill(
                                    entry.isSupported ? "硬件支持" : "不支持",
                                    tone: entry.isSupported ? .positive : .neutral
                                )
                            }
                            .padding(.vertical, 3)
                        }
                    }
                } else {
                    Text("当前无外接显示器能力快照。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            // Card 3: Native Keyboard Media Key Takeover & Live Diagnostics
            detailCard(title: "键盘亮度 / 音量快捷键接管与实时诊断", symbol: "keyboard") {
                // Real-time EventTap, Bundle Path, Code Signature & Permission Status Rows
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("EventTap 真实挂载状态")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(hkStatus.statusSummary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                        StatusPill(
                            hkStatus.isAnyHookActive ? "已激活" : "未激活",
                            tone: hkStatus.isAnyHookActive ? .positive : .warning
                        )
                    }

                    if !hkStatus.bundlePath.isEmpty {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text("当前运行程序路径")
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 12)
                            Text(hkStatus.bundlePath)
                                .font(.caption.monospaced())
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                                .multilineTextAlignment(.trailing)
                        }
                    }

                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("当前代码签名状态")
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 12)
                        Text(hkStatus.codeSignatureSummary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                        StatusPill(
                            hkStatus.isAdHocSigned ? "临时签名" : "固定证书",
                            tone: hkStatus.isAdHocSigned ? .warning : .positive
                        )
                    }

                    HStack(alignment: .center, spacing: 8) {
                        Text("系统权限检测")
                            .foregroundStyle(.secondary)
                        Spacer()
                        StatusPill(
                            hkStatus.accessibilityGranted ? "辅助功能：已授" : "辅助功能：未授",
                            tone: hkStatus.accessibilityGranted ? .positive : .warning
                        )
                    }

                    HStack(spacing: 8) {
                        if !hkStatus.accessibilityGranted {
                            Button("请求辅助功能授权") {
                                appState.requestAccessibilityPermissionOnly()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }

                        Button("打开系统设置") {
                            appState.openAccessibilitySettings()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("定位 FORMA.app") {
                            appState.revealCurrentAppInFinder()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Spacer()

                        Button("重检权限") {
                            appState.refreshCapabilities()
                        }
                        .controlSize(.small)
                    }
                    .padding(.vertical, 2)

                    HStack(alignment: .firstTextBaseline) {
                        Text("最近捕获按键读数")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(hkStatus.lastCapturedKey ?? "尚未收到按键（按下亮度/音量键可在此实时验证）")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(hkStatus.lastCapturedKey != nil ? .primary : .secondary)
                        if hkStatus.capturedCount > 0 {
                            StatusPill("累计 \(hkStatus.capturedCount) 次", tone: .positive)
                        }
                    }

                    HStack(spacing: 6) {
                        Image(systemName: "info.circle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("如同时运行 MonitorControl、BetterDisplay 等其他亮度工具，请先退出以免抢占系统热键。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 2)
                }

                Divider()

                Toggle(
                    isOn: Binding(
                        get: { appState.hotkeyConfiguration.interceptBrightnessKeys },
                        set: { appState.setInterceptBrightnessKeys($0) }
                    )
                ) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("接管键盘亮度键（兼容 Apple F1/F2、F14/F15 及外接键盘 HID 亮度键）")
                            .font(.subheadline.weight(.medium))
                        Text("常规步进 5%（20 格），按住 Shift + Option 支持 1% 细腻微调。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(!hkStatus.accessibilityGranted)

                Toggle(
                    isOn: Binding(
                        get: { appState.hotkeyConfiguration.interceptVolumeKeys },
                        set: { appState.setInterceptVolumeKeys($0) }
                    )
                ) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("智能接管外接屏音量键（仅当系统默认音频输出为该显示器时自动生效）")
                            .font(.subheadline.weight(.medium))
                        Text(
                            anyVolumeSupported
                                ? "默认输出切到该显示器（HDMI / DP）时自动驱动硬件音量与静音；切回蓝牙音箱、耳机或内置扬声器时自动放行给系统控制。"
                                : "当前外接显示器不支持 DDC 0x62 硬件音量，音量键保持由系统音频管理。"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
                .disabled(!hkStatus.accessibilityGranted || !anyVolumeSupported)
            }

            // Card 4: Clean Desktop OSD Appearance Settings (Default Locked to Style 1 Liquid Glass Capsule)
            detailCard(title: "桌面 OSD 外观样式", symbol: "sparkles.rectangle.stack") {
                HStack(spacing: 12) {
                    Picker(
                        "OSD 样式",
                        selection: Binding(
                            get: { appState.hotkeyConfiguration.osdStyle },
                            set: { appState.setOSDStyle($0) }
                        )
                    ) {
                        ForEach(DisplayOSDStyle.allCases) { style in
                            Text(style.fullTitle).tag(style)
                        }
                    }
                    .pickerStyle(.segmented)

                    Button("测试弹出 OSD") {
                        appState.triggerOSDPreview()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                }

                Text(appState.hotkeyConfiguration.osdStyle.styleDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Thermal & Fan Page (THRM-005 Phase 1 Read-Only)

    private struct ThermalCategoryBucket {
        let category: ThermalSensorCategory
        let allSensors: [ThermalSensorReading]
        let primarySensors: [ThermalSensorReading]
        let minCelsius: Double
        let avgCelsius: Double
        let peakCelsius: Double
    }

    private func buildThermalBuckets(
        from sensors: [ThermalSensorReading]
    ) -> (buckets: [ThermalCategoryBucket], overallPeak: ThermalSensorReading?) {
        guard !sensors.isEmpty else {
            return ([], nil)
        }

        var grouped: [ThermalSensorCategory: [ThermalSensorReading]] = [:]
        var overallPeak: ThermalSensorReading?

        for sensor in sensors {
            grouped[sensor.category, default: []].append(sensor)
            if let currentPeak = overallPeak {
                if sensor.celsius > currentPeak.celsius {
                    overallPeak = sensor
                }
            } else {
                overallPeak = sensor
            }
        }

        var buckets: [ThermalCategoryBucket] = []
        buckets.reserveCapacity(grouped.count)

        for category in ThermalSensorCategory.allCases {
            guard let group = grouped[category], !group.isEmpty else { continue }
            var minTemp = Double.greatestFiniteMagnitude
            var maxTemp = -Double.greatestFiniteMagnitude
            var sumTemp = 0.0
            var primaries: [ThermalSensorReading] = []
            primaries.reserveCapacity(group.count)

            for item in group {
                if item.celsius < minTemp { minTemp = item.celsius }
                if item.celsius > maxTemp { maxTemp = item.celsius }
                sumTemp += item.celsius
                if item.isPrimaryRepresentative {
                    primaries.append(item)
                }
            }

            buckets.append(
                ThermalCategoryBucket(
                    category: category,
                    allSensors: group,
                    primarySensors: primaries.isEmpty ? group : primaries,
                    minCelsius: minTemp,
                    avgCelsius: sumTemp / Double(group.count),
                    peakCelsius: maxTemp
                )
            )
        }

        return (buckets, overallPeak)
    }

    private func thermalDetail(capabilities: HardwareCapabilities) -> some View {
        let snap = appState.thermalSnapshot
        let isConfirmedFanless = (capabilities.fanCount == 0 && snap.fans.isEmpty)
        let (categoryBuckets, overallPeakSensor) = buildThermalBuckets(from: snap.sensors)

        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                pageHeader(
                    title: isConfirmedFanless ? "温控监测" : "温控与风扇",
                    subtitle: "AppleSMC + IOHID 实时监测与 SMAppService 特权 XPC 闭环曲线控速；主进程零 SMC 写入，退出或断连 100% 自动回退原生温控。"
                )
                Spacer()
                Button {
                    appState.refreshThermalSnapshot()
                } label: {
                    Label("立即刷新读数", systemImage: "arrow.clockwise")
                }
                .disabled(!appState.hasThermalController)
            }

            // Card 1: Thermal Pressure & Mode Status
            detailCard(title: "系统热压力与温控状态", symbol: "thermometer.medium") {
                HStack(alignment: .firstTextBaseline) {
                    Text("系统热压力（ProcessInfo）")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(snap.thermalPressure.detailText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    StatusPill(
                        snap.thermalPressure.displayName,
                        tone: snap.thermalPressure.isElevated ? .warning : .positive
                    )
                }

                infoRow(
                    "当前温控模式",
                    snap.mode == .systemAuto
                        ? "\(appState.displayTitle(for: snap.mode))（主进程零 SMC 写入）"
                        : "\(appState.displayTitle(for: snap.mode))（SMAppService 特权守护进程闭环执行中）"
                )
                infoRow("当前采样策略", "\(appState.samplingMode.displayName)（窗口关闭且处于自动温控时立即恢复 0 轮询）")
                infoRow(
                    "传感器数据通道",
                    "SMC \(snap.smcConnected ? "在线" : "受限降级") · IOHID 探头 \(snap.iohidSensorCount) 路 · 有效汇总 \(snap.sensors.count) 路"
                )
                if let cpuAvg = snap.coreAverageCelsius(in: .cpu) {
                    let smoothedPart = snap.smoothedDrivingCelsius.map { String(format: " · 平滑驱动 %.1f°C", $0) } ?? ""
                    infoRow(
                        "CPU 核心平均温度（控速基准）",
                        String(format: "%.1f°C%@（%@ / %@）", cpuAvg, smoothedPart, appState.thermalTemperatureAggregation.shortLabel, appState.thermalSmoothingProfile.displayName)
                    )
                }
                if let peak = overallPeakSensor {
                    infoRow(
                        "当前全机瞬时最高热点（安全红线监测）",
                        String(format: "%@ · %.1f°C", peak.label, peak.celsius)
                    )
                }
            }

            // Card 2: Real Hardware Fan Telemetry & Safe Bounds Gauge
            detailCard(title: "主动散热风扇仪表与安全极值", symbol: "fan.fill") {
                if isConfirmedFanless {
                    HStack(spacing: 8) {
                        StatusPill("无风扇架构", tone: .neutral)
                        Text("当前机型经硬件实测为无主动风扇被动散热设计（FNum = 0），风扇转速仪表已自动隐藏。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else if snap.fans.isEmpty {
                    let hasKnownActiveFanCount = (capabilities.fanCount ?? 0) > 0
                    HStack(spacing: 8) {
                        StatusPill(
                            snap.smcConnected ? (hasKnownActiveFanCount ? "极值缺失" : "待采样") : "SMC 受限",
                            tone: snap.smcConnected && !hasKnownActiveFanCount ? .neutral : .warning
                        )
                        Text(
                            snap.smcConnected
                                ? (hasKnownActiveFanCount
                                    ? "硬件报告存在主动风扇，但未能读取完整有效安全极值（F0Ac / F0Mn / F0Mx），已按真实原则跳过展示，绝不硬编码模拟极值。"
                                    : "正在读取风扇硬件极值与实时转速…")
                                : "当前运行环境无法打开 AppleSMC 读取风扇计数与转速（仅启用 IOHID 降级温度只读，请通过正式 FORMA.app 运行）。"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                } else {
                    ForEach(snap.fans) { fan in
                        let ratioPct = Int((fan.utilizationRatio * 100).rounded())
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(snap.fans.count == 1 ? "主散热风扇 (Fan #0)" : "散热风扇 #\(fan.index + 1) (Fan #\(fan.index))")
                                    .font(.subheadline.weight(.semibold))
                                StatusPill(appState.displayTitle(for: snap.mode), tone: .positive)
                                if let target = fan.targetRPM {
                                    Text("目标 \(target) RPM")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("\(fan.currentRPM) RPM")
                                    .font(.title3.weight(.semibold).monospacedDigit())
                                Text("(\(ratioPct)%)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }

                            ProgressView(value: fan.utilizationRatio)

                            HStack {
                                Text("硬件最低安全死线 F\(fan.index)Mn：\(fan.minimumSafeRPM) RPM（严禁低于此值或停转）")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("硬件最高转速 F\(fan.index)Mx：\(fan.maximumSafeRPM) RPM")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(12)
                        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            }

            // Card 2B: Privileged Helper Registration + Multi-Point Visual Curve Editor (THRM-005C)
            ThermalControlAndCurveSectionView(
                appState: appState,
                isConfirmedFanless: isConfirmedFanless
            )

            // Card 3: Grouped Real Temperature Sensors (Single-Pass All 5 Categories)
            detailCard(title: "实测有效温度传感器分组明细（过滤 <= 5°C / >= 125°C 与静态校准项）", symbol: "sensor.tag.radiowaves.forward") {
                if categoryBuckets.isEmpty {
                    Text("暂未采集到有效温度传感器读数。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(categoryBuckets, id: \.category) { bucket in
                            thermalCategorySection(bucket: bucket)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func thermalCategorySection(bucket: ThermalCategoryBucket) -> some View {
        let category = bucket.category
        let allSensors = bucket.allSensors
        let isExpanded = appState.expandedThermalCategories.contains(category)
        let collapsedList = Array(bucket.primarySensors.prefix(10))
        let hasHiddenSubProbes = allSensors.count > collapsedList.count
        let displayedSensors = (isExpanded || !hasHiddenSubProbes) ? allSensors : collapsedList

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label("\(category.displayName)（\(allSensors.count) 路）", systemImage: category.symbolName)
                    .font(.subheadline.weight(.semibold))

                Spacer()

                Text(String(format: "最低 %.1f°C · 平均 %.1f°C", bucket.minCelsius, bucket.avgCelsius))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                StatusPill(
                    String(format: "峰值 %.1f°C", bucket.peakCelsius),
                    tone: bucket.peakCelsius >= 75.0 ? .warning : .positive
                )

                if hasHiddenSubProbes {
                    Button(isExpanded ? "收起子探头" : "展开全部 \(allSensors.count) 路") {
                        appState.toggleThermalCategoryExpanded(category)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }

            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                spacing: 6
            ) {
                ForEach(displayedSensors) { sensor in
                    HStack(spacing: 6) {
                        Text(sensor.label)
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        Spacer(minLength: 4)

                        Text(sensor.source.badgeText)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.tertiary)

                        Text(String(format: "%.1f°C", sensor.celsius))
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(
                                sensor.celsius >= 85.0
                                    ? Color.red
                                    : (sensor.celsius >= 70.0 ? Color.orange : Color.primary)
                            )
                            .frame(width: 50, alignment: .trailing)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
            }
        }
        .padding(11)
        .background(Color.primary.opacity(0.02), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func audioDetail(capabilities: HardwareCapabilities) -> some View {
        let audioSnap = appState.audioSnapshot
        let rememberedEntries = audioSnap.rememberedVolumesByUID.sorted { $0.key < $1.key }

        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                pageHeader(
                    title: "音频设备、HDMI 硬件联动与单应用混音",
                    subtitle: "全程 CoreAudio 事件驱动零轮询；HDMI 外接屏优先联动 DDC 0x62/0x8D，单应用保持 100% 时零挂载零损耗。"
                )
                Spacer()
                Button {
                    appState.refreshCapabilities()
                } label: {
                    Label("刷新音频拓扑", systemImage: "arrow.clockwise")
                }
                .disabled(appState.isProbing)
            }

            // General Audio Operation Error Banner (separate from CATap signal/permission banner)
            if let errorMsg = appState.audioErrorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.orange)
                    Text(errorMsg)
                        .font(.caption)
                    Spacer()
                    Button("关闭") {
                        appState.dismissAudioError()
                    }
                    .controlSize(.mini)
                }
                .padding(10)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            // Safeguard #1: Non-alarmist Signal / Permission Hint Banner with Dismiss + 1-click Unmount
            if let warningReason = audioSnap.capturePermissionState.warningReason {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "waveform.badge.exclamationmark")
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("单应用分流信号 / 权限提示")
                                .font(.subheadline.weight(.semibold))
                            Text(warningReason)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("忽略") {
                            appState.dismissCaptureWarningBanner()
                        }
                        .controlSize(.mini)
                    }

                    HStack(spacing: 10) {
                        Button("卸载分流恢复原声") {
                            appState.resetAllAppChannels()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .controlSize(.small)

                        Button("打开「录屏与系统录音」设置") {
                            appState.openSystemAudioCaptureSettings()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(12)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            // Card 1: Output Devices & Seamless HDMI DDC Unification
            detailCard(title: "输出设备与快速切换（\(audioSnap.outputDevices.count)）", symbol: "speaker.wave.2.fill") {
                if audioSnap.outputDevices.isEmpty {
                    Text("当前未探测到可用音频输出设备。")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(audioSnap.outputDevices) { device in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Image(systemName: device.transport.symbolName)
                                    .foregroundStyle(device.isDefault ? Color.accentColor : Color.secondary)
                                    .frame(width: 18)

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(device.name)
                                            .font(.subheadline.weight(.semibold))
                                        if device.isDefault {
                                            StatusPill("当前默认输出", tone: .positive)
                                        }
                                        StatusPill(
                                            device.volumeControl.badgeText,
                                            tone: device.volumeControl.isControllable ? .positive : .warning
                                        )
                                    }
                                    Text(
                                        "\(device.transport.displayName)"
                                        + (device.formattedSampleRate.map { " · \($0)" } ?? "")
                                        + " · UID: \(device.uid)"
                                    )
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                }

                                Spacer()

                                if !device.isDefault {
                                    Button("设为默认输出") {
                                        appState.selectDefaultOutputDevice(uid: device.uid)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .disabled(!appState.hasAudioController)
                                }
                            }

                            if device.volumeControl.isControllable {
                                let vol = device.volume ?? 0.5
                                HStack(spacing: 10) {
                                    Button(device.isMuted ? "取消静音" : "静音") {
                                        appState.toggleAudioDeviceMute(deviceUID: device.uid, direction: .output)
                                    }
                                    .controlSize(.small)
                                    .disabled(!device.canMute || !appState.hasAudioController)

                                    FormaLiquidSlider(
                                        id: "console-audio-out-\(device.uid)",
                                        value: Binding(
                                            get: {
                                                appState.audioSnapshot.outputDevices
                                                    .first(where: { $0.uid == device.uid })?.volume ?? vol
                                            },
                                            set: {
                                                appState.setAudioDeviceVolume($0, deviceUID: device.uid, direction: .output)
                                            }
                                        ),
                                        in: 0.0...1.0,
                                        style: appState.sliderStyle,
                                        size: .regular,
                                        leadingSymbol: device.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                                        trailingSymbol: "speaker.wave.3.fill",
                                        isMuted: device.isMuted,
                                        tracker: appState.sliderInteraction,
                                        onEditingChanged: { editing in
                                            appState.setAudioDeviceSliderEditing(
                                                editing,
                                                deviceUID: device.uid,
                                                direction: .output
                                            )
                                        }
                                    )
                                    .disabled(!appState.hasAudioController)

                                    Text(device.isMuted ? "已静音" : "\(Int((vol * 100).rounded()))%")
                                        .font(.subheadline.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(device.isMuted ? .orange : .primary)
                                        .frame(width: 52, alignment: .trailing)
                                }
                            } else if case let .unsupportedFixedLevel(reason) = device.volumeControl {
                                Text(reason)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(10)
                        .background(
                            device.isDefault ? Color.accentColor.opacity(0.06) : Color.primary.opacity(0.03),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                    }

                    Text("切端纪律：仅切换默认输出端，绝不扰动输入设备或强改硬件采样率；切入未存记忆值的 HDMI 显示器时严格只读同步。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            // Card 2: Native CATapDescription Per-App Mixer
            detailCard(title: "正在发声的应用 · 单应用独立混音台（CATapDescription）", symbol: "slider.vertical.3") {
                HStack {
                    Text("保持 100% 且未静音时零挂载（0 额外 CPU 与延迟）；拉低音量或点击静音时按需挂载私有聚合分流。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if audioSnap.activeTapCount > 0 {
                        Button("全部恢复 100%（卸载 \(audioSnap.activeTapCount) 路分流）") {
                            appState.resetAllAppChannels()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                if audioSnap.appChannels.isEmpty {
                    Text("当前没有正在输出音频的应用。播放音乐或网页视频后将在此实时显现。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 6)
                } else {
                    ForEach(audioSnap.appChannels) { channel in
                        let pct = Int((channel.gain * 100).rounded())
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                if let icon = appState.appIcon(for: channel) {
                                    Image(nsImage: icon)
                                        .resizable()
                                        .interpolation(.high)
                                        .frame(width: 22, height: 22)
                                } else {
                                    Image(systemName: "waveform.circle.fill")
                                        .font(.title3)
                                        .foregroundStyle(.secondary)
                                        .frame(width: 22, height: 22)
                                }

                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(spacing: 6) {
                                        Text(channel.name)
                                            .font(.subheadline.weight(.semibold))
                                        StatusPill(
                                            channel.isTapMounted ? "CATap 分流中" : "原生直通 · 0 开销",
                                            tone: channel.isTapMounted ? .positive : .neutral
                                        )
                                    }
                                    Text("PID \(channel.pid)" + (channel.bundleID.map { " · \($0)" } ?? ""))
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                if channel.isTapMounted {
                                    Button("恢复 100%") {
                                        appState.resetSingleAppChannel(pid: channel.pid)
                                    }
                                    .controlSize(.small)
                                }
                            }

                            HStack(spacing: 10) {
                                Button(channel.isMuted ? "取消静音" : "静音") {
                                    appState.toggleAppChannelMute(pid: channel.pid)
                                }
                                .controlSize(.small)

                                FormaLiquidSlider(
                                    id: "console-audio-app-\(channel.pid)",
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
                                    leadingSymbol: channel.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                                    isMuted: channel.isMuted,
                                    tracker: appState.sliderInteraction,
                                    onEditingChanged: { editing in
                                        appState.setAppChannelSliderEditing(editing, pid: channel.pid)
                                    }
                                )

                                Text(channel.isMuted ? "已静音" : "\(pct)%")
                                    .font(.subheadline.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(channel.isMuted ? .orange : .primary)
                                    .frame(width: 52, alignment: .trailing)
                            }
                        }
                        .padding(10)
                        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            }

            // Card 3: Input Devices (Dynamic 0-Input Adaptation)
            detailCard(title: "音频输入设备", symbol: audioSnap.inputDevices.isEmpty ? "mic.slash" : "mic.fill") {
                if audioSnap.inputDevices.isEmpty {
                    HStack(spacing: 8) {
                        StatusPill("0 路输入", tone: .neutral)
                        Text("当前未检测到麦克风或音频输入设备，输入增益与静音滑块已自动隐藏；接入 USB 麦克风或耳麦后将自动显现。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ForEach(audioSnap.inputDevices) { inputDev in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(inputDev.name)
                                    .font(.subheadline.weight(.semibold))
                                if inputDev.isDefault {
                                    StatusPill("默认输入", tone: .positive)
                                }
                                Spacer()
                                if !inputDev.isDefault {
                                    Button("设为默认输入") {
                                        appState.selectDefaultInputDevice(uid: inputDev.uid)
                                    }
                                    .controlSize(.small)
                                }
                            }

                            if inputDev.volumeControl.isControllable {
                                let inVol = inputDev.volume ?? 0.8
                                HStack(spacing: 10) {
                                    Button(inputDev.isMuted ? "取消静音" : "静音") {
                                        appState.toggleAudioDeviceMute(deviceUID: inputDev.uid, direction: .input)
                                    }
                                    .controlSize(.small)
                                    .disabled(!inputDev.canMute || !appState.hasAudioController)

                                    FormaLiquidSlider(
                                        id: "console-audio-in-\(inputDev.uid)",
                                        value: Binding(
                                            get: {
                                                appState.audioSnapshot.inputDevices
                                                    .first(where: { $0.uid == inputDev.uid })?.volume ?? inVol
                                            },
                                            set: {
                                                appState.setAudioDeviceVolume($0, deviceUID: inputDev.uid, direction: .input)
                                            }
                                        ),
                                        in: 0.0...1.0,
                                        style: appState.sliderStyle,
                                        size: .compact,
                                        leadingSymbol: inputDev.isMuted ? "mic.slash.fill" : "mic.fill",
                                        isMuted: inputDev.isMuted,
                                        tracker: appState.sliderInteraction,
                                        onEditingChanged: { editing in
                                            appState.setAudioDeviceSliderEditing(
                                                editing,
                                                deviceUID: inputDev.uid,
                                                direction: .input
                                            )
                                        }
                                    )
                                    .disabled(!appState.hasAudioController)

                                    Text(inputDev.isMuted ? "已静音" : "\(Int((inVol * 100).rounded()))%")
                                        .font(.subheadline.monospacedDigit())
                                        .frame(width: 52, alignment: .trailing)
                                }
                            }
                        }
                    }
                }
            }

            // Card 4: Per-Device Volume Memory Management
            detailCard(title: "每设备专属音量记忆", symbol: "externaldrive.badge.checkmark") {
                Toggle(
                    isOn: Binding(
                        get: { audioSnap.isVolumeMemoryEnabled },
                        set: { appState.setAudioVolumeMemoryEnabled($0) }
                    )
                ) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("切换或重连输出设备时自动恢复该设备上次记忆音量")
                            .font(.subheadline.weight(.medium))
                        Text("按设备唯一 UID 隔离存储；切入未存过记忆值的 HDMI 外接屏时仅做只读同步，零多余 DDC 写入。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if rememberedEntries.isEmpty {
                    Text("暂未记录设备专属音量（调节任一输出设备音量后将自动按 UID 记忆）。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                } else {
                    Divider()
                    ForEach(rememberedEntries, id: \.key) { uid, savedVol in
                        let matchedName = audioSnap.outputDevices.first(where: { $0.uid == uid })?.name ?? uid
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(matchedName)
                                    .font(.caption.weight(.semibold))
                                if matchedName != uid {
                                    Text(uid)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            Spacer()
                            Text("\(Int((savedVol * 100).rounded()))%")
                                .font(.caption.weight(.semibold).monospacedDigit())
                            Button("清除") {
                                appState.removeRememberedAudioVolume(for: uid)
                            }
                            .controlSize(.mini)
                        }
                    }

                    HStack {
                        Spacer()
                        Button("清空全部音量记忆") {
                            appState.clearAllRememberedAudioVolumes()
                        }
                        .controlSize(.small)
                    }
                }
            }

            // Card 5: System Audio Capture Permission Diagnostics
            detailCard(title: "系统音频捕获权限体检（NSAudioCaptureUsageDescription）", symbol: "waveform.badge.magnifyingglass") {
                HStack(alignment: .firstTextBaseline) {
                    Text("单应用混音授权状态")
                        .foregroundStyle(.secondary)
                    Spacer()
                    StatusPill(
                        audioSnap.capturePermissionState.badgeText,
                        tone: audioSnap.capturePermissionState.isWarning
                            ? .warning
                            : (audioSnap.capturePermissionState == .activeConfirmed ? .positive : .neutral)
                    )
                }

                if case .probeTriggeredAwaitingPlayback = audioSnap.capturePermissionState {
                    Text("已触发系统权限检查（非静音短探针），当前无活跃非零音频流；请在播放音频后拉低单个应用音量确认生效。")
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                }

                Text("说明：启动与枚举发声应用绝不弹窗；仅首次拉低单应用音量、静音或点击下方测试按钮时触发系统授权（位于「隐私与安全性 → 录屏与系统录音」底部的「仅系统录音」列表）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    Button(appState.isVerifyingAudioCapture ? "检测中…" : "测试 / 请求音频捕获授权（不静音探针）") {
                        appState.verifyAudioCapturePermission()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(!appState.hasAudioController || appState.isVerifyingAudioCapture)

                    Button("打开「录屏与系统录音」设置") {
                        appState.openSystemAudioCaptureSettings()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
    }

    // MARK: - System, Power, Peripherals & Local Ports Page (EXT-006)

    private func systemAndPowerDetail(capabilities: HardwareCapabilities) -> some View {
        let sysSnap = appState.systemSnapshot
        let sleepState = sysSnap.sleepAssertion
        let metrics = sysSnap.metrics
        let runningRuleCandidates = appState.candidateRunningAppsForSleepRule()

        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                pageHeader(
                    title: "系统与电源",
                    subtitle: "IOPMAssertion 防休眠断言、区分 P/E 核的增量性能看板、蓝牙电量与外接盘推出；关闭弹窗与本窗口立即恢复 0 后台轮询。"
                )
                Spacer()
                Button {
                    appState.refreshSystemSnapshot()
                } label: {
                    Label("立即刷新读数", systemImage: "arrow.clockwise")
                }
                .disabled(!appState.hasSystemController)
            }

            if let errorMsg = appState.systemErrorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(errorMsg)
                        .font(.caption)
                    Spacer()
                    Button("关闭") {
                        appState.dismissSystemMessages()
                    }
                    .controlSize(.mini)
                }
                .padding(10)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            if let notice = appState.systemStatusNotice {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(notice)
                        .font(.caption)
                    Spacer()
                    Button("知道了") {
                        appState.dismissSystemMessages()
                    }
                    .controlSize(.mini)
                }
                .padding(10)
                .background(Color.green.opacity(0.11), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            // Card 1: IOPMAssertion Sleep Guard, Countdown & Event-Driven App Rules
            detailCard(title: "电源防休眠断言（IOPMAssertion）", symbol: "bolt.shield.fill") {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("当前生效策略")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(sleepState.effectiveMode.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                    if sleepState.manualMode.isPreventingSleep, sleepState.expiresAt != nil {
                        TimelineView(.periodic(from: .now, by: 1.0)) { context in
                            let remaining = sleepState.formattedCountdown(from: context.date) ?? "00:00"
                            StatusPill("\(sleepState.effectiveMode.shortLabel) · 剩余 \(remaining)", tone: .positive)
                        }
                    } else {
                        StatusPill(
                            sleepState.effectiveMode.isPreventingSleep
                                ? "\(sleepState.effectiveMode.shortLabel)（IOPM 已持有）"
                                : "未启用断言（原生休眠）",
                            tone: sleepState.effectiveMode.isPreventingSleep ? .positive : .neutral
                        )
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("手动防休眠模式")
                        .font(.subheadline.weight(.medium))

                    Picker(
                        "防休眠模式",
                        selection: Binding(
                            get: { sleepState.manualMode },
                            set: { appState.setSleepAssertion(mode: $0) }
                        )
                    ) {
                        ForEach(SleepAssertionMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .disabled(!appState.hasSystemController)

                    HStack(spacing: 10) {
                        Text("自动释放定时")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)

                        Picker(
                            "持续时长",
                            selection: Binding(
                                get: { appState.selectedSleepDurationPreset },
                                set: { appState.updateSleepDurationPreset($0) }
                            )
                        ) {
                            ForEach(SleepAssertionDurationPreset.allCases) { preset in
                                Text(preset.displayName).tag(preset)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .disabled(!appState.hasSystemController)
                    }

                    Text("安全保证：应用退出、模块停止或定时到期时 100% 自动调用 IOPMAssertionRelease，绝不残留孤儿防休眠句柄。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 2)

                Divider()

                // Event-driven per-app automatic anti-sleep rules
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("指定应用运行期间自动防休眠（纯事件驱动 · 0 轮询）")
                                .font(.subheadline.weight(.medium))
                            Text("监听 NSWorkspace 进程启动/退出通知实时切换断言；目标应用退出后自动恢复系统休眠。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Picker(
                            "新规则模式",
                            selection: $appState.selectedAppRuleModeDraft
                        ) {
                            Text("保后台不休眠").tag(SleepAssertionMode.preventIdleSleep)
                            Text("常亮不息屏").tag(SleepAssertionMode.preventDisplaySleep)
                        }
                        .labelsHidden()
                        .frame(width: 128)

                        Menu("添加运行中应用") {
                            if runningRuleCandidates.isEmpty {
                                Text("当前无未添加的前台应用")
                            } else {
                                ForEach(runningRuleCandidates, id: \.bundleID) { item in
                                    Button("\(item.name) (\(item.bundleID))") {
                                        appState.addAppSleepRule(bundleID: item.bundleID, appName: item.name)
                                    }
                                }
                            }
                        }
                        .controlSize(.small)
                        .disabled(!appState.hasSystemController)

                        Button("选择应用 (.app)…") {
                            appState.pickApplicationForSleepRule()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(!appState.hasSystemController)
                    }

                    if sleepState.appRules.isEmpty {
                        Text("暂未配置指定应用规则（默认不预置任何模拟规则）。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 2)
                    } else {
                        ForEach(sleepState.appRules) { rule in
                            let isMatchedRunning = sleepState.activeRuleMatchedBundleIDs.contains(rule.bundleID)
                            HStack(spacing: 10) {
                                Toggle(
                                    "",
                                    isOn: Binding(
                                        get: { rule.isEnabled },
                                        set: { appState.setAppSleepRuleEnabled($0, bundleID: rule.bundleID) }
                                    )
                                )
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.mini)

                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(spacing: 6) {
                                        Text(rule.appName)
                                            .font(.subheadline.weight(.semibold))
                                        if isMatchedRunning && rule.isEnabled {
                                            StatusPill("运行中 · 生效", tone: .positive)
                                        }
                                    }
                                    Text(rule.bundleID)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                Picker(
                                    "规则模式",
                                    selection: Binding(
                                        get: { rule.assertionMode },
                                        set: { appState.updateAppSleepRuleMode(bundleID: rule.bundleID, mode: $0) }
                                    )
                                ) {
                                    Text("保后台不休眠").tag(SleepAssertionMode.preventIdleSleep)
                                    Text("常亮不息屏").tag(SleepAssertionMode.preventDisplaySleep)
                                }
                                .labelsHidden()
                                .frame(width: 132)
                                .controlSize(.small)

                                Button("移除") {
                                    appState.removeAppSleepRule(bundleID: rule.bundleID)
                                }
                                .controlSize(.mini)
                            }
                            .padding(8)
                            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                }
            }

            // Card 2: Lightweight Real Hardware Performance Dashboard
            detailCard(title: "轻量真实硬件性能看板（增量采样 · 无伪科学内存清理）", symbol: "cpu") {
                infoRow("计算拓扑", "\(capabilities.machineModel) · \(capabilities.chipName) · \(capabilities.coreSummaryText)")
                infoRow("当前采样状态", "\(appState.samplingMode.displayName)（主控制台 1.5s / 菜单栏弹窗 2.0s / 关闭后 0 轮询）")

                Divider()

                // CPU P/E Core Breakdown
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("CPU 瞬时增量占用（host_processor_info 双采样差分）", systemImage: "cpu.fill")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Text("总占用 \(SystemDataFormatter.formatPercentage(metrics.totalCPUUsage))")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                    }

                    metricProgressBarRow(
                        label: "P 核（性能核 · \(capabilities.performanceCoreCount) 核）",
                        ratio: metrics.performanceCoreUsage,
                        valueText: SystemDataFormatter.formatPercentage(metrics.performanceCoreUsage)
                    )

                    if capabilities.efficiencyCoreCount > 0 {
                        metricProgressBarRow(
                            label: "E 核（能效核 · \(capabilities.efficiencyCoreCount) 核）",
                            ratio: metrics.efficiencyCoreUsage,
                            valueText: SystemDataFormatter.formatPercentage(metrics.efficiencyCoreUsage)
                        )
                    }
                }

                Divider()

                // GPU Utilization
                VStack(alignment: .leading, spacing: 6) {
                    if let gpu = metrics.gpuUsage {
                        metricProgressBarRow(
                            label: "GPU 图形核心（IOAccelerator PerformanceStatistics）",
                            ratio: gpu,
                            valueText: SystemDataFormatter.formatPercentage(gpu)
                        )
                    } else {
                        HStack {
                            Label("GPU 图形核心（IOAccelerator）", systemImage: "sparkles.tv")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            StatusPill("当前环境未返回利用率", tone: .neutral)
                        }
                    }
                }

                Divider()

                // Memory, Compressor & Swap (Strictly NO fake "Clean RAM" button)
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("统一内存与交换区（对齐活动监视器算法）", systemImage: "memorychip")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        StatusPill(
                            "内存压力：\(metrics.memoryPressure.displayName)",
                            tone: metrics.memoryPressure.isElevated ? .warning : .positive
                        )
                    }

                    if metrics.memoryTotalBytes > 0 {
                        metricProgressBarRow(
                            label: "已用内存 / 物理总量",
                            ratio: metrics.memoryUsageRatio,
                            valueText: "\(SystemDataFormatter.formatBytes(metrics.memoryUsedBytes)) / \(SystemDataFormatter.formatBytes(metrics.memoryTotalBytes))"
                        )
                    }

                    HStack(spacing: 16) {
                        infoPillStat(
                            title: "压缩内存 (Compressor)",
                            value: SystemDataFormatter.formatBytes(metrics.memoryCompressedBytes)
                        )
                        infoPillStat(
                            title: "Swap 已用 / 总分配",
                            value: "\(SystemDataFormatter.formatBytes(metrics.swapUsedBytes)) / \(SystemDataFormatter.formatBytes(metrics.swapTotalBytes))"
                        )
                    }
                }

                Divider()

                // Real-Time Network & Disk I/O + Root Volume Space
                VStack(alignment: .leading, spacing: 8) {
                    Label("实时物理网络吞吐与磁盘读写（已过滤 lo0 回环与 utun 隧道双计）", systemImage: "network")
                        .font(.subheadline.weight(.semibold))

                    HStack(spacing: 12) {
                        infoPillStat(
                            title: "实时下行网速 ↓",
                            value: SystemDataFormatter.formatTransferRate(metrics.networkDownloadBytesPerSec)
                        )
                        infoPillStat(
                            title: "实时上行网速 ↑",
                            value: SystemDataFormatter.formatTransferRate(metrics.networkUploadBytesPerSec)
                        )
                        infoPillStat(
                            title: "磁盘读取速率",
                            value: SystemDataFormatter.formatTransferRate(metrics.diskReadBytesPerSec)
                        )
                        infoPillStat(
                            title: "磁盘写入速率",
                            value: SystemDataFormatter.formatTransferRate(metrics.diskWriteBytesPerSec)
                        )
                    }

                    if let rootAvail = metrics.rootVolumeAvailableBytes,
                       let rootTotal = metrics.rootVolumeTotalBytes,
                       let rootRatio = metrics.rootVolumeUsedRatio {
                        metricProgressBarRow(
                            label: "系统主卷 (/) 存储空间",
                            ratio: rootRatio,
                            valueText: "可用 \(SystemDataFormatter.formatBytes(rootAvail)) / 共 \(SystemDataFormatter.formatBytes(rootTotal))"
                        )
                    }
                }
            }

            // Card 3: Bluetooth Peripheral Battery & Safe External Volume Eject
            detailCard(title: "蓝牙外设电量与外接存储管理", symbol: "externaldrive.connected.to.line.below") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("已连接蓝牙外设电量（零权限只读 IORegistry / IOPS）")
                        .font(.subheadline.weight(.semibold))

                    if sysSnap.bluetoothPeripherals.isEmpty {
                        Text("当前未探测到已连接的蓝牙 HID 或音频外设。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(sysSnap.bluetoothPeripherals) { peripheral in
                            HStack(spacing: 10) {
                                Image(systemName: peripheral.symbolName)
                                    .foregroundStyle(Color.accentColor)
                                    .frame(width: 20)

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(peripheral.name)
                                        .font(.subheadline.weight(.semibold))
                                    Text(peripheral.statusNote)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                if let pct = peripheral.batteryPercent {
                                    ProgressView(value: Double(pct) / 100.0)
                                        .frame(width: 90)
                                        .controlSize(.small)
                                    StatusPill(
                                        "\(pct)%",
                                        tone: pct <= 20 ? .warning : .positive
                                    )
                                } else {
                                    StatusPill("未上报电量", tone: .neutral)
                                }
                            }
                            .padding(9)
                            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    Text("可推出外接存储卷（排除内部系统卷 · 实时监听插拔）")
                        .font(.subheadline.weight(.semibold))

                    if sysSnap.externalVolumes.isEmpty {
                        Text("当前未挂载可推出的外接移动硬盘、U 盘或存储卡。插入外接盘后将自动在此与菜单栏浮现。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(sysSnap.externalVolumes) { volume in
                            let isEjecting = appState.ejectingVolumePaths.contains(volume.mountPath)
                            HStack(spacing: 10) {
                                Image(systemName: "externaldrive.fill")
                                    .foregroundStyle(Color.accentColor)
                                    .frame(width: 20)

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(volume.name)
                                            .font(.subheadline.weight(.semibold))
                                        if let fs = volume.fileSystemName {
                                            StatusPill(fs, tone: .neutral)
                                        }
                                    }
                                    Text(
                                        volume.mountPath
                                        + (volume.capacitySummaryText.map { " · \($0)" } ?? "")
                                    )
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                }

                                Spacer()

                                Button {
                                    appState.ejectExternalVolume(volume)
                                } label: {
                                    Label(isEjecting ? "正在推出…" : "安全推出", systemImage: "eject.fill")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(isEjecting || !appState.hasSystemController)
                            }
                            .padding(9)
                            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                }
            }

            // Card 4: On-Demand Local Developer Listening TCP Ports Inspector (Strictly Manual, 0 Polling)
            detailCard(title: "开发者辅助 · 本地监听 TCP 端口速查（按需手动刷新）", symbol: "terminal") {
                HStack(spacing: 10) {
                    Button {
                        appState.toggleDeveloperPortsExpanded()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: appState.isDeveloperPortsExpanded ? "chevron.down" : "chevron.right")
                                .font(.caption.weight(.semibold))
                            Text(appState.isDeveloperPortsExpanded ? "收起端口列表" : "展开查看本机监听中的 TCP 端口")
                                .font(.subheadline.weight(.medium))
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    if appState.isDeveloperPortsExpanded {
                        Button {
                            appState.scanDeveloperPorts()
                        } label: {
                            Label(appState.isScanningPorts ? "扫描中…" : "手动刷新端口", systemImage: "arrow.clockwise")
                        }
                        .controlSize(.small)
                        .disabled(appState.isScanningPorts || !appState.hasSystemController)
                    }

                    Spacer()

                    if !appState.listeningPorts.isEmpty {
                        StatusPill("\(appState.listeningPorts.count) 个监听项", tone: .neutral)
                    }
                }

                Text("基于 Darwin 原生 libproc 按需只读扫描，绝不后台轮询；自动保护 PID <= 100、Root 与其他系统账户进程。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if appState.isDeveloperPortsExpanded {
                    Divider()

                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField("按端口号（如 3000 / 8080）、进程名或 PID 筛选…", text: $appState.portSearchQuery)
                            .textFieldStyle(.roundedBorder)
                        if !appState.portSearchQuery.isEmpty {
                            Button("清空") {
                                appState.portSearchQuery = ""
                            }
                            .controlSize(.small)
                        }
                    }

                    let filtered = appState.filteredListeningPorts
                    if filtered.isEmpty {
                        Text(appState.isScanningPorts ? "正在读取本机 TCP LISTEN 套接字…" : "未找到匹配的本地监听 TCP 端口。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 6)
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(filtered) { entry in
                                developerPortRow(entry: entry)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func developerPortRow(entry: ListeningPortEntry) -> some View {
        let isConfirming = (appState.pendingTerminatePortEntry?.id == entry.id)

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text(":\(String(entry.port))")
                    .font(.subheadline.weight(.bold).monospaced())
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 68, alignment: .leading)

                StatusPill("\(entry.protocolName) · \(entry.bindAddress)", tone: .neutral)

                Text(entry.processName)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)

                Text("PID \(entry.pid)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)

                Spacer()

                if entry.isProtectedSystemProcess {
                    StatusPill(entry.protectionReason ?? "系统保护", tone: .neutral)
                } else if !isConfirming {
                    Button("释放 (SIGTERM)") {
                        appState.requestTerminatePort(entry)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            if isConfirming {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.shield.fill")
                        .foregroundStyle(.orange)
                    Text("确认向「\(entry.processName)」(PID \(entry.pid)) 发送温和退出信号 SIGTERM？")
                        .font(.caption.weight(.medium))
                    Spacer()
                    Button("确认发送 SIGTERM") {
                        appState.confirmTerminatePort(entry)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)

                    Button("取消") {
                        appState.cancelTerminatePort()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(8)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func metricProgressBarRow(label: String, ratio: Double?, valueText: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(valueText)
                    .font(.caption.weight(.semibold).monospacedDigit())
            }
            ProgressView(value: min(max(ratio ?? 0.0, 0.0), 1.0))
                .controlSize(.small)
        }
    }

    private func infoPillStat(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(9)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func batteryDetail(capabilities: HardwareCapabilities) -> some View {
        let battery = appState.systemSnapshot.metrics.battery

        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                pageHeader(
                    title: "电池健康",
                    subtitle: "仅在探测到内置电池的 MacBook 机型上自动显示（无电池桌面机完全隐藏）。"
                )
                Spacer()
                Button {
                    appState.refreshSystemSnapshot()
                } label: {
                    Label("刷新电池读数", systemImage: "arrow.clockwise")
                }
                .disabled(!appState.hasSystemController)
            }

            detailCard(title: "内置电池实时状态与健康度", symbol: "battery.100percent") {
                if let battery {
                    infoRow("当前电量", "\(Int(battery.chargePercent.rounded()))%")
                    infoRow("供电状态", battery.powerSourceText ?? (battery.isCharging ? "充电中" : "放电中"))
                    if let health = battery.healthPercent {
                        infoRow("最大容量健康度", String(format: "%.0f%%", health.rounded()))
                    }
                    if let cycles = battery.cycleCount {
                        infoRow("充放电循环次数", "\(cycles) 次")
                    }
                    if let remaining = battery.timeRemainingMinutes {
                        infoRow(battery.isCharging ? "预计充满剩余" : "预计续航剩余", "\(remaining) 分钟")
                    }
                } else {
                    infoRow("内置电池读数", "正在读取 AppleSmartBattery 与 IOPS 电源状态…")
                }
            }
        }
    }

    private func permissionsAndAppearanceDetail(capabilities: HardwareCapabilities) -> some View {
        let missingCount = appState.missingCorePermissionsCount
        let hasFan = !appState.thermalSnapshot.fans.isEmpty || (capabilities.fanCount ?? 1) > 0

        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                pageHeader(
                    title: "系统权限与安全体检",
                    subtitle: "按项逐一引导授权，每次点击只触发一个系统提示，绝不连环弹窗（不要求关闭 SIP）。"
                )
                Spacer()
                Button {
                    appState.refreshCapabilities()
                    appState.refreshLoginItemStatus()
                } label: {
                    Label("重新检测状态", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
            }

            // Summary Banner Card
            detailCard(title: "权限总览", symbol: "checkmark.shield.fill") {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: missingCount == 0 ? "checkmark.seal.fill" : "exclamationmark.shield.fill")
                        .font(.title2)
                        .foregroundStyle(missingCount == 0 ? Color.green : Color.orange)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(
                            missingCount == 0
                                ? "全部核心系统权限已就绪"
                                : "还有 \(missingCount) 项核心权限待完成（按下方列表逐项点击即可）"
                        )
                        .font(.subheadline.weight(.semibold))
                        Text(
                            missingCount == 0
                                ? "键盘亮度/音量热键、单应用音量混音与特权风扇调速均已打通；后续在 /Applications/FORMA.app 使用同一签名更新时权限会自动保留。"
                                : "已将全软件权限统一收口到本页，请从上到下按需逐项开启；权限变化时会自动检测并安全生效，无需重启。"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }

                    Spacer()
                }

                if let notice = appState.unifiedPermissionNotice {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(Color.accentColor)
                        Text(notice)
                            .font(.caption)
                            .foregroundStyle(.primary)
                        Spacer()
                    }
                    .padding(10)
                    .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
            }

            // Step-by-Step Permission Checklist (3 Real Permissions + Optional Auto-Launch)
            detailCard(title: "逐项权限配置（点一项、开一项，清晰不混乱）", symbol: "list.bullet.clipboard") {
                // Step 1: Accessibility (Single permission needed for keyboard hotkeys)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("1. 辅助功能（键盘亮度与音量热键）")
                                .font(.body.weight(.medium))
                            Text("接管键盘原生亮度/音量键并平滑调节外接显示器所必需（无需额外开启「输入监控」）。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        StatusPill(
                            appState.isAccessibilityPermissionReady ? "已授权" : "未授权",
                            tone: appState.isAccessibilityPermissionReady ? .positive : .warning
                        )
                        if !appState.isAccessibilityPermissionReady {
                            Button("请求授权") {
                                appState.requestAccessibilityPermissionOnly()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(appState.isRequestingUnifiedPermissions)
                        }
                        Button("打开系统设置") {
                            appState.openAccessibilitySettings()
                        }
                        .controlSize(.small)
                        Button("定位 FORMA.app") {
                            appState.revealCurrentAppInFinder()
                        }
                        .controlSize(.small)
                    }

                    if !appState.isAccessibilityPermissionReady {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("如何手动添加到「辅助功能」列表（如果系统设置里看不到 FORMA）：")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text("• 方法 A：点「打开系统设置」→ 点列表左下角「+」→ 左侧选「应用程序」→ 选中 FORMA 点「打开」并开启开关。")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text("• 方法 B：点「定位 FORMA.app」，直接把访达里的 FORMA 图标拖进系统设置的「辅助功能」列表即可。")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text("• 若列表里已有旧 FORMA 且开关亮着但此处仍显示未授权：请先选中它点左下角「-」减号彻底删掉，再用方法 A 重新添加。")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }

                Divider()

                // Step 2: System Audio Capture
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("2. 系统音频捕获（单应用独立调音量）")
                            .font(.body.weight(.medium))
                        Text("仅在调节单个发声应用音量时使用，绝不录制或保存任何音频内容。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    StatusPill(
                        appState.audioSnapshot.capturePermissionState.badgeText,
                        tone: appState.audioSnapshot.capturePermissionState.isWarning
                            ? .warning
                            : (appState.isAudioCapturePermissionReady ? .positive : .neutral)
                    )
                    if !appState.isAudioCapturePermissionReady {
                        Button("授权音频捕获") {
                            appState.requestAudioCapturePermissionOnly()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(appState.isRequestingUnifiedPermissions)
                    }
                    Button("打开系统设置") {
                        appState.openSystemAudioCaptureSettings()
                    }
                    .controlSize(.small)
                }

                if hasFan {
                    Divider()

                    // Step 3: Privileged Thermal Helper
                    HStack(alignment: .center, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("3. 特权温控助手（风扇调速与看门狗保护）")
                                .font(.body.weight(.medium))
                            Text("独立特权进程隔离 SMC 风扇写入；退出、休眠或断连时 100% 自动回退系统温控。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        StatusPill(
                            appState.thermalSnapshot.helperStatus.displayName,
                            tone: appState.isThermalHelperPermissionReady ? .positive : .warning
                        )
                        if !appState.isThermalHelperPermissionReady {
                            Button(
                                appState.thermalSnapshot.helperStatus == .requiresApproval
                                    ? "前往批准"
                                    : "注册助手"
                            ) {
                                appState.requestThermalHelperPermissionOnly()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(appState.isRegisteringThermalHelper)
                        } else {
                            Button("温控设置") {
                                appState.selectedConsoleSection = .thermal
                            }
                            .controlSize(.small)
                        }
                    }
                }

                Divider()

                // Optional: Login Item Auto-Launch
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("开机自动启动（可选 · SMAppService）")
                            .font(.body.weight(.medium))
                        Text(appState.loginItemStatus.detailNote)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    StatusPill(
                        appState.loginItemStatus.badgeText,
                        tone: appState.loginItemStatus == .enabled
                            ? .positive
                            : (appState.loginItemStatus == .requiresApproval ? .warning : .neutral)
                    )
                    Toggle(
                        "",
                        isOn: Binding(
                            get: { appState.isLoginItemEnabled },
                            set: { appState.setLoginItemEnabled($0) }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(appState.loginItemStatus == .unavailable)
                    Button("登录项设置") {
                        appState.openSystemLoginItemsSettings()
                    }
                    .controlSize(.small)
                }

                Divider()

                if !appState.hotkeyStatus.bundlePath.isEmpty {
                    infoRow("当前运行路径", appState.hotkeyStatus.bundlePath)
                }
                if !appState.hotkeyStatus.codeSignatureSummary.isEmpty {
                    infoRow("当前代码签名", appState.hotkeyStatus.codeSignatureSummary)
                }
                infoRow(
                    "后台常驻策略",
                    "当前模式：\(appState.samplingMode.displayName)（关闭顶栏网速与窗口后严格保持 0 后台轮询）"
                )
            }
        }
    }

    // MARK: - Reusable Layout Blocks

    private func pageHeader(title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.title2.weight(.semibold))
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private func detailCard<Content: View>(
        title: String,
        symbol: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Label(title, systemImage: symbol)
                .font(.headline)
            VStack(alignment: .leading, spacing: 7) {
                content()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .formaSurface(.compactCard, cornerRadius: 14)
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer(minLength: 16)
            Text(value)
                .font(.body.monospacedDigit())
                .multilineTextAlignment(.trailing)
        }
    }
}
