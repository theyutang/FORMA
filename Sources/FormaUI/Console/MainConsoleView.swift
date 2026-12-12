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
            ScrollView(.vertical) {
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
                .frame(maxWidth: 760, alignment: .leading)
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .top)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        appState.reprobeDisplays()
                    } label: {
                        Label("刷新硬件状态", systemImage: "arrow.clockwise")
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
                title: "硬件概览",
                subtitle: "查看本机设备配置、系统授权状态与各模块运行概况。"
            )

            detailCard(title: "本机配置", symbol: capabilities.hasBattery ? "laptopcomputer" : "macmini") {
                infoRow("机型", capabilities.machineModel)
                infoRow("芯片", capabilities.chipName)
                infoRow("CPU 核心", capabilities.coreSummaryText)
                infoRow("内存", capabilities.formattedMemory)
                infoRow("系统版本", capabilities.macOSVersion)
                infoRow(
                    "供电方式",
                    capabilities.hasBattery ? "内置电池" : "外接电源（桌面主机）"
                )
            }

            detailCard(title: "硬件通道与权限", symbol: "stethoscope") {
                infoRow(
                    "温度与风扇接口",
                    capabilities.smcEndpointDetected ? "正常可用" : "未检测到"
                )
                infoRow("散热风扇", capabilities.fanStatusText)
                infoRow(
                    "外接屏硬件控制",
                    capabilities.ddcServiceProxyDetected ? "已就绪（外接 \(capabilities.externalDisplays.count) 台）" : "未检测到"
                )
                infoRow(
                    "音频接口",
                    "输出 \(capabilities.audioOutputCount) 个 · 输入 \(capabilities.audioInputCount) 个"
                )
                infoRow("辅助功能权限", capabilities.accessibilityGranted ? "已开启" : "未开启")
                infoRow("后台调速服务", capabilities.helperStatus.displayName)
                infoRow("当前功耗策略", appState.samplingMode.displayName)
            }

            detailCard(title: "功能模块状态", symbol: "shippingbox") {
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
                            tone: module.state == .degraded || module.state == .error ? .warning : .neutral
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
                    title: "显示器与快捷键",
                    subtitle: "直接调节外接显示器硬件亮度、扬声器音量与输入源，硬件不支持的项目会自动隐藏。"
                )
                Spacer()
                Button {
                    appState.reprobeDisplays()
                } label: {
                    Label(
                        appState.isReprobingDisplays ? "检测中…" : "重新检测显示器",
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
            detailCard(title: "外接显示器控制", symbol: "display") {
                if capabilities.externalDisplays.isEmpty {
                    Text("当前未连接外接显示器。")
                        .foregroundStyle(.secondary)
                } else {
                    if capabilities.externalDisplays.count > 1 {
                        Picker(
                            "选择显示器",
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
                                StatusPill("主屏", tone: .neutral)
                            }
                            Spacer()
                            if isSubZero {
                                StatusPill("硬件 0% + 软件超暗", tone: .warning)
                            } else {
                                StatusPill(
                                    mode.displayName,
                                    tone: mode == .softwareGammaOverlay ? .warning : .neutral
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

                        // 1. Brightness (Pure Hardware by default, optional sub-zero software darkening)
                        let brightness = activeSnapshot?.brightness ?? 1.0
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Label(
                                    mode == .hardwareDDC
                                        ? (isSubZero ? "显示器亮度（当前已叠加软件超暗）" : "显示器亮度")
                                        : "软件调暗兜底（显示器不支持硬件亮度）",
                                    systemImage: isSubZero ? "sun.min.fill" : "sun.max.fill"
                                )
                                .font(.subheadline.weight(.medium))
                                Spacer()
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
                                HStack(alignment: .center, spacing: 12) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("允许低于 0% 后的超暗遮罩")
                                            .font(.caption.weight(.medium))
                                        Text("硬件背光降至最低后继续用柔和暗层压暗画面，不影响原生硬件调光（默认关闭）。")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    Spacer(minLength: 8)
                                    Toggle(
                                        "",
                                        isOn: Binding(
                                            get: { appState.hotkeyConfiguration.allowSubZeroSoftwareDimming },
                                            set: { appState.setAllowSubZeroSoftwareDimming($0) }
                                        )
                                    )
                                    .labelsHidden()
                                    .toggleStyle(.switch)
                                    .controlSize(.small)
                                }
                                .padding(.top, 2)

                                if appState.hotkeyConfiguration.allowSubZeroSoftwareDimming {
                                    let minVis = appState.hotkeyConfiguration.subZeroMinimumVisibility
                                    let minVisPercent = Int((minVis * 100).rounded())
                                    let maxDarkenPercent = 100 - minVisPercent

                                    VStack(alignment: .leading, spacing: 5) {
                                        HStack {
                                            Text("超暗最低保留亮度")
                                                .font(.caption.weight(.medium))
                                            Spacer()
                                            Text("保留 \(minVisPercent)%（最多压暗 \(maxDarkenPercent)%）")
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

                                        Text("说明：开启超暗遮罩时鼠标指针会保持正常亮度，方便夜间定位。")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(10)
                                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                }
                            }
                        }

                        Divider()

                        // 2. Hardware Speaker Volume & Mute
                        if activeSnapshot?.supportsHardwareVolume == true {
                            let volume = activeSnapshot?.volume ?? 0.5
                            let isMuted = activeSnapshot?.isMuted ?? false
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Label("显示器扬声器音量", systemImage: "speaker.wave.2.fill")
                                        .font(.subheadline.weight(.medium))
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
                                    Text("拖至 0% 时同步关闭显示器音频输出，调高音量时自动恢复声音。")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        } else {
                            HStack {
                                Label("显示器扬声器音量", systemImage: "speaker.slash")
                                    .foregroundStyle(.secondary)
                                Spacer()
                                StatusPill("由系统管理或硬件不支持", tone: .neutral)
                            }
                        }

                        Divider()

                        // 3. Input Source Switch
                        if activeSnapshot?.supportsInputSourceSwitch == true {
                            let currentInputText = activeSnapshot?.inputSource.map {
                                DisplayInputSourcePreset.label(for: $0)
                            } ?? "未知"

                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Label("视频信号输入源", systemImage: "cable.connector.horizontal")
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

                                    Button("切换输入源") {
                                        appState.confirmSwitchInputSource(for: display.id)
                                    }
                                    .buttonStyle(.bordered)
                                }

                                Text("提示：切往未连接信号线的端口会导致屏幕黑屏无信号，届时需用显示器实体按键切回。")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            HStack {
                                Label("视频信号输入源", systemImage: "cable.connector.horizontal")
                                    .foregroundStyle(.secondary)
                                Spacer()
                                StatusPill("当前显示器不支持软件切换", tone: .neutral)
                            }
                        }
                    }
                }
            }

            // Card 2: Keyboard Media Key Takeover (Clean User Preferences First)
            detailCard(title: "键盘亮度与音量键接管", symbol: "keyboard") {
                if !hkStatus.accessibilityGranted {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.shield.fill")
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("需要「辅助功能」权限以接管键盘按键")
                                .font(.caption.weight(.semibold))
                            Text("授权后即可直接用键盘功能键平滑调节外接屏幕亮度与音量。")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("请求授权") {
                            appState.requestAccessibilityPermissionOnly()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        Button("打开设置") {
                            appState.openAccessibilitySettings()
                        }
                        .controlSize(.small)
                    }
                    .padding(10)
                    .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }

                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("接管键盘亮度调节键")
                            .font(.subheadline.weight(.medium))
                        Text("支持 Apple 功能键与常见外接键盘亮度键；默认每格 5%，按住 Shift + Option 可微调 1%。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Toggle(
                        "",
                        isOn: Binding(
                            get: { appState.hotkeyConfiguration.interceptBrightnessKeys },
                            set: { appState.setInterceptBrightnessKeys($0) }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(!hkStatus.accessibilityGranted)
                }

                Divider()

                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("自动接管外接显示器音量键")
                            .font(.subheadline.weight(.medium))
                        Text(
                            anyVolumeSupported
                                ? "当默认音频输出切到该显示器时自动控制显示器音量；切回蓝牙音箱、耳机或内置扬声器时自动交还系统。"
                                : "当前外接显示器不支持硬件音量调节，音量键保持由系统音频管理。"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Toggle(
                        "",
                        isOn: Binding(
                            get: { appState.hotkeyConfiguration.interceptVolumeKeys },
                            set: { appState.setInterceptVolumeKeys($0) }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(!hkStatus.accessibilityGranted || !anyVolumeSupported)
                }

                HStack(spacing: 6) {
                    Image(systemName: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("若同时运行 MonitorControl、BetterDisplay 等亮度调节工具，建议仅保留一个以免快捷键冲突。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 2)
            }

            // Card 3: Screen OSD Appearance
            detailCard(title: "屏幕调节提示样式", symbol: "sparkles.rectangle.stack") {
                HStack(spacing: 12) {
                    Picker(
                        "提示样式",
                        selection: Binding(
                            get: { appState.hotkeyConfiguration.osdStyle },
                            set: { appState.setOSDStyle($0) }
                        )
                    ) {
                        ForEach(DisplayOSDStyle.allCases) { style in
                            Text(style.shortLabel).tag(style)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    Button("预览提示") {
                        appState.triggerOSDPreview()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                }

                Text(appState.hotkeyConfiguration.osdStyle.styleDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            // Card 4: Collapsed Hardware & Hotkey Diagnostics (For Troubleshooting Only)
            detailCard(title: "高级诊断与技术信息", symbol: "wrench.and.screwdriver") {
                DisclosureGroup("展开硬件通道与按键监听详情（排查问题时查看）", isExpanded: $appState.isDisplayDiagnosticsExpanded) {
                    VStack(alignment: .leading, spacing: 10) {
                        infoRow("按键接管服务", hkStatus.statusSummary)
                        if !hkStatus.bundlePath.isEmpty {
                            infoRow("运行程序路径", hkStatus.bundlePath)
                        }
                        infoRow("应用签名状态", hkStatus.codeSignatureSummary)
                        infoRow("辅助功能授权", hkStatus.accessibilityGranted ? "已授权" : "未授权")
                        infoRow("最近捕获按键", hkStatus.lastCapturedKey ?? "尚未捕获（按亮度/音量键可实时测试）")

                        HStack(spacing: 8) {
                            Button("定位 FORMA.app") {
                                appState.revealCurrentAppInFinder()
                            }
                            .controlSize(.small)
                            Button("重新检测权限") {
                                appState.refreshCapabilities()
                            }
                            .controlSize(.small)
                        }

                        Divider()

                        infoRow(
                            "DCPAVServiceProxy 硬件节点",
                            capabilities.ddcServiceProxyDetected ? "在线" : "未探测到"
                        )
                        if let snap = activeSnapshot {
                            infoRow(
                                "IOAVService 通道绑定",
                                snap.ddcServiceMatched ? "已绑定硬件通道" : "未绑定（软件模式）"
                            )
                            let visibleEntries = snap.vcpCapabilities.filter { $0.code != .contrast }
                            ForEach(visibleEntries) { entry in
                                HStack(spacing: 10) {
                                    Text(entry.code.hexText)
                                        .font(.caption.weight(.semibold).monospaced())
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))

                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(entry.code.displayName)
                                            .font(.caption.weight(.medium))
                                        Text(entry.note)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }

                                    Spacer()

                                    Text(entry.formattedValueText)
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)

                                    StatusPill(
                                        entry.isSupported ? "支持" : "不支持",
                                        tone: .neutral
                                    )
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    }
                    .padding(.top, 8)
                }
                .font(.caption.weight(.medium))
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
                    subtitle: "实时监测各部件温度并按安全曲线调节风扇转速；退出或异常时自动交还系统控制。"
                )
                Spacer()
                Button {
                    appState.refreshThermalSnapshot()
                } label: {
                    Label("刷新读数", systemImage: "arrow.clockwise")
                }
                .disabled(!appState.hasThermalController)
            }

            // Card 1: Thermal Pressure & Mode Status
            detailCard(title: "系统散热与温控状态", symbol: "thermometer.medium") {
                HStack(alignment: .firstTextBaseline) {
                    Text("系统散热负荷")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(snap.thermalPressure.detailText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    StatusPill(
                        snap.thermalPressure.displayName,
                        tone: snap.thermalPressure.isElevated ? .warning : .neutral
                    )
                }

                infoRow(
                    "当前温控模式",
                    snap.mode == .systemAuto
                        ? "\(appState.displayTitle(for: snap.mode))（不干预风扇）"
                        : "\(appState.displayTitle(for: snap.mode))（后台安全保护中）"
                )
                infoRow("后台刷新策略", "\(appState.samplingMode.displayName)")
                infoRow(
                    "温度传感通道",
                    "主板接口 \(snap.smcConnected ? "在线" : "受限") · 系统探头 \(snap.iohidSensorCount) 路 · 有效 \(snap.sensors.count) 路"
                )
                if let cpuAvg = snap.coreAverageCelsius(in: .cpu) {
                    let smoothedPart = snap.smoothedDrivingCelsius.map { String(format: " · 平滑参考 %.1f°C", $0) } ?? ""
                    infoRow(
                        "CPU 参考温度",
                        String(format: "%.1f°C%@（%@ / %@）", cpuAvg, smoothedPart, appState.thermalTemperatureAggregation.shortLabel, appState.thermalSmoothingProfile.displayName)
                    )
                }
                if let peak = overallPeakSensor {
                    infoRow(
                        "全机当前最高温度",
                        String(format: "%@ · %.1f°C", peak.label, peak.celsius)
                    )
                }
            }

            // Card 2: Real Hardware Fan Telemetry & Safe Bounds Gauge
            detailCard(title: "风扇转速与安全范围", symbol: "fan.fill") {
                if isConfirmedFanless {
                    HStack(spacing: 8) {
                        StatusPill("无风扇机型", tone: .neutral)
                        Text("当前设备为无主动风扇散热设计，风扇调速功能已自动隐藏。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else if snap.fans.isEmpty {
                    let hasKnownActiveFanCount = (capabilities.fanCount ?? 0) > 0
                    HStack(spacing: 8) {
                        StatusPill(
                            snap.smcConnected ? (hasKnownActiveFanCount ? "读取异常" : "待刷新") : "只读模式",
                            tone: snap.smcConnected && !hasKnownActiveFanCount ? .neutral : .warning
                        )
                        Text(
                            snap.smcConnected
                                ? (hasKnownActiveFanCount
                                    ? "检测到主动风扇但暂未读出有效安全转速范围，已跳过展示。"
                                    : "正在读取风扇转速与安全范围…")
                                : "当前运行环境仅可读取温度，请通过正式 /Applications/FORMA.app 运行。"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                } else {
                    ForEach(snap.fans) { fan in
                        let ratioPct = Int((fan.utilizationRatio * 100).rounded())
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(snap.fans.count == 1 ? "主散热风扇" : "散热风扇 #\(fan.index + 1)")
                                    .font(.subheadline.weight(.semibold))
                                StatusPill(appState.displayTitle(for: snap.mode), tone: .neutral)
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
                                Text("最低安全转速：\(fan.minimumSafeRPM) RPM（不会停转）")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("硬件最高转速：\(fan.maximumSafeRPM) RPM")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(12)
                        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            }

            // Card 2B: Privileged Helper Registration + Multi-Point Visual Curve Editor
            ThermalControlAndCurveSectionView(
                appState: appState,
                isConfirmedFanless: isConfirmedFanless
            )

            // Card 3: Grouped Real Temperature Sensors
            detailCard(title: "各部位温度详情", symbol: "sensor.tag.radiowaves.forward") {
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
                    title: "音频与单应用音量",
                    subtitle: "切换音频输出后自动同步键盘音量控制；未单独调音的应用保持系统原声直通，无额外资源占用。"
                )
                Spacer()
                Button {
                    appState.refreshCapabilities()
                } label: {
                    Label("刷新设备", systemImage: "arrow.clockwise")
                }
                .disabled(appState.isProbing)
            }

            // General Audio Operation Error Banner (separate from signal/permission banner)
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
                            Text("单应用调音状态提示")
                                .font(.subheadline.weight(.semibold))
                            Text(warningReason)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        Button("忽略") {
                            appState.dismissCaptureWarningBanner()
                        }
                        .controlSize(.mini)
                    }

                    HStack(spacing: 10) {
                        Button("恢复原声直通") {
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
            detailCard(title: "音频输出设备（\(audioSnap.outputDevices.count)）", symbol: "speaker.wave.2.fill") {
                if audioSnap.outputDevices.isEmpty {
                    Text("当前未检测到可用音频输出设备。")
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
                                            StatusPill("当前使用", tone: .positive)
                                        }
                                        StatusPill(
                                            device.volumeControl.badgeText,
                                            tone: device.volumeControl.isControllable ? .neutral : .warning
                                        )
                                    }
                                    Text(
                                        "\(device.transport.displayName)"
                                        + (device.formattedSampleRate.map { " · \($0)" } ?? "")
                                    )
                                    .font(.caption2.monospacedDigit())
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

                    Text("切换设备时不会改动麦克风输入或系统采样率；首次切入外接显示器会自动同步显示器当前音量。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            // Card 2: Native Per-App Mixer
            detailCard(title: "正在发声的应用 · 独立音量", symbol: "slider.vertical.3") {
                HStack {
                    Text("应用保持 100% 且未静音时走系统原声直通，无额外性能占用；调低音量或静音时自动启用独立音量调节。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if audioSnap.activeTapCount > 0 {
                        Button("全部恢复 100%（\(audioSnap.activeTapCount) 个应用）") {
                            appState.resetAllAppChannels()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                if audioSnap.appChannels.isEmpty {
                    Text("当前没有正在发声的应用；开始播放音乐或视频后会实时显示在这里。")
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

                                Text(channel.name)
                                    .font(.subheadline.weight(.semibold))

                                StatusPill(
                                    channel.isTapMounted ? "独立调音中" : "原声直通",
                                    tone: channel.isTapMounted ? .positive : .neutral
                                )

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
            detailCard(title: "麦克风与音频输入", symbol: audioSnap.inputDevices.isEmpty ? "mic.slash" : "mic.fill") {
                if audioSnap.inputDevices.isEmpty {
                    HStack(spacing: 8) {
                        StatusPill("无输入设备", tone: .neutral)
                        Text("当前未连接麦克风或音频输入设备；接入后会自动显示输入音量控制。")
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
                                    StatusPill("默认输入", tone: .neutral)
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
            detailCard(title: "按设备独立记忆音量", symbol: "externaldrive.badge.checkmark") {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("切换输出设备时自动恢复上次音量")
                            .font(.subheadline.weight(.medium))
                        Text("每个音箱和耳机分别记忆上次音量；首次切到外接显示器时仅读取显示器当前音量。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Toggle(
                        "",
                        isOn: Binding(
                            get: { audioSnap.isVolumeMemoryEnabled },
                            set: { appState.setAudioVolumeMemoryEnabled($0) }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }

                if rememberedEntries.isEmpty {
                    Text("暂未记录设备音量，调节任意输出设备的音量后会自动保存。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                } else {
                    Divider()
                    ForEach(rememberedEntries, id: \.key) { uid, savedVol in
                        let matchedName = audioSnap.outputDevices.first(where: { $0.uid == uid })?.name ?? uid
                        HStack(spacing: 10) {
                            Text(matchedName)
                                .font(.caption.weight(.semibold))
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
                        Button("清空全部记忆音量") {
                            appState.clearAllRememberedAudioVolumes()
                        }
                        .controlSize(.small)
                    }
                }
            }

            // Card 5: System Audio Capture Permission
            detailCard(title: "单应用调音权限", symbol: "waveform.badge.magnifyingglass") {
                HStack(alignment: .firstTextBaseline) {
                    Text("系统授权状态")
                        .foregroundStyle(.secondary)
                    Spacer()
                    StatusPill(
                        audioSnap.capturePermissionState.badgeText,
                        tone: audioSnap.capturePermissionState.isWarning
                            ? .warning
                            : .neutral
                    )
                }

                if case .probeTriggeredAwaitingPlayback = audioSnap.capturePermissionState {
                    Text("已发起系统授权检查；播放声音后试着调低任意应用音量即可确认生效。")
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                }

                Text("仅在您首次调节单个应用音量或点击下方检测按钮时申请「仅系统录音」权限，日常绝不打扰，也不会录制任何音频内容。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 10) {
                    Button(appState.isVerifyingAudioCapture ? "检测中…" : "测试并请求权限") {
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
                    subtitle: "防休眠保护、处理器与内存性能、蓝牙设备电量、外接存储安全推出与本机端口查看。"
                )
                Spacer()
                Button {
                    appState.refreshSystemSnapshot()
                } label: {
                    Label("刷新数据", systemImage: "arrow.clockwise")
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

            // Card 1: Sleep Guard, Countdown & Event-Driven App Rules
            detailCard(title: "防休眠保护", symbol: "bolt.shield.fill") {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("当前状态")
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
                                ? "\(sleepState.effectiveMode.shortLabel)中"
                                : "已关闭（跟随系统休眠）",
                            tone: sleepState.effectiveMode.isPreventingSleep ? .positive : .neutral
                        )
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("手动模式")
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
                        Text("自动关闭定时")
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

                    Text("安全保证：退出 FORMA、切回关闭或定时到期后会自动释放，不影响系统正常节能休眠。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 2)

                Divider()

                // Event-driven per-app automatic anti-sleep rules
                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 6) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("打开特定应用时自动保持唤醒")
                                .font(.subheadline.weight(.medium))
                            Text("监测指定应用启动与退出，应用全部关闭后自动恢复系统休眠。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        HStack(spacing: 8) {
                            Picker(
                                "新规则模式",
                                selection: $appState.selectedAppRuleModeDraft
                            ) {
                                Text("保后台不休眠").tag(SleepAssertionMode.preventIdleSleep)
                                Text("常亮不息屏").tag(SleepAssertionMode.preventDisplaySleep)
                            }
                            .labelsHidden()
                            .frame(width: 128)

                            Menu("添加运行中的应用") {
                                if runningRuleCandidates.isEmpty {
                                    Text("当前无其他未添加应用")
                                } else {
                                    ForEach(runningRuleCandidates, id: \.bundleID) { item in
                                        Button(item.name) {
                                            appState.addAppSleepRule(bundleID: item.bundleID, appName: item.name)
                                        }
                                    }
                                }
                            }
                            .controlSize(.small)
                            .disabled(!appState.hasSystemController)

                            Button("选择应用…") {
                                appState.pickApplicationForSleepRule()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(!appState.hasSystemController)

                            Spacer()
                        }
                    }

                    if sleepState.appRules.isEmpty {
                        Text("暂未添加应用防休眠规则。")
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
                                            StatusPill("运行中", tone: .positive)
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
            detailCard(title: "性能实时概览", symbol: "cpu") {
                infoRow("设备信息", "\(capabilities.machineModel) · \(capabilities.chipName) · \(capabilities.coreSummaryText)")
                infoRow("后台策略", appState.samplingMode.displayName)

                Divider()

                // CPU P/E Core Breakdown
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("CPU 实时占用", systemImage: "cpu.fill")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Text("总占用 \(SystemDataFormatter.formatPercentage(metrics.totalCPUUsage))")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                    }

                    metricProgressBarRow(
                        label: "性能核（P 核 · \(capabilities.performanceCoreCount) 核）",
                        ratio: metrics.performanceCoreUsage,
                        valueText: SystemDataFormatter.formatPercentage(metrics.performanceCoreUsage)
                    )

                    if capabilities.efficiencyCoreCount > 0 {
                        metricProgressBarRow(
                            label: "能效核（E 核 · \(capabilities.efficiencyCoreCount) 核）",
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
                            label: "GPU 图形核心占用",
                            ratio: gpu,
                            valueText: SystemDataFormatter.formatPercentage(gpu)
                        )
                    } else {
                        HStack {
                            Label("GPU 图形核心占用", systemImage: "sparkles.tv")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            StatusPill("暂无读数", tone: .neutral)
                        }
                    }
                }

                Divider()

                // Memory, Compressor & Swap
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("内存与交换空间", systemImage: "memorychip")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        StatusPill(
                            "内存压力：\(metrics.memoryPressure.displayName)",
                            tone: metrics.memoryPressure.isElevated ? .warning : .neutral
                        )
                    }

                    if metrics.memoryTotalBytes > 0 {
                        metricProgressBarRow(
                            label: "已用内存 / 总容量",
                            ratio: metrics.memoryUsageRatio,
                            valueText: "\(SystemDataFormatter.formatBytes(metrics.memoryUsedBytes)) / \(SystemDataFormatter.formatBytes(metrics.memoryTotalBytes))"
                        )
                    }

                    HStack(spacing: 12) {
                        infoPillStat(
                            title: "已压缩内存",
                            value: SystemDataFormatter.formatBytes(metrics.memoryCompressedBytes)
                        )
                        infoPillStat(
                            title: "交换空间 (Swap)",
                            value: "\(SystemDataFormatter.formatBytes(metrics.swapUsedBytes)) / \(SystemDataFormatter.formatBytes(metrics.swapTotalBytes))"
                        )
                    }
                }

                Divider()

                // Real-Time Network & Disk I/O + Root Volume Space
                VStack(alignment: .leading, spacing: 8) {
                    Label("网络速率与磁盘读写（已自动过滤 VPN 等虚拟流量）", systemImage: "network")
                        .font(.subheadline.weight(.semibold))

                    LazyVGrid(
                        columns: [
                            GridItem(.flexible(), spacing: 10),
                            GridItem(.flexible(), spacing: 10)
                        ],
                        spacing: 8
                    ) {
                        infoPillStat(
                            title: "实时下载 ↓",
                            value: SystemDataFormatter.formatTransferRate(metrics.networkDownloadBytesPerSec)
                        )
                        infoPillStat(
                            title: "实时上传 ↑",
                            value: SystemDataFormatter.formatTransferRate(metrics.networkUploadBytesPerSec)
                        )
                        infoPillStat(
                            title: "磁盘读取",
                            value: SystemDataFormatter.formatTransferRate(metrics.diskReadBytesPerSec)
                        )
                        infoPillStat(
                            title: "磁盘写入",
                            value: SystemDataFormatter.formatTransferRate(metrics.diskWriteBytesPerSec)
                        )
                    }

                    if let rootAvail = metrics.rootVolumeAvailableBytes,
                       let rootTotal = metrics.rootVolumeTotalBytes,
                       let rootRatio = metrics.rootVolumeUsedRatio {
                        metricProgressBarRow(
                            label: "系统磁盘空间",
                            ratio: rootRatio,
                            valueText: "可用 \(SystemDataFormatter.formatBytes(rootAvail)) / 共 \(SystemDataFormatter.formatBytes(rootTotal))"
                        )
                    }
                }
            }

            // Card 3: Bluetooth Peripheral Battery & Safe External Volume Eject
            detailCard(title: "蓝牙设备电量与外接存储", symbol: "externaldrive.connected.to.line.below") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("已连接的蓝牙设备")
                        .font(.subheadline.weight(.semibold))

                    if sysSnap.bluetoothPeripherals.isEmpty {
                        Text("当前未检测到已连接的蓝牙鼠标、键盘或音频设备。")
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
                                        tone: pct <= 20 ? .warning : .neutral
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
                    Text("可安全推出的外接磁盘")
                        .font(.subheadline.weight(.semibold))

                    if sysSnap.externalVolumes.isEmpty {
                        Text("当前未挂载外接移动硬盘、U 盘或存储卡。")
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

            // Card 4: On-Demand Local Developer Listening TCP Ports Inspector
            detailCard(title: "本地占用端口速查（开发者工具）", symbol: "terminal") {
                HStack(spacing: 10) {
                    Button {
                        appState.toggleDeveloperPortsExpanded()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: appState.isDeveloperPortsExpanded ? "chevron.down" : "chevron.right")
                                .font(.caption.weight(.semibold))
                            Text(appState.isDeveloperPortsExpanded ? "收起端口列表" : "查看本机监听端口")
                                .font(.subheadline.weight(.medium))
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    if appState.isDeveloperPortsExpanded {
                        Button {
                            appState.scanDeveloperPorts()
                        } label: {
                            Label(appState.isScanningPorts ? "扫描中…" : "手动刷新", systemImage: "arrow.clockwise")
                        }
                        .controlSize(.small)
                        .disabled(appState.isScanningPorts || !appState.hasSystemController)
                    }

                    Spacer()

                    if !appState.listeningPorts.isEmpty {
                        StatusPill("\(appState.listeningPorts.count) 项", tone: .neutral)
                    }
                }

                Text("仅在展开或手动刷新时扫描本地 TCP 监听端口，系统关键进程已自动保护。")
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
                        Text(appState.isScanningPorts ? "正在读取本机占用端口…" : "未找到匹配的本地监听端口。")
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
                    Button("结束进程") {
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
                    Text("确认让「\(entry.processName)」(PID \(entry.pid)) 正常退出？")
                        .font(.caption.weight(.medium))
                    Spacer()
                    Button("确认退出") {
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
                .onExitCommand {
                    appState.cancelTerminatePort()
                }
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
                    infoRow("内置电池状态", "正在读取电池信息…")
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
            detailCard(title: "逐项权限与启动配置", symbol: "list.bullet.clipboard") {
                // Step 1: Accessibility
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("1. 辅助功能（响应键盘亮度与音量键）")
                                .font(.body.weight(.medium))
                            Text("用于接管键盘亮度/音量按键并调节外接显示器。")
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
                        Button("定位应用") {
                            appState.revealCurrentAppInFinder()
                        }
                        .controlSize(.small)
                    }

                    if !appState.isAccessibilityPermissionReady {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("如果系统设置里看不到 FORMA，可按下面任一方式手动添加：")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text("• 点击「打开系统设置」→ 点击左下角「+」→ 从「应用程序」选中 FORMA 并开启开关。")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text("• 或点击「定位应用」，直接把 FORMA 图标拖进「辅助功能」列表即可。")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text("• 若列表里已有旧记录且开关开启但仍提示未授权：请先选中并点「-」删除后重新添加。")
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
                        Text("2. 系统音频权限（调节单个应用音量）")
                            .font(.body.weight(.medium))
                        Text("仅在调节单个应用音量时使用，不会录制或保存任何音频。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    StatusPill(
                        appState.audioSnapshot.capturePermissionState.badgeText,
                        tone: appState.audioSnapshot.capturePermissionState.isWarning
                            ? .warning
                            : .neutral
                    )
                    if !appState.isAudioCapturePermissionReady {
                        Button("授权调音") {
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
                            Text("3. 后台调速服务（安全调节风扇转速）")
                                .font(.body.weight(.medium))
                            Text("由独立安全服务负责调节风扇转速；应用退出或休眠时自动交还系统控制。")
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
                                    : "启用服务"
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
                        Text("开机自动启动（可选）")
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
                    infoRow("应用位置", appState.hotkeyStatus.bundlePath)
                }
                if !appState.hotkeyStatus.codeSignatureSummary.isEmpty {
                    infoRow("应用签名", appState.hotkeyStatus.codeSignatureSummary)
                }
                infoRow(
                    "后台功耗策略",
                    appState.samplingMode.displayName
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
                .fixedSize(horizontal: false, vertical: true)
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
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
