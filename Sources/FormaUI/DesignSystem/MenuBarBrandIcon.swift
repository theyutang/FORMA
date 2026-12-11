import AppKit
import CoreGraphics
import FormaCore
import SwiftUI

public enum MenuBarIconStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case monochromeTemplate
    case colorfulThumbnail

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .monochromeTemplate:
            return "A2 原生单色模板（默认）"
        case .colorfulThumbnail:
            return "A2 彩色精致缩略标"
        }
    }

    public var fullTitle: String {
        switch self {
        case .monochromeTemplate:
            return "A2 原生单色模板（默认，自动适配深浅色与液态玻璃顶栏）"
        case .colorfulThumbnail:
            return "A2 彩色精致缩略标"
        }
    }

    public var styleDescription: String {
        switch self {
        case .monochromeTemplate:
            return "基于 18×18pt Retina 矢量 Alpha 模板绘制 A2 液态 Bento 四宫格，随系统深/浅色壁纸与 macOS 液态玻璃顶栏自动反色。"
        case .colorfulThumbnail:
            return "保留 AppIcon 同款深海蓝灰底框、暖金渐变滑块与冰蓝/弯月方砖；搭配顶栏网速时右侧文字通过 NSColor.labelColor 独立随深浅色顶栏自动反色。"
        }
    }
}

public enum NetworkSpeedDisplayLocation: String, Codable, CaseIterable, Identifiable, Sendable {
    case popoverOnly
    case menuBarOnly
    case menuBarAndPopover

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .popoverOnly:
            return "仅弹窗显示"
        case .menuBarOnly:
            return "顶栏实时显示"
        case .menuBarAndPopover:
            return "顶栏与弹窗同时显示"
        }
    }

    public var detailDescription: String {
        switch self {
        case .popoverOnly:
            return "仅在打开菜单栏弹窗时刷新速率，关闭弹窗后保持严格 0 后台轮询。"
        case .menuBarOnly:
            return "顶栏常驻跑 1.8s 极轻量纯网卡计数器采样（零蓝牙/外接卷/SMC 扫描），弹窗内精简隐藏。"
        case .menuBarAndPopover:
            return "顶栏与弹窗同时显示实时上传/下载网速；关闭顶栏总开关后立刻恢复 0 轮询。"
        }
    }

    public var showsInMenuBar: Bool {
        switch self {
        case .menuBarOnly, .menuBarAndPopover:
            return true
        case .popoverOnly:
            return false
        }
    }

    public var showsInPopover: Bool {
        switch self {
        case .popoverOnly, .menuBarAndPopover:
            return true
        case .menuBarOnly:
            return false
        }
    }
}

public enum MenuBarNetworkSpeedStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case compactTwoLine
    case singleLineHorizontal

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .compactTwoLine:
            return "上下双行极紧凑 ↑/↓（省横宽）"
        case .singleLineHorizontal:
            return "单行横排 ↓/↑"
        }
    }

    public var styleDescription: String {
        switch self {
        case .compactTwoLine:
            return "固定 60pt 紧凑总宽，↑/↓ 箭头与单位统一靠右对齐，数值随流量自然向左延伸，与标志间留出恰到好处的呼吸空间且零抖动。"
        case .singleLineHorizontal:
            return "固定 124pt 总宽，单行并列展示下载↓与上传↑，箭头靠右、数值右对齐向左延伸，零抖动零裁切。"
        }
    }
}

public enum NetworkRateFormatter {
    /// Formats bytes/sec into a strictly bounded (<= 6 ASCII chars) menu bar string with early carry promotion:
    /// - `nil` / `NaN` / `Inf` / `< 0` -> `"—"`
    /// - `[0, 9.95 KiB)` -> `"0.0K/s" ... "9.9K/s"`
    /// - `[9.95 KiB, 999.5 KiB)` -> `"10K/s" ... "999K/s"`
    /// - `[999.5 KiB, 9.95 MiB)` -> `"1.0M/s" ... "9.9M/s"`
    /// - `[9.95 MiB, 999.5 MiB)` -> `"10M/s" ... "999M/s"`
    /// - `[999.5 MiB, 9.95 GiB)` -> `"1.0G/s" ... "9.9G/s"`
    /// - `[9.95 GiB, 999.5 GiB)` -> `"10G/s" ... "999G/s"`
    /// - `>= 999.5 GiB` -> `"999G+"`
    public static func formatMenuBarCompact(_ bytesPerSec: Double?) -> String {
        guard let bytesPerSec, bytesPerSec.isFinite, bytesPerSec >= 0 else {
            return "—"
        }
        let kib = 1_024.0
        let mib = 1_048_576.0
        let gib = 1_073_741_824.0

        if bytesPerSec >= gib * 999.5 {
            return "999G+"
        }
        if bytesPerSec >= gib * 9.95 {
            return String(format: "%.0fG/s", bytesPerSec / gib)
        }
        if bytesPerSec >= mib * 999.5 {
            return String(format: "%.1fG/s", max(bytesPerSec / gib, 1.0))
        }
        if bytesPerSec >= mib * 9.95 {
            return String(format: "%.0fM/s", bytesPerSec / mib)
        }
        if bytesPerSec >= kib * 999.5 {
            return String(format: "%.1fM/s", max(bytesPerSec / mib, 1.0))
        }
        if bytesPerSec >= kib * 9.95 {
            return String(format: "%.0fK/s", bytesPerSec / kib)
        }
        return String(format: "%.1fK/s", max(bytesPerSec / kib, 0.0))
    }
}

public enum A2BentoGeometry {
    /// Builds an exact closed two-arc crescent path `Circle(c1, r) \ Circle(c2, r)` in flipped (top-left origin) coordinates.
    public static func makeCrescentCGPath(
        outerCenter: CGPoint,
        cutCenter: CGPoint,
        radius: CGFloat
    ) -> CGPath {
        let dx = cutCenter.x - outerCenter.x
        let dy = cutCenter.y - outerCenter.y
        let d = hypot(dx, dy)
        let path = CGMutablePath()

        guard d > 0.001, d < radius * 1.99 else {
            path.addEllipse(
                in: CGRect(
                    x: outerCenter.x - radius,
                    y: outerCenter.y - radius,
                    width: radius * 2,
                    height: radius * 2
                )
            )
            return path
        }

        let midX = (outerCenter.x + cutCenter.x) * 0.5
        let midY = (outerCenter.y + cutCenter.y) * 0.5
        let halfChord = sqrt(max(0, radius * radius - (d * 0.5) * (d * 0.5)))
        let nx = -dy / d
        let ny = dx / d

        let p1 = CGPoint(x: midX + halfChord * nx, y: midY + halfChord * ny)
        let p2 = CGPoint(x: midX - halfChord * nx, y: midY - halfChord * ny)

        let a1Start = atan2(p1.y - outerCenter.y, p1.x - outerCenter.x)
        let a1End = atan2(p2.y - outerCenter.y, p2.x - outerCenter.x)
        let a2Start = atan2(p2.y - cutCenter.y, p2.x - cutCenter.x)
        let a2End = atan2(p1.y - cutCenter.y, p1.x - cutCenter.x)

        // Pick the outer arc on Circle 1 (the midpoint opposite cutCenter)
        let awayPoint = CGPoint(
            x: outerCenter.x - (dx / d) * radius,
            y: outerCenter.y - (dy / d) * radius
        )
        let awayAngle = atan2(awayPoint.y - outerCenter.y, awayPoint.x - outerCenter.x)
        let cw1 = isAngle(awayAngle, onArcFrom: a1Start, to: a1End, clockwise: true)

        // Pick the inner arc on Circle 2 (the midpoint closest to outerCenter, inside Circle 1)
        let innerPoint = CGPoint(
            x: cutCenter.x - (dx / d) * radius,
            y: cutCenter.y - (dy / d) * radius
        )
        let innerAngle = atan2(innerPoint.y - cutCenter.y, innerPoint.x - cutCenter.x)
        let cw2 = isAngle(innerAngle, onArcFrom: a2Start, to: a2End, clockwise: true)

        path.move(to: p1)
        path.addArc(center: outerCenter, radius: radius, startAngle: a1Start, endAngle: a1End, clockwise: cw1)
        path.addArc(center: cutCenter, radius: radius, startAngle: a2Start, endAngle: a2End, clockwise: cw2)
        path.closeSubpath()
        return path
    }

    private static func normalizePositiveAngle(_ angle: CGFloat) -> CGFloat {
        let twoPi = CGFloat.pi * 2.0
        var r = angle.truncatingRemainder(dividingBy: twoPi)
        if r < 0 { r += twoPi }
        return r
    }

    private static func isAngle(
        _ target: CGFloat,
        onArcFrom start: CGFloat,
        to end: CGFloat,
        clockwise: Bool
    ) -> Bool {
        // Note: in CoreGraphics, `clockwise: false` sweeps increasing angle (counter-clockwise in math coords; visual clockwise when flipped)
        let t = normalizePositiveAngle(target)
        let s = normalizePositiveAngle(start)
        let e = normalizePositiveAngle(end)
        let twoPi = CGFloat.pi * 2.0

        if !clockwise {
            // Increasing angle sweep from s -> e
            let span = normalizePositiveAngle(e - s)
            let offset = normalizePositiveAngle(t - s)
            return offset <= span
        } else {
            // Decreasing angle sweep from s -> e
            let span = normalizePositiveAngle(s - e)
            let offset = normalizePositiveAngle(s - t)
            return offset <= span && span < twoPi
        }
    }
}

@MainActor
public enum MenuBarBrandIconRenderer {
    public static let iconPointSize: CGFloat = 18
    public static let twoLineBadgeWidth: CGFloat = 60
    public static let twoLineValueSlotWidth: CGFloat = 34
    public static let singleLineBadgeWidth: CGFloat = 124
    public static let singleLineValueSlotWidth: CGFloat = 41

    private struct CacheKey: Equatable {
        let iconStyle: MenuBarIconStyle
        let showNetworkSpeed: Bool
        let speedStyle: MenuBarNetworkSpeedStyle
        let upText: String
        let downText: String
    }

    private static var lastCachedKey: CacheKey?
    private static var lastCachedImage: NSImage?
    private static var lastMultiMetricCacheKey: MultiMetricCacheKey?
    private static var lastMultiMetricCachedImage: NSImage?

    public static func availableRateSlotWidth(for style: MenuBarNetworkSpeedStyle) -> CGFloat {
        switch style {
        case .compactTwoLine:
            return twoLineValueSlotWidth
        case .singleLineHorizontal:
            return singleLineValueSlotWidth
        }
    }

    public static func measuredRateTextWidth(
        _ text: String,
        style: MenuBarNetworkSpeedStyle
    ) -> CGFloat {
        let font: NSFont = switch style {
        case .compactTwoLine:
            NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .semibold)
        case .singleLineHorizontal:
            NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        }
        return ceil(NSString(string: text).size(withAttributes: [.font: font]).width)
    }

    /// Renders an explicit `@2x` Retina snapshot evaluated under a forced `.darkAqua` or `.aqua` `NSAppearance`
    /// for Console simulated menu bar strips (so non-template `NSColor.labelColor` text inverts deterministically
    /// regardless of the host's current global system appearance).
    public static func renderSimulatedPreviewImage(
        iconStyle: MenuBarIconStyle,
        showNetworkSpeed: Bool,
        speedStyle: MenuBarNetworkSpeedStyle,
        uploadBytesPerSec: Double?,
        downloadBytesPerSec: Double?,
        isDarkMenuBar: Bool
    ) -> NSImage {
        let dynamicImage = renderStatusItemImage(
            iconStyle: iconStyle,
            showNetworkSpeed: showNetworkSpeed,
            speedStyle: speedStyle,
            uploadBytesPerSec: uploadBytesPerSec,
            downloadBytesPerSec: downloadBytesPerSec
        )
        let pointSize = dynamicImage.size
        let widthPx = max(Int(ceil(pointSize.width * 2.0)), 2)
        let heightPx = max(Int(ceil(pointSize.height * 2.0)), 2)

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: widthPx,
            pixelsHigh: heightPx,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return dynamicImage
        }
        rep.size = pointSize

        let targetAppearanceName: NSAppearance.Name = isDarkMenuBar ? .darkAqua : .aqua
        let runDraw = {
            NSGraphicsContext.saveGraphicsState()
            if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
                NSGraphicsContext.current = ctx
                if iconStyle == .monochromeTemplate {
                    // Draw template mask then tint to simulated menu bar foreground via .sourceIn
                    dynamicImage.draw(
                        in: NSRect(origin: .zero, size: pointSize),
                        from: .zero,
                        operation: .sourceOver,
                        fraction: 1.0
                    )
                    let tint = isDarkMenuBar
                        ? NSColor.white.withAlphaComponent(0.94)
                        : NSColor.black.withAlphaComponent(0.88)
                    tint.setFill()
                    NSRect(origin: .zero, size: pointSize).fill(using: .sourceIn)
                } else {
                    dynamicImage.draw(in: NSRect(origin: .zero, size: pointSize))
                }
                ctx.flushGraphics()
            }
            NSGraphicsContext.restoreGraphicsState()
        }

        if let appearance = NSAppearance(named: targetAppearanceName) {
            appearance.performAsCurrentDrawingAppearance(runDraw)
        } else {
            runDraw()
        }

        let snapshot = NSImage(size: pointSize)
        snapshot.addRepresentation(rep)
        snapshot.isTemplate = false
        return snapshot
    }

    public static func renderStatusItemImage(
        iconStyle: MenuBarIconStyle,
        showNetworkSpeed: Bool,
        speedStyle: MenuBarNetworkSpeedStyle,
        uploadBytesPerSec: Double?,
        downloadBytesPerSec: Double?
    ) -> NSImage {
        let upText = showNetworkSpeed ? NetworkRateFormatter.formatMenuBarCompact(uploadBytesPerSec) : ""
        let downText = showNetworkSpeed ? NetworkRateFormatter.formatMenuBarCompact(downloadBytesPerSec) : ""

        let key = CacheKey(
            iconStyle: iconStyle,
            showNetworkSpeed: showNetworkSpeed,
            speedStyle: speedStyle,
            upText: upText,
            downText: downText
        )
        if key == lastCachedKey, let cached = lastCachedImage {
            return cached
        }

        let totalWidth: CGFloat
        if !showNetworkSpeed {
            totalWidth = iconPointSize
        } else {
            switch speedStyle {
            case .compactTwoLine:
                totalWidth = twoLineBadgeWidth
            case .singleLineHorizontal:
                totalWidth = singleLineBadgeWidth
            }
        }

        let isTemplateMode = (iconStyle == .monochromeTemplate)
        let imageSize = NSSize(width: totalWidth, height: iconPointSize)

        let image = NSImage(size: imageSize, flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else {
                return false
            }

            switch iconStyle {
            case .monochromeTemplate:
                drawMonochromeA2Bento(in: ctx, origin: .zero, isTemplate: isTemplateMode)
            case .colorfulThumbnail:
                drawColorfulA2Bento(in: ctx, origin: .zero)
            }

            if showNetworkSpeed {
                drawNetworkRates(
                    style: speedStyle,
                    isTemplate: isTemplateMode,
                    upText: upText,
                    downText: downText,
                    totalWidth: totalWidth,
                    height: iconPointSize
                )
            }
            return true
        }

        image.isTemplate = isTemplateMode
        lastCachedKey = key
        lastCachedImage = image
        return image
    }

    // MARK: - CoreGraphics Vector Drawing (Flipped 18x18 Canvas)

    private static func drawMonochromeA2Bento(in ctx: CGContext, origin: CGPoint, isTemplate: Bool = true) {
        // When semantic alert colors turn off `isTemplate` for the composite status bar image,
        // resolve `NSColor.labelColor` dynamically so the A2 logo stays crisp white on dark menu bars
        // instead of painting pure black and vanishing into dark wallpaper/menu bars.
        let ink: NSColor = isTemplate ? .black : .labelColor

        ctx.saveGState()
        ctx.translateBy(x: origin.x, y: origin.y)

        // 1. Left full-height vertical pill slider (x: 1.5, y: 1.5, w: 6.3, h: 15.0)
        let leftRect = CGRect(x: 1.5, y: 1.5, width: 6.3, height: 15.0)
        let leftRadius: CGFloat = 2.65
        let leftPath = CGPath(roundedRect: leftRect, cornerWidth: leftRadius, cornerHeight: leftRadius, transform: nil)

        ctx.saveGState()
        ctx.addPath(leftPath)
        ctx.clip()

        // Upper recessed track
        ctx.setFillColor(ink.withAlphaComponent(0.20).cgColor)
        ctx.fill(CGRect(x: 1.5, y: 1.5, width: 6.3, height: 4.5))

        // Lower 62% warm-slider active fill (with crisp 1.1pt gap divider at y: 6.0..7.1)
        ctx.setFillColor(ink.withAlphaComponent(0.95).cgColor)
        ctx.fill(CGRect(x: 1.5, y: 7.1, width: 6.3, height: 9.4))
        ctx.restoreGState()

        // Crisp pill outline
        let strokeRect = leftRect.insetBy(dx: 0.55, dy: 0.55)
        let strokePath = CGPath(roundedRect: strokeRect, cornerWidth: 2.2, cornerHeight: 2.2, transform: nil)
        ctx.setStrokeColor(ink.withAlphaComponent(0.92).cgColor)
        ctx.setLineWidth(1.1)
        ctx.addPath(strokePath)
        ctx.strokePath()

        // 2. Top-right rounded square with glowing center orb (x: 9.4, y: 1.5, w: 7.1, h: 6.8)
        let topRightRect = CGRect(x: 9.4, y: 1.5, width: 7.1, height: 6.8)
        let trPath = CGPath(roundedRect: topRightRect, cornerWidth: 2.15, cornerHeight: 2.15, transform: nil)
        ctx.setFillColor(ink.withAlphaComponent(0.22).cgColor)
        ctx.addPath(trPath)
        ctx.fillPath()

        let trStroke = CGPath(
            roundedRect: topRightRect.insetBy(dx: 0.55, dy: 0.55),
            cornerWidth: 1.75,
            cornerHeight: 1.75,
            transform: nil
        )
        ctx.setStrokeColor(ink.withAlphaComponent(0.90).cgColor)
        ctx.setLineWidth(1.1)
        ctx.addPath(trStroke)
        ctx.strokePath()

        let orbRadius: CGFloat = 1.55
        ctx.setFillColor(ink.withAlphaComponent(1.0).cgColor)
        ctx.fillEllipse(
            in: CGRect(
                x: topRightRect.midX - orbRadius,
                y: topRightRect.midY - orbRadius,
                width: orbRadius * 2,
                height: orbRadius * 2
            )
        )

        // 3. Bottom-right rounded square with even-odd Crescent Moon cutout (x: 9.4, y: 9.7, w: 7.1, h: 6.8)
        let bottomRightRect = CGRect(x: 9.4, y: 9.7, width: 7.1, height: 6.8)
        let brCompound = CGMutablePath()
        brCompound.addRoundedRect(in: bottomRightRect, cornerWidth: 2.15, cornerHeight: 2.15)
        let crescent = A2BentoGeometry.makeCrescentCGPath(
            outerCenter: CGPoint(x: 13.25, y: 13.30),
            cutCenter: CGPoint(x: 12.20, y: 12.35),
            radius: 2.05
        )
        brCompound.addPath(crescent)

        ctx.setFillColor(ink.withAlphaComponent(0.92).cgColor)
        ctx.addPath(brCompound)
        ctx.fillPath(using: .evenOdd)

        ctx.restoreGState()
    }

    private static func drawColorfulA2Bento(in ctx: CGContext, origin: CGPoint) {
        ctx.saveGState()
        ctx.translateBy(x: origin.x, y: origin.y)
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        // 1. Outer A2 Squircle Container (x: 0.75, y: 0.75, w: 16.5, h: 16.5)
        let outerRect = CGRect(x: 0.75, y: 0.75, width: 16.5, height: 16.5)
        let outerPath = CGPath(roundedRect: outerRect, cornerWidth: 4.1, cornerHeight: 4.1, transform: nil)

        ctx.saveGState()
        ctx.addPath(outerPath)
        ctx.clip()
        if let bgGrad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                NSColor(srgbRed: 0.16, green: 0.20, blue: 0.27, alpha: 1.0).cgColor,
                NSColor(srgbRed: 0.06, green: 0.10, blue: 0.20, alpha: 1.0).cgColor
            ] as CFArray,
            locations: [0.0, 1.0]
        ) {
            ctx.drawLinearGradient(
                bgGrad,
                start: CGPoint(x: outerRect.minX, y: outerRect.minY),
                end: CGPoint(x: outerRect.maxX, y: outerRect.maxY),
                options: []
            )
        }
        ctx.restoreGState()

        ctx.setStrokeColor(NSColor(srgbRed: 0.55, green: 0.63, blue: 0.75, alpha: 0.35).cgColor)
        ctx.setLineWidth(0.5)
        ctx.addPath(outerPath)
        ctx.strokePath()

        // 2. Left Vertical Pill Slider (Dark Slate Top + Crisp Silver Bar + Warm Gold Fill)
        let pillRect = CGRect(x: 2.55, y: 2.55, width: 5.75, height: 12.9)
        let pillPath = CGPath(roundedRect: pillRect, cornerWidth: 2.35, cornerHeight: 2.35, transform: nil)
        ctx.saveGState()
        ctx.addPath(pillPath)
        ctx.clip()

        // Top dark slate track
        ctx.setFillColor(NSColor(srgbRed: 0.22, green: 0.26, blue: 0.32, alpha: 1.0).cgColor)
        ctx.fill(CGRect(x: pillRect.minX, y: pillRect.minY, width: pillRect.width, height: 4.65))

        // Bottom warm amber-gold gradient fill
        if let goldGrad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                NSColor(srgbRed: 0.98, green: 0.90, blue: 0.70, alpha: 1.0).cgColor,
                NSColor(srgbRed: 0.79, green: 0.57, blue: 0.27, alpha: 1.0).cgColor
            ] as CFArray,
            locations: [0.0, 1.0]
        ) {
            ctx.drawLinearGradient(
                goldGrad,
                start: CGPoint(x: pillRect.midX, y: pillRect.minY + 4.9),
                end: CGPoint(x: pillRect.midX, y: pillRect.maxY),
                options: []
            )
        }

        // Crisp silver-white divider bar
        ctx.setFillColor(NSColor(srgbRed: 0.95, green: 0.97, blue: 0.99, alpha: 0.96).cgColor)
        ctx.fill(CGRect(x: pillRect.minX, y: pillRect.minY + 4.35, width: pillRect.width, height: 0.85))
        ctx.restoreGState()

        // 3. Top-Right Ice-Blue Glass Square + Glowing Orb
        let trRect = CGRect(x: 9.45, y: 2.55, width: 6.0, height: 5.95)
        let trPath = CGPath(roundedRect: trRect, cornerWidth: 1.9, cornerHeight: 1.9, transform: nil)
        ctx.saveGState()
        ctx.addPath(trPath)
        ctx.clip()
        if let blueGrad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                NSColor(srgbRed: 0.66, green: 0.82, blue: 0.94, alpha: 1.0).cgColor,
                NSColor(srgbRed: 0.35, green: 0.55, blue: 0.72, alpha: 1.0).cgColor
            ] as CFArray,
            locations: [0.0, 1.0]
        ) {
            ctx.drawLinearGradient(
                blueGrad,
                start: CGPoint(x: trRect.minX, y: trRect.minY),
                end: CGPoint(x: trRect.maxX, y: trRect.maxY),
                options: []
            )
        }
        let orbR: CGFloat = 1.45
        ctx.setFillColor(NSColor(srgbRed: 0.95, green: 0.99, blue: 1.0, alpha: 0.98).cgColor)
        ctx.fillEllipse(
            in: CGRect(x: trRect.midX - orbR, y: trRect.midY - orbR, width: orbR * 2, height: orbR * 2)
        )
        ctx.restoreGState()

        // 4. Bottom-Right Deep Obsidian Square + Silver Crescent Moon
        let brRect = CGRect(x: 9.45, y: 9.50, width: 6.0, height: 5.95)
        let brPath = CGPath(roundedRect: brRect, cornerWidth: 1.9, cornerHeight: 1.9, transform: nil)
        ctx.saveGState()
        ctx.addPath(brPath)
        ctx.clip()
        ctx.setFillColor(NSColor(srgbRed: 0.07, green: 0.09, blue: 0.14, alpha: 1.0).cgColor)
        ctx.fill(brRect)

        let crescent = A2BentoGeometry.makeCrescentCGPath(
            outerCenter: CGPoint(x: brRect.midX + 0.25, y: brRect.midY + 0.20),
            cutCenter: CGPoint(x: brRect.midX - 0.65, y: brRect.midY - 0.65),
            radius: 1.78
        )
        ctx.setFillColor(NSColor(srgbRed: 0.84, green: 0.88, blue: 0.94, alpha: 0.92).cgColor)
        ctx.addPath(crescent)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.16).cgColor)
        ctx.setLineWidth(0.45)
        ctx.addPath(brPath)
        ctx.strokePath()

        ctx.restoreGState()
    }

    private static func drawNetworkRates(
        style: MenuBarNetworkSpeedStyle,
        isTemplate: Bool,
        upText: String,
        downText: String,
        totalWidth: CGFloat,
        height: CGFloat
    ) {
        // Crucial: When colorfulThumbnail is active (`isTemplate == false`), dynamically resolve `NSColor.labelColor`
        // inside `NSImage` drawingHandler so text automatically inverts across dark/light menu bars!
        let primaryColor: NSColor = isTemplate
            ? NSColor.black.withAlphaComponent(0.96)
            : NSColor.labelColor
        let secondaryColor: NSColor = isTemplate
            ? NSColor.black.withAlphaComponent(0.70)
            : NSColor.secondaryLabelColor

        let rightAlignStyle = NSMutableParagraphStyle()
        rightAlignStyle.alignment = .right
        rightAlignStyle.lineBreakMode = .byClipping

        switch style {
        case .compactTwoLine:
            let font = NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .semibold)
            let arrowFont = NSFont.systemFont(ofSize: 7.5, weight: .bold)

            // Shadowrocket-inspired layout with tighter left breathing room:
            // - A2 logo visual right edge: ~17pt
            // - Right-aligned value slot (`x: 19.5..53.5`, width 34pt) expands naturally leftward as speed grows
            //   (`0.0K/s` sits ~8pt from logo; `999M/s` sits ~3.5pt from logo, never colliding)
            // - Arrows `↑`/`↓` anchored flush right (`x: 53.5..60.0`) right beside the unit
            let valueX: CGFloat = 19.5
            let arrowX: CGFloat = 53.5

            NSString(string: upText).draw(
                in: NSRect(x: valueX, y: -0.2, width: twoLineValueSlotWidth, height: 9.5),
                withAttributes: [
                    .font: font,
                    .foregroundColor: secondaryColor,
                    .paragraphStyle: rightAlignStyle
                ]
            )
            NSString(string: "↑").draw(
                in: NSRect(x: arrowX, y: 0.2, width: 6.5, height: 9),
                withAttributes: [.font: arrowFont, .foregroundColor: secondaryColor]
            )

            NSString(string: downText).draw(
                in: NSRect(x: valueX, y: 8.4, width: twoLineValueSlotWidth, height: 9.5),
                withAttributes: [
                    .font: font,
                    .foregroundColor: primaryColor,
                    .paragraphStyle: rightAlignStyle
                ]
            )
            NSString(string: "↓").draw(
                in: NSRect(x: arrowX, y: 8.8, width: 6.5, height: 9),
                withAttributes: [.font: arrowFont, .foregroundColor: primaryColor]
            )

        case .singleLineHorizontal:
            let font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
            let arrowFont = NSFont.systemFont(ofSize: 9.5, weight: .bold)
            let yOffset = max(0, (height - 13.0) * 0.5)

            // Slot 1: Download right-aligned (x: 21.0..62.0), arrow ↓ flush right (x: 62.5..70.5)
            NSString(string: downText).draw(
                in: NSRect(x: 21.0, y: yOffset, width: singleLineValueSlotWidth, height: 14),
                withAttributes: [
                    .font: font,
                    .foregroundColor: primaryColor,
                    .paragraphStyle: rightAlignStyle
                ]
            )
            NSString(string: "↓").draw(
                in: NSRect(x: 62.5, y: yOffset + 0.5, width: 8.0, height: 13),
                withAttributes: [.font: arrowFont, .foregroundColor: primaryColor]
            )

            // Slot 2: Upload right-aligned (x: 74.0..115.0), arrow ↑ flush right (x: 115.5..123.5)
            NSString(string: upText).draw(
                in: NSRect(x: 74.0, y: yOffset, width: singleLineValueSlotWidth, height: 14),
                withAttributes: [
                    .font: font,
                    .foregroundColor: secondaryColor,
                    .paragraphStyle: rightAlignStyle
                ]
            )
            NSString(string: "↑").draw(
                in: NSRect(x: 115.5, y: yOffset + 0.5, width: 8.0, height: 13),
                withAttributes: [.font: arrowFont, .foregroundColor: secondaryColor]
            )
        }
    }
}

/// High-resolution vector preview of the A2 Bento mark for Console Demo comparison strips.
public struct A2BentoSimulatedMenuBarStrip: View {
    private let iconStyle: MenuBarIconStyle
    private let showNetworkSpeed: Bool
    private let speedStyle: MenuBarNetworkSpeedStyle
    private let uploadBytesPerSec: Double?
    private let downloadBytesPerSec: Double?
    private let forceColorScheme: ColorScheme

    public init(
        iconStyle: MenuBarIconStyle,
        showNetworkSpeed: Bool,
        speedStyle: MenuBarNetworkSpeedStyle,
        uploadBytesPerSec: Double?,
        downloadBytesPerSec: Double?,
        forceColorScheme: ColorScheme
    ) {
        self.iconStyle = iconStyle
        self.showNetworkSpeed = showNetworkSpeed
        self.speedStyle = speedStyle
        self.uploadBytesPerSec = uploadBytesPerSec
        self.downloadBytesPerSec = downloadBytesPerSec
        self.forceColorScheme = forceColorScheme
    }

    public var body: some View {
        let previewImage = MenuBarBrandIconRenderer.renderSimulatedPreviewImage(
            iconStyle: iconStyle,
            showNetworkSpeed: showNetworkSpeed,
            speedStyle: speedStyle,
            uploadBytesPerSec: uploadBytesPerSec,
            downloadBytesPerSec: downloadBytesPerSec,
            isDarkMenuBar: forceColorScheme == .dark
        )

        HStack(spacing: 12) {
            Text(forceColorScheme == .dark ? "深色顶栏预览" : "浅色顶栏预览")
                .font(.caption2.weight(.medium))
                .foregroundStyle(forceColorScheme == .dark ? Color.white.opacity(0.65) : Color.black.opacity(0.55))

            Spacer()

            HStack(spacing: 10) {
                Image(nsImage: previewImage)
                    .renderingMode(.original)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(
                        (forceColorScheme == .dark ? Color.white : Color.black).opacity(0.10),
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                    )

                Image(systemName: "wifi")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(forceColorScheme == .dark ? Color.white.opacity(0.88) : Color.black.opacity(0.82))

                Text("15:42")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(forceColorScheme == .dark ? Color.white.opacity(0.90) : Color.black.opacity(0.85))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(
            forceColorScheme == .dark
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
        .environment(\.colorScheme, forceColorScheme)
    }
}

// MARK: - Multi-Metric Menu Bar Rendering Engine (UIUX-007C)

public extension MenuBarBrandIconRenderer {
    static let multiMetricSlotSpacing: CGFloat = 6
    static let multiMetricIconTrailingGap: CGFloat = 4

    fileprivate enum SemanticAlertTone: Int, Equatable, Sendable {
        case normal = 0
        case warning = 1
        case critical = 2
        case info = 3
    }

    fileprivate struct MultiMetricCacheKey: Equatable {
        let iconStyle: MenuBarIconStyle
        let layoutStyle: MenuBarMetricsLayoutStyle
        let drawBrandIcon: Bool
        let isTemplate: Bool
        let useSemanticAlertColors: Bool
        let hasFans: Bool
        let memoryUnit: MenuBarMemoryDisplayUnit
        let fanUnit: MenuBarFanDisplayUnit
        let visibleItems: [MenuBarMetricItem]
        let slotTexts: [String]
        let gaugeBuckets: [Int]
        let tones: [SemanticAlertTone]
        let sleepPreventsDisplay: Bool
    }

    static func resolvedVisibleItems(for snapshot: MenuBarMetricsRenderSnapshot) -> [MenuBarMetricItem] {
        snapshot.orderedEnabledItems.filter { item in
            guard item.isAvailable(hasBattery: snapshot.hasBattery, hasFans: snapshot.hasFans) else {
                return false
            }
            if item == .sleepGuardBadge {
                return snapshot.sleepGuardActive
            }
            return true
        }
    }

    /// Anti-vanishing rule: whenever actual visible metrics count is 0 (all off, or only inactive sleepGuardBadge),
    /// force-render the A2 brand icon so the menu bar entry can never disappear.
    static func shouldDrawBrandIcon(for snapshot: MenuBarMetricsRenderSnapshot) -> Bool {
        let visible = resolvedVisibleItems(for: snapshot)
        return !snapshot.hideBrandIconWhenMetricsVisible || visible.isEmpty
    }

    /// Smart `isTemplate` fallback: keeps macOS native monochrome template auto-inversion whenever
    /// `iconStyle == .monochromeTemplate` and NO visible slot is currently triggering a semantic alert color.
    static func shouldUseTemplateRendering(for snapshot: MenuBarMetricsRenderSnapshot) -> Bool {
        guard snapshot.iconStyle == .monochromeTemplate else {
            return false
        }
        guard snapshot.useSemanticAlertColors else {
            return true
        }
        let visible = resolvedVisibleItems(for: snapshot)
        return !hasActiveSemanticAccent(for: snapshot, visibleItems: visible)
    }

    static func canvasHeight(for snapshot: MenuBarMetricsRenderSnapshot) -> CGFloat {
        let visible = resolvedVisibleItems(for: snapshot)
        guard !visible.isEmpty else {
            return iconPointSize
        }
        return snapshot.layoutStyle.canvasHeight
    }

    static func slotWidth(
        for item: MenuBarMetricItem,
        layoutStyle: MenuBarMetricsLayoutStyle,
        memoryUnit: MenuBarMemoryDisplayUnit,
        fanUnit: MenuBarFanDisplayUnit,
        hasFans: Bool,
        sleepGuardActive: Bool,
        hasSleepCountdown: Bool
    ) -> CGFloat {
        switch layoutStyle {
        case .minimalTwoLine:
            switch item {
            case .networkSpeed:
                return 42
            case .diskIO:
                return 44
            case .cpuAndGPU:
                return 40
            case .cpuAndMemory:
                return memoryUnit == .gigabytes ? 48 : 42
            case .thermalAndFan:
                if !hasFans { return 36 }
                return fanUnit == .rpm ? 46 : 44
            case .batteryPower:
                return 42
            case .cpuUsage, .gpuUsage:
                return 32
            case .memoryUsage:
                return memoryUnit == .gigabytes ? 40 : 34
            case .cpuTemperature:
                return 36
            case .fanSpeed:
                return fanUnit == .rpm ? 38 : 34
            case .sleepGuardBadge:
                guard sleepGuardActive else { return 0 }
                return hasSleepCountdown ? 40 : 16
            }

        case .miniGaugeTwoLine:
            switch item {
            case .networkSpeed:
                return 42
            case .diskIO:
                return 44
            case .cpuAndGPU:
                return 42
            case .cpuAndMemory:
                return memoryUnit == .gigabytes ? 50 : 44
            case .thermalAndFan:
                if !hasFans { return 36 }
                return fanUnit == .rpm ? 46 : 44
            case .batteryPower:
                return 42
            case .cpuUsage, .gpuUsage:
                return 38
            case .memoryUsage:
                return memoryUnit == .gigabytes ? 46 : 40
            case .cpuTemperature:
                return 36
            case .fanSpeed:
                return fanUnit == .rpm ? 38 : 34
            case .sleepGuardBadge:
                guard sleepGuardActive else { return 0 }
                return hasSleepCountdown ? 40 : 16
            }

        case .singleLineLarge:
            switch item {
            case .networkSpeed:
                return 120
            case .diskIO:
                return 124
            case .cpuAndGPU:
                return 104
            case .cpuAndMemory:
                return memoryUnit == .gigabytes ? 116 : 106
            case .thermalAndFan:
                if !hasFans { return 48 }
                return fanUnit == .rpm ? 98 : 90
            case .batteryPower:
                return 90
            case .cpuUsage, .gpuUsage:
                return 64
            case .memoryUsage:
                return memoryUnit == .gigabytes ? 78 : 70
            case .cpuTemperature:
                return 48
            case .fanSpeed:
                return fanUnit == .rpm ? 52 : 46
            case .sleepGuardBadge:
                guard sleepGuardActive else { return 0 }
                return hasSleepCountdown ? 54 : 16
            }
        }
    }

    static func estimatedWidth(for snapshot: MenuBarMetricsRenderSnapshot) -> CGFloat {
        let visible = resolvedVisibleItems(for: snapshot)
        let drawIcon = shouldDrawBrandIcon(for: snapshot)
        guard !visible.isEmpty else {
            return iconPointSize
        }

        let hasCountdown = (snapshot.sleepGuardCountdownText?.isEmpty == false)
        var total: CGFloat = drawIcon ? (iconPointSize + multiMetricIconTrailingGap) : 0
        for (index, item) in visible.enumerated() {
            if index > 0 {
                total += multiMetricSlotSpacing
            }
            total += slotWidth(
                for: item,
                layoutStyle: snapshot.layoutStyle,
                memoryUnit: snapshot.memoryUnit,
                fanUnit: snapshot.fanUnit,
                hasFans: snapshot.hasFans,
                sleepGuardActive: snapshot.sleepGuardActive,
                hasSleepCountdown: hasCountdown
            )
        }
        return max(total, iconPointSize)
    }

    static func quantizeGaugeRatio(_ ratio: Double?) -> Int {
        guard let ratio, ratio.isFinite else { return -1 }
        let clamped = min(max(ratio, 0.0), 1.0)
        // 5% quantization (0...20) prevents cache thrashing on minor float jitter in Style B.
        return Int((clamped * 20.0).rounded())
    }

    static func accessibilitySummary(for snapshot: MenuBarMetricsRenderSnapshot) -> String {
        let visible = resolvedVisibleItems(for: snapshot)
        guard !visible.isEmpty else {
            return "FORMA 控制中心"
        }
        var parts: [String] = ["FORMA"]
        for item in visible {
            switch item {
            case .networkSpeed:
                let down = NetworkRateFormatter.formatMenuBarCompact(snapshot.networkDownloadBytesPerSec)
                let up = NetworkRateFormatter.formatMenuBarCompact(snapshot.networkUploadBytesPerSec)
                parts.append("下载 \(down) 上传 \(up)")
            case .cpuAndGPU:
                let cpu = MenuBarMetricValueFormatter.formatPercent(snapshot.cpuUsageRatio)
                let gpu = MenuBarMetricValueFormatter.formatPercent(snapshot.gpuUsageRatio)
                parts.append("CPU \(cpu) GPU \(gpu)")
            case .cpuAndMemory:
                let cpu = MenuBarMetricValueFormatter.formatPercent(snapshot.cpuUsageRatio)
                let mem = formattedMemoryValue(for: snapshot)
                parts.append("CPU \(cpu) 内存 \(mem)")
            case .thermalAndFan:
                let temp = MenuBarMetricValueFormatter.formatTemperatureCelsius(snapshot.cpuTemperatureCelsius)
                if snapshot.hasFans {
                    let fan = MenuBarMetricValueFormatter.formatFanSpeed(snapshot.fanCurrentRPM, unit: snapshot.fanUnit)
                    parts.append("温度 \(temp) 风扇 \(fan)")
                } else {
                    parts.append("温度 \(temp)")
                }
            case .diskIO:
                let read = NetworkRateFormatter.formatMenuBarCompact(snapshot.diskReadBytesPerSec)
                let write = NetworkRateFormatter.formatMenuBarCompact(snapshot.diskWriteBytesPerSec)
                parts.append("磁盘读 \(read) 写 \(write)")
            case .batteryPower:
                let pct = MenuBarMetricValueFormatter.formatBatteryPercent(snapshot.batteryChargePercent)
                let pwr = MenuBarMetricValueFormatter.formatBatteryPowerWatts(
                    snapshot.batteryPowerWatts,
                    isPluggedIn: snapshot.batteryIsPluggedIn,
                    isCharging: snapshot.batteryIsCharging
                )
                parts.append("电池 \(pct) \(pwr)")
            case .cpuUsage:
                parts.append("CPU \(MenuBarMetricValueFormatter.formatPercent(snapshot.cpuUsageRatio))")
            case .memoryUsage:
                parts.append("内存 \(formattedMemoryValue(for: snapshot))")
            case .gpuUsage:
                parts.append("GPU \(MenuBarMetricValueFormatter.formatPercent(snapshot.gpuUsageRatio))")
            case .cpuTemperature:
                parts.append("CPU 温度 \(MenuBarMetricValueFormatter.formatTemperatureCelsius(snapshot.cpuTemperatureCelsius))")
            case .fanSpeed:
                parts.append("风扇 \(MenuBarMetricValueFormatter.formatFanSpeed(snapshot.fanCurrentRPM, unit: snapshot.fanUnit))")
            case .sleepGuardBadge:
                if let countdown = snapshot.sleepGuardCountdownText {
                    parts.append("防休眠已开启 剩余 \(countdown)")
                } else {
                    parts.append("防休眠已开启")
                }
            }
        }
        return parts.joined(separator: "，")
    }

    static func renderMultiMetricStatusItemImage(snapshot: MenuBarMetricsRenderSnapshot) -> NSImage {
        let visible = resolvedVisibleItems(for: snapshot)
        let drawIcon = shouldDrawBrandIcon(for: snapshot)
        let isTemplate = shouldUseTemplateRendering(for: snapshot)
        let totalWidth = estimatedWidth(for: snapshot)
        let height = canvasHeight(for: snapshot)

        let cacheKey = makeMultiMetricCacheKey(
            snapshot: snapshot,
            visible: visible,
            drawIcon: drawIcon,
            isTemplate: isTemplate
        )
        if cacheKey == lastMultiMetricCacheKey, let cached = lastMultiMetricCachedImage {
            return cached
        }

        let imageSize = NSSize(width: totalWidth, height: height)
        let image = NSImage(size: imageSize, flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else {
                return false
            }

            var cursorX: CGFloat = 0
            if drawIcon {
                let iconY = max(0, (height - iconPointSize) * 0.5)
                switch snapshot.iconStyle {
                case .monochromeTemplate:
                    drawMonochromeA2Bento(in: ctx, origin: CGPoint(x: 0, y: iconY), isTemplate: isTemplate)
                case .colorfulThumbnail:
                    drawColorfulA2Bento(in: ctx, origin: CGPoint(x: 0, y: iconY))
                }
                cursorX = iconPointSize + multiMetricIconTrailingGap
            }

            let hasCountdown = (snapshot.sleepGuardCountdownText?.isEmpty == false)
            for (index, item) in visible.enumerated() {
                if index > 0 {
                    cursorX += multiMetricSlotSpacing
                }
                let width = slotWidth(
                    for: item,
                    layoutStyle: snapshot.layoutStyle,
                    memoryUnit: snapshot.memoryUnit,
                    fanUnit: snapshot.fanUnit,
                    hasFans: snapshot.hasFans,
                    sleepGuardActive: snapshot.sleepGuardActive,
                    hasSleepCountdown: hasCountdown
                )
                let slotRect = CGRect(x: cursorX, y: 0, width: width, height: height)
                drawMultiMetricSlot(
                    item: item,
                    in: slotRect,
                    ctx: ctx,
                    snapshot: snapshot,
                    isTemplate: isTemplate
                )
                cursorX += width
            }

            return true
        }

        image.isTemplate = isTemplate
        lastMultiMetricCacheKey = cacheKey
        lastMultiMetricCachedImage = image
        return image
    }

    static func renderSimulatedMultiMetricPreviewImage(
        snapshot: MenuBarMetricsRenderSnapshot,
        isDarkMenuBar: Bool
    ) -> NSImage {
        let dynamicImage = renderMultiMetricStatusItemImage(snapshot: snapshot)
        let pointSize = dynamicImage.size
        let widthPx = max(Int(ceil(pointSize.width * 2.0)), 2)
        let heightPx = max(Int(ceil(pointSize.height * 2.0)), 2)

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: widthPx,
            pixelsHigh: heightPx,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return dynamicImage
        }
        rep.size = pointSize

        let targetAppearanceName: NSAppearance.Name = isDarkMenuBar ? .darkAqua : .aqua
        let runDraw = {
            NSGraphicsContext.saveGraphicsState()
            if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
                NSGraphicsContext.current = ctx
                if dynamicImage.isTemplate {
                    dynamicImage.draw(
                        in: NSRect(origin: .zero, size: pointSize),
                        from: .zero,
                        operation: .sourceOver,
                        fraction: 1.0
                    )
                    let tint = isDarkMenuBar
                        ? NSColor.white.withAlphaComponent(0.94)
                        : NSColor.black.withAlphaComponent(0.88)
                    tint.setFill()
                    NSRect(origin: .zero, size: pointSize).fill(using: .sourceIn)
                } else {
                    dynamicImage.draw(in: NSRect(origin: .zero, size: pointSize))
                }
                ctx.flushGraphics()
            }
            NSGraphicsContext.restoreGraphicsState()
        }

        if let appearance = NSAppearance(named: targetAppearanceName) {
            appearance.performAsCurrentDrawingAppearance(runDraw)
        } else {
            runDraw()
        }

        let snapshotImage = NSImage(size: pointSize)
        snapshotImage.addRepresentation(rep)
        snapshotImage.isTemplate = false
        return snapshotImage
    }

    // MARK: - Private Semantic Color, Formatting & Slot Drawing Helpers

    private static func memoryAlertTone(for snapshot: MenuBarMetricsRenderSnapshot) -> SemanticAlertTone {
        switch snapshot.memoryPressure {
        case .critical:
            return .critical
        case .warning:
            return .warning
        case .normal, .unknown:
            return .normal
        }
    }

    private static func temperatureAlertTone(for snapshot: MenuBarMetricsRenderSnapshot) -> SemanticAlertTone {
        guard let celsius = snapshot.cpuTemperatureCelsius, celsius.isFinite else {
            return .normal
        }
        if celsius >= 95.0 {
            return .critical
        }
        if celsius >= 85.0 {
            return .warning
        }
        return .normal
    }

    private static func loadGaugeAlertTone(for ratio: Double?) -> SemanticAlertTone {
        guard let ratio, ratio.isFinite else {
            return .normal
        }
        if ratio >= 0.92 {
            return .critical
        }
        if ratio >= 0.80 {
            return .warning
        }
        return .normal
    }

    private static func hasActiveSemanticAccent(
        for snapshot: MenuBarMetricsRenderSnapshot,
        visibleItems: [MenuBarMetricItem]
    ) -> Bool {
        let includeLoadGaugeAlerts = (snapshot.layoutStyle == .miniGaugeTwoLine)
        for item in visibleItems {
            switch item {
            case .cpuAndGPU:
                if includeLoadGaugeAlerts,
                   (loadGaugeAlertTone(for: snapshot.cpuUsageRatio) != .normal
                    || loadGaugeAlertTone(for: snapshot.gpuUsageRatio) != .normal) {
                    return true
                }
            case .cpuAndMemory:
                if memoryAlertTone(for: snapshot) != .normal { return true }
                if includeLoadGaugeAlerts && loadGaugeAlertTone(for: snapshot.cpuUsageRatio) != .normal {
                    return true
                }
            case .cpuUsage:
                if includeLoadGaugeAlerts && loadGaugeAlertTone(for: snapshot.cpuUsageRatio) != .normal {
                    return true
                }
            case .gpuUsage:
                if includeLoadGaugeAlerts && loadGaugeAlertTone(for: snapshot.gpuUsageRatio) != .normal {
                    return true
                }
            case .memoryUsage:
                if memoryAlertTone(for: snapshot) != .normal { return true }
            case .thermalAndFan, .cpuTemperature:
                if temperatureAlertTone(for: snapshot) != .normal { return true }
            case .sleepGuardBadge:
                if snapshot.sleepGuardActive { return true }
            default:
                break
            }
        }
        return false
    }

    private static func formattedMemoryValue(for snapshot: MenuBarMetricsRenderSnapshot) -> String {
        switch snapshot.memoryUnit {
        case .percent:
            return MenuBarMetricValueFormatter.formatPercent(snapshot.memoryUsageRatio)
        case .gigabytes:
            return MenuBarMetricValueFormatter.formatMemoryGigabytes(
                usedBytes: snapshot.memoryUsedBytes,
                totalBytes: snapshot.memoryTotalBytes
            )
        }
    }

    private static func primaryColor(
        tone: SemanticAlertTone,
        isTemplate: Bool,
        useSemanticColors: Bool
    ) -> NSColor {
        if isTemplate {
            return NSColor.black.withAlphaComponent(0.96)
        }
        if useSemanticColors {
            switch tone {
            case .warning:
                return NSColor.systemOrange
            case .critical:
                return NSColor.systemRed
            case .info:
                return NSColor.systemBlue
            case .normal:
                break
            }
        }
        return NSColor.labelColor
    }

    private static func secondaryColor(
        tone: SemanticAlertTone,
        isTemplate: Bool,
        useSemanticColors: Bool
    ) -> NSColor {
        if isTemplate {
            return NSColor.black.withAlphaComponent(0.68)
        }
        if useSemanticColors && tone != .normal {
            return primaryColor(tone: tone, isTemplate: false, useSemanticColors: true).withAlphaComponent(0.88)
        }
        return NSColor.secondaryLabelColor
    }

    private static func gaugeFillColor(
        tone: SemanticAlertTone,
        isTemplate: Bool,
        useSemanticColors: Bool
    ) -> NSColor {
        if isTemplate {
            return NSColor.black.withAlphaComponent(0.92)
        }
        if useSemanticColors {
            switch tone {
            case .critical:
                return NSColor.systemRed
            case .warning:
                return NSColor.systemOrange
            case .info:
                return NSColor.systemBlue
            case .normal:
                break
            }
        }
        return NSColor.labelColor.withAlphaComponent(0.85)
    }

    private static func gaugeTrackColor(isTemplate: Bool) -> NSColor {
        if isTemplate {
            return NSColor.black.withAlphaComponent(0.22)
        }
        return NSColor.labelColor.withAlphaComponent(0.20)
    }

    private static func makeMultiMetricCacheKey(
        snapshot: MenuBarMetricsRenderSnapshot,
        visible: [MenuBarMetricItem],
        drawIcon: Bool,
        isTemplate: Bool
    ) -> MultiMetricCacheKey {
        var texts: [String] = []
        var buckets: [Int] = []
        var tones: [SemanticAlertTone] = []
        let includeGauges = (snapshot.layoutStyle == .miniGaugeTwoLine)

        for item in visible {
            switch item {
            case .networkSpeed:
                texts.append(NetworkRateFormatter.formatMenuBarCompact(snapshot.networkUploadBytesPerSec))
                texts.append(NetworkRateFormatter.formatMenuBarCompact(snapshot.networkDownloadBytesPerSec))
            case .diskIO:
                texts.append(NetworkRateFormatter.formatMenuBarCompact(snapshot.diskReadBytesPerSec))
                texts.append(NetworkRateFormatter.formatMenuBarCompact(snapshot.diskWriteBytesPerSec))
            case .cpuAndGPU:
                texts.append(MenuBarMetricValueFormatter.formatPercent(snapshot.cpuUsageRatio))
                texts.append(MenuBarMetricValueFormatter.formatPercent(snapshot.gpuUsageRatio))
                if includeGauges {
                    buckets.append(quantizeGaugeRatio(snapshot.cpuUsageRatio))
                    buckets.append(quantizeGaugeRatio(snapshot.gpuUsageRatio))
                    tones.append(loadGaugeAlertTone(for: snapshot.cpuUsageRatio))
                    tones.append(loadGaugeAlertTone(for: snapshot.gpuUsageRatio))
                }
            case .cpuAndMemory:
                texts.append(MenuBarMetricValueFormatter.formatPercent(snapshot.cpuUsageRatio))
                texts.append(formattedMemoryValue(for: snapshot))
                tones.append(memoryAlertTone(for: snapshot))
                if includeGauges {
                    buckets.append(quantizeGaugeRatio(snapshot.cpuUsageRatio))
                    buckets.append(quantizeGaugeRatio(snapshot.memoryUsageRatio))
                    tones.append(loadGaugeAlertTone(for: snapshot.cpuUsageRatio))
                }
            case .thermalAndFan:
                texts.append(MenuBarMetricValueFormatter.formatTemperatureCelsius(snapshot.cpuTemperatureCelsius))
                if snapshot.hasFans {
                    texts.append(MenuBarMetricValueFormatter.formatFanSpeed(snapshot.fanCurrentRPM, unit: snapshot.fanUnit))
                }
                tones.append(temperatureAlertTone(for: snapshot))
            case .batteryPower:
                texts.append(MenuBarMetricValueFormatter.formatBatteryPercent(snapshot.batteryChargePercent))
                texts.append(
                    MenuBarMetricValueFormatter.formatBatteryPowerWatts(
                        snapshot.batteryPowerWatts,
                        isPluggedIn: snapshot.batteryIsPluggedIn,
                        isCharging: snapshot.batteryIsCharging
                    )
                )
                if includeGauges {
                    buckets.append(quantizeGaugeRatio(snapshot.batteryChargeRatio))
                }
            case .cpuUsage:
                texts.append(MenuBarMetricValueFormatter.formatPercent(snapshot.cpuUsageRatio))
                if includeGauges {
                    buckets.append(quantizeGaugeRatio(snapshot.cpuUsageRatio))
                    tones.append(loadGaugeAlertTone(for: snapshot.cpuUsageRatio))
                }
            case .gpuUsage:
                texts.append(MenuBarMetricValueFormatter.formatPercent(snapshot.gpuUsageRatio))
                if includeGauges {
                    buckets.append(quantizeGaugeRatio(snapshot.gpuUsageRatio))
                    tones.append(loadGaugeAlertTone(for: snapshot.gpuUsageRatio))
                }
            case .memoryUsage:
                texts.append(formattedMemoryValue(for: snapshot))
                tones.append(memoryAlertTone(for: snapshot))
                if includeGauges {
                    buckets.append(quantizeGaugeRatio(snapshot.memoryUsageRatio))
                }
            case .cpuTemperature:
                texts.append(MenuBarMetricValueFormatter.formatTemperatureCelsius(snapshot.cpuTemperatureCelsius))
                tones.append(temperatureAlertTone(for: snapshot))
            case .fanSpeed:
                texts.append(MenuBarMetricValueFormatter.formatFanSpeed(snapshot.fanCurrentRPM, unit: snapshot.fanUnit))
            case .sleepGuardBadge:
                texts.append(snapshot.sleepGuardCountdownText ?? "")
                tones.append(snapshot.sleepGuardActive ? .info : .normal)
            }
        }

        return MultiMetricCacheKey(
            iconStyle: snapshot.iconStyle,
            layoutStyle: snapshot.layoutStyle,
            drawBrandIcon: drawIcon,
            isTemplate: isTemplate,
            useSemanticAlertColors: snapshot.useSemanticAlertColors,
            hasFans: snapshot.hasFans,
            memoryUnit: snapshot.memoryUnit,
            fanUnit: snapshot.fanUnit,
            visibleItems: visible,
            slotTexts: texts,
            gaugeBuckets: buckets,
            tones: tones,
            sleepPreventsDisplay: snapshot.sleepGuardPreventsDisplay
        )
    }

    private static func drawMultiMetricSlot(
        item: MenuBarMetricItem,
        in rect: CGRect,
        ctx: CGContext,
        snapshot: MenuBarMetricsRenderSnapshot,
        isTemplate: Bool
    ) {
        switch snapshot.layoutStyle {
        case .minimalTwoLine:
            drawTwoLineSlot(item: item, in: rect, ctx: ctx, snapshot: snapshot, isTemplate: isTemplate, withMicroGauges: false)
        case .miniGaugeTwoLine:
            drawTwoLineSlot(item: item, in: rect, ctx: ctx, snapshot: snapshot, isTemplate: isTemplate, withMicroGauges: true)
        case .singleLineLarge:
            drawSingleLineLargeSlot(item: item, in: rect, ctx: ctx, snapshot: snapshot, isTemplate: isTemplate)
        }
    }

    private static func drawTwoLineSlot(
        item: MenuBarMetricItem,
        in rect: CGRect,
        ctx: CGContext,
        snapshot: MenuBarMetricsRenderSnapshot,
        isTemplate: Bool,
        withMicroGauges: Bool
    ) {
        let rightAlign = NSMutableParagraphStyle()
        rightAlign.alignment = .right
        rightAlign.lineBreakMode = .byClipping

        let centerAlign = NSMutableParagraphStyle()
        centerAlign.alignment = .center
        centerAlign.lineBreakMode = .byClipping

        // Strictly avoid Ultralight / Thin / Light per HIG Typography.
        let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .semibold)
        let tagFont = NSFont.systemFont(ofSize: 7.5, weight: .medium)
        let headerTagFont = NSFont.systemFont(ofSize: 7.0, weight: .semibold)
        let singleValueFont = NSFont.monospacedDigitSystemFont(ofSize: 9.0, weight: .semibold)
        let arrowFont = NSFont.systemFont(ofSize: 7.5, weight: .bold)

        let useSemantic = snapshot.useSemanticAlertColors
        let verticalPad = max(0, (rect.height - 18.0) * 0.5)

        switch item {
        case .networkSpeed:
            let upText = NetworkRateFormatter.formatMenuBarCompact(snapshot.networkUploadBytesPerSec)
            let downText = NetworkRateFormatter.formatMenuBarCompact(snapshot.networkDownloadBytesPerSec)
            let secColor = secondaryColor(tone: .normal, isTemplate: isTemplate, useSemanticColors: useSemantic)
            let priColor = primaryColor(tone: .normal, isTemplate: isTemplate, useSemanticColors: useSemantic)
            let valueW = rect.width - 7.0
            NSString(string: upText).draw(
                in: NSRect(x: rect.minX, y: verticalPad - 0.2, width: valueW, height: 9.5),
                withAttributes: [.font: valueFont, .foregroundColor: secColor, .paragraphStyle: rightAlign]
            )
            NSString(string: "↑").draw(
                in: NSRect(x: rect.maxX - 6.5, y: verticalPad + 0.2, width: 6.5, height: 9.0),
                withAttributes: [.font: arrowFont, .foregroundColor: secColor]
            )
            NSString(string: downText).draw(
                in: NSRect(x: rect.minX, y: verticalPad + 8.4, width: valueW, height: 9.5),
                withAttributes: [.font: valueFont, .foregroundColor: priColor, .paragraphStyle: rightAlign]
            )
            NSString(string: "↓").draw(
                in: NSRect(x: rect.maxX - 6.5, y: verticalPad + 8.8, width: 6.5, height: 9.0),
                withAttributes: [.font: arrowFont, .foregroundColor: priColor]
            )

        case .diskIO:
            let readText = NetworkRateFormatter.formatMenuBarCompact(snapshot.diskReadBytesPerSec)
            let writeText = NetworkRateFormatter.formatMenuBarCompact(snapshot.diskWriteBytesPerSec)
            drawTaggedTwoLinePair(
                topTag: "R",
                topValue: readText,
                topTone: .normal,
                topRatio: nil,
                bottomTag: "W",
                bottomValue: writeText,
                bottomTone: .normal,
                bottomRatio: nil,
                in: rect,
                ctx: ctx,
                tagWidth: 9.0,
                valueFont: valueFont,
                tagFont: tagFont,
                rightAlign: rightAlign,
                isTemplate: isTemplate,
                useSemantic: useSemantic,
                withMicroGauges: false
            )

        case .cpuAndGPU:
            drawTaggedTwoLinePair(
                topTag: "C",
                topValue: MenuBarMetricValueFormatter.formatPercent(snapshot.cpuUsageRatio),
                topTone: .normal,
                topRatio: withMicroGauges ? snapshot.cpuUsageRatio : nil,
                topGaugeTone: withMicroGauges ? loadGaugeAlertTone(for: snapshot.cpuUsageRatio) : .normal,
                bottomTag: "G",
                bottomValue: MenuBarMetricValueFormatter.formatPercent(snapshot.gpuUsageRatio),
                bottomTone: .normal,
                bottomRatio: withMicroGauges ? snapshot.gpuUsageRatio : nil,
                bottomGaugeTone: withMicroGauges ? loadGaugeAlertTone(for: snapshot.gpuUsageRatio) : .normal,
                in: rect,
                ctx: ctx,
                tagWidth: 9.0,
                valueFont: valueFont,
                tagFont: tagFont,
                rightAlign: rightAlign,
                isTemplate: isTemplate,
                useSemantic: useSemantic,
                withMicroGauges: withMicroGauges
            )

        case .cpuAndMemory:
            let memTone = memoryAlertTone(for: snapshot)
            let memTag = memTone == .normal ? "M" : "M!"
            drawTaggedTwoLinePair(
                topTag: "C",
                topValue: MenuBarMetricValueFormatter.formatPercent(snapshot.cpuUsageRatio),
                topTone: .normal,
                topRatio: withMicroGauges ? snapshot.cpuUsageRatio : nil,
                topGaugeTone: withMicroGauges ? loadGaugeAlertTone(for: snapshot.cpuUsageRatio) : .normal,
                bottomTag: memTag,
                bottomValue: formattedMemoryValue(for: snapshot),
                bottomTone: memTone,
                bottomRatio: withMicroGauges ? snapshot.memoryUsageRatio : nil,
                bottomGaugeTone: memTone,
                in: rect,
                ctx: ctx,
                tagWidth: 11.5,
                valueFont: valueFont,
                tagFont: tagFont,
                rightAlign: rightAlign,
                isTemplate: isTemplate,
                useSemantic: useSemantic,
                withMicroGauges: withMicroGauges
            )

        case .thermalAndFan:
            let tempTone = temperatureAlertTone(for: snapshot)
            let tempText = MenuBarMetricValueFormatter.formatTemperatureCelsius(snapshot.cpuTemperatureCelsius)
            if !snapshot.hasFans {
                let header = tempTone == .normal ? "TMP" : "TMP▲"
                drawStandaloneTwoLine(
                    header: header,
                    value: tempText,
                    tone: tempTone,
                    ratio: nil,
                    in: rect,
                    ctx: ctx,
                    headerFont: headerTagFont,
                    valueFont: singleValueFont,
                    rightAlign: rightAlign,
                    centerAlign: centerAlign,
                    isTemplate: isTemplate,
                    useSemantic: useSemantic,
                    withMicroGauge: false
                )
            } else {
                let tempTag = tempTone == .normal ? "T" : "T▲"
                let fanText = MenuBarMetricValueFormatter.formatFanSpeed(snapshot.fanCurrentRPM, unit: snapshot.fanUnit)
                drawTaggedTwoLinePair(
                    topTag: tempTag,
                    topValue: tempText,
                    topTone: tempTone,
                    topRatio: nil,
                    bottomTag: "F",
                    bottomValue: fanText,
                    bottomTone: .normal,
                    bottomRatio: nil,
                    in: rect,
                    ctx: ctx,
                    tagWidth: 11.5,
                    valueFont: valueFont,
                    tagFont: tagFont,
                    rightAlign: rightAlign,
                    isTemplate: isTemplate,
                    useSemantic: useSemantic,
                    withMicroGauges: false
                )
            }

        case .batteryPower:
            let pctText = MenuBarMetricValueFormatter.formatBatteryPercent(snapshot.batteryChargePercent)
            let wattsText = MenuBarMetricValueFormatter.formatBatteryPowerWatts(
                snapshot.batteryPowerWatts,
                isPluggedIn: snapshot.batteryIsPluggedIn,
                isCharging: snapshot.batteryIsCharging
            )
            let batTag = snapshot.batteryIsCharging ? "⚡" : "B"
            drawTaggedTwoLinePair(
                topTag: batTag,
                topValue: pctText,
                topTone: .normal,
                topRatio: withMicroGauges ? snapshot.batteryChargeRatio : nil,
                bottomTag: "W",
                bottomValue: wattsText,
                bottomTone: .normal,
                bottomRatio: nil,
                in: rect,
                ctx: ctx,
                tagWidth: 10.0,
                valueFont: valueFont,
                tagFont: tagFont,
                rightAlign: rightAlign,
                isTemplate: isTemplate,
                useSemantic: useSemantic,
                withMicroGauges: withMicroGauges
            )

        case .cpuUsage:
            drawStandaloneTwoLine(
                header: withMicroGauges ? "C" : "CPU",
                value: MenuBarMetricValueFormatter.formatPercent(snapshot.cpuUsageRatio),
                tone: .normal,
                ratio: withMicroGauges ? snapshot.cpuUsageRatio : nil,
                gaugeTone: withMicroGauges ? loadGaugeAlertTone(for: snapshot.cpuUsageRatio) : .normal,
                in: rect,
                ctx: ctx,
                headerFont: headerTagFont,
                valueFont: singleValueFont,
                rightAlign: rightAlign,
                centerAlign: centerAlign,
                isTemplate: isTemplate,
                useSemantic: useSemantic,
                withMicroGauge: withMicroGauges
            )

        case .gpuUsage:
            drawStandaloneTwoLine(
                header: withMicroGauges ? "G" : "GPU",
                value: MenuBarMetricValueFormatter.formatPercent(snapshot.gpuUsageRatio),
                tone: .normal,
                ratio: withMicroGauges ? snapshot.gpuUsageRatio : nil,
                gaugeTone: withMicroGauges ? loadGaugeAlertTone(for: snapshot.gpuUsageRatio) : .normal,
                in: rect,
                ctx: ctx,
                headerFont: headerTagFont,
                valueFont: singleValueFont,
                rightAlign: rightAlign,
                centerAlign: centerAlign,
                isTemplate: isTemplate,
                useSemantic: useSemantic,
                withMicroGauge: withMicroGauges
            )

        case .memoryUsage:
            let memTone = memoryAlertTone(for: snapshot)
            let header: String
            if withMicroGauges {
                header = memTone == .normal ? "M" : "M!"
            } else {
                header = memTone == .normal ? "MEM" : "MEM!"
            }
            drawStandaloneTwoLine(
                header: header,
                value: formattedMemoryValue(for: snapshot),
                tone: memTone,
                ratio: withMicroGauges ? snapshot.memoryUsageRatio : nil,
                in: rect,
                ctx: ctx,
                headerFont: headerTagFont,
                valueFont: singleValueFont,
                rightAlign: rightAlign,
                centerAlign: centerAlign,
                isTemplate: isTemplate,
                useSemantic: useSemantic,
                withMicroGauge: withMicroGauges
            )

        case .cpuTemperature:
            let tempTone = temperatureAlertTone(for: snapshot)
            drawStandaloneTwoLine(
                header: tempTone == .normal ? "TMP" : "TMP▲",
                value: MenuBarMetricValueFormatter.formatTemperatureCelsius(snapshot.cpuTemperatureCelsius),
                tone: tempTone,
                ratio: nil,
                in: rect,
                ctx: ctx,
                headerFont: headerTagFont,
                valueFont: singleValueFont,
                rightAlign: rightAlign,
                centerAlign: centerAlign,
                isTemplate: isTemplate,
                useSemantic: useSemantic,
                withMicroGauge: false
            )

        case .fanSpeed:
            drawStandaloneTwoLine(
                header: "FAN",
                value: MenuBarMetricValueFormatter.formatFanSpeed(snapshot.fanCurrentRPM, unit: snapshot.fanUnit),
                tone: .normal,
                ratio: nil,
                in: rect,
                ctx: ctx,
                headerFont: headerTagFont,
                valueFont: singleValueFont,
                rightAlign: rightAlign,
                centerAlign: centerAlign,
                isTemplate: isTemplate,
                useSemantic: useSemantic,
                withMicroGauge: false
            )

        case .sleepGuardBadge:
            drawSleepGuardBadge(
                in: rect,
                ctx: ctx,
                snapshot: snapshot,
                isTemplate: isTemplate,
                largeSingleLine: false
            )
        }
    }

    private static func drawTaggedTwoLinePair(
        topTag: String,
        topValue: String,
        topTone: SemanticAlertTone,
        topRatio: Double?,
        topGaugeTone: SemanticAlertTone? = nil,
        bottomTag: String,
        bottomValue: String,
        bottomTone: SemanticAlertTone,
        bottomRatio: Double?,
        bottomGaugeTone: SemanticAlertTone? = nil,
        in rect: CGRect,
        ctx: CGContext,
        tagWidth: CGFloat,
        valueFont: NSFont,
        tagFont: NSFont,
        rightAlign: NSMutableParagraphStyle,
        isTemplate: Bool,
        useSemantic: Bool,
        withMicroGauges: Bool
    ) {
        let topPri = primaryColor(tone: topTone, isTemplate: isTemplate, useSemanticColors: useSemantic)
        let topSec = secondaryColor(tone: topTone, isTemplate: isTemplate, useSemanticColors: useSemantic)
        let botPri = primaryColor(tone: bottomTone, isTemplate: isTemplate, useSemanticColors: useSemantic)
        let botSec = secondaryColor(tone: bottomTone, isTemplate: isTemplate, useSemanticColors: useSemantic)
        let valueX = rect.minX + tagWidth
        let valueW = max(1, rect.width - tagWidth)

        if withMicroGauges && (topRatio != nil || bottomRatio != nil) {
            // 20pt layout: Row1 (0..8) + Bar1 (8.1..9.9) + Row2 (10.2..18.2) + Bar2 (18.2..20.0)
            let compactValFont = NSFont.monospacedDigitSystemFont(ofSize: 7.8, weight: .semibold)
            let compactTagFont = NSFont.systemFont(ofSize: 7.0, weight: .semibold)

            NSString(string: topTag).draw(
                in: NSRect(x: rect.minX, y: -0.4, width: tagWidth, height: 8.5),
                withAttributes: [.font: compactTagFont, .foregroundColor: topSec]
            )
            NSString(string: topValue).draw(
                in: NSRect(x: valueX, y: -0.6, width: valueW, height: 8.5),
                withAttributes: [.font: compactValFont, .foregroundColor: topPri, .paragraphStyle: rightAlign]
            )
            if let topRatio {
                drawContinuousMicroGauge(
                    ratio: topRatio,
                    tone: topGaugeTone ?? topTone,
                    in: CGRect(x: rect.minX, y: 8.1, width: rect.width, height: 1.8),
                    ctx: ctx,
                    isTemplate: isTemplate,
                    useSemantic: useSemantic
                )
            }

            let row2Y: CGFloat = (topRatio != nil) ? 10.1 : 9.4
            NSString(string: bottomTag).draw(
                in: NSRect(x: rect.minX, y: row2Y, width: tagWidth, height: 8.5),
                withAttributes: [.font: compactTagFont, .foregroundColor: botSec]
            )
            NSString(string: bottomValue).draw(
                in: NSRect(x: valueX, y: row2Y - 0.2, width: valueW, height: 8.5),
                withAttributes: [.font: compactValFont, .foregroundColor: botPri, .paragraphStyle: rightAlign]
            )
            if let bottomRatio {
                drawContinuousMicroGauge(
                    ratio: bottomRatio,
                    tone: bottomGaugeTone ?? bottomTone,
                    in: CGRect(x: rect.minX, y: 18.2, width: rect.width, height: 1.8),
                    ctx: ctx,
                    isTemplate: isTemplate,
                    useSemantic: useSemantic
                )
            }
        } else {
            let vPad = max(0, (rect.height - 18.0) * 0.5)
            NSString(string: topTag).draw(
                in: NSRect(x: rect.minX, y: vPad + 0.3, width: tagWidth, height: 9.0),
                withAttributes: [.font: tagFont, .foregroundColor: topSec]
            )
            NSString(string: topValue).draw(
                in: NSRect(x: valueX, y: vPad - 0.2, width: valueW, height: 9.5),
                withAttributes: [.font: valueFont, .foregroundColor: topPri, .paragraphStyle: rightAlign]
            )
            NSString(string: bottomTag).draw(
                in: NSRect(x: rect.minX, y: vPad + 8.9, width: tagWidth, height: 9.0),
                withAttributes: [.font: tagFont, .foregroundColor: botSec]
            )
            NSString(string: bottomValue).draw(
                in: NSRect(x: valueX, y: vPad + 8.4, width: valueW, height: 9.5),
                withAttributes: [.font: valueFont, .foregroundColor: botPri, .paragraphStyle: rightAlign]
            )
        }
    }

    private static func drawStandaloneTwoLine(
        header: String,
        value: String,
        tone: SemanticAlertTone,
        ratio: Double?,
        gaugeTone: SemanticAlertTone? = nil,
        in rect: CGRect,
        ctx: CGContext,
        headerFont: NSFont,
        valueFont: NSFont,
        rightAlign: NSMutableParagraphStyle,
        centerAlign: NSMutableParagraphStyle,
        isTemplate: Bool,
        useSemantic: Bool,
        withMicroGauge: Bool
    ) {
        let pri = primaryColor(tone: tone, isTemplate: isTemplate, useSemanticColors: useSemantic)
        let sec = secondaryColor(tone: tone, isTemplate: isTemplate, useSemanticColors: useSemantic)

        if withMicroGauge, let ratio {
            // Style B standalone gauge: top compact tag+value row + crisp 2.2pt continuous bar underneath
            let tagW: CGFloat = 11.5
            let valFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
            let tagFont = NSFont.systemFont(ofSize: 8.0, weight: .semibold)
            NSString(string: header).draw(
                in: NSRect(x: rect.minX, y: 2.2, width: tagW, height: 11.0),
                withAttributes: [.font: tagFont, .foregroundColor: sec]
            )
            NSString(string: value).draw(
                in: NSRect(x: rect.minX + tagW, y: 1.5, width: rect.width - tagW, height: 12.0),
                withAttributes: [.font: valFont, .foregroundColor: pri, .paragraphStyle: rightAlign]
            )
            drawContinuousMicroGauge(
                ratio: ratio,
                tone: gaugeTone ?? tone,
                in: CGRect(x: rect.minX, y: 15.6, width: rect.width, height: 2.2),
                ctx: ctx,
                isTemplate: isTemplate,
                useSemantic: useSemantic
            )
        } else {
            let vPad = max(0, (rect.height - 18.0) * 0.5)
            NSString(string: header).draw(
                in: NSRect(x: rect.minX, y: vPad + 0.1, width: rect.width, height: 8.5),
                withAttributes: [.font: headerFont, .foregroundColor: sec, .paragraphStyle: centerAlign]
            )
            NSString(string: value).draw(
                in: NSRect(x: rect.minX, y: vPad + 7.8, width: rect.width, height: 10.5),
                withAttributes: [.font: valueFont, .foregroundColor: pri, .paragraphStyle: rightAlign]
            )
        }
    }

    private static func drawContinuousMicroGauge(
        ratio: Double,
        tone: SemanticAlertTone,
        in barRect: CGRect,
        ctx: CGContext,
        isTemplate: Bool,
        useSemantic: Bool
    ) {
        let clamped = ratio.isFinite ? min(max(ratio, 0.0), 1.0) : 0.0
        let radius = barRect.height * 0.5
        let trackPath = CGPath(roundedRect: barRect, cornerWidth: radius, cornerHeight: radius, transform: nil)

        ctx.saveGState()
        ctx.setFillColor(gaugeTrackColor(isTemplate: isTemplate).cgColor)
        ctx.addPath(trackPath)
        ctx.fillPath()

        let fillWidth = max(barRect.width * CGFloat(clamped), clamped > 0.01 ? barRect.height : 0)
        if fillWidth > 0 {
            let fillRect = CGRect(x: barRect.minX, y: barRect.minY, width: min(fillWidth, barRect.width), height: barRect.height)
            let fillPath = CGPath(roundedRect: fillRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            ctx.setFillColor(gaugeFillColor(tone: tone, isTemplate: isTemplate, useSemanticColors: useSemantic).cgColor)
            ctx.addPath(fillPath)
            ctx.fillPath()
        }
        ctx.restoreGState()
    }

    private static func drawSingleLineLargeSlot(
        item: MenuBarMetricItem,
        in rect: CGRect,
        ctx: CGContext,
        snapshot: MenuBarMetricsRenderSnapshot,
        isTemplate: Bool
    ) {
        let rightAlign = NSMutableParagraphStyle()
        rightAlign.alignment = .right
        rightAlign.lineBreakMode = .byClipping

        // HIG-compliant 12pt Medium monospaced digits for Style C (zero thin/light weights).
        let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 12.0, weight: .medium)
        let tagFont = NSFont.systemFont(ofSize: 10.0, weight: .semibold)
        let useSemantic = snapshot.useSemanticAlertColors
        let valY = max(0, (rect.height - 15.0) * 0.5)
        let tagY = valY + 1.5

        func drawTagValue(
            tag: String,
            value: String,
            in subRect: CGRect,
            tagWidth: CGFloat,
            tone: SemanticAlertTone = .normal,
            dimmed: Bool = false
        ) {
            let pri = dimmed
                ? secondaryColor(tone: tone, isTemplate: isTemplate, useSemanticColors: useSemantic)
                : primaryColor(tone: tone, isTemplate: isTemplate, useSemanticColors: useSemantic)
            let sec = secondaryColor(tone: tone, isTemplate: isTemplate, useSemanticColors: useSemantic)
            if tagWidth > 0, !tag.isEmpty {
                NSString(string: tag).draw(
                    in: NSRect(x: subRect.minX, y: tagY, width: tagWidth, height: 13.0),
                    withAttributes: [.font: tagFont, .foregroundColor: sec]
                )
            }
            NSString(string: value).draw(
                in: NSRect(x: subRect.minX + tagWidth, y: valY, width: max(1, subRect.width - tagWidth), height: 15.0),
                withAttributes: [.font: valueFont, .foregroundColor: pri, .paragraphStyle: rightAlign]
            )
        }

        switch item {
        case .networkSpeed:
            let halfW = (rect.width - 6.0) * 0.5
            drawTagValue(
                tag: "↓",
                value: NetworkRateFormatter.formatMenuBarCompact(snapshot.networkDownloadBytesPerSec),
                in: CGRect(x: rect.minX, y: rect.minY, width: halfW, height: rect.height),
                tagWidth: 9.0
            )
            drawTagValue(
                tag: "↑",
                value: NetworkRateFormatter.formatMenuBarCompact(snapshot.networkUploadBytesPerSec),
                in: CGRect(x: rect.minX + halfW + 6.0, y: rect.minY, width: halfW, height: rect.height),
                tagWidth: 9.0,
                dimmed: true
            )

        case .diskIO:
            let halfW = (rect.width - 6.0) * 0.5
            drawTagValue(
                tag: "R",
                value: NetworkRateFormatter.formatMenuBarCompact(snapshot.diskReadBytesPerSec),
                in: CGRect(x: rect.minX, y: rect.minY, width: halfW, height: rect.height),
                tagWidth: 11.0
            )
            drawTagValue(
                tag: "W",
                value: NetworkRateFormatter.formatMenuBarCompact(snapshot.diskWriteBytesPerSec),
                in: CGRect(x: rect.minX + halfW + 6.0, y: rect.minY, width: halfW, height: rect.height),
                tagWidth: 12.0,
                dimmed: true
            )

        case .cpuAndGPU:
            let halfW = (rect.width - 6.0) * 0.5
            drawTagValue(
                tag: "C",
                value: MenuBarMetricValueFormatter.formatPercent(snapshot.cpuUsageRatio),
                in: CGRect(x: rect.minX, y: rect.minY, width: halfW, height: rect.height),
                tagWidth: 11.0
            )
            drawTagValue(
                tag: "G",
                value: MenuBarMetricValueFormatter.formatPercent(snapshot.gpuUsageRatio),
                in: CGRect(x: rect.minX + halfW + 6.0, y: rect.minY, width: halfW, height: rect.height),
                tagWidth: 11.0
            )

        case .cpuAndMemory:
            let cpuW: CGFloat = 48.0
            let memTone = memoryAlertTone(for: snapshot)
            drawTagValue(
                tag: "C",
                value: MenuBarMetricValueFormatter.formatPercent(snapshot.cpuUsageRatio),
                in: CGRect(x: rect.minX, y: rect.minY, width: cpuW, height: rect.height),
                tagWidth: 11.0
            )
            drawTagValue(
                tag: memTone == .normal ? "M" : "M!",
                value: formattedMemoryValue(for: snapshot),
                in: CGRect(x: rect.minX + cpuW + 6.0, y: rect.minY, width: rect.width - cpuW - 6.0, height: rect.height),
                tagWidth: memTone == .normal ? 12.0 : 16.0,
                tone: memTone
            )

        case .thermalAndFan:
            let tempTone = temperatureAlertTone(for: snapshot)
            let tempText = MenuBarMetricValueFormatter.formatTemperatureCelsius(snapshot.cpuTemperatureCelsius)
            if !snapshot.hasFans {
                drawTagValue(
                    tag: tempTone == .normal ? "" : "▲",
                    value: tempText,
                    in: rect,
                    tagWidth: tempTone == .normal ? 0 : 10.0,
                    tone: tempTone
                )
            } else {
                let tempW: CGFloat = 46.0
                drawTagValue(
                    tag: tempTone == .normal ? "" : "▲",
                    value: tempText,
                    in: CGRect(x: rect.minX, y: rect.minY, width: tempW, height: rect.height),
                    tagWidth: tempTone == .normal ? 0 : 10.0,
                    tone: tempTone
                )
                drawTagValue(
                    tag: "",
                    value: MenuBarMetricValueFormatter.formatFanSpeed(snapshot.fanCurrentRPM, unit: snapshot.fanUnit),
                    in: CGRect(x: rect.minX + tempW + 4.0, y: rect.minY, width: rect.width - tempW - 4.0, height: rect.height),
                    tagWidth: 0,
                    dimmed: true
                )
            }

        case .batteryPower:
            let pctW: CGFloat = 42.0
            drawTagValue(
                tag: snapshot.batteryIsCharging ? "⚡" : "",
                value: MenuBarMetricValueFormatter.formatBatteryPercent(snapshot.batteryChargePercent),
                in: CGRect(x: rect.minX, y: rect.minY, width: pctW, height: rect.height),
                tagWidth: snapshot.batteryIsCharging ? 10.0 : 0
            )
            drawTagValue(
                tag: "",
                value: MenuBarMetricValueFormatter.formatBatteryPowerWatts(
                    snapshot.batteryPowerWatts,
                    isPluggedIn: snapshot.batteryIsPluggedIn,
                    isCharging: snapshot.batteryIsCharging
                ),
                in: CGRect(x: rect.minX + pctW + 4.0, y: rect.minY, width: rect.width - pctW - 4.0, height: rect.height),
                tagWidth: 0,
                dimmed: true
            )

        case .cpuUsage:
            drawTagValue(
                tag: "CPU",
                value: MenuBarMetricValueFormatter.formatPercent(snapshot.cpuUsageRatio),
                in: rect,
                tagWidth: 25.0
            )

        case .gpuUsage:
            drawTagValue(
                tag: "GPU",
                value: MenuBarMetricValueFormatter.formatPercent(snapshot.gpuUsageRatio),
                in: rect,
                tagWidth: 25.0
            )

        case .memoryUsage:
            let memTone = memoryAlertTone(for: snapshot)
            drawTagValue(
                tag: memTone == .normal ? "MEM" : "MEM!",
                value: formattedMemoryValue(for: snapshot),
                in: rect,
                tagWidth: memTone == .normal ? 28.0 : 32.0,
                tone: memTone
            )

        case .cpuTemperature:
            let tempTone = temperatureAlertTone(for: snapshot)
            drawTagValue(
                tag: tempTone == .normal ? "" : "▲",
                value: MenuBarMetricValueFormatter.formatTemperatureCelsius(snapshot.cpuTemperatureCelsius),
                in: rect,
                tagWidth: tempTone == .normal ? 0 : 10.0,
                tone: tempTone
            )

        case .fanSpeed:
            drawTagValue(
                tag: "",
                value: MenuBarMetricValueFormatter.formatFanSpeed(snapshot.fanCurrentRPM, unit: snapshot.fanUnit),
                in: rect,
                tagWidth: 0
            )

        case .sleepGuardBadge:
            drawSleepGuardBadge(
                in: rect,
                ctx: ctx,
                snapshot: snapshot,
                isTemplate: isTemplate,
                largeSingleLine: true
            )
        }
    }

    private static func drawSleepGuardBadge(
        in rect: CGRect,
        ctx: CGContext,
        snapshot: MenuBarMetricsRenderSnapshot,
        isTemplate: Bool,
        largeSingleLine: Bool
    ) {
        guard snapshot.sleepGuardActive else { return }
        let color = primaryColor(
            tone: .info,
            isTemplate: isTemplate,
            useSemanticColors: snapshot.useSemanticAlertColors
        )

        let symbolName = snapshot.sleepGuardPreventsDisplay ? "sun.max.fill" : "bolt.shield.fill"
        let glyphSize: CGFloat = largeSingleLine ? 12.0 : 11.0
        let glyphY = max(0, (rect.height - glyphSize) * 0.5)
        let glyphRect = NSRect(x: rect.minX + 1.0, y: glyphY, width: glyphSize + 1.5, height: glyphSize)

        if let baseSymbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil) {
            let config = NSImage.SymbolConfiguration(pointSize: glyphSize, weight: .semibold)
            let configured = baseSymbol.withSymbolConfiguration(config) ?? baseSymbol
            // Tint into an offscreen tinted copy so both template (black alpha) and semantic blue render crisply
            let tinted = NSImage(size: glyphRect.size, flipped: true) { drawRect in
                configured.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
                color.setFill()
                drawRect.fill(using: .sourceIn)
                return true
            }
            tinted.draw(in: glyphRect)
        } else {
            ctx.saveGState()
            ctx.setFillColor(color.cgColor)
            ctx.fillEllipse(in: CGRect(x: rect.minX + 3, y: rect.midY - 4, width: 8, height: 8))
            ctx.restoreGState()
        }

        if let countdown = snapshot.sleepGuardCountdownText, !countdown.isEmpty {
            let rightAlign = NSMutableParagraphStyle()
            rightAlign.alignment = .right
            rightAlign.lineBreakMode = .byClipping

            let font = largeSingleLine
                ? NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
                : NSFont.monospacedDigitSystemFont(ofSize: 9.0, weight: .semibold)
            let textH: CGFloat = largeSingleLine ? 14.5 : 11.5
            let textY = max(0, (rect.height - textH) * 0.5)
            let textX = glyphRect.maxX + 1.5
            NSString(string: countdown).draw(
                in: NSRect(x: textX, y: textY, width: max(1, rect.maxX - textX), height: textH),
                withAttributes: [
                    .font: font,
                    .foregroundColor: color,
                    .paragraphStyle: rightAlign
                ]
            )
        }
    }
}
