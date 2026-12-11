import FormaCore
import SwiftUI

public struct MenuBarLayoutConsoleView: View {
    @Bindable private var appState: FormaAppState
    @Environment(\.colorScheme) private var colorScheme

    public init(appState: FormaAppState) {
        self.appState = appState
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("菜单栏与外观定制")
                    .font(.title2.weight(.semibold))
                Text("实时切换弹窗 Liquid Glass 视觉方案、状态栏多指标监控与弹窗模块显隐排序。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            popoverVisualStyleCard
            MenuBarMetricsSettingsCard(appState: appState)
            popoverModuleOrderAndVisibilityCard
            demoComparisonShowcaseCard
            loginItemAutoLaunchCard
        }
    }

    // MARK: - Card 0A: Popover Liquid Glass Visual Style (Plan A / B / C Live Demo)

    private var popoverVisualStyleCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Label("弹窗 Liquid Glass 视觉方案（默认方案 A · 轻盈透色）", systemImage: "paintpalette.fill")
                    .font(.headline)
                Spacer()
                Toggle("在弹窗顶部显示切换条", isOn: $appState.showVisualStyleSwitcherInPopover)
                    .font(.caption)
                    .toggleStyle(.checkbox)
            }

            Picker("弹窗视觉方案", selection: $appState.popoverVisualStyle) {
                ForEach(FormaPopoverVisualStyle.allCases) { style in
                    Text(style.shortLabel).tag(style)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            HStack(spacing: 8) {
                ForEach(FormaPopoverVisualStyle.allCases) { style in
                    let isSelected = (appState.popoverVisualStyle == style)
                    Button {
                        appState.popoverVisualStyle = style
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 4) {
                                Text(style.shortLabel)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 2)
                                HStack(spacing: 3) {
                                    Circle()
                                        .fill(style.accentColor(for: .display, colorScheme: colorScheme))
                                        .frame(width: 6, height: 6)
                                    Circle()
                                        .fill(style.accentColor(for: .audio, colorScheme: colorScheme))
                                        .frame(width: 6, height: 6)
                                    Circle()
                                        .fill(style.accentColor(for: .thermal, colorScheme: colorScheme))
                                        .frame(width: 6, height: 6)
                                    Circle()
                                        .fill(style.accentColor(for: .system, colorScheme: colorScheme))
                                        .frame(width: 6, height: 6)
                                }
                            }
                            Text(style.styleDescription)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                                .multilineTextAlignment(.leading)
                        }
                        .padding(9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .formaSurface(.controlCenterTile, cornerRadius: 10, visualStyle: style, accent: .audio)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(
                                    isSelected ? Color.accentColor.opacity(0.85) : Color.clear,
                                    lineWidth: 1.5
                                )
                        )
                    }
                    .buttonStyle(FormaPressableButtonStyle())
                }
            }
        }
        .padding(14)
        .formaSurface(.compactCard, cornerRadius: 14)
    }

    // MARK: - Card 0: Native Login Item Auto-Launch (SMAppService.mainApp)

    private var loginItemAutoLaunchCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("开机自动启动（原生登录项）", systemImage: "power.circle.fill")
                    .font(.headline)
                Spacer()
                StatusPill(
                    appState.loginItemStatus.badgeText,
                    tone: appState.loginItemStatus == .enabled
                        ? .positive
                        : (appState.loginItemStatus == .requiresApproval ? .warning : .neutral)
                )
            }

            Toggle(
                isOn: Binding(
                    get: { appState.isLoginItemEnabled },
                    set: { appState.setLoginItemEnabled($0) }
                )
            ) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("登录 macOS 时自动启动 FORMA")
                        .font(.subheadline.weight(.medium))
                    Text(appState.loginItemStatus.detailNote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(appState.loginItemStatus == .unavailable)

            if !appState.isRunningFromApplications && appState.loginItemStatus != .unavailable {
                Text("提示：建议从 /Applications/FORMA.app 启动后再开启开机自启，避免开发目录移动导致登录项失效。")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if let errorMessage = appState.loginItemErrorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack(spacing: 8) {
                Button("刷新状态") {
                    appState.refreshLoginItemStatus()
                }
                .controlSize(.small)

                Button("打开系统「登录项与扩展」") {
                    appState.openSystemLoginItemsSettings()
                }
                .controlSize(.small)
            }
        }
        .padding(14)
        .formaSurface(.compactCard, cornerRadius: 14)
    }

    // MARK: - Card 2: Popover Module Visibility & Reordering

    private var popoverModuleOrderAndVisibilityCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("弹窗模块开关与排序", systemImage: "rectangle.grid.1x2.fill")
                    .font(.headline)
                Spacer()
                Button("恢复默认") {
                    appState.resetPopoverCardsConfiguration()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Text("快捷场景默认隐藏以保持弹窗紧凑，按需随时勾选开启；隐藏的模块在打开弹窗时严格零轮询。")
                .font(.caption)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(appState.popoverCardOrder.enumerated()), id: \.element.id) { index, card in
                    let isEnabled = appState.isPopoverCardEnabled(card)
                    HStack(spacing: 10) {
                        Toggle(
                            "",
                            isOn: Binding(
                                get: { appState.isPopoverCardEnabled(card) },
                                set: { appState.setPopoverCardEnabled($0, for: card) }
                            )
                        )
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)

                        Image(systemName: card.symbolName)
                            .foregroundStyle(isEnabled ? Color.accentColor : Color.secondary)
                            .frame(width: 18)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(card.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(isEnabled ? .primary : .secondary)
                            Text(card.subtitle)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        if !isEnabled {
                            StatusPill("已隐藏 · 弹窗 0 轮询", tone: .neutral)
                        }

                        HStack(spacing: 4) {
                            Button {
                                appState.movePopoverCardUp(card)
                            } label: {
                                Image(systemName: "chevron.up")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .disabled(index == 0)
                            .help("上移该模块")
                            .accessibilityLabel("上移\(card.title)模块")

                            Button {
                                appState.movePopoverCardDown(card)
                            } label: {
                                Image(systemName: "chevron.down")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .disabled(index == appState.popoverCardOrder.count - 1)
                            .help("下移该模块")
                            .accessibilityLabel("下移\(card.title)模块")
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
            }

            Divider()
                .padding(.vertical, 2)

            HStack(spacing: 10) {
                Toggle(isOn: $appState.showsQuickFanControlsInPopover) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("在温控卡片内显示快捷风扇控制开关")
                            .font(.subheadline.weight(.semibold))
                        Text("开启后可在菜单栏弹窗直接一键切换「自动 / 静音 / 积极 / 高载 / 定速」并快速拖动固定转速（仅在特权温控助手就绪且存在风扇时显示）。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .padding(14)
        .formaSurface(.compactCard, cornerRadius: 14)
    }

    // MARK: - Card 3: 3-Group Live Physical Demo Switchers

    private var demoComparisonShowcaseCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("顶栏图标与交互细节定制", systemImage: "sparkles.rectangle.stack.fill")
                .font(.headline)

            // Demo Group 1: Menu Bar A2 Logo Style (pure icon focus; full live multi-metric preview lives in MenuBarMetricsSettingsCard above)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("① 顶栏专属图标（彻底替换默认设置符号）")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    StatusPill("实时同步系统顶栏", tone: .positive)
                }

                Picker("顶栏图标风格", selection: $appState.menuBarIconStyle) {
                    ForEach(MenuBarIconStyle.allCases) { style in
                        Text(style.shortLabel).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Text(appState.menuBarIconStyle.styleDescription)
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    A2BentoSimulatedMenuBarStrip(
                        iconStyle: appState.menuBarIconStyle,
                        showNetworkSpeed: false,
                        speedStyle: .compactTwoLine,
                        uploadBytesPerSec: nil,
                        downloadBytesPerSec: nil,
                        forceColorScheme: .dark
                    )
                    A2BentoSimulatedMenuBarStrip(
                        iconStyle: appState.menuBarIconStyle,
                        showNetworkSpeed: false,
                        speedStyle: .compactTwoLine,
                        uploadBytesPerSec: nil,
                        downloadBytesPerSec: nil,
                        forceColorScheme: .light
                    )
                }
            }
            .padding(12)
            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            // Demo Group 2: Global Liquid Capsule Slider Feel
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("② 全局控制滑块手感（消除默认 NSSlider 点按轨道瞬移闪现）")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("试拖数值：\(Int((appState.demoSliderPreviewValue * 100).rounded()))%")
                        .font(.caption.weight(.semibold).monospacedDigit())
                }

                Picker("全局滑块样式", selection: $appState.sliderStyle) {
                    ForEach(FormaSliderStyle.allCases) { style in
                        Text(style.fullTitle).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Text(appState.sliderStyle.styleDescription)
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                FormaLiquidSlider(
                    id: "console-demo-live-slider",
                    value: $appState.demoSliderPreviewValue,
                    in: 0.0...1.0,
                    style: appState.sliderStyle,
                    size: .regular,
                    leadingSymbol: "sun.max.fill",
                    trailingSymbol: "sun.max",
                    accentTint: appState.popoverVisualStyle.accentColor(for: .display, colorScheme: colorScheme),
                    tracker: appState.sliderInteraction
                )
                .padding(.top, 2)
            }
            .padding(12)
            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            // Demo Group 3: Popover Right Scrollbar Style + Optional Layout A/B/C Switcher
            VStack(alignment: .leading, spacing: 8) {
                Text("③ 菜单栏弹窗右侧滚动指示条")
                    .font(.subheadline.weight(.semibold))

                Picker("弹窗滚动条样式", selection: $appState.popoverScrollbarStyle) {
                    ForEach(PopoverScrollbarStyle.allCases) { style in
                        Text(style.shortLabel).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Text(appState.popoverScrollbarStyle.styleDescription)
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                Divider()
                    .padding(.vertical, 2)

                HStack {
                    Text("弹窗整体信息架构（方案 A 原生控制中心风已定版为默认主界面）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Toggle("在弹窗顶部显示方案切换条", isOn: $appState.showLayoutDemoSwitcherInPopover)
                        .font(.caption)
                        .toggleStyle(.checkbox)
                }

                Picker("菜单栏布局方案", selection: $appState.selectedLayoutStyle) {
                    ForEach(MenuBarLayoutStyle.allCases) { style in
                        Text(style.fullTitle).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            .padding(12)
            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .padding(14)
        .formaSurface(.compactCard, cornerRadius: 14)
    }
}
