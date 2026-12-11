import AppKit
import FormaCore
import Observation
import os
import SwiftUI

public enum FormaWindowID {
    public static let console = "forma-main-console"
}

public enum PopoverScrollbarStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case microCapsule
    case completelyHidden

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .microCapsule:
            return "极细短胶囊指示条（默认）"
        case .completelyHidden:
            return "完全隐藏（纯触控板/滚轮）"
        }
    }

    public var styleDescription: String {
        switch self {
        case .microCapsule:
            return "彻底隐藏系统粗长滚动槽，仅在内容超出限高且滚动或悬停时柔和浮现 2.5pt 超细短胶囊指示条，静止后自动渐隐。"
        case .completelyHidden:
            return "完全不显示任何右侧滚动条，保持极简无边框视觉，通过触控板或鼠标滚轮顺滑浏览。"
        }
    }
}

public enum PopoverCardID: String, Codable, CaseIterable, Identifiable, Sendable {
    case display
    case audio
    case scenes
    case thermal
    case system

    public var id: String { rawValue }

    public static let defaultOrder: [PopoverCardID] = [
        .display,
        .audio,
        .scenes,
        .thermal,
        .system
    ]

    /// Default visible cards in the menu bar popover. `.scenes` is hidden by default
    /// to keep the popover compact and can be enabled anytime in Settings.
    public static let defaultEnabledCards: Set<PopoverCardID> = [
        .display,
        .audio,
        .thermal,
        .system
    ]

    public var title: String {
        switch self {
        case .display:
            return "显示器硬件亮度"
        case .audio:
            return "音频输出与单应用混音"
        case .scenes:
            return "Smart Scenes 快捷场景"
        case .thermal:
            return "温控与风扇状态"
        case .system:
            return "系统性能、防休眠与外接卷"
        }
    }

    public var subtitle: String {
        switch self {
        case .display:
            return "外接显示器硬件背光快速调节"
        case .audio:
            return "主音量、多输出一键快切与按需 CATap 单应用独立音量"
        case .scenes:
            return "3 个内置跨模块场景一键触发、激活态与还原前态"
        case .thermal:
            return "CPU/GPU/SoC/SSD 代表峰值温度与风扇实时转速（无风扇机型自动隐藏风扇行）"
        case .system:
            return "IOPMAssertion 防休眠胶囊、P/E 核与内存速览、外接移动盘安全推出"
        }
    }

    public var symbolName: String {
        switch self {
        case .display:
            return "display"
        case .audio:
            return "speaker.wave.2.fill"
        case .scenes:
            return "sparkles"
        case .thermal:
            return "thermometer.medium"
        case .system:
            return "bolt.shield.fill"
        }
    }
}

public struct PopoverScrollMetrics: Equatable, Sendable {
    public let contentHeight: CGFloat
    public let viewportHeight: CGFloat
    public let offsetY: CGFloat

    public init(contentHeight: CGFloat, viewportHeight: CGFloat, offsetY: CGFloat) {
        self.contentHeight = contentHeight
        self.viewportHeight = viewportHeight
        self.offsetY = offsetY
    }
}

@Observable
@MainActor
public final class PopoverScrollIndicatorState {
    public private(set) var contentHeight: CGFloat = 0
    public private(set) var viewportHeight: CGFloat = 0
    public private(set) var offsetY: CGFloat = 0
    public private(set) var isActivelyScrolling = false
    public var isHoveringEdge = false

    private var fadeTask: Task<Void, Never>?

    public init() {}

    public var hasOverflow: Bool {
        contentHeight > viewportHeight + 2 && viewportHeight > 20
    }

    public var isIndicatorVisible: Bool {
        hasOverflow && (isActivelyScrolling || isHoveringEdge)
    }

    public func thumbGeometry(in trackHeight: CGFloat) -> (height: CGFloat, offsetY: CGFloat) {
        guard hasOverflow, trackHeight > 24 else {
            return (24, 0)
        }
        let ratio = min(max(viewportHeight / max(contentHeight, 1), 0.08), 1.0)
        // Keep the indicator refined and compact (22pt...48pt) — never a giant clunky full-height bar
        let thumbHeight = min(max(trackHeight * ratio * 0.68, 22), min(48, trackHeight * 0.45))
        let maxScroll = max(contentHeight - viewportHeight, 1)
        let progress = min(max(offsetY / maxScroll, 0.0), 1.0)
        let y = progress * max(trackHeight - thumbHeight, 0)
        return (thumbHeight, y)
    }

    public func update(metrics: PopoverScrollMetrics) {
        guard metrics.contentHeight.isFinite,
              metrics.viewportHeight.isFinite,
              metrics.offsetY.isFinite
        else {
            return
        }
        let scrolled = abs(metrics.offsetY - offsetY) >= 0.5
        contentHeight = max(metrics.contentHeight, 0)
        viewportHeight = max(metrics.viewportHeight, 0)
        offsetY = max(metrics.offsetY, 0)

        if scrolled && hasOverflow {
            isActivelyScrolling = true
            scheduleAutoFade()
        } else if !hasOverflow {
            isActivelyScrolling = false
            fadeTask?.cancel()
            fadeTask = nil
        }
    }

    public func reset() {
        fadeTask?.cancel()
        fadeTask = nil
        isActivelyScrolling = false
        isHoveringEdge = false
        offsetY = 0
    }

    private func scheduleAutoFade() {
        fadeTask?.cancel()
        fadeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            self?.isActivelyScrolling = false
        }
    }
}

public struct FormaMicroScrollIndicator: View {
    @Bindable private var state: PopoverScrollIndicatorState
    private let style: PopoverScrollbarStyle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(state: PopoverScrollIndicatorState, style: PopoverScrollbarStyle) {
        self.state = state
        self.style = style
    }

    public var body: some View {
        if style == .microCapsule && state.hasOverflow {
            GeometryReader { proxy in
                let trackH = max(proxy.size.height - 8, 24)
                let (thumbH, thumbY) = state.thumbGeometry(in: trackH)

                ZStack(alignment: .topTrailing) {
                    Color.clear
                        .frame(width: 10, height: proxy.size.height)
                        .contentShape(Rectangle())
                        .onHover { hovering in
                            state.isHoveringEdge = hovering
                        }

                    Capsule(style: .continuous)
                        .fill(Color.primary.opacity(state.isHoveringEdge ? 0.48 : 0.34))
                        .frame(width: state.isHoveringEdge ? 3.5 : 2.5, height: thumbH)
                        .padding(.top, 4 + thumbY)
                        .padding(.trailing, 1.5)
                        .opacity(state.isIndicatorVisible ? 1.0 : 0.0)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: state.isIndicatorVisible)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: state.isHoveringEdge)
                        .allowsHitTesting(false)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }
        }
    }
}

/// Forces the enclosing AppKit `NSScrollView` to suppress legacy mouse-mode vertical/horizontal scrollers,
/// preventing macOS from rendering a thick legacy scrollbar alongside or over `FormaMicroScrollIndicator`.
public struct FormaScrollViewScrollerHider: NSViewRepresentable {
    public init() {}

    public func makeNSView(context: Context) -> ScrollerHidingAnchorView {
        ScrollerHidingAnchorView(frame: .zero)
    }

    public func updateNSView(_ nsView: ScrollerHidingAnchorView, context: Context) {
        nsView.enforceHiddenScrollers()
    }

    private struct ScrollerObserverBox: @unchecked Sendable {
        var token: NSObjectProtocol?
    }

    @MainActor
    public final class ScrollerHidingAnchorView: NSView {
        private let observerLock = OSAllocatedUnfairLock(initialState: ScrollerObserverBox())

        public override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            isHidden = true
            installScrollerStyleObserver()
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            nil
        }

        deinit {
            let box = observerLock.withLock { current -> ScrollerObserverBox in
                let existing = current
                current.token = nil
                return existing
            }
            if let token = box.token {
                NotificationCenter.default.removeObserver(token)
            }
        }

        public override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        public override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            enforceHiddenScrollers()
            scheduleDeferredEnforcement()
        }

        public override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            enforceHiddenScrollers()
            scheduleDeferredEnforcement()
        }

        public override func layout() {
            super.layout()
            enforceHiddenScrollers()
        }

        public func enforceHiddenScrollers() {
            guard let scrollView = locateEnclosingScrollView() else { return }
            Self.hideScrollers(on: scrollView)
        }

        public static func hideScrollers(on scrollView: NSScrollView) {
            if scrollView.scrollerStyle != .overlay {
                scrollView.scrollerStyle = .overlay
            }
            if scrollView.hasVerticalScroller {
                scrollView.hasVerticalScroller = false
            }
            if scrollView.hasHorizontalScroller {
                scrollView.hasHorizontalScroller = false
            }
            scrollView.autohidesScrollers = true
            if let verticalScroller = scrollView.verticalScroller {
                verticalScroller.isHidden = true
                verticalScroller.alphaValue = 0
            }
            if let horizontalScroller = scrollView.horizontalScroller {
                horizontalScroller.isHidden = true
                horizontalScroller.alphaValue = 0
            }
        }

        private func locateEnclosingScrollView() -> NSScrollView? {
            if let direct = enclosingScrollView {
                return direct
            }
            var cursor = superview
            while let current = cursor {
                if let scrollView = current as? NSScrollView {
                    return scrollView
                }
                cursor = current.superview
            }
            return nil
        }

        private func scheduleDeferredEnforcement() {
            DispatchQueue.main.async { [weak self] in
                self?.enforceHiddenScrollers()
            }
        }

        private func installScrollerStyleObserver() {
            let token = NotificationCenter.default.addObserver(
                forName: NSScroller.preferredScrollerStyleDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.enforceHiddenScrollers()
                }
            }
            observerLock.withLockUnchecked { $0.token = token }
        }
    }
}

public enum MenuBarLayoutStyle: String, CaseIterable, Identifiable, Sendable {
    case controlCenter
    case compactCards
    case minimalStream

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .controlCenter:
            return "方案 A"
        case .compactCards:
            return "方案 B"
        case .minimalStream:
            return "方案 C"
        }
    }

    public var fullTitle: String {
        switch self {
        case .controlCenter:
            return "方案 A：原生控制中心风"
        case .compactCards:
            return "方案 B：紧凑分组卡片风"
        case .minimalStream:
            return "方案 C：极简信息流风"
        }
    }

    public var styleDescription: String {
        switch self {
        case .controlCenter:
            return "大圆角 Liquid Glass / 磨砂磁贴 + Bento 分块，贴近系统 Control Center 手感"
        case .compactCards:
            return "12pt 紧凑圆角分组卡片 + 结构化键值列表，同屏信息密度更高"
        case .minimalStream:
            return "去套盒轻量信息流 + 细分割线与胶囊标签，视觉干扰最低"
        }
    }

    public var popoverWidth: CGFloat {
        switch self {
        case .controlCenter:
            return 356
        case .compactCards:
            return 332
        case .minimalStream:
            return 316
        }
    }
}

public enum FormaModuleAccent: String, Sendable {
    case display
    case audio
    case thermal
    case system
    case scenes
    case neutral
}

public enum FormaPopoverVisualStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case translucentTint
    case seamlessControlCenter
    case softTintedGlass

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .translucentTint:
            return "方案 A"
        case .seamlessControlCenter:
            return "方案 B"
        case .softTintedGlass:
            return "方案 C"
        }
    }

    public var fullTitle: String {
        switch self {
        case .translucentTint:
            return "方案 A：原生通透玻璃 · 淡彩功能色"
        case .seamlessControlCenter:
            return "方案 B：Control Center 无缝融合层"
        case .softTintedGlass:
            return "方案 C：柔雾分层玻璃 · 轻色相染色"
        }
    }

    public var styleDescription: String {
        switch self {
        case .translucentTint:
            return "去掉双层玻璃发白，通透半透明层次面融入底板，搭配柔和语义色区分显示/音频/温控/系统模块。"
        case .seamlessControlCenter:
            return "卡片近乎无缝融入顶层玻璃底板，仅靠极细内描边与微弱明暗差分层，由滑块与激活控件承担色彩锚点。"
        case .softTintedGlass:
            return "每个功能模块自带 4–6% 低饱和微色相底雾与高辨识度语义控件，功能分区一眼可辨。"
        }
    }

    public func accentColor(for module: FormaModuleAccent, colorScheme: ColorScheme) -> Color {
        // Strictly use SwiftUI dynamic system colors so macOS Light/Dark and
        // Accessibility "Increase Contrast" automatically resolve high-contrast variants.
        switch module {
        case .display:
            return .orange
        case .audio:
            return .blue
        case .thermal:
            return .teal
        case .system:
            return .indigo
        case .scenes:
            return .purple
        case .neutral:
            return .accentColor
        }
    }

    public func thermalAccent(
        utilizationRatio: Double,
        pressure: SystemThermalPressure,
        colorScheme: ColorScheme
    ) -> Color {
        let clamped = min(max(utilizationRatio.isFinite ? utilizationRatio : 0.0, 0.0), 1.0)
        if pressure == .serious || pressure == .critical || clamped >= 0.75 {
            return .red
        }
        if pressure == .fair || clamped >= 0.45 {
            return .orange
        }
        return .teal
    }

    public func subItemBackground(
        colorScheme: ColorScheme,
        reduceTransparency: Bool = false
    ) -> Color {
        if reduceTransparency {
            return colorScheme == .dark
                ? Color.white.opacity(0.14)
                : Color.black.opacity(0.09)
        }
        switch self {
        case .translucentTint:
            return colorScheme == .dark
                ? Color.white.opacity(0.065)
                : Color.black.opacity(0.048)
        case .seamlessControlCenter:
            return colorScheme == .dark
                ? Color.white.opacity(0.055)
                : Color.black.opacity(0.042)
        case .softTintedGlass:
            return colorScheme == .dark
                ? Color.white.opacity(0.07)
                : Color.black.opacity(0.045)
        }
    }

    public func neutralSelectedBackground(
        colorScheme: ColorScheme,
        reduceTransparency: Bool = false
    ) -> Color {
        if reduceTransparency {
            return colorScheme == .dark
                ? Color.white.opacity(0.26)
                : Color.black.opacity(0.18)
        }
        return colorScheme == .dark
            ? Color.white.opacity(0.18)
            : Color.black.opacity(0.11)
    }

    public func neutralSelectedBorder(
        colorScheme: ColorScheme,
        increasedContrast: Bool = false
    ) -> Color {
        if increasedContrast {
            return Color.primary.opacity(0.42)
        }
        return colorScheme == .dark
            ? Color.white.opacity(0.20)
            : Color.black.opacity(0.14)
    }

    public func cardFill(
        for module: FormaModuleAccent,
        colorScheme: ColorScheme,
        reduceTransparency: Bool = false
    ) -> Color {
        if reduceTransparency {
            return Color(nsColor: .controlBackgroundColor)
        }
        switch self {
        case .translucentTint:
            return colorScheme == .dark
                ? Color.white.opacity(0.075)
                : Color.white.opacity(0.34)
        case .seamlessControlCenter:
            return colorScheme == .dark
                ? Color.white.opacity(0.04)
                : Color.black.opacity(0.032)
        case .softTintedGlass:
            return colorScheme == .dark
                ? Color.white.opacity(0.055)
                : Color.white.opacity(0.28)
        }
    }

    public func cardTintOverlay(
        for module: FormaModuleAccent,
        colorScheme: ColorScheme,
        reduceTransparency: Bool = false
    ) -> Color {
        guard self == .softTintedGlass, module != .neutral, !reduceTransparency else {
            return .clear
        }
        let base = accentColor(for: module, colorScheme: colorScheme)
        return base.opacity(colorScheme == .dark ? 0.075 : 0.052)
    }

    public func cardStroke(
        for module: FormaModuleAccent,
        colorScheme: ColorScheme,
        reduceTransparency: Bool = false,
        increasedContrast: Bool = false
    ) -> Color {
        if increasedContrast {
            return Color.primary.opacity(0.36)
        }
        if reduceTransparency {
            return Color.primary.opacity(0.20)
        }
        switch self {
        case .translucentTint:
            return colorScheme == .dark
                ? Color.white.opacity(0.12)
                : Color.black.opacity(0.075)
        case .seamlessControlCenter:
            return colorScheme == .dark
                ? Color.white.opacity(0.10)
                : Color.black.opacity(0.085)
        case .softTintedGlass:
            if module == .neutral {
                return colorScheme == .dark
                    ? Color.white.opacity(0.12)
                    : Color.black.opacity(0.08)
            }
            let base = accentColor(for: module, colorScheme: colorScheme)
            return base.opacity(colorScheme == .dark ? 0.24 : 0.18)
        }
    }
}

/// Custom button style providing native tactile press feedback for plain custom controls.
public struct FormaPressableButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.74 : 1.0)
            .scaleEffect((configuration.isPressed && !reduceMotion) ? 0.98 : 1.0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: configuration.isPressed)
    }
}

public enum FormaSurfaceKind: Sendable {
    case controlCenterTile
    case compactCard
    case subtleCapsule
}

public struct FormaSurfaceModifier: ViewModifier {
    private let kind: FormaSurfaceKind
    private let cornerRadius: CGFloat
    private let visualStyle: FormaPopoverVisualStyle
    private let accent: FormaModuleAccent

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public init(
        kind: FormaSurfaceKind,
        cornerRadius: CGFloat,
        visualStyle: FormaPopoverVisualStyle = .translucentTint,
        accent: FormaModuleAccent = .neutral
    ) {
        self.kind = kind
        self.cornerRadius = cornerRadius
        self.visualStyle = visualStyle
        self.accent = accent
    }

    public func body(content: Content) -> some View {
        let increasedContrast = (colorSchemeContrast == .increased)
        let strokeWidth: CGFloat = (increasedContrast || reduceTransparency) ? 1.0 : 0.6

        switch kind {
        case .controlCenterTile:
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            let fill = visualStyle.cardFill(
                for: accent,
                colorScheme: colorScheme,
                reduceTransparency: reduceTransparency
            )
            let tintOverlay = visualStyle.cardTintOverlay(
                for: accent,
                colorScheme: colorScheme,
                reduceTransparency: reduceTransparency
            )
            let stroke = visualStyle.cardStroke(
                for: accent,
                colorScheme: colorScheme,
                reduceTransparency: reduceTransparency,
                increasedContrast: increasedContrast
            )

            content
                .background(fill, in: shape)
                .background(tintOverlay, in: shape)
                .overlay(
                    shape.strokeBorder(stroke, lineWidth: strokeWidth)
                )

        case .compactCard:
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            let fill = reduceTransparency
                ? Color(nsColor: .controlBackgroundColor)
                : (colorScheme == .dark
                    ? Color(nsColor: .controlBackgroundColor).opacity(0.45)
                    : Color(nsColor: .controlBackgroundColor).opacity(0.68))
            let tintOverlay = visualStyle.cardTintOverlay(
                for: accent,
                colorScheme: colorScheme,
                reduceTransparency: reduceTransparency
            )
            let stroke: Color = {
                if increasedContrast { return Color.primary.opacity(0.36) }
                if reduceTransparency { return Color.primary.opacity(0.20) }
                return colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.08)
            }()

            content
                .background(fill, in: shape)
                .background(tintOverlay, in: shape)
                .overlay(
                    shape.strokeBorder(stroke, lineWidth: strokeWidth)
                )

        case .subtleCapsule:
            let fill = reduceTransparency
                ? Color(nsColor: .controlBackgroundColor)
                : (colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.055))
            let stroke: Color = {
                if increasedContrast { return Color.primary.opacity(0.36) }
                if reduceTransparency { return Color.primary.opacity(0.20) }
                return colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.08)
            }()

            content
                .background(fill, in: Capsule())
                .overlay(
                    Capsule().strokeBorder(stroke, lineWidth: strokeWidth)
                )
        }
    }
}

public extension View {
    func formaSurface(
        _ kind: FormaSurfaceKind,
        cornerRadius: CGFloat = 14,
        visualStyle: FormaPopoverVisualStyle = .translucentTint,
        accent: FormaModuleAccent = .neutral
    ) -> some View {
        modifier(
            FormaSurfaceModifier(
                kind: kind,
                cornerRadius: cornerRadius,
                visualStyle: visualStyle,
                accent: accent
            )
        )
    }
}

public struct FormaThermalProgressBar: View {
    private let progress: Double
    private let pressure: SystemThermalPressure
    private let visualStyle: FormaPopoverVisualStyle
    private let height: CGFloat
    private let accessibilityLabelText: String
    private let accessibilityValueText: String?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        progress: Double,
        pressure: SystemThermalPressure = .nominal,
        visualStyle: FormaPopoverVisualStyle = .translucentTint,
        height: CGFloat = 6,
        accessibilityLabel: String = "风扇负载",
        accessibilityValue: String? = nil
    ) {
        self.progress = min(max(progress.isFinite ? progress : 0.0, 0.0), 1.0)
        self.pressure = pressure
        self.visualStyle = visualStyle
        self.height = height
        self.accessibilityLabelText = accessibilityLabel
        self.accessibilityValueText = accessibilityValue
    }

    public var body: some View {
        let highContrast = (colorSchemeContrast == .increased || reduceTransparency)
        let activeColor = visualStyle.thermalAccent(
            utilizationRatio: progress,
            pressure: pressure,
            colorScheme: colorScheme
        )
        let trackColor: Color = {
            if highContrast {
                return colorScheme == .dark ? Color.white.opacity(0.24) : Color.black.opacity(0.20)
            }
            return colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.10)
        }()
        let resolvedAccessibilityValue = accessibilityValueText ?? "\(Int((progress * 100).rounded()))%"

        GeometryReader { proxy in
            let width = max(proxy.size.width, 0)
            let rawFill = width * progress
            let fillWidth: CGFloat = progress <= 0.005 ? 0 : min(width, max(height, rawFill))

            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(trackColor)

                if fillWidth > 0 {
                    Capsule(style: .continuous)
                        .fill(activeColor.opacity(highContrast ? 1.0 : (colorScheme == .dark ? 0.92 : 0.88)))
                        .frame(width: fillWidth, height: height)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: progress)
                }
            }
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(
                        highContrast ? Color.primary.opacity(0.32) : Color.clear,
                        lineWidth: 0.6
                    )
            )
        }
        .frame(height: height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabelText)
        .accessibilityValue(resolvedAccessibilityValue)
    }
}

public struct FormaGlassContainer<Content: View>: View {
    private let spacing: CGFloat
    private let content: Content

    public init(spacing: CGFloat = 10, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    public var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
    }
}

public struct StatusPill: View {
    public enum Tone: Sendable {
        case positive
        case warning
        case neutral
    }

    private let text: String
    private let tone: Tone

    public init(_ text: String, tone: Tone = .neutral) {
        self.text = text
        self.tone = tone
    }

    private var foregroundColor: Color {
        switch tone {
        case .positive:
            return .green
        case .warning:
            return .orange
        case .neutral:
            return .secondary
        }
    }

    private var backgroundColor: Color {
        switch tone {
        case .positive:
            return Color.green.opacity(0.14)
        case .warning:
            return Color.orange.opacity(0.14)
        case .neutral:
            return Color.secondary.opacity(0.12)
        }
    }

    public var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(backgroundColor, in: Capsule())
    }
}
