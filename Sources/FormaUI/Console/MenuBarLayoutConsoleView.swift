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
                Text("外观、菜单栏与启动")
                    .font(.title2.weight(.semibold))
                Text("自定义控制弹窗视觉风格、菜单栏实时监控内容、模块显示顺序与开机自启。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            popoverVisualStyleCard
            MenuBarMetricsSettingsCard(appState: appState)
            popoverModuleOrderAndVisibilityCard
            demoComparisonShowcaseCard
            loginItemAutoLaunchCard
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Card 0A: Popover Visual Style

    private var popoverVisualStyleCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            Label("控制弹窗外观风格", systemImage: "paintpalette.fill")
                .font(.headline)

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
                                .fixedSize(horizontal: false, vertical: true)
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
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .formaSurface(.compactCard, cornerRadius: 14)
    }

    // MARK: - Card 0: Native Login Item Auto-Launch (SMAppService.mainApp)

    private var loginItemAutoLaunchCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("开机自动启动", systemImage: "power.circle.fill")
                    .font(.headline)
                Spacer()
                StatusPill(
                    appState.loginItemStatus.badgeText,
                    tone: appState.loginItemStatus == .enabled
                        ? .positive
                        : (appState.loginItemStatus == .requiresApproval ? .warning : .neutral)
                )
            }

            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("登录 macOS 时自动启动 FORMA")
                        .font(.subheadline.weight(.medium))
                    Text(appState.loginItemStatus.detailNote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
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
            }

            if !appState.isRunningFromApplications && appState.loginItemStatus != .unavailable {
                Text("提示：建议将应用放在 /Applications/FORMA.app 后再开启开机自启，以免位置变化导致自启失效。")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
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
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .formaSurface(.compactCard, cornerRadius: 14)
    }

    // MARK: - Card 2: Popover Module Visibility & Reordering

    private var popoverModuleOrderAndVisibilityCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("弹窗卡片显示与排序", systemImage: "rectangle.grid.1x2.fill")
                    .font(.headline)
                Spacer()
                Button("恢复默认") {
                    appState.resetPopoverCardsConfiguration()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Text("智能场景默认隐藏以保持弹窗简洁，按需勾选开启；隐藏的卡片不会占用后台资源。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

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
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Spacer(minLength: 6)

                        if !isEnabled {
                            StatusPill("已隐藏", tone: .neutral)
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

            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("在弹窗温控卡片中显示快捷调速开关")
                        .font(.subheadline.weight(.semibold))
                    Text("开启后可在菜单栏弹窗里直接切换「自动 / 静音 / 积极 / 高载 / 定速」或拖动固定转速（需硬件风扇与温控服务就绪）。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Toggle("", isOn: $appState.showsQuickFanControlsInPopover)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .accessibilityLabel("在弹窗温控卡片中显示快捷调速开关")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .formaSurface(.compactCard, cornerRadius: 14)
    }

    // MARK: - Card 3: Icon, Slider & Scrollbar Customization

    private var demoComparisonShowcaseCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("图标与操作细节", systemImage: "sparkles.rectangle.stack.fill")
                .font(.headline)

            // Group 1: Menu Bar Brand Icon Style
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("菜单栏图标风格")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    StatusPill("实时同步", tone: .neutral)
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
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 10) {
                    A2BentoSimulatedMenuBarStrip(
                        iconStyle: appState.menuBarIconStyle,
                        showNetworkSpeed: false,
                        speedStyle: .compactTwoLine,
                        uploadBytesPerSec: nil,
                        downloadBytesPerSec: nil,
                        forceColorScheme: .dark
                    )
                    .frame(maxWidth: .infinity)
                    A2BentoSimulatedMenuBarStrip(
                        iconStyle: appState.menuBarIconStyle,
                        showNetworkSpeed: false,
                        speedStyle: .compactTwoLine,
                        uploadBytesPerSec: nil,
                        downloadBytesPerSec: nil,
                        forceColorScheme: .light
                    )
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            // Group 2: Slider Feel
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("滑块样式与跟手度")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("试拖：\(Int((appState.demoSliderPreviewValue * 100).rounded()))%")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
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
                    .fixedSize(horizontal: false, vertical: true)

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
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            // Group 3: Popover Right Scrollbar Style + Optional Lab Layout Switchers
            VStack(alignment: .leading, spacing: 8) {
                Text("弹窗右侧滚动条样式")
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
                    .fixedSize(horizontal: false, vertical: true)

                Divider()
                    .padding(.vertical, 2)

                DisclosureGroup("高级外观对比选项", isExpanded: $appState.isMenuBarLabOptionsExpanded) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .center, spacing: 12) {
                            Text("在弹窗顶部显示外观切换条（方案 A/B/C）")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Toggle("", isOn: $appState.showVisualStyleSwitcherInPopover)
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                        }

                        HStack(alignment: .center, spacing: 12) {
                            Text("在弹窗顶部显示布局对比条")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Toggle("", isOn: $appState.showLayoutDemoSwitcherInPopover)
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("弹窗排版布局")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            Picker("菜单栏布局方案", selection: $appState.selectedLayoutStyle) {
                                ForEach(MenuBarLayoutStyle.allCases) { style in
                                    Text(style.fullTitle).tag(style)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            Text(appState.selectedLayoutStyle.styleDescription)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.top, 8)
                }
                .font(.caption.weight(.medium))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .formaSurface(.compactCard, cornerRadius: 14)
    }
}
