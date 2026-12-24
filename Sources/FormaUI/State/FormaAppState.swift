import AppKit
import FormaCore
import Foundation
import Observation
import os
import UniformTypeIdentifiers

private struct AppStateLifecycleBox: @unchecked Sendable {
    var activeProbeTask: Task<Void, Never>?
    var defaultOutputSelectionTask: Task<Void, Never>?
    var defaultInputSelectionTask: Task<Void, Never>?
    var displayMuteTasks: [UInt32: Task<Void, Never>] = [:]
    var audioMuteTasks: [SliderSlotKey: Task<Void, Never>] = [:]
    var samplingModeTask: Task<Void, Never>?
    var eventSubscriptionTask: Task<Void, Never>?
    var displayStreamTask: Task<Void, Never>?
    var hotkeyStatusStreamTask: Task<Void, Never>?
    var audioStreamTask: Task<Void, Never>?
    var thermalStreamTask: Task<Void, Never>?
    var systemStreamTask: Task<Void, Never>?
    var sceneStreamTask: Task<Void, Never>?
    var appActiveObserver: NSObjectProtocol?
    var workspaceAppObservers: [NSObjectProtocol] = []
}

@Observable
@MainActor
public final class FormaAppState {
    private static let layoutStyleDefaultsKey = "forma.menuBar.layoutStyle"
    private static let popoverVisualStyleDefaultsKey = "forma.menuBar.popoverVisualStyle.v1"
    private static let showVisualStyleSwitcherDefaultsKey = "forma.menuBar.showVisualStyleSwitcher.v1"
    private static let menuBarIconStyleDefaultsKey = "forma.menuBar.iconStyle"
    private static let networkSpeedEnabledDefaultsKey = "forma.menuBar.networkSpeed.enabled"
    private static let networkSpeedLocationDefaultsKey = "forma.menuBar.networkSpeed.location"
    private static let networkSpeedStyleDefaultsKey = "forma.menuBar.networkSpeed.style"
    private static let sliderStyleDefaultsKey = "forma.ui.sliderStyle"
    private static let popoverScrollbarStyleDefaultsKey = "forma.menuBar.scrollbarStyle"
    private static let showPopoverDemoBarDefaultsKey = "forma.menuBar.showDemoSwitcher"
    private static let popoverCardOrderDefaultsKey = "forma.menuBar.cardOrder"
    private static let enabledPopoverCardsDefaultsKey = "forma.menuBar.enabledCards"
    private static let enabledPopoverCardsMigrationVersionKey = "forma.menuBar.enabledCards.migrationVersion"
    private static let currentEnabledCardsMigrationVersion = 2
    private static let quickFanControlsInPopoverDefaultsKey = "forma.menuBar.quickFanControls.enabled"
    private static let thermalSmoothingProfileDefaultsKey = "forma.thermal.smoothingProfile.v1"
    private static let thermalTempAggregationDefaultsKey = "forma.thermal.temperatureAggregation.v1"
    private static let thermalFixedTargetRPMDefaultsKey = "forma.thermal.fixedTargetRPM.v1"

    public private(set) var capabilities: HardwareCapabilities?
    public private(set) var modules: [FormaModuleDescriptor] = []
    public private(set) var isProbing = false
    public private(set) var isReprobingDisplays = false
    public private(set) var lastProbedAt: Date?
    public private(set) var samplingMode: SamplingMode = .idle

    public private(set) var displaySnapshots: [UInt32: DisplayControlSnapshot] = [:]
    public var selectedExternalDisplayID: UInt32?
    public var pendingInputSources: [UInt32: UInt16] = [:]
    public private(set) var hotkeyConfiguration = DisplayHotkeyConfiguration()
    public private(set) var hotkeyStatus = DisplayHotkeyStatus()
    public private(set) var displayErrorMessage: String?

    public private(set) var audioSnapshot = AudioStateSnapshot()
    public var isAudioOutputListExpanded = false
    public var isAppMixerExpanded = false
    public private(set) var audioErrorMessage: String?
    public private(set) var isVerifyingAudioCapture = false

    public private(set) var thermalSnapshot: ThermalSnapshot = .empty
    public var expandedThermalCategories: Set<ThermalSensorCategory> = []
    public private(set) var isRegisteringThermalHelper = false
    public private(set) var isApplyingThermalMode = false
    public private(set) var thermalErrorMessage: String?
    public private(set) var thermalStatusNotice: String?
    public private(set) var thermalAutoFallbackNotice: String?
    public private(set) var thermalSmoothingProfile: ThermalSmoothingProfile = .balanced
    public private(set) var thermalTemperatureAggregation: ThermalTemperatureAggregation = .average
    public var fixedFanTargetRPM: Int = 1800

    public private(set) var sceneSnapshot = SceneStateSnapshot()
    public private(set) var isExecutingSceneID: UUID?
    public private(set) var isRevertingScene = false
    public private(set) var sceneErrorMessage: String?
    public private(set) var sceneStatusNotice: String?

    public private(set) var systemSnapshot: SystemStateSnapshot = .empty
    public private(set) var systemErrorMessage: String?
    public private(set) var systemStatusNotice: String?
    public private(set) var ejectingVolumePaths: Set<String> = []
    public var selectedSleepDurationPreset: SleepAssertionDurationPreset = .indefinite
    public var selectedAppRuleModeDraft: SleepAssertionMode = .preventIdleSleep
    public var isDeveloperPortsExpanded = false
    public private(set) var listeningPorts: [ListeningPortEntry] = []
    public private(set) var isScanningPorts = false
    public private(set) var lastPortsScannedAt: Date?
    public var portSearchQuery: String = ""
    public var pendingTerminatePortEntry: ListeningPortEntry?

    public var selectedConsoleSection: ConsoleSection? = .overview
    public var isOverviewDiagnosticsExpanded = false
    public var isDisplayDiagnosticsExpanded = false
    public var isMenuBarLabOptionsExpanded = false
    public var isAudioDiagnosticsExpanded = false
    public private(set) var popoverContentHeight: CGFloat = 0
    public private(set) var loginItemStatus: LoginItemStatus = .notRegistered
    public private(set) var loginItemErrorMessage: String?
    public private(set) var isRunningFromApplications: Bool = false
    public private(set) var isRequestingUnifiedPermissions: Bool = false
    public private(set) var unifiedPermissionNotice: String?

    public let sliderInteraction = SliderInteractionTracker()
    public let popoverScrollState = PopoverScrollIndicatorState()
    public let thermalCurveEditor = ThermalCurveEditorState()
    public let sceneEditor = SceneEditorState()
    public var demoSliderPreviewValue: Double = 0.68

    public var selectedLayoutStyle: MenuBarLayoutStyle {
        didSet {
            userDefaults.set(selectedLayoutStyle.rawValue, forKey: Self.layoutStyleDefaultsKey)
        }
    }

    public var popoverVisualStyle: FormaPopoverVisualStyle {
        didSet {
            userDefaults.set(popoverVisualStyle.rawValue, forKey: Self.popoverVisualStyleDefaultsKey)
        }
    }

    public var showVisualStyleSwitcherInPopover: Bool {
        didSet {
            userDefaults.set(showVisualStyleSwitcherInPopover, forKey: Self.showVisualStyleSwitcherDefaultsKey)
        }
    }

    public var menuBarIconStyle: MenuBarIconStyle {
        didSet {
            userDefaults.set(menuBarIconStyle.rawValue, forKey: Self.menuBarIconStyleDefaultsKey)
        }
    }

    public var isNetworkSpeedEnabled: Bool {
        didSet {
            userDefaults.set(isNetworkSpeedEnabled, forKey: Self.networkSpeedEnabledDefaultsKey)
            syncMenuBarNetworkMetricFromLegacyIfNeeded()
            updateSamplingMode()
        }
    }

    public var networkSpeedDisplayLocation: NetworkSpeedDisplayLocation {
        didSet {
            userDefaults.set(networkSpeedDisplayLocation.rawValue, forKey: Self.networkSpeedLocationDefaultsKey)
            syncMenuBarNetworkMetricFromLegacyIfNeeded()
            updateSamplingMode()
        }
    }

    public var menuBarNetworkSpeedStyle: MenuBarNetworkSpeedStyle {
        didSet {
            userDefaults.set(menuBarNetworkSpeedStyle.rawValue, forKey: Self.networkSpeedStyleDefaultsKey)
            syncMenuBarLayoutStyleFromLegacyIfNeeded()
        }
    }

    public var menuBarMetricOrder: [MenuBarMetricItem] {
        didSet {
            persistMenuBarMetricOrder()
        }
    }

    public var enabledMenuBarMetrics: Set<MenuBarMetricItem> {
        didSet {
            persistEnabledMenuBarMetrics()
            syncLegacyNetworkPrefsFromMetricsIfNeeded()
            updateSamplingMode()
        }
    }

    public var menuBarMetricsLayoutStyle: MenuBarMetricsLayoutStyle {
        didSet {
            persistMenuBarMetricsLayoutStyle()
            syncLegacyNetworkStyleFromMetricsIfNeeded()
        }
    }

    public var menuBarMemoryDisplayUnit: MenuBarMemoryDisplayUnit {
        didSet {
            persistMenuBarMemoryDisplayUnit()
        }
    }

    public var menuBarFanDisplayUnit: MenuBarFanDisplayUnit {
        didSet {
            persistMenuBarFanDisplayUnit()
        }
    }

    public var hideBrandIconWhenMetricsVisible: Bool {
        didSet {
            persistHideBrandIconWhenMetricsVisible()
        }
    }

    public var menuBarUsesSemanticAlertColors: Bool {
        didSet {
            persistMenuBarUsesSemanticAlertColors()
        }
    }

    public var sliderStyle: FormaSliderStyle {
        didSet {
            userDefaults.set(sliderStyle.rawValue, forKey: Self.sliderStyleDefaultsKey)
        }
    }

    public var popoverScrollbarStyle: PopoverScrollbarStyle {
        didSet {
            userDefaults.set(popoverScrollbarStyle.rawValue, forKey: Self.popoverScrollbarStyleDefaultsKey)
        }
    }

    public var showLayoutDemoSwitcherInPopover: Bool {
        didSet {
            userDefaults.set(showLayoutDemoSwitcherInPopover, forKey: Self.showPopoverDemoBarDefaultsKey)
        }
    }

    public var showsQuickFanControlsInPopover: Bool {
        didSet {
            userDefaults.set(showsQuickFanControlsInPopover, forKey: Self.quickFanControlsInPopoverDefaultsKey)
        }
    }

    public private(set) var popoverCardOrder: [PopoverCardID]
    public private(set) var enabledPopoverCards: Set<PopoverCardID>

    private var isPopoverOpen = false
    private var isConsoleOpen = false
    private var lastActivationRefreshAt: Date?
    private let activationRefreshCooldown: TimeInterval
    private var isUserInitiatedThermalAutoSwitch = false
    private var pendingThermalControlMode: ThermalControlMode?
    private var probeGeneration: UInt64 = 0
    private var defaultOutputSelectionGeneration: UInt64 = 0
    private var defaultInputSelectionGeneration: UInt64 = 0
    private var displayMuteGenerations: [UInt32: UInt64] = [:]
    private var audioMuteGenerations: [SliderSlotKey: UInt64] = [:]
    private var lastDispatchedModuleModes: [FormaModuleID: SamplingMode] = [:]
    private var lastDispatchedSystemMetricMask: MenuBarSystemMetricMask?
    internal var isSyncingLegacyNetworkPrefs = false
    private var appIconCache: [String: NSImage] = [:]
    private var cachedRegularApps: [(bundleID: String, name: String)] = []
    private var hasSeededRegularApps = false
    private let lifecycleBox = OSAllocatedUnfairLock(initialState: AppStateLifecycleBox())
    private var sliderCoordinator: SliderSendCoordinator!

    internal let userDefaults: UserDefaults
    private let probe: SystemCapabilityProbe
    private let eventBus: FormaEventBus
    private let registeredModules: [any FormaModule]
    private let displayController: (any DisplayControlling)?
    private let audioController: (any AudioControlling)?
    private let thermalController: (any ThermalControlling)?
    private let systemController: (any PowerAndSystemControlling)?
    private let sceneController: (any SceneControlling)?
    private let thermalCurveBridge: (any ThermalCurveBridging)?
    private let loginItemController: any LoginItemControlling

    public init(
        probe: SystemCapabilityProbe = SystemCapabilityProbe(),
        eventBus: FormaEventBus = FormaEventBus(),
        registeredModules: [any FormaModule] = [],
        displayController: (any DisplayControlling)? = nil,
        audioController: (any AudioControlling)? = nil,
        thermalController: (any ThermalControlling)? = nil,
        systemController: (any PowerAndSystemControlling)? = nil,
        sceneController: (any SceneControlling)? = nil,
        thermalCurveBridge: (any ThermalCurveBridging)? = nil,
        loginItemController: any LoginItemControlling = LiveLoginItemController(),
        userDefaults: UserDefaults = .standard,
        sliderSettleDuration: Duration = .milliseconds(350),
        bluetoothVolumeMinSendInterval: Duration = .milliseconds(130),
        activationRefreshCooldown: TimeInterval = 3.0
    ) {
        self.userDefaults = userDefaults
        self.activationRefreshCooldown = max(activationRefreshCooldown, 0)
        self.probe = probe
        self.eventBus = eventBus
        self.registeredModules = registeredModules
        self.displayController = displayController
        self.audioController = audioController
        self.thermalController = thermalController
        self.systemController = systemController
        self.sceneController = sceneController
        self.thermalCurveBridge = thermalCurveBridge
        self.loginItemController = loginItemController

        if let savedRaw = userDefaults.string(forKey: Self.layoutStyleDefaultsKey),
           let savedStyle = MenuBarLayoutStyle(rawValue: savedRaw) {
            self.selectedLayoutStyle = savedStyle
        } else {
            self.selectedLayoutStyle = .controlCenter
        }

        if let savedVisualRaw = userDefaults.string(forKey: Self.popoverVisualStyleDefaultsKey),
           let savedVisual = FormaPopoverVisualStyle(rawValue: savedVisualRaw) {
            self.popoverVisualStyle = savedVisual
        } else {
            self.popoverVisualStyle = .translucentTint
        }

        if userDefaults.object(forKey: Self.showVisualStyleSwitcherDefaultsKey) != nil {
            self.showVisualStyleSwitcherInPopover = userDefaults.bool(forKey: Self.showVisualStyleSwitcherDefaultsKey)
        } else {
            self.showVisualStyleSwitcherInPopover = false
        }

        if let savedIcon = userDefaults.string(forKey: Self.menuBarIconStyleDefaultsKey),
           let style = MenuBarIconStyle(rawValue: savedIcon) {
            self.menuBarIconStyle = style
        } else {
            self.menuBarIconStyle = .monochromeTemplate
        }

        let initialNetworkSpeedEnabled: Bool
        if userDefaults.object(forKey: Self.networkSpeedEnabledDefaultsKey) != nil {
            initialNetworkSpeedEnabled = userDefaults.bool(forKey: Self.networkSpeedEnabledDefaultsKey)
        } else {
            initialNetworkSpeedEnabled = true
        }
        self.isNetworkSpeedEnabled = initialNetworkSpeedEnabled

        let initialNetworkSpeedLocation: NetworkSpeedDisplayLocation
        if let savedLoc = userDefaults.string(forKey: Self.networkSpeedLocationDefaultsKey),
           let loc = NetworkSpeedDisplayLocation(rawValue: savedLoc) {
            initialNetworkSpeedLocation = loc
        } else {
            initialNetworkSpeedLocation = .popoverOnly
        }
        self.networkSpeedDisplayLocation = initialNetworkSpeedLocation

        let initialNetworkSpeedStyle: MenuBarNetworkSpeedStyle
        if let savedNetStyle = userDefaults.string(forKey: Self.networkSpeedStyleDefaultsKey),
           let netStyle = MenuBarNetworkSpeedStyle(rawValue: savedNetStyle) {
            initialNetworkSpeedStyle = netStyle
        } else {
            initialNetworkSpeedStyle = .compactTwoLine
        }
        self.menuBarNetworkSpeedStyle = initialNetworkSpeedStyle

        let metricsConfig = Self.loadAndMigrateMenuBarMetricsConfiguration(
            from: userDefaults,
            legacyNetworkSpeedEnabled: initialNetworkSpeedEnabled,
            legacyNetworkSpeedLocation: initialNetworkSpeedLocation,
            legacyNetworkSpeedStyle: initialNetworkSpeedStyle
        )
        self.menuBarMetricOrder = metricsConfig.order
        self.enabledMenuBarMetrics = metricsConfig.enabled
        self.menuBarMetricsLayoutStyle = metricsConfig.layoutStyle
        self.menuBarMemoryDisplayUnit = metricsConfig.memoryUnit
        self.menuBarFanDisplayUnit = metricsConfig.fanUnit
        self.hideBrandIconWhenMetricsVisible = metricsConfig.hideBrandIconWhenMetricsVisible
        self.menuBarUsesSemanticAlertColors = metricsConfig.useSemanticAlertColors

        if let savedSlider = userDefaults.string(forKey: Self.sliderStyleDefaultsKey),
           let slStyle = FormaSliderStyle(rawValue: savedSlider) {
            self.sliderStyle = slStyle
        } else {
            self.sliderStyle = .controlCenterFullCapsule
        }

        if let savedScroll = userDefaults.string(forKey: Self.popoverScrollbarStyleDefaultsKey),
           let scStyle = PopoverScrollbarStyle(rawValue: savedScroll) {
            self.popoverScrollbarStyle = scStyle
        } else {
            self.popoverScrollbarStyle = .microCapsule
        }

        self.showLayoutDemoSwitcherInPopover = userDefaults.bool(forKey: Self.showPopoverDemoBarDefaultsKey)
        if userDefaults.object(forKey: Self.quickFanControlsInPopoverDefaultsKey) != nil {
            self.showsQuickFanControlsInPopover = userDefaults.bool(forKey: Self.quickFanControlsInPopoverDefaultsKey)
        } else {
            self.showsQuickFanControlsInPopover = true
        }
        self.popoverCardOrder = Self.loadPopoverCardOrder(from: userDefaults)
        self.enabledPopoverCards = Self.loadEnabledPopoverCards(from: userDefaults)

        if let savedSmoothing = userDefaults.string(forKey: Self.thermalSmoothingProfileDefaultsKey),
           let smoothing = ThermalSmoothingProfile(rawValue: savedSmoothing) {
            self.thermalSmoothingProfile = smoothing
        } else {
            self.thermalSmoothingProfile = .balanced
        }

        if let savedAgg = userDefaults.string(forKey: Self.thermalTempAggregationDefaultsKey),
           let agg = ThermalTemperatureAggregation(rawValue: savedAgg) {
            self.thermalTemperatureAggregation = agg
        } else {
            self.thermalTemperatureAggregation = .average
        }

        let savedFixed = userDefaults.integer(forKey: Self.thermalFixedTargetRPMDefaultsKey)
        self.fixedFanTargetRPM = savedFixed >= ThermalCurveDescriptor.absoluteSafeFloorRPM ? savedFixed : 1800

        self.loginItemStatus = loginItemController.currentStatus()
        self.isRunningFromApplications = loginItemController.isRunningFromApplicationsFolder()

        self.sliderCoordinator = SliderSendCoordinator(
            settleDuration: sliderSettleDuration,
            minIntervalProvider: { [weak self] key in
                guard let self,
                      case let .audioDevice(uid, .output) = key.target,
                      self.audioSnapshot.outputDevices.first(where: { $0.uid == uid })?.transport == .bluetooth
                else {
                    return .zero
                }
                return bluetoothVolumeMinSendInterval
            },
            dedupeQuantumProvider: { [weak self] key in
                guard let self,
                      case let .audioDevice(uid, .output) = key.target,
                      self.audioSnapshot.outputDevices.first(where: { $0.uid == uid })?.transport == .bluetooth
                else {
                    return 0.0
                }
                // Bluetooth AVRCP SetAbsoluteVolume uses a 7-bit grid (0x00...0x7F = 127 steps);
                // skip duplicate intermediate floats that map to the exact same AVRCP step.
                return 1.0 / 127.0
            }
        ) { [weak self] key, value in
            await self?.performSequentialSliderSend(key: key, value: value)
        }

        startBackgroundStreamsIfNeeded()
        installAppActivationObserverIfNeeded()
        if needsSystemMenuBarSampling || needsThermalMenuBarSampling {
            updateSamplingMode()
        }
    }

    deinit {
        Self.teardownLifecycle(from: lifecycleBox)
    }

    public var hasDisplayController: Bool {
        displayController != nil
    }

    public var hasAudioController: Bool {
        audioController != nil
    }

    public var hasThermalController: Bool {
        thermalController != nil
    }

    public var hasSystemController: Bool {
        systemController != nil
    }

    public var hasSceneController: Bool {
        sceneController != nil
    }

    public var showsNetworkSpeedInMenuBar: Bool {
        enabledMenuBarMetrics.contains(.networkSpeed) && hasSystemController
    }

    public var showsNetworkSpeedInPopover: Bool {
        isNetworkSpeedEnabled && networkSpeedDisplayLocation.showsInPopover
    }

    public var visiblePopoverCards: [PopoverCardID] {
        popoverCardOrder.filter { enabledPopoverCards.contains($0) }
    }

    // MARK: - MenuBar & Popover Card Customization (UIUX-007)

    public func isPopoverCardEnabled(_ card: PopoverCardID) -> Bool {
        enabledPopoverCards.contains(card)
    }

    public func setPopoverCardEnabled(_ enabled: Bool, for card: PopoverCardID) {
        var next = enabledPopoverCards
        if enabled {
            next.insert(card)
        } else {
            next.remove(card)
        }
        guard next != enabledPopoverCards else { return }
        enabledPopoverCards = next
        userDefaults.set(next.map(\.rawValue), forKey: Self.enabledPopoverCardsDefaultsKey)
        updateSamplingMode()
    }

    public func movePopoverCards(fromOffsets source: IndexSet, toOffset destination: Int) {
        var reordered = popoverCardOrder
        let moving = source.sorted().map { reordered[$0] }
        var adjustedDestination = destination
        for idx in source.sorted(by: >) {
            reordered.remove(at: idx)
            if idx < adjustedDestination {
                adjustedDestination -= 1
            }
        }
        adjustedDestination = min(max(adjustedDestination, 0), reordered.count)
        reordered.insert(contentsOf: moving, at: adjustedDestination)
        guard reordered != popoverCardOrder else { return }
        popoverCardOrder = reordered
        userDefaults.set(reordered.map(\.rawValue), forKey: Self.popoverCardOrderDefaultsKey)
    }

    public func movePopoverCardUp(_ card: PopoverCardID) {
        guard let idx = popoverCardOrder.firstIndex(of: card), idx > 0 else { return }
        var reordered = popoverCardOrder
        reordered.swapAt(idx, idx - 1)
        popoverCardOrder = reordered
        userDefaults.set(reordered.map(\.rawValue), forKey: Self.popoverCardOrderDefaultsKey)
    }

    public func movePopoverCardDown(_ card: PopoverCardID) {
        guard let idx = popoverCardOrder.firstIndex(of: card), idx < popoverCardOrder.count - 1 else { return }
        var reordered = popoverCardOrder
        reordered.swapAt(idx, idx + 1)
        popoverCardOrder = reordered
        userDefaults.set(reordered.map(\.rawValue), forKey: Self.popoverCardOrderDefaultsKey)
    }

    public func resetPopoverCardsConfiguration() {
        popoverCardOrder = PopoverCardID.defaultOrder
        enabledPopoverCards = PopoverCardID.defaultEnabledCards
        userDefaults.removeObject(forKey: Self.popoverCardOrderDefaultsKey)
        userDefaults.removeObject(forKey: Self.enabledPopoverCardsDefaultsKey)
        userDefaults.set(Self.currentEnabledCardsMigrationVersion, forKey: Self.enabledPopoverCardsMigrationVersionKey)
        updateSamplingMode()
    }

    private static func loadPopoverCardOrder(from defaults: UserDefaults) -> [PopoverCardID] {
        guard let rawList = defaults.stringArray(forKey: popoverCardOrderDefaultsKey) else {
            return PopoverCardID.defaultOrder
        }
        var seen = Set<PopoverCardID>()
        var resolved: [PopoverCardID] = []
        for raw in rawList {
            if let card = PopoverCardID(rawValue: raw), seen.insert(card).inserted {
                resolved.append(card)
            }
        }
        for missing in PopoverCardID.defaultOrder where seen.insert(missing).inserted {
            resolved.append(missing)
        }
        return resolved
    }

    private static func loadEnabledPopoverCards(from defaults: UserDefaults) -> Set<PopoverCardID> {
        let migratedVersion = defaults.integer(forKey: enabledPopoverCardsMigrationVersionKey)
        guard let rawList = defaults.stringArray(forKey: enabledPopoverCardsDefaultsKey) else {
            if migratedVersion < currentEnabledCardsMigrationVersion {
                defaults.set(currentEnabledCardsMigrationVersion, forKey: enabledPopoverCardsMigrationVersionKey)
            }
            return PopoverCardID.defaultEnabledCards
        }
        var loaded = Set(rawList.compactMap(PopoverCardID.init(rawValue:)))
        if migratedVersion < currentEnabledCardsMigrationVersion {
            // One-time migration for upgrading users: hide .scenes by default without ever overriding later re-enables.
            loaded.remove(.scenes)
            defaults.set(loaded.map(\.rawValue), forKey: enabledPopoverCardsDefaultsKey)
            defaults.set(currentEnabledCardsMigrationVersion, forKey: enabledPopoverCardsMigrationVersionKey)
        }
        return loaded
    }

    // MARK: - Smart Scenes Integration (AUTO-008B)

    public func dismissSceneMessages() {
        sceneErrorMessage = nil
        sceneStatusNotice = nil
    }

    public func executeScene(id: UUID) {
        guard let sceneController, isExecutingSceneID == nil, !isRevertingScene else { return }
        isExecutingSceneID = id
        sceneErrorMessage = nil
        sceneStatusNotice = nil

        Task { [weak self] in
            do {
                let report = try await sceneController.executeScene(id: id)
                let snap = await sceneController.currentSnapshot()
                guard let self else { return }
                self.sceneSnapshot = snap
                self.sceneStatusNotice = "已执行「\(report.sceneName)」：\(report.summaryText)"
                await self.syncLiveHardwareAfterSceneMutation()
            } catch {
                self?.sceneErrorMessage = error.localizedDescription
            }
            self?.isExecutingSceneID = nil
        }
    }

    public func revertLastScene() {
        guard let sceneController, !isRevertingScene, isExecutingSceneID == nil else { return }
        isRevertingScene = true
        sceneErrorMessage = nil
        sceneStatusNotice = nil

        Task { [weak self] in
            do {
                let report = try await sceneController.revertLastScene()
                let snap = await sceneController.currentSnapshot()
                guard let self else { return }
                self.sceneSnapshot = snap
                self.sceneStatusNotice = "已撤销还原「\(report.sceneName)」前态：\(report.summaryText)"
                await self.syncLiveHardwareAfterSceneMutation()
            } catch {
                self?.sceneErrorMessage = error.localizedDescription
            }
            self?.isRevertingScene = false
        }
    }

    public func setSceneEnabled(_ enabled: Bool, id: UUID) {
        guard let sceneController else { return }
        sceneErrorMessage = nil

        Task { [weak self] in
            do {
                _ = try await sceneController.setSceneEnabled(enabled, id: id)
                guard let self else { return }
                self.sceneSnapshot = await sceneController.currentSnapshot()
                self.modules = await self.loadModuleDescriptors()
            } catch {
                self?.sceneErrorMessage = error.localizedDescription
            }
        }
    }

    public func saveSceneFromEditor() {
        guard let sceneController else { return }
        sceneEditor.validationError = nil
        sceneErrorMessage = nil

        let validated: SmartScene
        do {
            validated = try sceneEditor.buildValidatedScene()
        } catch {
            sceneEditor.validationError = error.localizedDescription
            return
        }

        Task { [weak self] in
            do {
                _ = try await sceneController.saveScene(validated)
                guard let self else { return }
                self.sceneSnapshot = await sceneController.currentSnapshot()
                self.modules = await self.loadModuleDescriptors()
                self.sceneEditor.isPresented = false
                self.sceneStatusNotice = "已保存场景「\(validated.name)」"
            } catch {
                self?.sceneEditor.validationError = error.localizedDescription
            }
        }
    }

    public func requestDeleteScene(_ scene: SmartScene) {
        guard !scene.isBuiltIn else { return }
        sceneEditor.pendingDeleteSceneID = scene.id
    }

    public func cancelDeleteScene() {
        sceneEditor.pendingDeleteSceneID = nil
    }

    public func confirmDeleteScene(id: UUID) {
        guard let sceneController else { return }
        sceneEditor.pendingDeleteSceneID = nil
        sceneErrorMessage = nil

        Task { [weak self] in
            do {
                try await sceneController.deleteScene(id: id)
                guard let self else { return }
                self.sceneSnapshot = await sceneController.currentSnapshot()
                self.modules = await self.loadModuleDescriptors()
                if self.sceneEditor.isPresented && self.sceneEditor.editingSceneID == id {
                    self.sceneEditor.cancel()
                }
                self.sceneStatusNotice = "已删除自定义场景"
            } catch {
                self?.sceneErrorMessage = error.localizedDescription
            }
        }
    }

    public func resetBuiltInScenesToDefaults() {
        guard let sceneController else { return }
        sceneErrorMessage = nil

        Task { [weak self] in
            _ = await sceneController.resetBuiltInScenes()
            guard let self else { return }
            self.sceneSnapshot = await sceneController.currentSnapshot()
            self.modules = await self.loadModuleDescriptors()
            self.sceneStatusNotice = "已恢复 3 个内置默认场景配置"
        }
    }

    private func syncLiveHardwareAfterSceneMutation() async {
        if let displays = capabilities?.displays {
            await syncDisplayStates(for: displays, respectSliderShields: false)
        }
        if let audioController {
            let freshAudio = await audioController.currentSnapshot()
            commitIncomingAudioSnapshot(freshAudio, respectSliderShields: false)
        }
        if let thermalController {
            let freshThermal = await thermalController.currentSnapshot()
            applyIncomingThermalSnapshot(freshThermal, userInitiated: true)
        }
        if let systemController {
            systemSnapshot = await systemController.currentStateSnapshot()
        }
        modules = await loadModuleDescriptors()
    }

    // MARK: - Privileged Thermal Helper & Fan Curve Controls (THRM-005C)

    public var canActivateActiveFanControl: Bool {
        let status = thermalSnapshot.helperStatus
        let helperReady = (status == .connected || status == .registeredDisconnected)
        return hasThermalController && helperReady && !thermalSnapshot.fans.isEmpty
    }

    /// Maps internal preset/custom curve IDs (e.g. `preset.active_cooling` or `custom.a1b2c3d4`) back to human-readable curve names.
    public func displayTitle(for mode: ThermalControlMode) -> String {
        switch mode {
        case .systemAuto:
            return "系统自动温控"
        case let .preset(key):
            let resolved = thermalCurveEditor.builtInPresets
                .first(where: { $0.id == key || $0.name == key })?.name
                ?? ThermalPresetID.displayName(for: key)
            return "预设：\(resolved)"
        case let .customCurve(key):
            if let matched = thermalCurveEditor.customCurves.first(where: { $0.id == key || $0.name == key }) {
                return "自定义曲线：\(matched.name)"
            }
            if !thermalCurveEditor.isViewingBuiltInPreset && thermalCurveEditor.draftID == key {
                return "自定义曲线：\(thermalCurveEditor.draftName)"
            }
            return "自定义曲线：\(key)"
        case let .fixedRPM(rpm):
            return "固定转速：\(rpm) RPM"
        }
    }

    public func setThermalSmoothingProfile(_ profile: ThermalSmoothingProfile) {
        guard thermalSmoothingProfile != profile else { return }
        thermalSmoothingProfile = profile
        userDefaults.set(profile.rawValue, forKey: Self.thermalSmoothingProfileDefaultsKey)
        thermalStatusNotice = "温控响应手感已切换为：\(profile.displayName)"
        guard let thermalController else { return }
        Task { [weak self] in
            await thermalController.setSmoothingProfile(profile)
            let fresh = await thermalController.currentSnapshot()
            self?.applyIncomingThermalSnapshot(fresh)
        }
    }

    public func setThermalTemperatureAggregation(_ aggregation: ThermalTemperatureAggregation) {
        guard thermalTemperatureAggregation != aggregation else { return }
        thermalTemperatureAggregation = aggregation
        userDefaults.set(aggregation.rawValue, forKey: Self.thermalTempAggregationDefaultsKey)
        thermalStatusNotice = "温控采样基准已切换为：\(aggregation.displayName)"
        guard let thermalController else { return }
        Task { [weak self] in
            await thermalController.setTemperatureAggregation(aggregation)
            let fresh = await thermalController.currentSnapshot()
            self?.applyIncomingThermalSnapshot(fresh)
        }
    }

    public func setFixedFanTargetRPMDraft(_ rpm: Int) {
        let minSafe: Int
        let maxSafe: Int
        if thermalSnapshot.fans.isEmpty {
            minSafe = max(1000, ThermalCurveDescriptor.absoluteSafeFloorRPM)
            maxSafe = 4900
        } else {
            let aggregatedMin = thermalSnapshot.fans.map(\.minimumSafeRPM).max() ?? 1000
            let aggregatedMax = thermalSnapshot.fans.map(\.maximumSafeRPM).min() ?? 4900
            minSafe = max(aggregatedMin, ThermalCurveDescriptor.absoluteSafeFloorRPM)
            maxSafe = max(aggregatedMax, minSafe)
        }
        let snapped: Int
        if rpm <= minSafe + 25 {
            snapped = minSafe
        } else if rpm >= maxSafe - 25 {
            snapped = maxSafe
        } else {
            snapped = Int((Double(rpm) / 50.0).rounded()) * 50
        }
        let clamped = min(max(snapped, minSafe), maxSafe)
        fixedFanTargetRPM = clamped
        userDefaults.set(clamped, forKey: Self.thermalFixedTargetRPMDefaultsKey)
    }

    public func applyFixedFanRPM(_ rpm: Int) {
        setFixedFanTargetRPMDraft(rpm)
        applyThermalControlMode(.fixedRPM(fixedFanTargetRPM))
    }

    public var activeThermalPopoverBannerMessage: String? {
        thermalErrorMessage ?? thermalAutoFallbackNotice
    }

    public func dismissThermalPopoverBanner() {
        thermalErrorMessage = nil
        thermalAutoFallbackNotice = nil
    }

    public func dismissThermalMessages() {
        thermalErrorMessage = nil
        thermalStatusNotice = nil
        thermalAutoFallbackNotice = nil
    }

    public func applyIncomingThermalSnapshot(_ next: ThermalSnapshot, userInitiated: Bool = false) {
        let previousMode = thermalSnapshot.mode
        let previousBackendNotice = thermalSnapshot.lastAutoFallbackNotice
        if let backendNotice = next.lastAutoFallbackNotice, !backendNotice.isEmpty {
            if backendNotice != previousBackendNotice {
                thermalAutoFallbackNotice = backendNotice
            }
        } else if previousMode != .systemAuto,
                  next.mode == .systemAuto,
                  !userInitiated,
                  !isUserInitiatedThermalAutoSwitch {
            thermalAutoFallbackNotice = "已自动回退至系统原生温控（此前：\(displayTitle(for: previousMode))）"
        } else if next.mode != .systemAuto {
            thermalAutoFallbackNotice = nil
        }
        thermalSnapshot = next
    }

    public func refreshThermalHelperStatus() {
        guard let thermalController else { return }
        thermalErrorMessage = nil
        Task { [weak self] in
            let status = await thermalController.helperStatus()
            if let fresh = try? await thermalController.readSnapshot() {
                self?.applyIncomingThermalSnapshot(fresh)
            }
            guard let self else { return }
            self.modules = await self.loadModuleDescriptors()
            self.thermalStatusNotice = "特权温控助手当前状态：\(status.displayName)"
        }
    }

    public func registerThermalPrivilegedHelper() {
        guard let thermalController, !isRegisteringThermalHelper else { return }
        isRegisteringThermalHelper = true
        thermalErrorMessage = nil
        thermalStatusNotice = nil

        Task { [weak self] in
            do {
                let status = try await thermalController.registerPrivilegedHelper()
                let fresh = await thermalController.currentSnapshot()
                guard let self else { return }
                self.thermalSnapshot = fresh
                self.modules = await self.loadModuleDescriptors()
                if status == .requiresApproval {
                    self.thermalStatusNotice = "已提交守护进程注册，请前往「系统设置 → 通用 → 登录项与扩展」开启后台允许。"
                } else {
                    self.thermalStatusNotice = "特权温控助手注册状态：\(status.displayName)"
                }
            } catch {
                self?.thermalErrorMessage = error.localizedDescription
            }
            self?.isRegisteringThermalHelper = false
        }
    }

    public func applyThermalControlMode(_ mode: ThermalControlMode) {
        guard let thermalController else { return }
        if isApplyingThermalMode {
            // Coalesce rapid successive slider drags / mode clicks so the user's latest target is never dropped.
            pendingThermalControlMode = mode
            if mode == .systemAuto {
                thermalErrorMessage = nil
                thermalAutoFallbackNotice = nil
            }
            return
        }
        if mode != .systemAuto && !canActivateActiveFanControl {
            thermalErrorMessage = "当前处于只读监测模式（特权助手状态：\(thermalSnapshot.helperStatus.displayName)），严禁伪造手动调速。"
            return
        }

        isApplyingThermalMode = true
        thermalErrorMessage = nil
        thermalStatusNotice = nil
        if mode == .systemAuto {
            isUserInitiatedThermalAutoSwitch = true
            thermalAutoFallbackNotice = nil
        }

        Task { [weak self] in
            do {
                if mode == .systemAuto {
                    try await thermalController.restoreSystemAutoControl()
                } else {
                    try await thermalController.setMode(mode)
                }
                let fresh = await thermalController.currentSnapshot()
                guard let self else { return }
                let hasQueuedNext = (self.pendingThermalControlMode != nil)
                let treatAsUserAuto = (mode == .systemAuto) || (self.pendingThermalControlMode == .systemAuto)
                self.applyIncomingThermalSnapshot(fresh, userInitiated: treatAsUserAuto)
                if !hasQueuedNext {
                    self.thermalCurveEditor.syncTabToActiveMode(fresh.mode)
                    if case let .fixedRPM(appliedRPM) = fresh.mode {
                        self.fixedFanTargetRPM = appliedRPM
                        self.userDefaults.set(appliedRPM, forKey: Self.thermalFixedTargetRPMDefaultsKey)
                    }
                }
                self.modules = await self.loadModuleDescriptors()
                if self.pendingThermalControlMode == nil {
                    self.thermalStatusNotice = "温控模式已切换为：\(self.displayTitle(for: fresh.mode))"
                }
            } catch {
                guard let self else { return }
                if self.pendingThermalControlMode == nil {
                    self.thermalErrorMessage = error.localizedDescription
                }
                if let fresh = await self.thermalController?.currentSnapshot() {
                    let treatAsUserAuto = (mode == .systemAuto) || (self.pendingThermalControlMode == .systemAuto)
                    self.applyIncomingThermalSnapshot(fresh, userInitiated: treatAsUserAuto)
                }
            }
            guard let self else { return }
            self.isUserInitiatedThermalAutoSwitch = false
            self.isApplyingThermalMode = false
            if let queuedMode = self.pendingThermalControlMode {
                self.pendingThermalControlMode = nil
                self.applyThermalControlMode(queuedMode)
            }
        }
    }

    public func saveCurrentDraftCustomCurve(andActivate activate: Bool) {
        let descriptor = thermalCurveEditor.buildSaveableCustomDescriptor()
        thermalErrorMessage = nil
        thermalStatusNotice = nil

        Task { [weak self] in
            guard let self else { return }
            do {
                if let bridge = self.thermalCurveBridge {
                    try await bridge.upsertCustomCurve(descriptor)
                    self.thermalCurveEditor.customCurves = await bridge.customCurves()
                } else {
                    var updated = self.thermalCurveEditor.customCurves.filter { $0.id != descriptor.id }
                    updated.append(descriptor)
                    self.thermalCurveEditor.customCurves = updated
                }
                self.thermalCurveEditor.loadDescriptor(descriptor)

                if activate {
                    guard self.canActivateActiveFanControl else {
                        self.thermalStatusNotice = "曲线「\(descriptor.name)」已保存；当前特权助手未就绪，保持只读监测模式。"
                        return
                    }
                    self.applyThermalControlMode(.customCurve(descriptor.id))
                } else {
                    self.thermalStatusNotice = "已保存自定义曲线「\(descriptor.name)」"
                }
            } catch {
                self.thermalErrorMessage = error.localizedDescription
            }
        }
    }

    public func deleteCustomThermalCurve(id: String) {
        thermalCurveEditor.pendingDeleteCurveID = nil
        thermalErrorMessage = nil

        Task { [weak self] in
            guard let self else { return }
            do {
                if let bridge = self.thermalCurveBridge {
                    try await bridge.removeCustomCurve(id: id)
                    self.thermalCurveEditor.customCurves = await bridge.customCurves()
                } else {
                    self.thermalCurveEditor.customCurves.removeAll { $0.id == id }
                }
                if let thermalController = self.thermalController {
                    self.thermalSnapshot = await thermalController.currentSnapshot()
                }
                if self.thermalCurveEditor.draftID == id {
                    if let firstPreset = self.thermalCurveEditor.builtInPresets.first {
                        self.thermalCurveEditor.loadDescriptor(firstPreset)
                    } else {
                        self.thermalCurveEditor.startNewCustomCurve()
                    }
                }
                self.modules = await self.loadModuleDescriptors()
                self.thermalStatusNotice = "已移除自定义温控曲线"
            } catch {
                self.thermalErrorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - System, Sleep Assertion, Peripherals & Local Ports (EXT-006)

    public func dismissSystemMessages() {
        systemErrorMessage = nil
        systemStatusNotice = nil
    }

    public func refreshSystemSnapshot() {
        refreshCachedRegularApps()
        guard let systemController else { return }
        systemErrorMessage = nil
        Task { [weak self] in
            _ = try? await systemController.readMetricsSnapshot()
            _ = await systemController.listBluetoothPeripherals()
            _ = try? await systemController.listExternalVolumes()
            let fresh = await systemController.currentStateSnapshot()
            guard let self else { return }
            self.systemSnapshot = fresh
            self.modules = await self.loadModuleDescriptors()
        }
    }

    public func setSleepAssertion(
        mode: SleepAssertionMode,
        duration: SleepAssertionDurationPreset? = nil
    ) {
        guard let systemController else { return }
        let chosenDuration = duration ?? selectedSleepDurationPreset
        selectedSleepDurationPreset = chosenDuration
        systemErrorMessage = nil

        Task { [weak self] in
            do {
                try await systemController.setSleepAssertion(mode: mode, duration: chosenDuration)
                let fresh = await systemController.currentStateSnapshot()
                guard let self else { return }
                self.systemSnapshot = fresh
                self.modules = await self.loadModuleDescriptors()
            } catch {
                self?.systemErrorMessage = error.localizedDescription
            }
        }
    }

    public func toggleQuickSleepAssertion() {
        let currentManual = systemSnapshot.sleepAssertion.manualMode
        let nextMode: SleepAssertionMode = currentManual.isPreventingSleep ? .inactive : .preventDisplaySleep
        setSleepAssertion(mode: nextMode, duration: selectedSleepDurationPreset)
    }

    public func updateSleepDurationPreset(_ preset: SleepAssertionDurationPreset) {
        selectedSleepDurationPreset = preset
        let currentManual = systemSnapshot.sleepAssertion.manualMode
        if currentManual.isPreventingSleep {
            setSleepAssertion(mode: currentManual, duration: preset)
        }
    }

    public func allRunningRegularApps() -> [(bundleID: String, name: String)] {
        if !hasSeededRegularApps {
            refreshCachedRegularApps()
        }
        return cachedRegularApps
    }

    public func candidateRunningAppsForSleepRule() -> [(bundleID: String, name: String)] {
        let all = allRunningRegularApps()
        let existingBundleIDs = Set(systemSnapshot.sleepAssertion.appRules.map(\.bundleID))
        return all.filter { !existingBundleIDs.contains($0.bundleID) }
    }

    private func refreshCachedRegularApps() {
        hasSeededRegularApps = true
        var seen = Set<String>()
        var items: [(bundleID: String, name: String)] = []

        for app in NSWorkspace.shared.runningApplications {
            guard !app.isTerminated,
                  app.activationPolicy == .regular,
                  let bundleID = app.bundleIdentifier,
                  !bundleID.isEmpty,
                  bundleID != Bundle.main.bundleIdentifier,
                  seen.insert(bundleID).inserted
            else {
                continue
            }
            let name = app.localizedName ?? bundleID
            items.append((bundleID: bundleID, name: name))
        }

        cachedRegularApps = items.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    public func addAppSleepRule(bundleID: String, appName: String, mode: SleepAssertionMode? = nil) {
        guard let systemController else { return }
        let effectiveMode = mode ?? selectedAppRuleModeDraft
        let rule = AppSleepRule(
            bundleID: bundleID,
            appName: appName,
            assertionMode: effectiveMode == .inactive ? .preventIdleSleep : effectiveMode,
            isEnabled: true
        )
        Task { [weak self] in
            await systemController.upsertAppSleepRule(rule)
            let fresh = await systemController.currentStateSnapshot()
            guard let self else { return }
            self.systemSnapshot = fresh
            self.modules = await self.loadModuleDescriptors()
        }
    }

    public func pickApplicationForSleepRule() {
        let panel = NSOpenPanel()
        panel.title = "选择运行时自动防休眠的应用"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")

        guard panel.runModal() == .OK,
              let url = panel.url,
              let bundle = Bundle(url: url),
              let bundleID = bundle.bundleIdentifier,
              !bundleID.isEmpty
        else {
            return
        }

        let displayName = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? url.deletingPathExtension().lastPathComponent
        addAppSleepRule(bundleID: bundleID, appName: displayName)
    }

    public func updateAppSleepRuleMode(bundleID: String, mode: SleepAssertionMode) {
        guard let systemController,
              let existing = systemSnapshot.sleepAssertion.appRules.first(where: { $0.bundleID == bundleID })
        else {
            return
        }
        let updated = AppSleepRule(
            bundleID: existing.bundleID,
            appName: existing.appName,
            assertionMode: mode == .inactive ? .preventIdleSleep : mode,
            isEnabled: existing.isEnabled
        )
        Task { [weak self] in
            await systemController.upsertAppSleepRule(updated)
            self?.systemSnapshot = await systemController.currentStateSnapshot()
        }
    }

    public func setAppSleepRuleEnabled(_ enabled: Bool, bundleID: String) {
        guard let systemController else { return }
        Task { [weak self] in
            await systemController.setAppSleepRuleEnabled(enabled, bundleID: bundleID)
            let fresh = await systemController.currentStateSnapshot()
            guard let self else { return }
            self.systemSnapshot = fresh
            self.modules = await self.loadModuleDescriptors()
        }
    }

    public func removeAppSleepRule(bundleID: String) {
        guard let systemController else { return }
        Task { [weak self] in
            await systemController.removeAppSleepRule(bundleID: bundleID)
            let fresh = await systemController.currentStateSnapshot()
            guard let self else { return }
            self.systemSnapshot = fresh
            self.modules = await self.loadModuleDescriptors()
        }
    }

    public func ejectExternalVolume(_ volume: ExternalVolumeInfo) {
        guard let systemController, !ejectingVolumePaths.contains(volume.mountPath) else {
            return
        }
        ejectingVolumePaths.insert(volume.mountPath)
        systemErrorMessage = nil
        systemStatusNotice = nil

        Task { [weak self] in
            do {
                try await systemController.ejectVolume(mountPath: volume.mountPath)
                guard let self else { return }
                self.systemSnapshot = await systemController.currentStateSnapshot()
                self.systemStatusNotice = "已安全推出「\(volume.name)」"
            } catch {
                self?.systemErrorMessage = "推出「\(volume.name)」失败：\(error.localizedDescription)"
            }
            self?.ejectingVolumePaths.remove(volume.mountPath)
        }
    }

    public var filteredListeningPorts: [ListeningPortEntry] {
        let query = portSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else {
            return listeningPorts
        }
        return listeningPorts.filter { entry in
            String(entry.port).contains(query)
                || entry.processName.lowercased().contains(query)
                || String(entry.pid).contains(query)
                || entry.bindAddress.lowercased().contains(query)
        }
    }

    public func toggleDeveloperPortsExpanded() {
        isDeveloperPortsExpanded.toggle()
        if isDeveloperPortsExpanded && listeningPorts.isEmpty && !isScanningPorts {
            scanDeveloperPorts()
        }
        if !isDeveloperPortsExpanded {
            pendingTerminatePortEntry = nil
        }
    }

    public func scanDeveloperPorts() {
        guard let systemController, !isScanningPorts else { return }
        isScanningPorts = true
        pendingTerminatePortEntry = nil
        systemErrorMessage = nil

        Task { [weak self] in
            let scanned = await systemController.scanListeningPorts()
            guard let self else { return }
            self.listeningPorts = scanned
            self.lastPortsScannedAt = Date()
            self.isScanningPorts = false
        }
    }

    public func requestTerminatePort(_ entry: ListeningPortEntry) {
        guard !entry.isProtectedSystemProcess else { return }
        systemErrorMessage = nil
        systemStatusNotice = nil
        pendingTerminatePortEntry = entry
    }

    public func cancelTerminatePort() {
        pendingTerminatePortEntry = nil
    }

    public func confirmTerminatePort(_ entry: ListeningPortEntry) {
        guard let systemController else { return }
        pendingTerminatePortEntry = nil
        systemErrorMessage = nil
        systemStatusNotice = nil

        Task { [weak self] in
            do {
                try await systemController.terminatePortProcess(
                    pid: entry.pid,
                    expectedProcessName: entry.processName
                )
                try? await Task.sleep(for: .milliseconds(250))
                let rescanned = await systemController.scanListeningPorts()
                guard let self else { return }
                self.listeningPorts = rescanned
                self.lastPortsScannedAt = Date()
                self.systemStatusNotice = "已向「\(entry.processName)」(PID \(entry.pid)，端口 \(entry.port)) 发送温和退出信号 SIGTERM"
            } catch {
                self?.systemErrorMessage = error.localizedDescription
            }
        }
    }

    public func toggleThermalCategoryExpanded(_ category: ThermalSensorCategory) {
        if expandedThermalCategories.contains(category) {
            expandedThermalCategories.remove(category)
        } else {
            expandedThermalCategories.insert(category)
        }
    }

    public func refreshThermalSnapshot() {
        guard let thermalController else { return }
        Task { [weak self] in
            if let fresh = try? await thermalController.readSnapshot() {
                self?.applyIncomingThermalSnapshot(fresh)
            }
            if let self {
                self.modules = await self.loadModuleDescriptors()
            }
        }
    }

    public func activeExternalDisplay(in capabilities: HardwareCapabilities) -> DisplayCapability? {
        let externals = capabilities.externalDisplays
        guard !externals.isEmpty else { return nil }
        if let selectedID = selectedExternalDisplayID,
           let matched = externals.first(where: { $0.id == selectedID }) {
            return matched
        }
        return externals.first
    }

    public func snapshot(for displayID: UInt32) -> DisplayControlSnapshot? {
        displaySnapshots[displayID]
    }

    public func appIcon(for channel: AppAudioChannel) -> NSImage? {
        if let path = channel.appBundlePath, !path.isEmpty {
            if let cached = appIconCache[path] {
                return cached
            }
            if FileManager.default.fileExists(atPath: path) {
                let icon = NSWorkspace.shared.icon(forFile: path)
                appIconCache[path] = icon
                return icon
            }
        }
        if let running = NSRunningApplication(processIdentifier: channel.pid),
           let icon = running.icon {
            return icon
        }
        return nil
    }

    public func bootstrapIfNeeded() {
        guard capabilities == nil, !isProbing else { return }
        refreshCapabilities()
    }

    public func refreshCapabilities() {
        probeGeneration &+= 1
        let expectedGen = probeGeneration
        lifecycleBox.withLock { $0.activeProbeTask?.cancel() }
        isProbing = true
        isReprobingDisplays = false

        let task = Task { [weak self] in
            guard let self else { return }
            if let displayController = self.displayController {
                await displayController.refreshPermissionsAndHooks()
                guard self.isProbeCurrent(expectedGen) else { return }
            }
            let result = await self.probe.probe()
            guard self.isProbeCurrent(expectedGen) else { return }
            await self.syncDisplayStates(
                for: result.displays,
                respectSliderShields: true,
                probeGeneration: expectedGen
            )
            guard self.isProbeCurrent(expectedGen) else { return }
            if let audioController = self.audioController {
                let freshAudio = await audioController.refreshDevices()
                guard self.isProbeCurrent(expectedGen) else { return }
                self.commitIncomingAudioSnapshot(freshAudio, respectSliderShields: true)
            }
            if let thermalController = self.thermalController,
               let freshThermal = try? await thermalController.readSnapshot() {
                guard self.isProbeCurrent(expectedGen) else { return }
                self.applyIncomingThermalSnapshot(freshThermal)
            }
            guard self.isProbeCurrent(expectedGen) else { return }
            if let systemController = self.systemController {
                let freshSystem = await systemController.currentStateSnapshot()
                guard self.isProbeCurrent(expectedGen) else { return }
                self.systemSnapshot = freshSystem
            }
            if let sceneController = self.sceneController {
                let freshScenes = await sceneController.currentSnapshot()
                guard self.isProbeCurrent(expectedGen) else { return }
                self.sceneSnapshot = freshScenes
            }
            if let curveBridge = self.thermalCurveBridge {
                let presets = await curveBridge.builtInPresets()
                guard self.isProbeCurrent(expectedGen) else { return }
                let customs = await curveBridge.customCurves()
                guard self.isProbeCurrent(expectedGen) else { return }
                self.thermalCurveEditor.builtInPresets = presets
                self.thermalCurveEditor.customCurves = customs
            }
            let descriptors = await self.loadModuleDescriptors()
            guard self.isProbeCurrent(expectedGen) else { return }

            self.capabilities = result
            self.modules = descriptors
            self.lastProbedAt = result.probedAt
            self.reconcileSelectedExternalDisplay(with: result.externalDisplays)
            self.updateSamplingMode()
            self.isProbing = false

            await self.eventBus.publish(.capabilitiesUpdated(result))
            FormaLogger.ui.info("UI capabilities refreshed (\(result.machineModel, privacy: .public))")
        }
        lifecycleBox.withLock { $0.activeProbeTask = task }
    }

    public func reprobeDisplays() {
        guard let displayController, !isReprobingDisplays else {
            refreshCapabilities()
            return
        }

        probeGeneration &+= 1
        let expectedGen = probeGeneration
        lifecycleBox.withLock { $0.activeProbeTask?.cancel() }
        isProbing = false
        isReprobingDisplays = true
        displayErrorMessage = nil
        audioErrorMessage = nil
        sliderCoordinator.clearAllShields()

        let task = Task { [weak self] in
            guard let self else { return }
            _ = await displayController.refreshDisplays(forceProbe: true)
            guard self.isProbeCurrent(expectedGen) else { return }
            await displayController.refreshPermissionsAndHooks()
            guard self.isProbeCurrent(expectedGen) else { return }
            let result = await self.probe.probe()
            guard self.isProbeCurrent(expectedGen) else { return }
            await self.syncDisplayStates(
                for: result.displays,
                respectSliderShields: false,
                probeGeneration: expectedGen
            )
            guard self.isProbeCurrent(expectedGen) else { return }
            if let audioController = self.audioController {
                let freshAudio = await audioController.refreshDevices()
                guard self.isProbeCurrent(expectedGen) else { return }
                self.commitIncomingAudioSnapshot(freshAudio, respectSliderShields: false)
            }
            if let thermalController = self.thermalController,
               let freshThermal = try? await thermalController.readSnapshot() {
                guard self.isProbeCurrent(expectedGen) else { return }
                self.applyIncomingThermalSnapshot(freshThermal)
            }
            guard self.isProbeCurrent(expectedGen) else { return }
            if let systemController = self.systemController {
                let freshSystem = await systemController.currentStateSnapshot()
                guard self.isProbeCurrent(expectedGen) else { return }
                self.systemSnapshot = freshSystem
            }
            if let sceneController = self.sceneController {
                let freshScenes = await sceneController.currentSnapshot()
                guard self.isProbeCurrent(expectedGen) else { return }
                self.sceneSnapshot = freshScenes
            }
            let descriptors = await self.loadModuleDescriptors()
            guard self.isProbeCurrent(expectedGen) else { return }

            self.capabilities = result
            self.modules = descriptors
            self.lastProbedAt = result.probedAt
            self.reconcileSelectedExternalDisplay(with: result.externalDisplays)
            self.updateSamplingMode()
            self.isReprobingDisplays = false
        }
        lifecycleBox.withLock { $0.activeProbeTask = task }
    }

    // MARK: - Sequential Anti-Bounce Display Slider Controls

    public func setSliderEditing(_ isEditing: Bool, field: DisplaySliderField, for displayID: UInt32) {
        sliderCoordinator.setEditing(isEditing, for: SliderSlotKey(displayID: displayID, field: field))
    }

    public func setDisplayBrightness(_ value: Double, for displayID: UInt32) {
        guard value.isFinite, displayController != nil else { return }
        let clamped = min(max(value, 0.0), 1.0)
        displayErrorMessage = nil

        if let existing = displaySnapshots[displayID] {
            let subZeroActive = existing.controlMode == .hardwareDDC
                && hotkeyConfiguration.allowSubZeroSoftwareDimming
                && clamped < 0.25

            displaySnapshots[displayID] = DisplayControlSnapshot(
                displayID: displayID,
                controlMode: existing.controlMode,
                brightness: clamped,
                contrast: existing.contrast,
                volume: existing.volume,
                inputSource: existing.inputSource,
                isMuted: existing.isMuted,
                muteStrategyNote: existing.muteStrategyNote,
                isSubZeroDimmingActive: subZeroActive,
                hardwareBrightnessRaw: existing.hardwareBrightnessRaw,
                vcpCapabilities: existing.vcpCapabilities,
                ddcServiceMatched: existing.ddcServiceMatched,
                updateSource: .userSlider,
                updatedAt: Date()
            )
        }

        sliderCoordinator.submit(clamped, for: SliderSlotKey(displayID: displayID, field: .brightness))
    }

    public func setDisplayContrast(_ value: Double, for displayID: UInt32) {
        guard value.isFinite, displayController != nil else { return }
        let clamped = min(max(value, 0.0), 1.0)
        displayErrorMessage = nil

        if let existing = displaySnapshots[displayID] {
            displaySnapshots[displayID] = DisplayControlSnapshot(
                displayID: displayID,
                controlMode: existing.controlMode,
                brightness: existing.brightness,
                contrast: clamped,
                volume: existing.volume,
                inputSource: existing.inputSource,
                isMuted: existing.isMuted,
                muteStrategyNote: existing.muteStrategyNote,
                isSubZeroDimmingActive: existing.isSubZeroDimmingActive,
                hardwareBrightnessRaw: existing.hardwareBrightnessRaw,
                vcpCapabilities: existing.vcpCapabilities,
                ddcServiceMatched: existing.ddcServiceMatched,
                updateSource: .userSlider,
                updatedAt: Date()
            )
        }

        sliderCoordinator.submit(clamped, for: SliderSlotKey(displayID: displayID, field: .contrast))
    }

    public func setDisplayVolume(_ value: Double, for displayID: UInt32) {
        guard value.isFinite, displayController != nil else { return }
        let clamped = min(max(value, 0.0), 1.0)
        displayErrorMessage = nil

        if let existing = displaySnapshots[displayID] {
            displaySnapshots[displayID] = DisplayControlSnapshot(
                displayID: displayID,
                controlMode: existing.controlMode,
                brightness: existing.brightness,
                contrast: existing.contrast,
                volume: clamped,
                inputSource: existing.inputSource,
                isMuted: clamped <= 0.001,
                muteStrategyNote: existing.muteStrategyNote,
                isSubZeroDimmingActive: existing.isSubZeroDimmingActive,
                hardwareBrightnessRaw: existing.hardwareBrightnessRaw,
                vcpCapabilities: existing.vcpCapabilities,
                ddcServiceMatched: existing.ddcServiceMatched,
                updateSource: .userSlider,
                updatedAt: Date()
            )
        }

        sliderCoordinator.submit(clamped, for: SliderSlotKey(displayID: displayID, field: .volume))
    }

    public func toggleDisplayMute(for displayID: UInt32) {
        guard let displayController else { return }
        let nextMuted = !(displaySnapshots[displayID]?.isMuted ?? false)
        displayErrorMessage = nil
        sliderCoordinator.clearCooldownIfReleased(for: SliderSlotKey(displayID: displayID, field: .volume))

        let expectedGen = (displayMuteGenerations[displayID] ?? 0) &+ 1
        displayMuteGenerations[displayID] = expectedGen
        lifecycleBox.withLock { $0.displayMuteTasks[displayID]?.cancel() }

        let task = Task { [weak self] in
            defer {
                if let self, self.displayMuteGenerations[displayID] == expectedGen {
                    self.lifecycleBox.withLock {
                        _ = $0.displayMuteTasks.removeValue(forKey: displayID)
                    }
                }
            }
            do {
                try await displayController.setMuted(nextMuted, for: displayID)
                guard let self, !Task.isCancelled, self.displayMuteGenerations[displayID] == expectedGen else {
                    return
                }
                if let fresh = try? await displayController.readState(for: displayID) {
                    guard !Task.isCancelled, self.displayMuteGenerations[displayID] == expectedGen else {
                        return
                    }
                    self.commitIncomingDisplaySnapshot(fresh, respectSliderShields: true)
                }
            } catch {
                guard let self, !Task.isCancelled, self.displayMuteGenerations[displayID] == expectedGen else {
                    return
                }
                self.displayErrorMessage = error.localizedDescription
            }
        }
        lifecycleBox.withLock { $0.displayMuteTasks[displayID] = task }
    }

    public func selectedInputSourceDraft(for displayID: UInt32) -> UInt16 {
        if let pending = pendingInputSources[displayID] {
            return pending
        }
        if let current = displaySnapshots[displayID]?.inputSource {
            return DisplayInputSourcePreset.normalizedCode(current)
        }
        return DisplayInputSourcePreset.hdmi1.rawValue
    }

    public func setInputSourceDraft(_ code: UInt16, for displayID: UInt32) {
        pendingInputSources[displayID] = code
    }

    public func confirmSwitchInputSource(for displayID: UInt32) {
        guard let displayController else { return }
        let code = selectedInputSourceDraft(for: displayID)
        displayErrorMessage = nil

        Task { [weak self] in
            do {
                try await displayController.setInputSource(code, for: displayID)
                if let fresh = try? await displayController.readState(for: displayID) {
                    guard let self else { return }
                    let merged = self.commitIncomingDisplaySnapshot(fresh, respectSliderShields: true)
                    if let input = merged.inputSource {
                        self.pendingInputSources[displayID] = DisplayInputSourcePreset.normalizedCode(input)
                    }
                }
            } catch {
                self?.displayErrorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Sequential Anti-Bounce Audio & CATap Controls (AUD-004)

    public func dismissAudioError() {
        audioErrorMessage = nil
    }

    public func dismissCaptureWarningBanner() {
        guard let audioController else { return }
        Task { [weak self] in
            await audioController.clearCaptureWarningBanner()
            let fresh = await audioController.currentSnapshot()
            self?.commitIncomingAudioSnapshot(fresh, respectSliderShields: true)
        }
    }

    public func setAudioDeviceSliderEditing(
        _ isEditing: Bool,
        deviceUID: String,
        direction: AudioDeviceDirection = .output
    ) {
        sliderCoordinator.setEditing(
            isEditing,
            for: .audioDevice(uid: deviceUID, direction: direction)
        )
    }

    public func setAudioDeviceVolume(
        _ value: Double,
        deviceUID: String,
        direction: AudioDeviceDirection = .output
    ) {
        guard value.isFinite, audioController != nil else { return }
        let clamped = min(max(value, 0.0), 1.0)
        audioErrorMessage = nil

        let updatedOutputs: [AudioDeviceInfo]
        let updatedInputs: [AudioDeviceInfo]

        switch direction {
        case .output:
            updatedOutputs = audioSnapshot.outputDevices.map { dev -> AudioDeviceInfo in
                guard dev.uid == deviceUID else { return dev }
                if case let .hardwareDDC(displayID, _) = dev.volumeControl,
                   let existingDisp = displaySnapshots[displayID] {
                    displaySnapshots[displayID] = DisplayControlSnapshot(
                        displayID: displayID,
                        controlMode: existingDisp.controlMode,
                        brightness: existingDisp.brightness,
                        contrast: existingDisp.contrast,
                        volume: clamped,
                        inputSource: existingDisp.inputSource,
                        isMuted: clamped <= 0.001,
                        muteStrategyNote: existingDisp.muteStrategyNote,
                        isSubZeroDimmingActive: existingDisp.isSubZeroDimmingActive,
                        hardwareBrightnessRaw: existingDisp.hardwareBrightnessRaw,
                        vcpCapabilities: existingDisp.vcpCapabilities,
                        ddcServiceMatched: existingDisp.ddcServiceMatched,
                        updateSource: .userSlider,
                        updatedAt: Date()
                    )
                }

                // P2: Only DDC 0x62 auto-mutes at 0%; native CoreAudio preserves `dev.isMuted` at 0% (no false "静音" flash!)
                let optimisticMuted: Bool
                if case .hardwareDDC = dev.volumeControl {
                    optimisticMuted = clamped <= 0.001
                } else {
                    optimisticMuted = clamped > 0.001 ? false : dev.isMuted
                }

                return AudioDeviceInfo(
                    id: dev.id,
                    uid: dev.uid,
                    name: dev.name,
                    direction: dev.direction,
                    transport: dev.transport,
                    volume: clamped,
                    isMuted: optimisticMuted,
                    isDefault: dev.isDefault,
                    sampleRateHz: dev.sampleRateHz,
                    volumeControl: dev.volumeControl,
                    canMute: dev.canMute
                )
            }
            updatedInputs = audioSnapshot.inputDevices

        case .input:
            updatedOutputs = audioSnapshot.outputDevices
            updatedInputs = audioSnapshot.inputDevices.map { dev -> AudioDeviceInfo in
                guard dev.uid == deviceUID else { return dev }
                let optimisticMuted = clamped > 0.001 ? false : dev.isMuted
                return AudioDeviceInfo(
                    id: dev.id,
                    uid: dev.uid,
                    name: dev.name,
                    direction: dev.direction,
                    transport: dev.transport,
                    volume: clamped,
                    isMuted: optimisticMuted,
                    isDefault: dev.isDefault,
                    sampleRateHz: dev.sampleRateHz,
                    volumeControl: dev.volumeControl,
                    canMute: dev.canMute
                )
            }
        }

        audioSnapshot = AudioStateSnapshot(
            outputDevices: updatedOutputs,
            inputDevices: updatedInputs,
            appChannels: audioSnapshot.appChannels,
            rememberedVolumesByUID: audioSnapshot.rememberedVolumesByUID,
            isVolumeMemoryEnabled: audioSnapshot.isVolumeMemoryEnabled,
            capturePermissionState: audioSnapshot.capturePermissionState,
            activeTapCount: audioSnapshot.activeTapCount,
            updateSource: .userSlider,
            updatedAt: Date()
        )

        sliderCoordinator.submit(clamped, for: .audioDevice(uid: deviceUID, direction: direction))
    }

    public func toggleAudioDeviceMute(
        deviceUID: String,
        direction: AudioDeviceDirection = .output
    ) {
        guard let audioController else { return }
        let currentDev = (direction == .output)
            ? audioSnapshot.outputDevices.first(where: { $0.uid == deviceUID })
            : audioSnapshot.inputDevices.first(where: { $0.uid == deviceUID })
        let nextMuted = !(currentDev?.isMuted ?? false)
        let key = SliderSlotKey.audioDevice(uid: deviceUID, direction: direction)
        audioErrorMessage = nil
        sliderCoordinator.clearCooldownIfReleased(for: key)

        let expectedGen = (audioMuteGenerations[key] ?? 0) &+ 1
        audioMuteGenerations[key] = expectedGen
        lifecycleBox.withLock { $0.audioMuteTasks[key]?.cancel() }

        let task = Task { [weak self] in
            defer {
                if let self, self.audioMuteGenerations[key] == expectedGen {
                    self.lifecycleBox.withLock {
                        _ = $0.audioMuteTasks.removeValue(forKey: key)
                    }
                }
            }
            do {
                try await audioController.setDeviceMuted(nextMuted, deviceUID: deviceUID, direction: direction)
                guard let self, !Task.isCancelled, self.audioMuteGenerations[key] == expectedGen else {
                    return
                }
                let fresh = await audioController.currentSnapshot()
                guard !Task.isCancelled, self.audioMuteGenerations[key] == expectedGen else {
                    return
                }
                self.commitIncomingAudioSnapshot(fresh, respectSliderShields: true)
            } catch {
                guard let self, !Task.isCancelled, self.audioMuteGenerations[key] == expectedGen else {
                    return
                }
                self.audioErrorMessage = error.localizedDescription
            }
        }
        lifecycleBox.withLock { $0.audioMuteTasks[key] = task }
    }

    public func selectDefaultOutputDevice(uid: String) {
        guard let audioController else { return }
        guard audioSnapshot.defaultOutputDevice?.uid != uid else { return }
        audioErrorMessage = nil
        sliderCoordinator.clearAllShields()

        // Optimistically flip `isDefault` in-place (preserving stable list order and non-nil `defaultOutputDevice`)
        // so the Master Volume slider & checkmark never flicker or vanish for even 1 frame during switch!
        if audioSnapshot.outputDevices.contains(where: { $0.uid == uid }) {
            let optimisticOutputs = audioSnapshot.outputDevices.map { dev in
                AudioDeviceInfo(
                    id: dev.id,
                    uid: dev.uid,
                    name: dev.name,
                    direction: dev.direction,
                    transport: dev.transport,
                    volume: dev.volume,
                    isMuted: dev.isMuted,
                    isDefault: dev.uid == uid,
                    sampleRateHz: dev.sampleRateHz,
                    volumeControl: dev.volumeControl,
                    canMute: dev.canMute
                )
            }
            audioSnapshot = AudioStateSnapshot(
                outputDevices: optimisticOutputs,
                inputDevices: audioSnapshot.inputDevices,
                appChannels: audioSnapshot.appChannels,
                rememberedVolumesByUID: audioSnapshot.rememberedVolumesByUID,
                isVolumeMemoryEnabled: audioSnapshot.isVolumeMemoryEnabled,
                capturePermissionState: audioSnapshot.capturePermissionState,
                activeTapCount: audioSnapshot.activeTapCount,
                updateSource: .deviceSwitch,
                updatedAt: Date()
            )
        }

        defaultOutputSelectionGeneration &+= 1
        let expectedGen = defaultOutputSelectionGeneration
        lifecycleBox.withLock { $0.defaultOutputSelectionTask?.cancel() }

        let task = Task { [weak self] in
            defer {
                if let self, self.defaultOutputSelectionGeneration == expectedGen {
                    self.lifecycleBox.withLock { $0.defaultOutputSelectionTask = nil }
                }
            }
            do {
                try await audioController.setDefaultDevice(uid: uid, direction: .output)
                guard let self, !Task.isCancelled, self.defaultOutputSelectionGeneration == expectedGen else {
                    return
                }
                await self.displayController?.refreshPermissionsAndHooks()
                guard !Task.isCancelled, self.defaultOutputSelectionGeneration == expectedGen else {
                    return
                }
                let fresh = await audioController.currentSnapshot()
                guard !Task.isCancelled, self.defaultOutputSelectionGeneration == expectedGen else {
                    return
                }
                self.commitIncomingAudioSnapshot(fresh, respectSliderShields: true)
                let descriptors = await self.loadModuleDescriptors()
                guard !Task.isCancelled, self.defaultOutputSelectionGeneration == expectedGen else {
                    return
                }
                self.modules = descriptors
            } catch {
                guard let self, !Task.isCancelled, self.defaultOutputSelectionGeneration == expectedGen else {
                    return
                }
                self.audioErrorMessage = error.localizedDescription
                let fresh = await audioController.currentSnapshot()
                guard !Task.isCancelled, self.defaultOutputSelectionGeneration == expectedGen else {
                    return
                }
                self.commitIncomingAudioSnapshot(fresh, respectSliderShields: true)
            }
        }
        lifecycleBox.withLock { $0.defaultOutputSelectionTask = task }
    }

    public func selectDefaultInputDevice(uid: String) {
        guard let audioController else { return }
        guard audioSnapshot.defaultInputDevice?.uid != uid else { return }
        audioErrorMessage = nil

        if audioSnapshot.inputDevices.contains(where: { $0.uid == uid }) {
            let optimisticInputs = audioSnapshot.inputDevices.map { dev in
                AudioDeviceInfo(
                    id: dev.id,
                    uid: dev.uid,
                    name: dev.name,
                    direction: dev.direction,
                    transport: dev.transport,
                    volume: dev.volume,
                    isMuted: dev.isMuted,
                    isDefault: dev.uid == uid,
                    sampleRateHz: dev.sampleRateHz,
                    volumeControl: dev.volumeControl,
                    canMute: dev.canMute
                )
            }
            audioSnapshot = AudioStateSnapshot(
                outputDevices: audioSnapshot.outputDevices,
                inputDevices: optimisticInputs,
                appChannels: audioSnapshot.appChannels,
                rememberedVolumesByUID: audioSnapshot.rememberedVolumesByUID,
                isVolumeMemoryEnabled: audioSnapshot.isVolumeMemoryEnabled,
                capturePermissionState: audioSnapshot.capturePermissionState,
                activeTapCount: audioSnapshot.activeTapCount,
                updateSource: .deviceSwitch,
                updatedAt: Date()
            )
        }

        defaultInputSelectionGeneration &+= 1
        let expectedGen = defaultInputSelectionGeneration
        lifecycleBox.withLock { $0.defaultInputSelectionTask?.cancel() }

        let task = Task { [weak self] in
            defer {
                if let self, self.defaultInputSelectionGeneration == expectedGen {
                    self.lifecycleBox.withLock { $0.defaultInputSelectionTask = nil }
                }
            }
            do {
                try await audioController.setDefaultDevice(uid: uid, direction: .input)
                guard let self, !Task.isCancelled, self.defaultInputSelectionGeneration == expectedGen else {
                    return
                }
                let fresh = await audioController.currentSnapshot()
                guard !Task.isCancelled, self.defaultInputSelectionGeneration == expectedGen else {
                    return
                }
                self.commitIncomingAudioSnapshot(fresh, respectSliderShields: true)
            } catch {
                guard let self, !Task.isCancelled, self.defaultInputSelectionGeneration == expectedGen else {
                    return
                }
                self.audioErrorMessage = error.localizedDescription
                let fresh = await audioController.currentSnapshot()
                guard !Task.isCancelled, self.defaultInputSelectionGeneration == expectedGen else {
                    return
                }
                self.commitIncomingAudioSnapshot(fresh, respectSliderShields: true)
            }
        }
        lifecycleBox.withLock { $0.defaultInputSelectionTask = task }
    }

    public func setAppChannelSliderEditing(_ isEditing: Bool, pid: Int32) {
        sliderCoordinator.setEditing(isEditing, for: .appChannel(pid: pid))
    }

    public func setAppChannelGain(_ gain: Double, pid: Int32) {
        guard gain.isFinite, audioController != nil else { return }
        let clamped = min(max(gain, 0.0), 1.0)
        let snapped = clamped >= 0.995 ? 1.0 : clamped
        audioErrorMessage = nil

        let updatedApps = audioSnapshot.appChannels.map { channel -> AppAudioChannel in
            guard channel.pid == pid else { return channel }
            let nextMuted = snapped > 0.001 ? false : channel.isMuted
            return AppAudioChannel(
                pid: channel.pid,
                bundleID: channel.bundleID,
                name: channel.name,
                gain: snapped,
                isMuted: nextMuted,
                appBundlePath: channel.appBundlePath,
                isTapMounted: nextMuted || snapped < 0.995,
                isRunningOutput: channel.isRunningOutput
            )
        }

        let activeCount = updatedApps.filter(\.isTapMounted).count
        audioSnapshot = AudioStateSnapshot(
            outputDevices: audioSnapshot.outputDevices,
            inputDevices: audioSnapshot.inputDevices,
            appChannels: updatedApps,
            rememberedVolumesByUID: audioSnapshot.rememberedVolumesByUID,
            isVolumeMemoryEnabled: audioSnapshot.isVolumeMemoryEnabled,
            capturePermissionState: audioSnapshot.capturePermissionState,
            activeTapCount: activeCount,
            updateSource: .userSlider,
            updatedAt: Date()
        )

        sliderCoordinator.submit(snapped, for: .appChannel(pid: pid))
    }

    public func toggleAppChannelMute(pid: Int32) {
        guard let audioController else { return }
        let currentMuted = audioSnapshot.appChannels.first(where: { $0.pid == pid })?.isMuted ?? false
        let nextMuted = !currentMuted
        let key = SliderSlotKey.appChannel(pid: pid)
        audioErrorMessage = nil
        sliderCoordinator.clearCooldownIfReleased(for: key)

        let expectedGen = (audioMuteGenerations[key] ?? 0) &+ 1
        audioMuteGenerations[key] = expectedGen
        lifecycleBox.withLock { $0.audioMuteTasks[key]?.cancel() }

        let task = Task { [weak self] in
            defer {
                if let self, self.audioMuteGenerations[key] == expectedGen {
                    self.lifecycleBox.withLock {
                        _ = $0.audioMuteTasks.removeValue(forKey: key)
                    }
                }
            }
            do {
                try await audioController.setAppAudioMuted(nextMuted, pid: pid)
                guard let self, !Task.isCancelled, self.audioMuteGenerations[key] == expectedGen else {
                    return
                }
                let fresh = await audioController.currentSnapshot()
                guard !Task.isCancelled, self.audioMuteGenerations[key] == expectedGen else {
                    return
                }
                self.commitIncomingAudioSnapshot(fresh, respectSliderShields: true)
                let descriptors = await self.loadModuleDescriptors()
                guard !Task.isCancelled, self.audioMuteGenerations[key] == expectedGen else {
                    return
                }
                self.modules = descriptors
            } catch {
                guard let self, !Task.isCancelled, self.audioMuteGenerations[key] == expectedGen else {
                    return
                }
                self.audioErrorMessage = error.localizedDescription
            }
        }
        lifecycleBox.withLock { $0.audioMuteTasks[key] = task }
    }

    public func resetSingleAppChannel(pid: Int32) {
        guard let audioController else { return }
        audioErrorMessage = nil
        // P2: Cancel any pending/active slider send task for this PID so reset is never overwritten!
        sliderCoordinator.cancel(for: .appChannel(pid: pid))

        Task { [weak self] in
            do {
                try await audioController.setAppAudioMuted(false, pid: pid)
                try await audioController.setAppAudioGain(1.0, pid: pid)
                guard let self else { return }
                let fresh = await audioController.currentSnapshot()
                self.commitIncomingAudioSnapshot(fresh, respectSliderShields: true)
                self.modules = await self.loadModuleDescriptors()
            } catch {
                self?.audioErrorMessage = error.localizedDescription
            }
        }
    }

    public func resetAllAppChannels() {
        guard let audioController else { return }
        audioErrorMessage = nil
        for channel in audioSnapshot.appChannels {
            sliderCoordinator.cancel(for: .appChannel(pid: channel.pid))
        }

        Task { [weak self] in
            await audioController.resetAllAppAudioChannels()
            guard let self else { return }
            let fresh = await audioController.currentSnapshot()
            self.commitIncomingAudioSnapshot(fresh, respectSliderShields: true)
            self.modules = await self.loadModuleDescriptors()
        }
    }

    public func setAudioVolumeMemoryEnabled(_ enabled: Bool) {
        guard let audioController else { return }
        Task { [weak self] in
            await audioController.setVolumeMemoryEnabled(enabled)
            let fresh = await audioController.currentSnapshot()
            self?.commitIncomingAudioSnapshot(fresh, respectSliderShields: true)
        }
    }

    public func removeRememberedAudioVolume(for deviceUID: String) {
        guard let audioController else { return }
        Task { [weak self] in
            await audioController.removeRememberedVolume(for: deviceUID)
            let fresh = await audioController.currentSnapshot()
            self?.commitIncomingAudioSnapshot(fresh, respectSliderShields: true)
        }
    }

    public func clearAllRememberedAudioVolumes() {
        guard let audioController else { return }
        Task { [weak self] in
            await audioController.clearAllRememberedVolumes()
            let fresh = await audioController.currentSnapshot()
            self?.commitIncomingAudioSnapshot(fresh, respectSliderShields: true)
        }
    }

    public func verifyAudioCapturePermission() {
        guard let audioController, !isVerifyingAudioCapture else { return }
        isVerifyingAudioCapture = true
        audioErrorMessage = nil

        Task { [weak self] in
            do {
                try await audioController.verifyAudioCaptureAccess()
            } catch {
                self?.audioErrorMessage = error.localizedDescription
            }
            guard let self else { return }
            let fresh = await audioController.currentSnapshot()
            self.commitIncomingAudioSnapshot(fresh, respectSliderShields: true)
            self.isVerifyingAudioCapture = false
        }
    }

    public func openSystemAudioCaptureSettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        ) else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Hotkey, Sub-Zero Visibility & Permission Actions

    public func setInterceptBrightnessKeys(_ enabled: Bool) {
        var next = hotkeyConfiguration
        next.interceptBrightnessKeys = enabled
        applyHotkeyConfiguration(next, clearBrightnessShield: false)
    }

    public func setInterceptVolumeKeys(_ enabled: Bool) {
        var next = hotkeyConfiguration
        next.interceptVolumeKeys = enabled
        applyHotkeyConfiguration(next, clearBrightnessShield: false)
    }

    public func setAllowSubZeroSoftwareDimming(_ enabled: Bool) {
        var next = hotkeyConfiguration
        next.allowSubZeroSoftwareDimming = enabled
        applyHotkeyConfiguration(next, clearBrightnessShield: true)
    }

    public func setSubZeroMinimumVisibility(_ visibility: Double) {
        guard visibility.isFinite else { return }
        var next = hotkeyConfiguration
        next.subZeroMinimumVisibility = DisplayHotkeyConfiguration.clampVisibility(visibility)
        hotkeyConfiguration = next
        guard let displayController else { return }
        Task {
            await displayController.updateHotkeyConfiguration(next)
        }
    }

    public func setOSDStyle(_ style: DisplayOSDStyle) {
        var next = hotkeyConfiguration
        next.osdStyle = style
        applyHotkeyConfiguration(next, clearBrightnessShield: false)
    }

    public func triggerOSDPreview(_ kind: DisplayOSDPreviewKind? = nil, for displayID: UInt32? = nil) {
        guard let displayController else { return }
        let style = hotkeyConfiguration.osdStyle
        let targetID = displayID ?? selectedExternalDisplayID
        let resolvedKind: DisplayOSDPreviewKind
        if let kind {
            resolvedKind = kind
        } else {
            let currentBrightness = targetID.flatMap { displaySnapshots[$0]?.brightness } ?? 0.75
            resolvedKind = .brightness(currentBrightness)
        }
        Task {
            await displayController.previewOSD(style: style, kind: resolvedKind, for: targetID)
        }
    }

    public func promptAccessibilityRegistration() {
        guard let displayController else {
            openAccessibilitySettings()
            return
        }
        Task { [weak self] in
            await displayController.promptAccessibilityPermission()
            guard let self else { return }
            self.hotkeyStatus = await displayController.hotkeyStatus()
            self.refreshCapabilities()
        }
    }

    public func revealCurrentAppInFinder() {
        let path = hotkeyStatus.bundlePath
        if !path.isEmpty {
            let url = URL(fileURLWithPath: path)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
        }
    }

    // MARK: - Window & App Termination Lifecycle

    public func setPopoverOpen(_ open: Bool) {
        guard isPopoverOpen != open else { return }
        isPopoverOpen = open
        if !open {
            popoverScrollState.reset()
        }
        updateSamplingMode()
        if open && (capabilities == nil || !isAccessibilityPermissionReady || !isThermalHelperPermissionReady) {
            refreshCapabilities()
        }
    }

    public func updatePopoverContentHeight(_ measuredHeight: CGFloat) {
        guard measuredHeight.isFinite, measuredHeight > 1 else { return }
        let rounded = ceil(measuredHeight)
        if abs(popoverContentHeight - rounded) >= 1 {
            popoverContentHeight = rounded
        }
    }

    public func setConsoleOpen(_ open: Bool) {
        guard isConsoleOpen != open else { return }
        isConsoleOpen = open
        if open {
            refreshCachedRegularApps()
            refreshLoginItemStatus()
        }
        updateSamplingMode()
        if open && capabilities == nil {
            refreshCapabilities()
        }
    }

    public var isLoginItemEnabled: Bool {
        loginItemStatus == .enabled
    }

    public func refreshLoginItemStatus() {
        loginItemStatus = loginItemController.currentStatus()
        isRunningFromApplications = loginItemController.isRunningFromApplicationsFolder()
    }

    public func setLoginItemEnabled(_ enabled: Bool) {
        loginItemErrorMessage = nil
        do {
            loginItemStatus = try loginItemController.setEnabled(enabled)
            isRunningFromApplications = loginItemController.isRunningFromApplicationsFolder()
        } catch {
            loginItemStatus = loginItemController.currentStatus()
            loginItemErrorMessage = "开机自启设置失败：\(error.localizedDescription)"
        }
    }

    public func openSystemLoginItemsSettings() {
        loginItemController.openSystemSettingsLoginItems()
    }

    public func openAccessibilitySettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        ) else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    public func openInputMonitoringSettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"
        ) else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Guided Step-by-Step System Permissions (Strictly 1 Action = 1 Prompt, Zero Runtime tccutil Reset)

    public var isAccessibilityPermissionReady: Bool {
        if hasDisplayController {
            return hotkeyStatus.accessibilityGranted
        }
        return capabilities?.accessibilityGranted ?? false
    }

    public var isAudioCapturePermissionReady: Bool {
        audioSnapshot.capturePermissionState == .activeConfirmed
    }

    public var isThermalHelperPermissionReady: Bool {
        let hasFan = (capabilities?.fanCount ?? 0) > 0 || !thermalSnapshot.fans.isEmpty
        guard hasFan else { return true }
        return thermalSnapshot.helperStatus == .connected || thermalSnapshot.helperStatus == .registeredDisconnected
    }

    public var missingCorePermissionsCount: Int {
        var missing = 0
        if !isAccessibilityPermissionReady { missing += 1 }
        if hasAudioController && !isAudioCapturePermissionReady { missing += 1 }
        if hasThermalController && !isThermalHelperPermissionReady { missing += 1 }
        return missing
    }

    /// Triggers ONLY the single native macOS Accessibility prompt (never chains multiple system prompts).
    public func requestAccessibilityPermissionOnly() {
        guard !isRequestingUnifiedPermissions else { return }
        isRequestingUnifiedPermissions = true
        unifiedPermissionNotice = nil

        Task { [weak self] in
            guard let self else { return }
            if let displayController = self.displayController {
                await displayController.promptAccessibilityPermission()
                self.hotkeyStatus = await displayController.hotkeyStatus()
            }
            self.refreshCapabilities()
            if self.isAccessibilityPermissionReady {
                self.unifiedPermissionNotice = "「辅助功能」已授权，键盘亮度与音量热键已自动激活。"
            } else {
                self.unifiedPermissionNotice = "已弹出系统「辅助功能」提示。若列表里未显示 FORMA，请点下方「定位 FORMA.app」将其拖入列表，或点列表左下角「+」选「应用程序 → FORMA」。"
            }
            self.isRequestingUnifiedPermissions = false
        }
    }

    /// Triggers ONLY the single native macOS System Audio Capture confirmation dialog.
    public func requestAudioCapturePermissionOnly() {
        guard !isRequestingUnifiedPermissions else { return }
        guard let audioController else {
            openSystemAudioCaptureSettings()
            return
        }
        isRequestingUnifiedPermissions = true
        unifiedPermissionNotice = nil

        Task { [weak self] in
            guard let self else { return }
            _ = try? await audioController.verifyAudioCaptureAccess()
            let fresh = await audioController.currentSnapshot()
            self.commitIncomingAudioSnapshot(fresh, respectSliderShields: true)
            if self.isAudioCapturePermissionReady {
                self.unifiedPermissionNotice = "「系统音频捕获」已授权就绪，单应用独立音量调节可直接使用。"
            } else {
                self.unifiedPermissionNotice = "若未弹出允许框，说明此前可能点过不允许，请点右侧「系统设置」在「仅系统录音」中开启 FORMA。"
            }
            self.isRequestingUnifiedPermissions = false
        }
    }

    /// Triggers ONLY the Privileged Thermal Helper registration or opens Login Items if awaiting approval.
    public func requestThermalHelperPermissionOnly() {
        guard !isRequestingUnifiedPermissions else { return }
        if thermalSnapshot.helperStatus == .requiresApproval {
            openSystemLoginItemsSettings()
            unifiedPermissionNotice = "已打开「登录项与扩展」，请在「允许在后台」里打开 FORMA，完成后切回本页即可自动生效。"
            return
        }
        registerThermalPrivilegedHelper()
    }

    public func prepareForSystemTermination() {
        sliderCoordinator.cancelAll()
        sliderInteraction.cancelAll()
        popoverScrollState.reset()
        Self.teardownLifecycle(from: lifecycleBox)
    }

    public func terminateApp() {
        prepareForSystemTermination()
        let modulesToStop = registeredModules
        Task {
            await withTaskGroup(of: Void.self) { group in
                for module in modulesToStop {
                    group.addTask {
                        await module.stop()
                    }
                }
            }
            NSApp.terminate(nil)
        }
    }

    // MARK: - Private Coordination

    private nonisolated static func teardownLifecycle(from box: OSAllocatedUnfairLock<AppStateLifecycleBox>) {
        let extracted = box.withLock { state -> AppStateLifecycleBox in
            let current = state
            state = AppStateLifecycleBox()
            return current
        }

        extracted.activeProbeTask?.cancel()
        extracted.defaultOutputSelectionTask?.cancel()
        extracted.defaultInputSelectionTask?.cancel()
        for task in extracted.displayMuteTasks.values {
            task.cancel()
        }
        for task in extracted.audioMuteTasks.values {
            task.cancel()
        }
        extracted.samplingModeTask?.cancel()
        extracted.eventSubscriptionTask?.cancel()
        extracted.displayStreamTask?.cancel()
        extracted.hotkeyStatusStreamTask?.cancel()
        extracted.audioStreamTask?.cancel()
        extracted.thermalStreamTask?.cancel()
        extracted.systemStreamTask?.cancel()
        extracted.sceneStreamTask?.cancel()
        if let observer = extracted.appActiveObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        for wsObs in extracted.workspaceAppObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(wsObs)
        }
    }

    private func performSequentialSliderSend(key: SliderSlotKey, value: Double) async {
        switch key.target {
        case let .display(displayID, field):
            guard let displayController else { return }
            do {
                switch field {
                case .brightness:
                    try await displayController.setBrightness(value, for: displayID)
                case .contrast:
                    try await displayController.setContrast(value, for: displayID)
                case .volume:
                    try await displayController.setVolume(value, for: displayID)
                }
            } catch {
                displayErrorMessage = error.localizedDescription
            }

        case let .audioDevice(uid, direction):
            guard let audioController else { return }
            do {
                try await audioController.setDeviceVolume(value, deviceUID: uid, direction: direction)
            } catch {
                audioErrorMessage = error.localizedDescription
            }

        case let .appChannel(pid):
            guard let audioController else { return }
            do {
                try await audioController.setAppAudioGain(value, pid: pid)
                modules = await loadModuleDescriptors()
            } catch {
                audioErrorMessage = error.localizedDescription
                let fresh = await audioController.currentSnapshot()
                commitIncomingAudioSnapshot(fresh, respectSliderShields: true)
            }
        }
    }

    private func isProbeCurrent(_ expectedGeneration: UInt64) -> Bool {
        !Task.isCancelled && expectedGeneration == probeGeneration
    }

    @discardableResult
    private func commitIncomingDisplaySnapshot(
        _ incoming: DisplayControlSnapshot,
        respectSliderShields: Bool = true,
        allowExternalCooldownClear: Bool = false
    ) -> DisplayControlSnapshot {
        let merged = mergeIncomingSnapshot(
            incoming,
            respectSliderShields: respectSliderShields,
            allowExternalCooldownClear: allowExternalCooldownClear
        )
        displaySnapshots[incoming.displayID] = merged
        return merged
    }

    @discardableResult
    private func commitIncomingAudioSnapshot(
        _ incoming: AudioStateSnapshot,
        respectSliderShields: Bool = true,
        allowExternalCooldownClear: Bool = false,
        deduplicateVisibleContent: Bool = false
    ) -> Bool {
        let merged = mergeIncomingAudioSnapshot(
            incoming,
            respectSliderShields: respectSliderShields,
            allowExternalCooldownClear: allowExternalCooldownClear
        )
        if deduplicateVisibleContent && Self.hasSameVisibleAudioContent(audioSnapshot, merged) {
            return false
        }
        audioSnapshot = merged
        return true
    }

    private func mergeIncomingSnapshot(
        _ incoming: DisplayControlSnapshot,
        respectSliderShields: Bool,
        allowExternalCooldownClear: Bool = true
    ) -> DisplayControlSnapshot {
        guard respectSliderShields else {
            return incoming
        }

        let id = incoming.displayID
        let existing = displaySnapshots[id]
        let briKey = SliderSlotKey(displayID: id, field: .brightness)
        let conKey = SliderSlotKey(displayID: id, field: .contrast)
        let volKey = SliderSlotKey(displayID: id, field: .volume)

        let isExternalPush = allowExternalCooldownClear
            && (incoming.updateSource == .hotkey || incoming.updateSource == .hardwareProbe)

        if isExternalPush {
            sliderCoordinator.clearCooldownIfReleased(for: briKey)
            sliderCoordinator.clearCooldownIfReleased(for: conKey)
            sliderCoordinator.clearCooldownIfReleased(for: volKey)
        }

        let shieldedBri: Double?
        let shieldedCon: Double?
        let shieldedVol: Double?

        if isExternalPush {
            shieldedBri = sliderCoordinator.hasInFlightWork(briKey) ? sliderCoordinator.shieldedValue(for: briKey) : nil
            shieldedCon = sliderCoordinator.hasInFlightWork(conKey) ? sliderCoordinator.shieldedValue(for: conKey) : nil
            shieldedVol = sliderCoordinator.hasInFlightWork(volKey) ? sliderCoordinator.shieldedValue(for: volKey) : nil
        } else {
            shieldedBri = sliderCoordinator.shieldedValue(for: briKey)
                ?? (sliderCoordinator.isShielded(briKey) ? existing?.brightness : nil)
            shieldedCon = sliderCoordinator.shieldedValue(for: conKey)
                ?? (sliderCoordinator.isShielded(conKey) ? existing?.contrast : nil)
            shieldedVol = sliderCoordinator.shieldedValue(for: volKey)
                ?? (sliderCoordinator.isShielded(volKey) ? existing?.volume : nil)
        }

        if shieldedBri == nil && shieldedCon == nil && shieldedVol == nil {
            return incoming
        }

        let effectiveBri = shieldedBri ?? incoming.brightness
        let effectiveSubZero: Bool
        if let shieldedBri {
            effectiveSubZero = incoming.controlMode == .hardwareDDC
                && hotkeyConfiguration.allowSubZeroSoftwareDimming
                && shieldedBri < 0.25
        } else {
            effectiveSubZero = incoming.isSubZeroDimmingActive
        }

        let effectiveVol = shieldedVol ?? incoming.volume
        let effectiveMuted = shieldedVol != nil
            ? ((shieldedVol ?? 1.0) <= 0.001)
            : incoming.isMuted

        return DisplayControlSnapshot(
            displayID: id,
            controlMode: incoming.controlMode,
            brightness: effectiveBri,
            contrast: shieldedCon ?? incoming.contrast,
            volume: effectiveVol,
            inputSource: incoming.inputSource,
            isMuted: effectiveMuted,
            muteStrategyNote: incoming.muteStrategyNote,
            isSubZeroDimmingActive: effectiveSubZero,
            hardwareBrightnessRaw: incoming.hardwareBrightnessRaw,
            vcpCapabilities: incoming.vcpCapabilities,
            ddcServiceMatched: incoming.ddcServiceMatched,
            updateSource: incoming.updateSource,
            updatedAt: incoming.updatedAt
        )
    }

    private func mergeIncomingAudioSnapshot(
        _ incoming: AudioStateSnapshot,
        respectSliderShields: Bool,
        allowExternalCooldownClear: Bool = true
    ) -> AudioStateSnapshot {
        guard respectSliderShields else {
            return incoming
        }

        let isExternalPush = allowExternalCooldownClear
            && (incoming.updateSource == .hardwareEvent || incoming.updateSource == .deviceSwitch)

        let mergedOutputs = incoming.outputDevices.map { dev -> AudioDeviceInfo in
            let key = SliderSlotKey.audioDevice(uid: dev.uid, direction: .output)
            if isExternalPush {
                sliderCoordinator.clearCooldownIfReleased(for: key)
            }
            let shielded: Double? = isExternalPush
                ? (sliderCoordinator.hasInFlightWork(key) ? sliderCoordinator.shieldedValue(for: key) : nil)
                : sliderCoordinator.shieldedValue(for: key)

            guard let shielded else { return dev }
            let nextMuted: Bool
            if case .hardwareDDC = dev.volumeControl {
                nextMuted = shielded <= 0.001
            } else {
                nextMuted = shielded > 0.001 ? false : dev.isMuted
            }
            return AudioDeviceInfo(
                id: dev.id,
                uid: dev.uid,
                name: dev.name,
                direction: dev.direction,
                transport: dev.transport,
                volume: shielded,
                isMuted: nextMuted,
                isDefault: dev.isDefault,
                sampleRateHz: dev.sampleRateHz,
                volumeControl: dev.volumeControl,
                canMute: dev.canMute
            )
        }

        let mergedInputs = incoming.inputDevices.map { dev -> AudioDeviceInfo in
            let key = SliderSlotKey.audioDevice(uid: dev.uid, direction: .input)
            if isExternalPush {
                sliderCoordinator.clearCooldownIfReleased(for: key)
            }
            let shielded: Double? = isExternalPush
                ? (sliderCoordinator.hasInFlightWork(key) ? sliderCoordinator.shieldedValue(for: key) : nil)
                : sliderCoordinator.shieldedValue(for: key)

            guard let shielded else { return dev }
            let nextMuted = shielded > 0.001 ? false : dev.isMuted
            return AudioDeviceInfo(
                id: dev.id,
                uid: dev.uid,
                name: dev.name,
                direction: dev.direction,
                transport: dev.transport,
                volume: shielded,
                isMuted: nextMuted,
                isDefault: dev.isDefault,
                sampleRateHz: dev.sampleRateHz,
                volumeControl: dev.volumeControl,
                canMute: dev.canMute
            )
        }

        let mergedApps = incoming.appChannels.map { channel -> AppAudioChannel in
            let key = SliderSlotKey.appChannel(pid: channel.pid)
            if isExternalPush {
                sliderCoordinator.clearCooldownIfReleased(for: key)
            }
            let shielded: Double? = isExternalPush
                ? (sliderCoordinator.hasInFlightWork(key) ? sliderCoordinator.shieldedValue(for: key) : nil)
                : sliderCoordinator.shieldedValue(for: key)

            guard let shielded else { return channel }
            let nextMuted = shielded > 0.001 ? false : channel.isMuted
            return AppAudioChannel(
                pid: channel.pid,
                bundleID: channel.bundleID,
                name: channel.name,
                gain: shielded,
                isMuted: nextMuted,
                appBundlePath: channel.appBundlePath,
                isTapMounted: nextMuted || shielded < 0.995,
                isRunningOutput: channel.isRunningOutput
            )
        }

        return AudioStateSnapshot(
            outputDevices: mergedOutputs,
            inputDevices: mergedInputs,
            appChannels: mergedApps,
            rememberedVolumesByUID: incoming.rememberedVolumesByUID,
            isVolumeMemoryEnabled: incoming.isVolumeMemoryEnabled,
            capturePermissionState: incoming.capturePermissionState,
            activeTapCount: incoming.activeTapCount,
            updateSource: incoming.updateSource,
            updatedAt: incoming.updatedAt
        )
    }

    private static func hasSameVisibleAudioContent(
        _ lhs: AudioStateSnapshot,
        _ rhs: AudioStateSnapshot
    ) -> Bool {
        lhs.outputDevices == rhs.outputDevices
            && lhs.inputDevices == rhs.inputDevices
            && lhs.appChannels == rhs.appChannels
            && lhs.rememberedVolumesByUID == rhs.rememberedVolumesByUID
            && lhs.isVolumeMemoryEnabled == rhs.isVolumeMemoryEnabled
            && lhs.capturePermissionState == rhs.capturePermissionState
            && lhs.activeTapCount == rhs.activeTapCount
    }

    private func applyHotkeyConfiguration(_ next: DisplayHotkeyConfiguration, clearBrightnessShield: Bool) {
        hotkeyConfiguration = next
        if clearBrightnessShield {
            sliderCoordinator.clearAllShields()
        }
        guard let displayController else { return }
        Task { [weak self] in
            await displayController.updateHotkeyConfiguration(next)
            guard let self else { return }
            self.hotkeyStatus = await displayController.hotkeyStatus()
            if let displays = self.capabilities?.displays {
                await self.syncDisplayStates(for: displays, respectSliderShields: !clearBrightnessShield)
            }
        }
    }

    private func installAppActivationObserverIfNeeded() {
        guard NSApp != nil else { return }
        let alreadyInstalled = lifecycleBox.withLock { $0.appActiveObserver != nil }
        guard !alreadyInstalled else { return }

        let obs = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                _ = self?.handleAppDidBecomeActive()
            }
        }

        let wsCenter = NSWorkspace.shared.notificationCenter
        let launchObs = wsCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isConsoleOpen else { return }
                self.refreshCachedRegularApps()
            }
        }
        let termObs = wsCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isConsoleOpen else { return }
                self.refreshCachedRegularApps()
            }
        }

        lifecycleBox.withLockUnchecked { box in
            box.appActiveObserver = obs
            box.workspaceAppObservers = [launchObs, termObs]
        }
    }

    @discardableResult
    public func handleAppDidBecomeActive(now: Date = Date()) -> Bool {
        refreshLoginItemStatus()
        if let last = lastActivationRefreshAt,
           now.timeIntervalSince(last) < activationRefreshCooldown {
            return false
        }
        lastActivationRefreshAt = now
        refreshCapabilities()
        return true
    }

    private func startBackgroundStreamsIfNeeded() {
        let bus = eventBus
        let eventTask = Task { [weak self] in
            let stream = await bus.subscribe()
            for await event in stream {
                guard !Task.isCancelled else { break }
                await self?.handleBusEvent(event)
            }
        }
        lifecycleBox.withLock { $0.eventSubscriptionTask = eventTask }

        if let displayController {
            let dispTask = Task { [weak self] in
                let config = await displayController.hotkeyConfiguration()
                self?.hotkeyConfiguration = config

                let updates = await displayController.stateUpdates()
                for await snapshot in updates {
                    guard !Task.isCancelled else { break }
                    guard let self else { break }
                    let merged = self.commitIncomingDisplaySnapshot(
                        snapshot,
                        respectSliderShields: true,
                        allowExternalCooldownClear: true
                    )
                    if let input = merged.inputSource,
                       snapshot.updateSource == .hardwareProbe || self.pendingInputSources[snapshot.displayID] == nil {
                        self.pendingInputSources[snapshot.displayID] = DisplayInputSourcePreset.normalizedCode(input)
                    }
                }
            }

            let hkTask = Task { [weak self] in
                let initial = await displayController.hotkeyStatus()
                self?.hotkeyStatus = initial

                let statusStream = await displayController.hotkeyStatusUpdates()
                for await nextStatus in statusStream {
                    guard !Task.isCancelled else { break }
                    self?.hotkeyStatus = nextStatus
                }
            }

            lifecycleBox.withLock { state in
                state.displayStreamTask = dispTask
                state.hotkeyStatusStreamTask = hkTask
            }
        }

        if let audioController {
            let audTask = Task { [weak self] in
                let initial = await audioController.currentSnapshot()
                self?.commitIncomingAudioSnapshot(initial, respectSliderShields: true)

                let updates = await audioController.stateUpdates()
                for await nextAudio in updates {
                    guard !Task.isCancelled else { break }
                    guard let self else { break }
                    self.commitIncomingAudioSnapshot(
                        nextAudio,
                        respectSliderShields: true,
                        allowExternalCooldownClear: true,
                        deduplicateVisibleContent: true
                    )
                }
            }
            lifecycleBox.withLock { state in
                state.audioStreamTask = audTask
            }
        }

        if let thermalController {
            let thrmTask = Task { [weak self] in
                let initial = await thermalController.currentSnapshot()
                if !initial.sensors.isEmpty || !initial.fans.isEmpty || initial.smcConnected {
                    self?.applyIncomingThermalSnapshot(initial, userInitiated: true)
                }

                let updates = await thermalController.stateUpdates()
                for await nextThermal in updates {
                    guard !Task.isCancelled else { break }
                    self?.applyIncomingThermalSnapshot(nextThermal)
                }
            }
            lifecycleBox.withLock { state in
                state.thermalStreamTask = thrmTask
            }
        }

        if let systemController {
            let sysTask = Task { [weak self] in
                let initial = await systemController.currentStateSnapshot()
                self?.systemSnapshot = initial
                self?.selectedSleepDurationPreset = initial.sleepAssertion.durationPreset

                let updates = await systemController.stateUpdates()
                for await nextSystem in updates {
                    guard !Task.isCancelled else { break }
                    self?.systemSnapshot = nextSystem
                }
            }
            lifecycleBox.withLock { state in
                state.systemStreamTask = sysTask
            }
        }

        if let sceneController {
            let scTask = Task { [weak self] in
                let initial = await sceneController.currentSnapshot()
                self?.sceneSnapshot = initial

                let updates = await sceneController.stateUpdates()
                for await nextScenes in updates {
                    guard !Task.isCancelled else { break }
                    self?.sceneSnapshot = nextScenes
                }
            }
            lifecycleBox.withLock { state in
                state.sceneStreamTask = scTask
            }
        }

        if let thermalCurveBridge {
            Task { [weak self] in
                let presets = await thermalCurveBridge.builtInPresets()
                let customs = await thermalCurveBridge.customCurves()
                guard let self else { return }
                self.thermalCurveEditor.builtInPresets = presets
                self.thermalCurveEditor.customCurves = customs
                if let firstCustom = customs.first {
                    self.thermalCurveEditor.loadDescriptor(firstCustom)
                }
            }
        }
    }

    private func handleBusEvent(_ event: FormaEvent) async {
        switch event {
        case .displayTopologyChanged, .systemDidWake:
            sliderCoordinator.clearAllShields()
            refreshCapabilities()
        case .defaultAudioOutputChanged, .powerAssertionChanged, .moduleStateChanged, .thermalStateChanged:
            modules = await loadModuleDescriptors()
        default:
            break
        }
    }

    private func syncDisplayStates(
        for displays: [DisplayCapability],
        respectSliderShields: Bool,
        probeGeneration expectedGeneration: UInt64? = nil
    ) async {
        guard let displayController else { return }
        let config = await displayController.hotkeyConfiguration()
        if let expectedGeneration, !isProbeCurrent(expectedGeneration) { return }
        let status = await displayController.hotkeyStatus()
        if let expectedGeneration, !isProbeCurrent(expectedGeneration) { return }

        var nextMap: [UInt32: DisplayControlSnapshot] = [:]
        var nextPendingInputs: [UInt32: UInt16] = [:]
        for display in displays {
            if let snap = try? await displayController.readState(for: display.id) {
                if let expectedGeneration, !isProbeCurrent(expectedGeneration) { return }
                nextMap[display.id] = mergeIncomingSnapshot(
                    snap,
                    respectSliderShields: respectSliderShields,
                    allowExternalCooldownClear: false
                )
                if let input = snap.inputSource,
                   !respectSliderShields || pendingInputSources[display.id] == nil {
                    nextPendingInputs[display.id] = DisplayInputSourcePreset.normalizedCode(input)
                }
            } else if let expectedGeneration, !isProbeCurrent(expectedGeneration) {
                return
            }
        }
        if let expectedGeneration, !isProbeCurrent(expectedGeneration) { return }

        hotkeyConfiguration = config
        hotkeyStatus = status
        for (displayID, inputCode) in nextPendingInputs {
            pendingInputSources[displayID] = inputCode
        }
        displaySnapshots = nextMap
    }

    private func reconcileSelectedExternalDisplay(with externals: [DisplayCapability]) {
        guard !externals.isEmpty else {
            selectedExternalDisplayID = nil
            return
        }
        if let current = selectedExternalDisplayID, externals.contains(where: { $0.id == current }) {
            return
        }
        selectedExternalDisplayID = externals.first?.id
    }

    public func effectiveSamplingMode(for moduleID: FormaModuleID) -> SamplingMode {
        if isConsoleOpen {
            return .detailWindowOpen
        }
        if isPopoverOpen {
            switch moduleID {
            case .display:
                return enabledPopoverCards.contains(.display) ? .popoverOpen : .idle
            case .audio:
                return enabledPopoverCards.contains(.audio) ? .popoverOpen : .idle
            case .thermal:
                if enabledPopoverCards.contains(.thermal) {
                    return .popoverOpen
                }
                return needsThermalMenuBarSampling ? .menuBarVisible : .idle
            case .system:
                if enabledPopoverCards.contains(.system) {
                    return .popoverOpen
                }
                return needsSystemMenuBarSampling ? .menuBarVisible : .idle
            case .automation:
                return enabledPopoverCards.contains(.scenes) ? .popoverOpen : .idle
            }
        }
        switch moduleID {
        case .system:
            return needsSystemMenuBarSampling ? .menuBarVisible : .idle
        case .thermal:
            return needsThermalMenuBarSampling ? .menuBarVisible : .idle
        case .display, .audio, .automation:
            return .idle
        }
    }

    internal func updateSamplingMode() {
        let nextMode: SamplingMode
        if isConsoleOpen {
            nextMode = .detailWindowOpen
        } else if isPopoverOpen {
            nextMode = .popoverOpen
        } else if needsSystemMenuBarSampling || needsThermalMenuBarSampling {
            nextMode = .menuBarVisible
        } else {
            nextMode = .idle
        }

        let nextMask = effectiveMenuBarSystemMetricMask
        var nextPerModule: [FormaModuleID: SamplingMode] = [:]
        for module in registeredModules {
            nextPerModule[module.moduleID] = effectiveSamplingMode(for: module.moduleID)
        }

        guard samplingMode != nextMode
            || lastDispatchedModuleModes != nextPerModule
            || lastDispatchedSystemMetricMask != nextMask
        else {
            return
        }
        samplingMode = nextMode
        lastDispatchedModuleModes = nextPerModule
        lastDispatchedSystemMetricMask = nextMask
        FormaLogger.ui.debug("Sampling mode switched to \(nextMode.rawValue, privacy: .public) (mask=\(nextMask.rawValue, privacy: .public))")

        let previousTask = lifecycleBox.withLock { box -> Task<Void, Never>? in
            let current = box.samplingModeTask
            box.samplingModeTask = nil
            return current
        }
        previousTask?.cancel()

        let modulesSnapshot = registeredModules
        let systemCtrl = systemController
        let fallbackMap = nextPerModule
        let fallbackMode = nextMode
        let fallbackMask = nextMask
        let nextTask = Task { @MainActor [weak self] in
            // Serialize behind any cancelled in-flight mode update so stale .popoverOpen can NEVER overtake .idle
            _ = await previousTask?.result
            guard !Task.isCancelled else { return }
            let maskToApply = self?.effectiveMenuBarSystemMetricMask ?? fallbackMask
            if let systemCtrl {
                await systemCtrl.setMenuBarSystemMetricMask(maskToApply)
            }
            for module in modulesSnapshot {
                guard !Task.isCancelled else { return }
                let modeForModule = self?.effectiveSamplingMode(for: module.moduleID)
                    ?? fallbackMap[module.moduleID]
                    ?? fallbackMode
                await module.setSamplingMode(modeForModule)
            }
        }
        lifecycleBox.withLock { $0.samplingModeTask = nextTask }
    }

    private func loadModuleDescriptors() async -> [FormaModuleDescriptor] {
        var loaded: [FormaModuleDescriptor] = []
        loaded.reserveCapacity(registeredModules.count)
        for module in registeredModules {
            loaded.append(await module.descriptor)
        }
        return loaded
    }
}
