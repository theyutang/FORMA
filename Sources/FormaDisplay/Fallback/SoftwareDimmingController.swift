import AppKit
import CoreGraphics
import FormaCore
import Foundation
import os

private struct DimmerObserverState: @unchecked Sendable {
    var screenObserver: NSObjectProtocol?
    var terminationObserver: NSObjectProtocol?
}

@MainActor
public final class SoftwareDimmingController {
    public nonisolated static let maxSafeOverlayOpacity: Double = HybridBrightnessMapping.maxSafeOverlayOpacity

    private var overlayPanels: [UInt32: NSPanel] = [:]
    private var brightnessByDisplayID: [UInt32: Double] = [:]
    private var opacityByDisplayID: [UInt32: Double] = [:]
    private let observerBox = OSAllocatedUnfairLock(initialState: DimmerObserverState())

    public init() {}

    deinit {
        Self.removeObservers(from: observerBox)
    }

    public nonisolated static func overlayOpacity(forNormalizedBrightness brightness: Double) -> Double {
        let clamped = min(max(brightness, 0.0), 1.0)
        return (1.0 - clamped) * maxSafeOverlayOpacity
    }

    public func currentBrightness(for displayID: UInt32) -> Double {
        brightnessByDisplayID[displayID] ?? 1.0
    }

    public func currentOverlayOpacity(for displayID: UInt32) -> Double {
        opacityByDisplayID[displayID] ?? 0.0
    }

    public func applyBrightness(_ brightness: Double, for displayID: UInt32) {
        let clamped = min(max(brightness, 0.0), 1.0)
        brightnessByDisplayID[displayID] = clamped
        let alpha = clamped >= 0.998 ? 0.0 : Self.overlayOpacity(forNormalizedBrightness: clamped)
        applyOverlayOpacity(alpha, for: displayID)
    }

    public func applyOverlayOpacity(_ opacity: Double, for displayID: UInt32) {
        let clampedAlpha = min(max(opacity, 0.0), Self.maxSafeOverlayOpacity)
        opacityByDisplayID[displayID] = clampedAlpha

        guard NSApp != nil else { return }

        if clampedAlpha <= 0.002 {
            removeOverlay(for: displayID)
            updateLifecycleObservers()
            return
        }

        guard let screen = Self.screen(for: displayID) else {
            removeOverlay(for: displayID)
            updateLifecycleObservers()
            return
        }

        let panel = overlayPanels[displayID] ?? makeOverlayPanel(for: screen)
        panel.setFrame(screen.frame, display: true)
        panel.backgroundColor = NSColor.black.withAlphaComponent(clampedAlpha)
        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
        overlayPanels[displayID] = panel
        updateLifecycleObservers()
    }

    public func removeOverlay(for displayID: UInt32) {
        opacityByDisplayID[displayID] = 0.0
        if let panel = overlayPanels.removeValue(forKey: displayID) {
            panel.orderOut(nil)
            panel.close()
        }
        updateLifecycleObservers()
    }

    public func reconcile(activeOverlayDisplayIDs: Set<UInt32>) {
        let staleIDs = Set(overlayPanels.keys).subtracting(activeOverlayDisplayIDs)
        for id in staleIDs {
            removeOverlay(for: id)
        }
        for id in overlayPanels.keys {
            if let screen = Self.screen(for: id), let panel = overlayPanels[id] {
                panel.setFrame(screen.frame, display: true)
            }
        }
        updateLifecycleObservers()
    }

    public func resetAll() {
        for panel in overlayPanels.values {
            panel.orderOut(nil)
            panel.close()
        }
        overlayPanels.removeAll()
        brightnessByDisplayID.removeAll()
        opacityByDisplayID.removeAll()
        Self.removeObservers(from: observerBox)
        // Intentionally do NOT call CGDisplayRestoreColorSyncSettings() here:
        // SoftwareDimmingController strictly uses window overlays and never modifies Gamma LUTs,
        // so leaving ColorSync untouched preserves user Night Shift / True Tone / ICC calibration.
    }

    private func makeOverlayPanel(for screen: NSScreen) -> NSPanel {
        let panel = NSPanel(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        // Sit one level below CGShieldingWindowLevel so FORMA's own OSD (Shield + 1) stays bright above the overlay
        panel.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()) - 1)
        panel.collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .stationary,
            .ignoresCycle
        ]
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.sharingType = .none
        panel.isReleasedWhenClosed = false
        return panel
    }

    private func updateLifecycleObservers() {
        if overlayPanels.isEmpty {
            Self.removeObservers(from: observerBox)
            return
        }

        let (hasScreenObs, hasTermObs) = observerBox.withLock {
            ($0.screenObserver != nil, $0.terminationObserver != nil)
        }

        if !hasScreenObs {
            let obs = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.syncAllPanelFrames()
                }
            }
            observerBox.withLockUnchecked { $0.screenObserver = obs }
        }

        if !hasTermObs {
            let obs = NotificationCenter.default.addObserver(
                forName: NSApplication.willTerminateNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.resetAll()
                }
            }
            observerBox.withLockUnchecked { $0.terminationObserver = obs }
        }
    }

    private nonisolated static func removeObservers(from box: OSAllocatedUnfairLock<DimmerObserverState>) {
        let (screenObs, termObs) = box.withLockUnchecked { state -> (NSObjectProtocol?, NSObjectProtocol?) in
            let s = state.screenObserver
            let t = state.terminationObserver
            state.screenObserver = nil
            state.terminationObserver = nil
            return (s, t)
        }
        if let screenObs {
            NotificationCenter.default.removeObserver(screenObs)
        }
        if let termObs {
            NotificationCenter.default.removeObserver(termObs)
        }
    }

    private func syncAllPanelFrames() {
        for (displayID, panel) in overlayPanels {
            if let screen = Self.screen(for: displayID) {
                panel.setFrame(screen.frame, display: true)
            } else {
                panel.orderOut(nil)
            }
        }
    }

    static func screen(for displayID: UInt32) -> NSScreen? {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        return NSScreen.screens.first { screen in
            (screen.deviceDescription[key] as? NSNumber)?.uint32Value == displayID
        }
    }
}
