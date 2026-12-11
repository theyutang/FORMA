import AppKit
import Observation
import os
import SwiftUI

public enum FormaSliderStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case controlCenterFullCapsule
    case slimLiquidTrack

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .controlCenterFullCapsule:
            return "控制中心饱满液态胶囊（默认）"
        case .slimLiquidTrack:
            return "纤薄精致液态轨道胶囊"
        }
    }

    public var fullTitle: String {
        switch self {
        case .controlCenterFullCapsule:
            return "控制中心饱满液态胶囊（内嵌图标 + 细高光）"
        case .slimLiquidTrack:
            return "纤薄精致液态轨道胶囊"
        }
    }

    public var styleDescription: String {
        switch self {
        case .controlCenterFullCapsule:
            return "复刻 macOS 原生控制中心饱满液态胶囊，内嵌动态对比度前置图标与柔和顶部高光，彻底消除 NSSlider 点击轨道瞬移闪跳。"
        case .slimLiquidTrack:
            return "纤薄连续液态轨道搭配圆润悬浮玻璃滑块，视觉更轻盈紧凑，同样支持平滑跟手拖拽与零闪现定位。"
        }
    }
}

public enum FormaLiquidSliderMath {
    public static func normalizedProgress(
        for value: Double,
        in range: ClosedRange<Double>
    ) -> Double {
        let span = range.upperBound - range.lowerBound
        guard span.isFinite, span > 0, value.isFinite else {
            return 0.0
        }
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        return min(max((clamped - range.lowerBound) / span, 0.0), 1.0)
    }

    public static func value(
        forLocationX locationX: CGFloat,
        trackWidth: CGFloat,
        in range: ClosedRange<Double>
    ) -> Double {
        let span = range.upperBound - range.lowerBound
        guard span.isFinite, span > 0, trackWidth.isFinite, trackWidth > 0, locationX.isFinite else {
            return range.lowerBound
        }
        let normalized = min(max(Double(locationX / trackWidth), 0.0), 1.0)
        let mapped = range.lowerBound + normalized * span
        return min(max(mapped, range.lowerBound), range.upperBound)
    }
}

/// Pure `@Observable` drag tracker owned by `FormaAppState` (zero SwiftUI state macros required).
/// Guarantees 1:1 `onEditingChanged(true)` / `onEditingChanged(false)` pairing across disable, ID swap, disappear, and app focus loss.
private struct SliderObserverBox: @unchecked Sendable {
    var resignActiveObserver: NSObjectProtocol?
}

@Observable
@MainActor
public final class SliderInteractionTracker {
    private var activeReleaseCallbacks: [String: () -> Void] = [:]
    @ObservationIgnored private nonisolated let notificationCenter: NotificationCenter
    @ObservationIgnored private nonisolated let observerBox = OSAllocatedUnfairLock(initialState: SliderObserverBox())

    public init(notificationCenter: NotificationCenter = .default) {
        self.notificationCenter = notificationCenter
        let obs = notificationCenter.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.cancelAll()
            }
        }
        self.observerBox.withLockUnchecked { $0.resignActiveObserver = obs }
    }

    deinit {
        let obs = observerBox.withLockUnchecked { state -> NSObjectProtocol? in
            let current = state.resignActiveObserver
            state.resignActiveObserver = nil
            return current
        }
        if let obs {
            notificationCenter.removeObserver(obs)
        }
    }

    public func isDragging(_ id: String) -> Bool {
        activeReleaseCallbacks[id] != nil
    }

    /// Marks `id` as dragging, registers its paired release callback, and returns `true` only on the rising edge (`false -> true`).
    @discardableResult
    public func beginIfNeeded(
        _ id: String,
        onRelease: @escaping () -> Void = {}
    ) -> Bool {
        guard activeReleaseCallbacks[id] == nil else {
            return false
        }
        activeReleaseCallbacks[id] = onRelease
        return true
    }

    /// Clears dragging state for `id`, invokes its registered release callback once, and returns `true` on the falling edge (`true -> false`).
    @discardableResult
    public func endIfNeeded(_ id: String) -> Bool {
        guard let callback = activeReleaseCallbacks.removeValue(forKey: id) else {
            return false
        }
        callback()
        return true
    }

    /// Releases all active slider drags and invokes each paired release callback (re-entrancy safe).
    public func cancelAll() {
        guard !activeReleaseCallbacks.isEmpty else { return }
        let callbacks = Array(activeReleaseCallbacks.values)
        activeReleaseCallbacks.removeAll()
        for callback in callbacks {
            callback()
        }
    }
}

public struct FormaLiquidSlider: View {
    public enum Size: Sendable {
        case regular
        case compact

        var fullCapsuleHeight: CGFloat {
            switch self {
            case .regular:
                return 26
            case .compact:
                return 20
            }
        }

        var slimTrackHeight: CGFloat {
            switch self {
            case .regular:
                return 7
            case .compact:
                return 5.5
            }
        }

        var slimThumbSize: CGFloat {
            switch self {
            case .regular:
                return 15
            case .compact:
                return 12.5
            }
        }

        var embeddedIconSize: CGFloat {
            switch self {
            case .regular:
                return 12.5
            case .compact:
                return 10.5
            }
        }
    }

    private let id: String
    private let value: Binding<Double>
    private let range: ClosedRange<Double>
    private let style: FormaSliderStyle
    private let size: Size
    private let leadingSymbol: String?
    private let trailingSymbol: String?
    private let accentTint: Color?
    private let isMuted: Bool
    private let tracker: SliderInteractionTracker
    private let onEditingChanged: (Bool) -> Void

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        id: String,
        value: Binding<Double>,
        in range: ClosedRange<Double> = 0.0...1.0,
        style: FormaSliderStyle,
        size: Size = .regular,
        leadingSymbol: String? = nil,
        trailingSymbol: String? = nil,
        accentTint: Color? = nil,
        isMuted: Bool = false,
        tracker: SliderInteractionTracker,
        onEditingChanged: @escaping (Bool) -> Void = { _ in }
    ) {
        self.id = id
        self.value = value
        self.range = range
        self.style = style
        self.size = size
        self.leadingSymbol = leadingSymbol
        self.trailingSymbol = trailingSymbol
        self.accentTint = accentTint
        self.isMuted = isMuted
        self.tracker = tracker
        self.onEditingChanged = onEditingChanged
    }

    public var body: some View {
        let progress = FormaLiquidSliderMath.normalizedProgress(for: value.wrappedValue, in: range)
        let activelyDragging = tracker.isDragging(id)

        Group {
            switch style {
            case .controlCenterFullCapsule:
                fullCapsuleBody(progress: progress, isDragging: activelyDragging)
            case .slimLiquidTrack:
                slimTrackBody(progress: progress, isDragging: activelyDragging)
            }
        }
        .opacity(isEnabled ? 1.0 : 0.45)
        .accessibilityElement(children: .ignore)
        .accessibilityValue(isMuted ? "已静音" : "\(Int((progress * 100).rounded()))%")
        .accessibilityAdjustableAction { direction in
            guard isEnabled else { return }
            let span = range.upperBound - range.lowerBound
            guard span > 0 else { return }
            let step = span * 0.05
            let delta = (direction == .increment) ? step : -step
            let nextValue = min(max(value.wrappedValue + delta, range.lowerBound), range.upperBound)
            onEditingChanged(true)
            value.wrappedValue = nextValue
            onEditingChanged(false)
        }
        .onChange(of: isEnabled) { _, nextEnabled in
            if !nextEnabled {
                _ = tracker.endIfNeeded(id)
            }
        }
        .onChange(of: id) { oldID, _ in
            _ = tracker.endIfNeeded(oldID)
        }
        .onDisappear {
            _ = tracker.endIfNeeded(id)
        }
    }

    // MARK: - Style 1: Control Center Full Liquid Capsule

    private func fullCapsuleBody(progress: Double, isDragging: Bool) -> some View {
        let barHeight = size.fullCapsuleHeight

        return GeometryReader { proxy in
            let rawTrackWidth = proxy.size.width
            let layoutWidth = max(rawTrackWidth, 0)
            let rawFillWidth = layoutWidth * progress
            let visibleFillWidth: CGFloat = (progress <= 0.002 || layoutWidth <= 0)
                ? 0
                : max(min(barHeight * 0.48, layoutWidth), rawFillWidth)

            let highContrast = (colorSchemeContrast == .increased || reduceTransparency)
            let fillColor: Color = {
                let opacity = highContrast ? 1.0 : (colorScheme == .dark ? 0.90 : 0.88)
                if isMuted {
                    return Color.orange.opacity(opacity)
                }
                if let accentTint {
                    return accentTint.opacity(opacity)
                }
                return colorScheme == .dark
                    ? Color.white.opacity(highContrast ? 1.0 : 0.88)
                    : Color.accentColor.opacity(opacity)
            }()

            let iconCoveredByFill = visibleFillWidth >= (size == .regular ? 22 : 18)
            let embeddedIconColor: Color = {
                if !iconCoveredByFill {
                    return Color.primary.opacity(highContrast ? 0.92 : 0.74)
                }
                if isMuted || accentTint != nil || colorScheme == .light {
                    return Color.white.opacity(0.98)
                }
                return Color.black.opacity(0.84)
            }()

            let trackFillColor: Color = {
                if highContrast {
                    return colorScheme == .dark ? Color.white.opacity(0.24) : Color.black.opacity(0.20)
                }
                return colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.11)
            }()

            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(trackFillColor)

                if visibleFillWidth > 0 {
                    Rectangle()
                        .fill(fillColor)
                        .frame(width: visibleFillWidth, height: barHeight)
                        .overlay(alignment: .top) {
                            Rectangle()
                                .fill(Color.white.opacity(colorScheme == .dark ? 0.28 : 0.36))
                                .frame(height: 0.75)
                        }
                        .shadow(
                            color: Color.black.opacity(colorScheme == .dark ? 0.20 : 0.12),
                            radius: 2.0,
                            x: 1,
                            y: 0
                        )
                        .animation(
                            reduceMotion
                                ? nil
                                : (isDragging
                                    ? .interactiveSpring(response: 0.07, dampingFraction: 0.96)
                                    : .interactiveSpring(response: 0.18, dampingFraction: 0.90)),
                            value: progress
                        )
                }

                if let leadingSymbol {
                    Image(systemName: leadingSymbol)
                        .font(.system(size: size.embeddedIconSize, weight: .semibold))
                        .foregroundStyle(embeddedIconColor)
                        .padding(.leading, size == .regular ? 9 : 7)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: layoutWidth, height: barHeight)
            .clipShape(Capsule(style: .continuous))
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(
                        Color.primary.opacity(
                            highContrast
                                ? 0.38
                                : (isDragging ? 0.24 : (colorScheme == .light ? 0.14 : 0.12))
                        ),
                        lineWidth: highContrast ? 1.0 : 0.6
                    )
            )
            .scaleEffect(y: (!reduceMotion && isDragging) ? 1.03 : 1.0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isDragging)
            .contentShape(Rectangle())
            .gesture(makeDragGesture(trackWidth: rawTrackWidth))
        }
        .frame(height: barHeight)
    }

    // MARK: - Style 2: Slim Liquid Track Capsule

    private func slimTrackBody(progress: Double, isDragging: Bool) -> some View {
        let trackH = size.slimTrackHeight
        let thumbD = size.slimThumbSize
        let rowH = max(thumbD + 4, 18)

        return HStack(spacing: 7) {
            if let leadingSymbol {
                Image(systemName: leadingSymbol)
                    .font(.system(size: size.embeddedIconSize - 1, weight: .medium))
                    .foregroundStyle(isMuted ? Color.orange : Color.secondary)
                    .frame(width: 14)
            }

            GeometryReader { proxy in
                let rawTrackWidth = proxy.size.width
                let layoutWidth = max(rawTrackWidth, 0)
                let fillWidth = max(0, layoutWidth * progress)
                let usableThumbSpan = max(0, layoutWidth - thumbD)
                let thumbX = usableThumbSpan * progress

                let activeFill: Color = {
                    if isMuted { return .orange }
                    if let accentTint { return accentTint }
                    return Color.accentColor
                }()

                let highContrast = (colorSchemeContrast == .increased || reduceTransparency)
                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(
                            highContrast
                                ? (colorScheme == .dark ? Color.white.opacity(0.28) : Color.black.opacity(0.24))
                                : (colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.13))
                        )
                        .frame(height: trackH)

                    if fillWidth > 0 && layoutWidth > 0 {
                        Capsule(style: .continuous)
                            .fill(activeFill)
                            .frame(width: min(max(trackH, fillWidth), layoutWidth), height: trackH)
                    }

                    if layoutWidth >= thumbD {
                        Circle()
                            .fill(Color.white)
                            .frame(width: thumbD, height: thumbD)
                            .shadow(color: .black.opacity(0.22), radius: isDragging ? 3.5 : 2.0, y: 1)
                            .overlay(
                                Circle()
                                    .strokeBorder(Color.black.opacity(0.10), lineWidth: 0.5)
                            )
                            .scaleEffect((!reduceMotion && isDragging) ? 1.08 : 1.0)
                            .offset(x: thumbX)
                    }
                }
                .frame(width: layoutWidth, height: rowH)
                .animation(
                    reduceMotion
                        ? nil
                        : (isDragging
                            ? .interactiveSpring(response: 0.07, dampingFraction: 0.96)
                            : .interactiveSpring(response: 0.18, dampingFraction: 0.90)),
                    value: progress
                )
                .contentShape(Rectangle())
                .gesture(makeDragGesture(trackWidth: rawTrackWidth))
            }
            .frame(height: rowH)

            if let trailingSymbol {
                Image(systemName: trailingSymbol)
                    .font(.system(size: size.embeddedIconSize - 1, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 14)
            }
        }
    }

    private func makeDragGesture(trackWidth: CGFloat) -> some Gesture {
        let capturedID = id
        let capturedOnEditingChanged = onEditingChanged

        return DragGesture(minimumDistance: 0)
            .onChanged { gesture in
                guard isEnabled, trackWidth.isFinite, trackWidth > 0 else {
                    return
                }
                if tracker.beginIfNeeded(capturedID, onRelease: { capturedOnEditingChanged(false) }) {
                    capturedOnEditingChanged(true)
                }
                let nextVal = FormaLiquidSliderMath.value(
                    forLocationX: gesture.location.x,
                    trackWidth: trackWidth,
                    in: range
                )
                value.wrappedValue = nextVal
            }
            .onEnded { gesture in
                // P1-3: Unconditionally pair-release editing state FIRST, then conditionally commit value if valid
                _ = tracker.endIfNeeded(capturedID)
                if isEnabled, trackWidth.isFinite, trackWidth > 0 {
                    let finalVal = FormaLiquidSliderMath.value(
                        forLocationX: gesture.location.x,
                        trackWidth: trackWidth,
                        in: range
                    )
                    value.wrappedValue = finalVal
                }
            }
    }
}
