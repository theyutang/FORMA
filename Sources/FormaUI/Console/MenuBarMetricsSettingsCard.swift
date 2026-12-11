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
            // MARK: Header & Live Sampling / Width Badges
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Label("菜单栏常驻多指标监控条（按位掩码精确采样）", systemImage: "menubar.rectangle")
                        .font(.headline)
                    Text("自由勾选单项或双行成对黄金组并调整顺序；开哪项采哪项，全关或仅开防休眠徽章时严格 0 轮询。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 4) {
                    StatusPill(
                        appState.menuBarSamplingSummaryText,
                        tone: (!appState.needsSystemMenuBarSampling && !appState.needsThermalMenuBarSampling)
                            ? .positive
                            : .neutral
                    )
                    StatusPill(
                        "估算总宽约 \(Int(estimatedWidth.rounded())) pt",
                        tone: isWidthWarning ? .warning : .neutral
                    )
                }
            }

            if isWidthWarning {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.caption)
                        .padding(.top, 1)
                    Text("当前估算总宽约 \(Int(estimatedWidth.rounded())) pt（超过 \(Int(FormaAppState.menuBarWidthSoftWarningThreshold)) pt 建议上限）。在小屏或应用菜单较长时，macOS 可能会动态折叠右侧项；建议改用双行成对组合或隐藏品牌图标以节省空间。")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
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
                HStack {
                    Text("实时顶栏预览（真实采集数值，直接复用系统顶栏渲染引擎）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    StatusPill(
                        isTemplateActive ? "模板自动反色" : "动态语义色/彩色",
                        tone: isTemplateActive ? .positive : .neutral
                    )
                }

                HStack(spacing: 10) {
                    livePreviewStrip(snapshot: liveSnapshot, isDarkMenuBar: true)
                    livePreviewStrip(snapshot: liveSnapshot, isDarkMenuBar: false)
                }
            }

            // MARK: One-Click Presets
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("一键场景预设")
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
                                }
                                Text(preset.subtitle)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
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
                Text("顶栏排版样式（默认样式 A · 极简双行）")
                    .font(.subheadline.weight(.semibold))

                Picker("顶栏排版样式", selection: $appState.menuBarMetricsLayoutStyle) {
                    ForEach(MenuBarMetricsLayoutStyle.allCases) { style in
                        Text(style.shortLabel).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Text(appState.menuBarMetricsLayoutStyle.styleDescription)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            // MARK: Compact Display Options
            VStack(alignment: .leading, spacing: 8) {
                Toggle(isOn: $appState.hideBrandIconWhenMetricsVisible) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("有活跃指标显示时隐藏 A2 品牌图标（节省 22 pt 宽）")
                            .font(.subheadline.weight(.medium))
                        Text(
                            visibleItems.isEmpty && appState.hideBrandIconWhenMetricsVisible
                                ? "当前无实际可见指标，已触发防入口消失保底机制：强制显示 A2 图标。"
                                : "当实际可见指标为 0（例如全关或仅开未激活的防休眠徽章）时，系统自动保底显示 A2 图标。"
                        )
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)

                Toggle(isOn: $appState.menuBarUsesSemanticAlertColors) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("异常阈值与防休眠激活时启用动态系统告警色")
                            .font(.subheadline.weight(.medium))
                        Text("常态下仍保持单色模板自动反色；仅内存吃紧、CPU 温度 ≥ 85°C、样式 B 核载 ≥ 80% 或防休眠开启时使用 macOS 动态系统色，并同步保留数字 / ▲ / ! 非色提示。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)

                Toggle(
                    isOn: Binding(
                        get: { appState.showsNetworkSpeedInPopover },
                        set: { appState.setShowsNetworkSpeedInPopover($0) }
                    )
                ) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("在菜单栏弹窗内保留实时网速显示")
                            .font(.subheadline.weight(.medium))
                        Text("独立于顶栏网速开关，仅在展开弹窗时采集物理网卡速率（自动过滤 lo0 与 utun 隧道双计）。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)

                HStack(spacing: 12) {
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
                }
                .padding(.top, 2)
            }
            .padding(10)
            .background(subContainerFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(subContainerStroke, lineWidth: subContainerBorderWidth)
            )

            // MARK: Redundancy / Overlap Warnings
            if !overlapWarnings.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label("检测到重复指标组合", systemImage: "exclamationmark.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("一键去重（保留成对组）") {
                            appState.deduplicateOverlappingMenuBarMetrics()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    ForEach(overlapWarnings) { warning in
                        Text("· \(warning.message)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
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
                    Text("逐项勾选与排序（从左到右对应上到下顺序）")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("已勾选 \(appState.orderedEnabledMenuBarMetrics.count) / \(appState.availableMenuBarMetricItems.count) 项")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                let available = appState.availableMenuBarMetricItems
                ForEach(Array(available.enumerated()), id: \.element.id) { index, item in
                    metricRow(
                        item: item,
                        index: index,
                        totalCount: available.count,
                        liveSnapshot: liveSnapshot
                    )
                }

                if !appState.menuBarHasBattery || !appState.menuBarHasFans {
                    let hiddenReasons: [String] = [
                        !appState.menuBarHasBattery ? "当前桌面机型无内置电池，已自动隐藏「电池 / 实时功率」并保持 0 电池采样" : nil,
                        !appState.menuBarHasFans ? "当前无风扇机型已自动隐藏独立「风扇转速」，「散热对」仅显示温度" : nil
                    ].compactMap { $0 }

                    Text("硬件能力自适应：\(hiddenReasons.joined(separator: "；"))。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.top, 2)
                }
            }
        }
        .padding(14)
        .formaSurface(.compactCard, cornerRadius: 14)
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
            Text(isDarkMenuBar ? "深色顶栏" : "浅色顶栏")
                .font(.caption2.weight(.medium))
                .foregroundStyle(isDarkMenuBar ? Color.white.opacity(0.68) : Color.black.opacity(0.58))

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
        totalCount: Int,
        liveSnapshot: MenuBarMetricsRenderSnapshot
    ) -> some View {
        let isEnabled = appState.isMenuBarMetricEnabled(item)
        let widthPt = MenuBarBrandIconRenderer.slotWidth(
            for: item,
            layoutStyle: appState.menuBarMetricsLayoutStyle,
            memoryUnit: appState.menuBarMemoryDisplayUnit,
            fanUnit: appState.menuBarFanDisplayUnit,
            hasFans: appState.menuBarHasFans,
            sleepGuardActive: liveSnapshot.sleepGuardActive,
            hasSleepCountdown: liveSnapshot.sleepGuardCountdownText != nil
        )
        let widthLabel: String = {
            if item == .sleepGuardBadge && !liveSnapshot.sleepGuardActive {
                return "未激活 0 pt"
            }
            return "\(Int(widthPt.rounded())) pt"
        }()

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

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isEnabled ? .primary : .secondary)
                    Text(item.category.displayName)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.primary.opacity(0.05), in: Capsule())
                }
                Text(
                    item == .thermalAndFan && !appState.menuBarHasFans
                        ? "当前无风扇机型自动降级为仅显示 CPU 核心温度"
                        : item.subtitle
                )
                .font(.caption2)
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 6)

            StatusPill(
                item.samplingCostTag,
                tone: item == .sleepGuardBadge ? .positive : .neutral
            )

            Text(widthLabel)
                .font(.caption2.weight(.medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 44, alignment: .trailing)

            HStack(spacing: 4) {
                Button {
                    appState.moveMenuBarMetricUp(item)
                } label: {
                    Image(systemName: "chevron.up")
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(index == 0)
                .help("在顶栏中向左移")
                .accessibilityLabel("将\(item.title)在顶栏中向左移")

                Button {
                    appState.moveMenuBarMetricDown(item)
                } label: {
                    Image(systemName: "chevron.down")
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(index == totalCount - 1)
                .help("在顶栏中向右移")
                .accessibilityLabel("将\(item.title)在顶栏中向右移")
            }
        }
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
