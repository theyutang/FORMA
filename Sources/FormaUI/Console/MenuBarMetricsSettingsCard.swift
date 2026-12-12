import FormaCore
import SwiftUI

public struct MenuBarMetricsSettingsCard: View {
    @Bindable private var appState: FormaAppState
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public init(appState: FormaAppState) {
        self.appState = appState
    }

    private var highContrastSurface: Bool {
        colorSchemeContrast == .increased || reduceTransparency
    }

    private var subContainerFill: Color {
        highContrastSurface ? Color(nsColor: .controlBackgroundColor) : Color.primary.opacity(0.03)
    }

    private var subContainerStroke: Color {
        Color.primary.opacity(highContrastSurface ? 0.30 : 0.08)
    }

    private var subContainerBorderWidth: CGFloat {
        highContrastSurface ? 1.0 : 0.5
    }

    public var body: some View {
        let liveSnapshot = appState.makeMenuBarRenderSnapshot()
        let estimatedWidth = MenuBarBrandIconRenderer.estimatedWidth(for: liveSnapshot)
        let isWidthWarning = estimatedWidth > FormaAppState.menuBarWidthSoftWarningThreshold
        let overlapWarnings = appState.menuBarMetricOverlapWarnings
        let visibleItems = MenuBarBrandIconRenderer.resolvedVisibleItems(for: liveSnapshot)
        let isTemplateActive = MenuBarBrandIconRenderer.shouldUseTemplateRendering(for: liveSnapshot)

        VStack(alignment: .leading, spacing: 14) {
            // MARK: Header & Live Sampling Badge
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Label("菜单栏状态监控显示", systemImage: "menubar.rectangle")
                        .font(.headline)
                    Text("自由勾选想在顶部菜单栏常驻显示的系统数据并调整顺序；未勾选的项目不会后台运行。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                StatusPill(
                    appState.menuBarSamplingSummaryText,
                    tone: (!appState.needsSystemMenuBarSampling && !appState.needsThermalMenuBarSampling)
                        ? .positive
                        : .neutral
                )
            }

            if isWidthWarning {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.caption)
                        .padding(.top, 1)
                    Text("当前菜单栏监控内容较宽，在小屏或前景应用菜单较长时，macOS 可能会自动收起部分状态；建议改用「双行组合」或关闭部分不常用项。")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    Color.orange.opacity(highContrastSurface ? 0.18 : 0.10),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            Color.orange.opacity(highContrastSurface ? 0.65 : 0.25),
                            lineWidth: subContainerBorderWidth
                        )
                )
            }

            // MARK: WYSIWYG Live Menu Bar Preview (Reality First — Strictly Real Live Values)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("菜单栏效果预览")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    StatusPill(
                        isTemplateActive ? "随系统明暗自动适配" : "异常时彩色提醒",
                        tone: .neutral
                    )
                }

                HStack(spacing: 10) {
                    livePreviewStrip(snapshot: liveSnapshot, isDarkMenuBar: true)
                        .frame(maxWidth: .infinity)
                    livePreviewStrip(snapshot: liveSnapshot, isDarkMenuBar: false)
                        .frame(maxWidth: .infinity)
                }
            }

            // MARK: One-Click Presets
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("一键预设")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button("恢复默认") {
                        appState.resetMenuBarMetricsConfiguration()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }

                HStack(spacing: 8) {
                    ForEach(MenuBarMetricsPreset.allCases) { preset in
                        let presetItems = Set(
                            preset.items(hasBattery: appState.menuBarHasBattery, hasFans: appState.menuBarHasFans)
                        )
                        let isMatched = Set(appState.orderedEnabledMenuBarMetrics) == presetItems
                        Button {
                            appState.applyMenuBarMetricsPreset(preset)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 4) {
                                    Image(systemName: preset.symbolName)
                                        .font(.caption2.weight(.semibold))
                                    Text(preset.title)
                                        .font(.caption.weight(.semibold))
                                        .lineLimit(1)
                                }
                                Text(preset.subtitle)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 7)
                            .background(
                                isMatched
                                    ? Color.accentColor.opacity(highContrastSurface ? 0.24 : 0.14)
                                    : (highContrastSurface ? Color(nsColor: .controlBackgroundColor) : Color.primary.opacity(0.035)),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(
                                        isMatched
                                            ? Color.accentColor.opacity(highContrastSurface ? 0.95 : 0.65)
                                            : Color.primary.opacity(highContrastSurface ? 0.34 : 0.08),
                                        lineWidth: (isMatched || highContrastSurface) ? 1.0 : 0.5
                                    )
                            )
                        }
                        .buttonStyle(FormaPressableButtonStyle())
                    }
                }
            }

            Divider()

            // MARK: 3-Style Layout Switcher
            VStack(alignment: .leading, spacing: 6) {
                Text("菜单栏排版样式")
                    .font(.subheadline.weight(.semibold))

                Picker("菜单栏排版样式", selection: $appState.menuBarMetricsLayoutStyle) {
                    ForEach(MenuBarMetricsLayoutStyle.allCases) { style in
                        Text(style.shortLabel).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Text(appState.menuBarMetricsLayoutStyle.styleDescription)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // MARK: Compact Display Options (Aligned Edge-to-Edge)
            VStack(alignment: .leading, spacing: 10) {
                alignedSwitchRow(
                    title: "显示监控数据时隐藏 FORMA 图标",
                    subtitle: visibleItems.isEmpty && appState.hideBrandIconWhenMetricsVisible
                        ? "当前未显示任何监控数据，已自动保留 FORMA 图标以免找不到菜单入口。"
                        : "菜单栏已有数据展示时可隐藏图标以节省空间；若全部关闭会自动保留图标。",
                    isOn: $appState.hideBrandIconWhenMetricsVisible
                )

                Divider()

                alignedSwitchRow(
                    title: "高负载、高温或开启防休眠时彩色提醒",
                    subtitle: "平时保持黑白融入菜单栏；内存吃紧、温度 ≥ 85°C、负载 ≥ 80% 或开启防休眠时使用系统提示色。",
                    isOn: $appState.menuBarUsesSemanticAlertColors
                )

                Divider()

                alignedSwitchRow(
                    title: "在菜单栏弹窗内显示实时网速",
                    subtitle: "仅在展开菜单栏弹窗时刷新物理网卡速率（已自动忽略本地与 VPN 虚拟重复流量）。",
                    isOn: Binding(
                        get: { appState.showsNetworkSpeedInPopover },
                        set: { appState.setShowsNetworkSpeedInPopover($0) }
                    )
                )

                Divider()

                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("内存显示单位")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Picker("内存显示单位", selection: $appState.menuBarMemoryDisplayUnit) {
                            ForEach(MenuBarMemoryDisplayUnit.allCases) { unit in
                                Text(unit.shortLabel).tag(unit)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .controlSize(.small)
                    }

                    if appState.menuBarHasFans {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("风扇转速格式")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            Picker("风扇转速格式", selection: $appState.menuBarFanDisplayUnit) {
                                ForEach(MenuBarFanDisplayUnit.allCases) { unit in
                                    Text(unit.shortLabel).tag(unit)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .controlSize(.small)
                        }
                    }

                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(subContainerFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(subContainerStroke, lineWidth: subContainerBorderWidth)
            )

            // MARK: Redundancy / Overlap Warnings
            if !overlapWarnings.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label("检测到重复显示项", systemImage: "exclamationmark.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("一键合并去重") {
                            appState.deduplicateOverlappingMenuBarMetrics()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    ForEach(overlapWarnings) { warning in
                        Text("· \(warning.message)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(
                    Color.orange.opacity(highContrastSurface ? 0.18 : 0.09),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(
                            Color.orange.opacity(highContrastSurface ? 0.65 : 0.25),
                            lineWidth: subContainerBorderWidth
                        )
                )
            }

            Divider()

            // MARK: Metric Catalog Toggles & Reordering
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("逐项勾选与排序（从上到下对应菜单栏从左到右）")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("已选 \(appState.orderedEnabledMenuBarMetrics.count) / \(appState.availableMenuBarMetricItems.count) 项")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                let available = appState.availableMenuBarMetricItems
                ForEach(Array(available.enumerated()), id: \.element.id) { index, item in
                    metricRow(
                        item: item,
                        index: index,
                        totalCount: available.count
                    )
                }

                if !appState.menuBarHasBattery || !appState.menuBarHasFans {
                    let hiddenReasons: [String] = [
                        !appState.menuBarHasBattery ? "台式机无内置电池，已自动隐藏电池项目" : nil,
                        !appState.menuBarHasFans ? "无风扇机型已隐藏独立风扇转速，温控仅显示温度" : nil
                    ].compactMap { $0 }

                    Text("设备自适应：\(hiddenReasons.joined(separator: "；"))。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.top, 2)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .formaSurface(.compactCard, cornerRadius: 14)
    }

    private func alignedSwitchRow(
        title: String,
        subtitle: String,
        isOn: Binding<Bool>
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel(title)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func livePreviewStrip(
        snapshot: MenuBarMetricsRenderSnapshot,
        isDarkMenuBar: Bool
    ) -> some View {
        let previewImage = MenuBarBrandIconRenderer.renderSimulatedMultiMetricPreviewImage(
            snapshot: snapshot,
            isDarkMenuBar: isDarkMenuBar
        )

        return HStack(spacing: 10) {
            Text(isDarkMenuBar ? "深色菜单栏" : "浅色菜单栏")
                .font(.caption2.weight(.medium))
                .foregroundStyle(isDarkMenuBar ? Color.white.opacity(0.68) : Color.black.opacity(0.58))
                .lineLimit(1)

            Spacer(minLength: 4)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Image(nsImage: previewImage)
                        .renderingMode(.original)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            (isDarkMenuBar ? Color.white : Color.black).opacity(0.10),
                            in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                        )

                    Image(systemName: "wifi")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(isDarkMenuBar ? Color.white.opacity(0.86) : Color.black.opacity(0.82))
                }
            }
            .frame(maxHeight: 24)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .background(
            isDarkMenuBar
                ? LinearGradient(
                    colors: [Color(red: 0.11, green: 0.13, blue: 0.18), Color(red: 0.17, green: 0.21, blue: 0.28)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                : LinearGradient(
                    colors: [Color(red: 0.92, green: 0.94, blue: 0.97), Color(red: 0.85, green: 0.89, blue: 0.94)],
                    startPoint: .leading,
                    endPoint: .trailing
                ),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
        )
        .environment(\.colorScheme, isDarkMenuBar ? .dark : .light)
    }

    private func metricRow(
        item: MenuBarMetricItem,
        index: Int,
        totalCount: Int
    ) -> some View {
        let isEnabled = appState.isMenuBarMetricEnabled(item)

        return HStack(spacing: 10) {
            Toggle(
                "",
                isOn: Binding(
                    get: { appState.isMenuBarMetricEnabled(item) },
                    set: { appState.setMenuBarMetricEnabled($0, for: item) }
                )
            )
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .accessibilityLabel("在菜单栏显示\(item.title)")

            Image(systemName: item.symbolName)
                .foregroundStyle(isEnabled ? Color.accentColor : Color.secondary)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isEnabled ? .primary : .secondary)
                        .lineLimit(1)
                    Text(item.category.shortTag)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.primary.opacity(0.05), in: Capsule())
                }
                Text(
                    item == .thermalAndFan && !appState.menuBarHasFans
                        ? "当前无风扇机型自动仅显示 CPU 平均温度"
                        : item.subtitle
                )
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            Text(item.samplingCostTag)
                .font(.caption2)
                .foregroundStyle(.secondary)

            HStack(spacing: 4) {
                Button {
                    appState.moveMenuBarMetricUp(item)
                } label: {
                    Image(systemName: "chevron.up")
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(index == 0)
                .help("在菜单栏中左移")
                .accessibilityLabel("将\(item.title)在菜单栏中左移")

                Button {
                    appState.moveMenuBarMetricDown(item)
                } label: {
                    Image(systemName: "chevron.down")
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(index == totalCount - 1)
                .help("在菜单栏中右移")
                .accessibilityLabel("将\(item.title)在菜单栏中右移")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            isEnabled
                ? Color.accentColor.opacity(highContrastSurface ? 0.12 : 0.05)
                : (highContrastSurface ? Color(nsColor: .controlBackgroundColor) : Color.primary.opacity(0.025)),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(
                    isEnabled
                        ? Color.accentColor.opacity(highContrastSurface ? 0.55 : 0.16)
                        : Color.primary.opacity(highContrastSurface ? 0.24 : 0.0),
                    lineWidth: highContrastSurface ? 0.9 : 0.5
                )
        )
    }
}
