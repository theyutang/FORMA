import FormaCore
import Foundation

public struct MenuBarMetricsPersistedConfiguration: Sendable, Equatable {
    public let order: [MenuBarMetricItem]
    public let enabled: Set<MenuBarMetricItem>
    public let layoutStyle: MenuBarMetricsLayoutStyle
    public let memoryUnit: MenuBarMemoryDisplayUnit
    public let fanUnit: MenuBarFanDisplayUnit
    public let hideBrandIconWhenMetricsVisible: Bool
    public let useSemanticAlertColors: Bool
}

extension FormaAppState {
    private enum MenuBarMetricsStorageKey {
        static let migrated = "forma.menuBar.metrics.migrated.v1"
        static let order = "forma.menuBar.metrics.order.v1"
        static let enabled = "forma.menuBar.metrics.enabled.v1"
        static let layoutStyle = "forma.menuBar.metrics.layoutStyle.v1"
        static let memoryUnit = "forma.menuBar.metrics.memoryUnit.v1"
        static let fanUnit = "forma.menuBar.metrics.fanUnit.v1"
        static let hideBrandIcon = "forma.menuBar.metrics.hideBrandIcon.v1"
        static let semanticColors = "forma.menuBar.metrics.semanticColors.v1"
    }

    public static let menuBarWidthSoftWarningThreshold: CGFloat = 220

    // MARK: - Persistence & Lossless Legacy Migration

    internal static func loadAndMigrateMenuBarMetricsConfiguration(
        from defaults: UserDefaults,
        legacyNetworkSpeedEnabled: Bool,
        legacyNetworkSpeedLocation: NetworkSpeedDisplayLocation,
        legacyNetworkSpeedStyle: MenuBarNetworkSpeedStyle
    ) -> MenuBarMetricsPersistedConfiguration {
        let order = loadNormalizedMetricOrder(from: defaults)
        let memoryUnit = defaults.string(forKey: MenuBarMetricsStorageKey.memoryUnit)
            .flatMap(MenuBarMemoryDisplayUnit.init(rawValue:)) ?? .percent
        let fanUnit = defaults.string(forKey: MenuBarMetricsStorageKey.fanUnit)
            .flatMap(MenuBarFanDisplayUnit.init(rawValue:)) ?? .compactK
        let hideBrandIcon = defaults.object(forKey: MenuBarMetricsStorageKey.hideBrandIcon) != nil
            ? defaults.bool(forKey: MenuBarMetricsStorageKey.hideBrandIcon)
            : false
        let useSemanticColors = defaults.object(forKey: MenuBarMetricsStorageKey.semanticColors) != nil
            ? defaults.bool(forKey: MenuBarMetricsStorageKey.semanticColors)
            : true

        let isMigrated = defaults.bool(forKey: MenuBarMetricsStorageKey.migrated)
        let enabled: Set<MenuBarMetricItem>
        let layoutStyle: MenuBarMetricsLayoutStyle

        if isMigrated {
            if let savedEnabled = defaults.stringArray(forKey: MenuBarMetricsStorageKey.enabled) {
                enabled = Set(savedEnabled.compactMap(MenuBarMetricItem.init(rawValue:)))
            } else {
                enabled = []
            }
            layoutStyle = defaults.string(forKey: MenuBarMetricsStorageKey.layoutStyle)
                .flatMap(MenuBarMetricsLayoutStyle.init(rawValue:)) ?? .minimalTwoLine
        } else {
            // Lossless migration from legacy single-metric network speed preferences
            if legacyNetworkSpeedEnabled && legacyNetworkSpeedLocation.showsInMenuBar {
                enabled = [.networkSpeed]
                layoutStyle = (legacyNetworkSpeedStyle == .singleLineHorizontal)
                    ? .singleLineLarge
                    : .minimalTwoLine
            } else {
                enabled = []
                layoutStyle = (legacyNetworkSpeedStyle == .singleLineHorizontal)
                    ? .singleLineLarge
                    : .minimalTwoLine
            }
            defaults.set(true, forKey: MenuBarMetricsStorageKey.migrated)
            defaults.set(order.map(\.rawValue), forKey: MenuBarMetricsStorageKey.order)
            defaults.set(enabled.map(\.rawValue), forKey: MenuBarMetricsStorageKey.enabled)
            defaults.set(layoutStyle.rawValue, forKey: MenuBarMetricsStorageKey.layoutStyle)
            defaults.set(memoryUnit.rawValue, forKey: MenuBarMetricsStorageKey.memoryUnit)
            defaults.set(fanUnit.rawValue, forKey: MenuBarMetricsStorageKey.fanUnit)
            defaults.set(hideBrandIcon, forKey: MenuBarMetricsStorageKey.hideBrandIcon)
            defaults.set(useSemanticColors, forKey: MenuBarMetricsStorageKey.semanticColors)
        }

        return MenuBarMetricsPersistedConfiguration(
            order: order,
            enabled: enabled,
            layoutStyle: layoutStyle,
            memoryUnit: memoryUnit,
            fanUnit: fanUnit,
            hideBrandIconWhenMetricsVisible: hideBrandIcon,
            useSemanticAlertColors: useSemanticColors
        )
    }

    private static func loadNormalizedMetricOrder(from defaults: UserDefaults) -> [MenuBarMetricItem] {
        guard let rawList = defaults.stringArray(forKey: MenuBarMetricsStorageKey.order) else {
            return MenuBarMetricItem.defaultOrder
        }
        var seen = Set<MenuBarMetricItem>()
        var resolved: [MenuBarMetricItem] = []
        for raw in rawList {
            if let item = MenuBarMetricItem(rawValue: raw), seen.insert(item).inserted {
                resolved.append(item)
            }
        }
        for missing in MenuBarMetricItem.defaultOrder where seen.insert(missing).inserted {
            resolved.append(missing)
        }
        return resolved
    }

    internal func persistMenuBarMetricOrder() {
        userDefaults.set(menuBarMetricOrder.map(\.rawValue), forKey: MenuBarMetricsStorageKey.order)
    }

    internal func persistEnabledMenuBarMetrics() {
        userDefaults.set(true, forKey: MenuBarMetricsStorageKey.migrated)
        userDefaults.set(enabledMenuBarMetrics.map(\.rawValue), forKey: MenuBarMetricsStorageKey.enabled)
    }

    internal func persistMenuBarMetricsLayoutStyle() {
        userDefaults.set(menuBarMetricsLayoutStyle.rawValue, forKey: MenuBarMetricsStorageKey.layoutStyle)
    }

    internal func persistMenuBarMemoryDisplayUnit() {
        userDefaults.set(menuBarMemoryDisplayUnit.rawValue, forKey: MenuBarMetricsStorageKey.memoryUnit)
    }

    internal func persistMenuBarFanDisplayUnit() {
        userDefaults.set(menuBarFanDisplayUnit.rawValue, forKey: MenuBarMetricsStorageKey.fanUnit)
    }

    internal func persistHideBrandIconWhenMetricsVisible() {
        userDefaults.set(hideBrandIconWhenMetricsVisible, forKey: MenuBarMetricsStorageKey.hideBrandIcon)
    }

    internal func persistMenuBarUsesSemanticAlertColors() {
        userDefaults.set(menuBarUsesSemanticAlertColors, forKey: MenuBarMetricsStorageKey.semanticColors)
    }

    // MARK: - Bidirectional Sync with Legacy Network Speed Properties

    internal func syncMenuBarNetworkMetricFromLegacyIfNeeded() {
        guard !isSyncingLegacyNetworkPrefs else { return }
        isSyncingLegacyNetworkPrefs = true
        defer { isSyncingLegacyNetworkPrefs = false }

        let wantsMenuBarNet = isNetworkSpeedEnabled && networkSpeedDisplayLocation.showsInMenuBar
        if wantsMenuBarNet {
            if !enabledMenuBarMetrics.contains(.networkSpeed) {
                var next = enabledMenuBarMetrics
                next.insert(.networkSpeed)
                enabledMenuBarMetrics = next
            }
        } else {
            if enabledMenuBarMetrics.contains(.networkSpeed) {
                var next = enabledMenuBarMetrics
                next.remove(.networkSpeed)
                enabledMenuBarMetrics = next
            }
        }
    }

    internal func syncLegacyNetworkPrefsFromMetricsIfNeeded() {
        guard !isSyncingLegacyNetworkPrefs else { return }
        isSyncingLegacyNetworkPrefs = true
        defer { isSyncingLegacyNetworkPrefs = false }

        let wantsMenuBarNet = enabledMenuBarMetrics.contains(.networkSpeed)
        if wantsMenuBarNet {
            if !isNetworkSpeedEnabled {
                isNetworkSpeedEnabled = true
                networkSpeedDisplayLocation = .menuBarOnly
            } else if !networkSpeedDisplayLocation.showsInMenuBar {
                networkSpeedDisplayLocation = .menuBarAndPopover
            }
        } else {
            if networkSpeedDisplayLocation == .menuBarAndPopover {
                networkSpeedDisplayLocation = .popoverOnly
            } else if networkSpeedDisplayLocation == .menuBarOnly {
                networkSpeedDisplayLocation = .popoverOnly
                isNetworkSpeedEnabled = false
            }
        }
    }

    internal func syncMenuBarLayoutStyleFromLegacyIfNeeded() {
        guard !isSyncingLegacyNetworkPrefs else { return }
        isSyncingLegacyNetworkPrefs = true
        defer { isSyncingLegacyNetworkPrefs = false }

        switch menuBarNetworkSpeedStyle {
        case .singleLineHorizontal:
            if menuBarMetricsLayoutStyle != .singleLineLarge {
                menuBarMetricsLayoutStyle = .singleLineLarge
            }
        case .compactTwoLine:
            if menuBarMetricsLayoutStyle == .singleLineLarge {
                menuBarMetricsLayoutStyle = .minimalTwoLine
            }
        }
    }

    internal func syncLegacyNetworkStyleFromMetricsIfNeeded() {
        guard !isSyncingLegacyNetworkPrefs else { return }
        isSyncingLegacyNetworkPrefs = true
        defer { isSyncingLegacyNetworkPrefs = false }

        let target: MenuBarNetworkSpeedStyle = (menuBarMetricsLayoutStyle == .singleLineLarge)
            ? .singleLineHorizontal
            : .compactTwoLine
        if menuBarNetworkSpeedStyle != target {
            menuBarNetworkSpeedStyle = target
        }
    }

    public func setShowsNetworkSpeedInPopover(_ enabled: Bool) {
        isSyncingLegacyNetworkPrefs = true
        defer {
            isSyncingLegacyNetworkPrefs = false
            updateSamplingMode()
        }
        let hasMenuBarNet = enabledMenuBarMetrics.contains(.networkSpeed)
        if enabled {
            isNetworkSpeedEnabled = true
            networkSpeedDisplayLocation = hasMenuBarNet ? .menuBarAndPopover : .popoverOnly
        } else {
            if hasMenuBarNet {
                isNetworkSpeedEnabled = true
                networkSpeedDisplayLocation = .menuBarOnly
            } else {
                networkSpeedDisplayLocation = .popoverOnly
                isNetworkSpeedEnabled = false
            }
        }
    }

    // MARK: - Dynamic Hardware Capability Probing & Exact Sampling Masks

    /// Strictly hides battery on battery-less desktop Macs (e.g. Mac mini) with 0 battery sampling.
    public var menuBarHasBattery: Bool {
        if let hasBattery = capabilities?.hasBattery {
            return hasBattery
        }
        return systemSnapshot.metrics.battery != nil
    }

    /// Dynamically hides fan-only item on fanless Macs (e.g. MacBook Air) while keeping thermal-only fallback.
    public var menuBarHasFans: Bool {
        if !thermalSnapshot.fans.isEmpty {
            return true
        }
        if let fanCount = capabilities?.fanCount {
            return fanCount > 0
        }
        return true
    }

    public var availableMenuBarMetricItems: [MenuBarMetricItem] {
        menuBarMetricOrder.filter { $0.isAvailable(hasBattery: menuBarHasBattery, hasFans: menuBarHasFans) }
    }

    public var orderedEnabledMenuBarMetrics: [MenuBarMetricItem] {
        availableMenuBarMetricItems.filter { enabledMenuBarMetrics.contains($0) }
    }

    public var effectiveMenuBarSystemMetricMask: MenuBarSystemMetricMask {
        var mask: MenuBarSystemMetricMask = []
        for item in orderedEnabledMenuBarMetrics {
            mask.formUnion(item.systemMetricMask)
        }
        if !menuBarHasBattery {
            mask.remove(.battery)
        }
        return mask
    }

    public var requiresThermalMenuBarSampling: Bool {
        orderedEnabledMenuBarMetrics.contains(where: \.requiresThermalSampling)
    }

    public var needsSystemMenuBarSampling: Bool {
        hasSystemController && !effectiveMenuBarSystemMetricMask.isEmpty
    }

    public var needsThermalMenuBarSampling: Bool {
        hasThermalController && requiresThermalMenuBarSampling
    }

    public var menuBarMetricOverlapWarnings: [MenuBarMetricsOverlapWarning] {
        MenuBarMetricsCatalog.overlapWarnings(
            for: orderedEnabledMenuBarMetrics,
            hasFans: menuBarHasFans
        )
    }

    public var estimatedMenuBarTotalWidth: CGFloat {
        MenuBarBrandIconRenderer.estimatedWidth(for: makeMenuBarRenderSnapshot())
    }

    public var isMenuBarWidthWarningActive: Bool {
        estimatedMenuBarTotalWidth > Self.menuBarWidthSoftWarningThreshold
    }

    /// Only true when the user enabled `sleepGuardBadge` AND a timed manual sleep assertion is actively counting down.
    /// Keeps `FormaMenuBarLabelView` strictly 0-timer when no timed sleep assertion is running.
    public var needsSleepCountdownMinuteTick: Bool {
        guard enabledMenuBarMetrics.contains(.sleepGuardBadge) else { return false }
        let assertion = systemSnapshot.sleepAssertion
        return assertion.manualMode.isPreventingSleep && assertion.expiresAt != nil
    }

    public var menuBarSamplingSummaryText: String {
        let sysActive = needsSystemMenuBarSampling
        let thrmActive = needsThermalMenuBarSampling
        if !sysActive && !thrmActive {
            if enabledMenuBarMetrics.contains(.sleepGuardBadge) {
                return "严格 0 轮询（纯事件驱动）"
            }
            return "严格 0 轮询（后台休眠）"
        }
        var parts: [String] = []
        if sysActive {
            let mask = effectiveMenuBarSystemMetricMask
            var names: [String] = []
            if mask.contains(.network) { names.append("网速") }
            if mask.contains(.cpu) { names.append("CPU") }
            if mask.contains(.memory) { names.append("内存") }
            if mask.contains(.gpu) { names.append("GPU") }
            if mask.contains(.diskIO) { names.append("磁盘") }
            if mask.contains(.battery) { names.append("电池") }
            parts.append("系统掩码 \(names.joined(separator: "/"))")
        }
        if thrmActive {
            parts.append("温控 5s 轻采")
        }
        return parts.joined(separator: " + ")
    }

    // MARK: - Metric Toggle, Ordering & Presets

    public func isMenuBarMetricEnabled(_ item: MenuBarMetricItem) -> Bool {
        enabledMenuBarMetrics.contains(item)
    }

    public func setMenuBarMetricEnabled(_ enabled: Bool, for item: MenuBarMetricItem) {
        if enabled && !item.isAvailable(hasBattery: menuBarHasBattery, hasFans: menuBarHasFans) {
            return
        }
        var next = enabledMenuBarMetrics
        if enabled {
            next.insert(item)
        } else {
            next.remove(item)
        }
        guard next != enabledMenuBarMetrics else { return }
        enabledMenuBarMetrics = next
    }

    public func moveMenuBarMetricUp(_ item: MenuBarMetricItem) {
        let visible = availableMenuBarMetricItems
        guard let visibleIdx = visible.firstIndex(of: item), visibleIdx > 0 else { return }
        let prevVisible = visible[visibleIdx - 1]
        guard let fromIdx = menuBarMetricOrder.firstIndex(of: item),
              let toIdx = menuBarMetricOrder.firstIndex(of: prevVisible)
        else {
            return
        }
        var reordered = menuBarMetricOrder
        reordered.swapAt(fromIdx, toIdx)
        menuBarMetricOrder = reordered
    }

    public func moveMenuBarMetricDown(_ item: MenuBarMetricItem) {
        let visible = availableMenuBarMetricItems
        guard let visibleIdx = visible.firstIndex(of: item), visibleIdx < visible.count - 1 else { return }
        let nextVisible = visible[visibleIdx + 1]
        guard let fromIdx = menuBarMetricOrder.firstIndex(of: item),
              let toIdx = menuBarMetricOrder.firstIndex(of: nextVisible)
        else {
            return
        }
        var reordered = menuBarMetricOrder
        reordered.swapAt(fromIdx, toIdx)
        menuBarMetricOrder = reordered
    }

    public func applyMenuBarMetricsPreset(_ preset: MenuBarMetricsPreset) {
        let desired = preset.items(hasBattery: menuBarHasBattery, hasFans: menuBarHasFans)
        enabledMenuBarMetrics = Set(desired)
        if !desired.isEmpty {
            var reordered = desired
            for item in menuBarMetricOrder where !reordered.contains(item) {
                reordered.append(item)
            }
            menuBarMetricOrder = reordered
        }
    }

    public func deduplicateOverlappingMenuBarMetrics() {
        let deduped = MenuBarMetricsCatalog.deduplicatedMetrics(
            from: orderedEnabledMenuBarMetrics,
            hasFans: menuBarHasFans
        )
        let next = Set(deduped)
        guard next != enabledMenuBarMetrics else { return }
        enabledMenuBarMetrics = next
    }

    public func resetMenuBarMetricsConfiguration() {
        menuBarMetricOrder = MenuBarMetricItem.defaultOrder
        enabledMenuBarMetrics = []
        menuBarMetricsLayoutStyle = .minimalTwoLine
        menuBarMemoryDisplayUnit = .percent
        menuBarFanDisplayUnit = .compactK
        hideBrandIconWhenMetricsVisible = false
        menuBarUsesSemanticAlertColors = true
    }

    // MARK: - Live Snapshot Assembly (Reality First + Clean Sleep Expiry Boundary)

    public func makeMenuBarRenderSnapshot(now: Date = Date()) -> MenuBarMetricsRenderSnapshot {
        let metrics = systemSnapshot.metrics
        let sleep = systemSnapshot.sleepAssertion

        // Closing Detail #4: Never get stuck displaying "0m" when TimelineView(.everyMinute) crosses expiresAt.
        let resolvedSleepActive: Bool
        let resolvedCountdown: String?
        let resolvedPreventsDisplay: Bool

        if sleep.manualMode.isPreventingSleep, let expiresAt = sleep.expiresAt, now >= expiresAt {
            if !sleep.activeRuleMatchedApps.isEmpty {
                let ruleMode = sleep.appRules
                    .filter { $0.isEnabled && sleep.activeRuleMatchedApps.contains($0.appName) }
                    .map(\.assertionMode)
                    .max(by: { lhs, rhs in
                        (lhs == .preventIdleSleep ? 1 : 2) < (rhs == .preventIdleSleep ? 1 : 2)
                    }) ?? .preventIdleSleep
                resolvedSleepActive = true
                resolvedCountdown = nil
                resolvedPreventsDisplay = (ruleMode == .preventDisplaySleep)
            } else {
                resolvedSleepActive = false
                resolvedCountdown = nil
                resolvedPreventsDisplay = false
            }
        } else {
            resolvedSleepActive = sleep.effectiveMode.isPreventingSleep
            resolvedCountdown = MenuBarMetricValueFormatter.formatSleepCountdown(
                expiresAt: sleep.manualMode.isPreventingSleep ? sleep.expiresAt : nil,
                now: now
            )
            resolvedPreventsDisplay = (sleep.effectiveMode == .preventDisplaySleep)
        }

        let cpuTemp = thermalSnapshot.coreAverageCelsius(in: .cpu)
            ?? thermalSnapshot.averageCelsius(in: .cpu)
            ?? thermalSnapshot.peakCelsius(in: .cpu)
        let fanRPM = menuBarHasFans ? thermalSnapshot.fans.first?.currentRPM : nil

        let battery = menuBarHasBattery ? metrics.battery : nil

        return MenuBarMetricsRenderSnapshot(
            iconStyle: menuBarIconStyle,
            layoutStyle: menuBarMetricsLayoutStyle,
            orderedEnabledItems: orderedEnabledMenuBarMetrics,
            hideBrandIconWhenMetricsVisible: hideBrandIconWhenMetricsVisible,
            useSemanticAlertColors: menuBarUsesSemanticAlertColors,
            memoryUnit: menuBarMemoryDisplayUnit,
            fanUnit: menuBarFanDisplayUnit,
            hasBattery: menuBarHasBattery,
            hasFans: menuBarHasFans,
            networkUploadBytesPerSec: metrics.networkUploadBytesPerSec,
            networkDownloadBytesPerSec: metrics.networkDownloadBytesPerSec,
            diskReadBytesPerSec: metrics.diskReadBytesPerSec,
            diskWriteBytesPerSec: metrics.diskWriteBytesPerSec,
            cpuUsageRatio: metrics.totalCPUUsage,
            gpuUsageRatio: metrics.gpuUsage,
            memoryUsedBytes: metrics.memoryUsedBytes,
            memoryTotalBytes: metrics.memoryTotalBytes,
            memoryPressure: metrics.memoryPressure,
            cpuTemperatureCelsius: cpuTemp,
            fanCurrentRPM: fanRPM,
            batteryChargePercent: battery?.chargePercent,
            batteryPowerWatts: battery?.powerWatts,
            batteryIsPluggedIn: battery?.isPluggedIn ?? false,
            batteryIsCharging: battery?.isCharging ?? false,
            sleepGuardActive: resolvedSleepActive,
            sleepGuardPreventsDisplay: resolvedPreventsDisplay,
            sleepGuardCountdownText: resolvedCountdown
        )
    }
}
