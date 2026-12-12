import AppKit
import CoreGraphics
import FormaCore
import Observation
import SwiftUI

@Observable
@MainActor
final class DisplayOSDViewModel {
    var style: DisplayOSDStyle = .liquidGlassCapsule
    var displayName: String = "外接显示器"
    var contextHint: String? = nil
    var kind: DisplayOSDPreviewKind = .brightness(0.75)

    var isBrightnessKind: Bool {
        if case .brightness = kind {
            return true
        }
        return false
    }

    var normalizedValue: Double {
        switch kind {
        case let .brightness(value):
            return min(max(value, 0.0), 1.0)
        case let .volume(value):
            return min(max(value, 0.0), 1.0)
        case let .muted(isMuted):
            return isMuted ? 0.0 : 0.5
        }
    }

    var isMutedState: Bool {
        if case let .muted(muted) = kind {
            return muted
        }
        if case let .volume(value) = kind {
            return value <= 0.001
        }
        return false
    }
}

struct DisplayOSDContentView: View {
    @Bindable var model: DisplayOSDViewModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isHighContrast: Bool {
        colorSchemeContrast == .increased || reduceTransparency
    }

    private var osdPrimaryForeground: Color {
        if isHighContrast {
            return colorScheme == .dark ? Color.white : Color.black
        }
        return colorScheme == .dark ? Color.white.opacity(0.92) : Color.primary.opacity(0.84)
    }

    private var osdMutedIconForeground: Color {
        if isHighContrast {
            return colorScheme == .dark ? Color.white.opacity(0.82) : Color.black.opacity(0.74)
        }
        return Color.secondary
    }

    private var trackBackgroundColor: Color {
        if isHighContrast {
            return colorScheme == .dark ? Color.white.opacity(0.28) : Color.black.opacity(0.22)
        }
        return colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.12)
    }

    var body: some View {
        switch model.style {
        case .liquidGlassCapsule:
            liquidGlassCapsuleHUD
        case .classicCenteredHUD:
            classicCenteredSquareHUD
        }
    }

    private var liquidGlassCapsuleHUD: some View {
        let hasHint = (model.contextHint != nil)

        return HStack(spacing: 12) {
            smoothOSDIcon(size: 17, frameSize: 22)

            VStack(alignment: .leading, spacing: 4) {
                if let hint = model.contextHint {
                    Text(hint)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color.secondary)
                        .lineLimit(1)
                }

                GeometryReader { proxy in
                    let effectiveProgress = model.isMutedState ? 0.0 : model.normalizedValue
                    let fillWidth = max(0, proxy.size.width * effectiveProgress)

                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(trackBackgroundColor)
                        Capsule()
                            .fill(osdPrimaryForeground)
                            .frame(width: fillWidth)
                            .animation(
                                reduceMotion ? nil : .interactiveSpring(response: 0.16, dampingFraction: 0.9),
                                value: effectiveProgress
                            )
                    }
                }
                .frame(height: 6)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, hasHint ? 10 : 11)
        .frame(width: hasHint ? 248 : 228, height: hasHint ? 50 : 42)
        .modifier(OSDGlassSurfaceModifier(isCapsule: true, cornerRadius: hasHint ? 25 : 21))
        .shadow(
            color: .black.opacity(colorScheme == .dark ? 0.30 : 0.14),
            radius: 14,
            y: 5
        )
        .padding(18)
    }

    private var classicCenteredSquareHUD: some View {
        let effectiveProgress = model.isMutedState ? 0.0 : model.normalizedValue

        return VStack(spacing: 16) {
            Spacer(minLength: 8)

            smoothOSDIcon(size: 54, frameSize: 68)

            if let hint = model.contextHint {
                Text(hint)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Color.secondary)
                    .lineLimit(1)
            } else {
                Spacer()
                    .frame(height: 8)
            }

            HStack(spacing: 2.5) {
                ForEach(0..<20, id: \.self) { index in
                    let segmentFill = segmentProgress(for: index, total: 20, value: effectiveProgress)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Rectangle()
                                .fill(trackBackgroundColor)
                            if segmentFill > 0 {
                                Rectangle()
                                    .fill(osdPrimaryForeground)
                                    .frame(width: geo.size.width * segmentFill)
                            }
                        }
                    }
                    .frame(height: 6.5)
                    .clipShape(RoundedRectangle(cornerRadius: 1.5, style: .continuous))
                }
            }
            .animation(
                reduceMotion ? nil : .interactiveSpring(response: 0.16, dampingFraction: 0.9),
                value: effectiveProgress
            )
            .padding(.horizontal, 16)
            .padding(.bottom, 14)
        }
        .frame(width: 192, height: 192)
        .modifier(OSDGlassSurfaceModifier(isCapsule: false, cornerRadius: 26))
        .shadow(
            color: .black.opacity(colorScheme == .dark ? 0.32 : 0.16),
            radius: 16,
            y: 7
        )
        .padding(20)
    }

    @ViewBuilder
    private func smoothOSDIcon(size: CGFloat, frameSize: CGFloat) -> some View {
        if model.isBrightnessKind {
            Image(systemName: "sun.max.fill")
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(osdPrimaryForeground)
                .rotationEffect(.degrees(reduceMotion ? 0 : model.normalizedValue * 90.0))
                .animation(
                    reduceMotion ? nil : .interactiveSpring(response: 0.20, dampingFraction: 0.88),
                    value: model.normalizedValue
                )
                .frame(width: frameSize, height: frameSize)
        } else {
            ZStack(alignment: .leading) {
                Image(systemName: "speaker.wave.3.fill", variableValue: model.normalizedValue)
                    .symbolRenderingMode(.hierarchical)
                    .font(.system(size: size, weight: .medium))
                    .foregroundStyle(osdPrimaryForeground)
                    .opacity(model.isMutedState ? 0.0 : 1.0)

                Image(systemName: "speaker.slash.fill")
                    .symbolRenderingMode(.hierarchical)
                    .font(.system(size: size, weight: .medium))
                    .foregroundStyle(osdMutedIconForeground)
                    .opacity(model.isMutedState ? 1.0 : 0.0)
            }
            .frame(width: frameSize, height: frameSize, alignment: .leading)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: model.isMutedState)
            .animation(
                reduceMotion ? nil : .interactiveSpring(response: 0.16, dampingFraction: 0.9),
                value: model.normalizedValue
            )
        }
    }

    private func segmentProgress(for index: Int, total: Int, value: Double) -> Double {
        let scaled = value * Double(total)
        let raw = scaled - Double(index)
        return min(max(raw, 0.0), 1.0)
    }
}

private struct OSDGlassSurfaceModifier: ViewModifier {
    let isCapsule: Bool
    let cornerRadius: CGFloat
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let highContrast = (colorSchemeContrast == .increased || reduceTransparency)
        let strokeColor = Color.primary.opacity(highContrast ? 0.34 : (colorScheme == .dark ? 0.16 : 0.10))
        let strokeWidth: CGFloat = highContrast ? 1.0 : 0.5

        if isCapsule {
            if reduceTransparency {
                content
                    .background(Color(nsColor: .windowBackgroundColor), in: Capsule())
                    .overlay(Capsule().strokeBorder(strokeColor, lineWidth: strokeWidth))
            } else if #available(macOS 26.0, *) {
                content
                    .glassEffect(.regular, in: Capsule())
                    .overlay(Capsule().strokeBorder(strokeColor, lineWidth: strokeWidth))
            } else {
                content
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(strokeColor, lineWidth: strokeWidth))
            }
        } else {
            let rect = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            if reduceTransparency {
                content
                    .background(Color(nsColor: .windowBackgroundColor), in: rect)
                    .overlay(rect.strokeBorder(strokeColor, lineWidth: strokeWidth))
            } else if #available(macOS 26.0, *) {
                content
                    .glassEffect(.regular, in: rect)
                    .overlay(rect.strokeBorder(strokeColor, lineWidth: strokeWidth))
            } else {
                content
                    .background(.regularMaterial, in: rect)
                    .overlay(rect.strokeBorder(strokeColor, lineWidth: strokeWidth))
            }
        }
    }
}

@MainActor
public final class DisplayOSDWindowController {
    private let viewModel = DisplayOSDViewModel()
    private var panel: NSPanel?
    private var hostingView: NSHostingView<DisplayOSDContentView>?
    private var dismissTask: Task<Void, Never>?
    private var presentationGeneration: UInt64 = 0

    public init() {}

    public func present(
        style: DisplayOSDStyle,
        kind: DisplayOSDPreviewKind,
        displayName: String,
        contextHint: String?,
        targetDisplayID: UInt32?
    ) {
        guard NSApp != nil else { return }

        presentationGeneration &+= 1
        viewModel.style = style
        viewModel.kind = kind
        viewModel.displayName = displayName
        viewModel.contextHint = contextHint

        let osdPanel = ensurePanel()
        let size = panelWindowSize(for: style, hasHint: contextHint != nil)
        let targetScreen = targetDisplayID.flatMap { SoftwareDimmingController.screen(for: $0) }
            ?? NSScreen.main
            ?? NSScreen.screens.first

        if let screen = targetScreen {
            let origin = panelOrigin(for: style, size: size, on: screen)
            osdPanel.setFrame(NSRect(origin: origin, size: size), display: true)
        }

        dismissTask?.cancel()
        if !osdPanel.isVisible || osdPanel.alphaValue < 0.98 {
            if !osdPanel.isVisible {
                osdPanel.alphaValue = 0
                osdPanel.orderFrontRegardless()
            }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                osdPanel.animator().alphaValue = 1.0
            }
        }

        let capturedGen = presentationGeneration
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1400))
            guard !Task.isCancelled else { return }
            self?.fadeOutPanel(expectedGeneration: capturedGen)
        }
    }

    public func hideImmediately() {
        presentationGeneration &+= 1
        dismissTask?.cancel()
        dismissTask = nil
        panel?.orderOut(nil)
    }

    private func ensurePanel() -> NSPanel {
        if let existing = panel {
            return existing
        }

        let content = DisplayOSDContentView(model: viewModel)
        let host = NSHostingView(rootView: content)
        let newPanel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 264, height: 78),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        // Sit one level above CGShieldingWindowLevel so OSD is never darkened by SoftwareDimmingController (Shield - 1)
        newPanel.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()) + 1)
        newPanel.collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .stationary,
            .ignoresCycle
        ]
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = false
        newPanel.ignoresMouseEvents = true
        newPanel.hidesOnDeactivate = false
        newPanel.isReleasedWhenClosed = false
        newPanel.contentView = host

        self.hostingView = host
        self.panel = newPanel
        return newPanel
    }

    private func panelWindowSize(for style: DisplayOSDStyle, hasHint: Bool) -> NSSize {
        switch style {
        case .liquidGlassCapsule:
            return hasHint ? NSSize(width: 284, height: 86) : NSSize(width: 264, height: 78)
        case .classicCenteredHUD:
            return NSSize(width: 232, height: 232)
        }
    }

    private func panelOrigin(for style: DisplayOSDStyle, size: NSSize, on screen: NSScreen) -> NSPoint {
        let visible = screen.visibleFrame
        let x = visible.midX - (size.width / 2.0)
        let y: CGFloat
        switch style {
        case .liquidGlassCapsule:
            // Kept strictly at bottom-center per user confirmation
            y = visible.minY + 52
        case .classicCenteredHUD:
            y = visible.minY + (visible.height * 0.17)
        }
        return NSPoint(x: x.rounded(), y: y.rounded())
    }

    private func fadeOutPanel(expectedGeneration: UInt64) {
        guard presentationGeneration == expectedGeneration,
              let panel, panel.isVisible
        else {
            return
        }

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.20
            panel.animator().alphaValue = 0.0
        } completionHandler: { [weak self, weak panel] in
            MainActor.assumeIsolated {
                guard let self, self.presentationGeneration == expectedGeneration else {
                    return
                }
                if panel?.alphaValue == 0.0 {
                    panel?.orderOut(nil)
                }
            }
        }
    }
}
