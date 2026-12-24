import AppKit
import ApplicationServices
import CoreGraphics
import FormaCore
import Foundation
import os

private actor CoalescedDDCExecutor {
    private let transport: any DDCTransport
    private var supportsMuteCodeByID: [UInt32: Bool] = [:]
    private var isHardwareMutedByID: [UInt32: Bool] = [:]
    private var lastConfirmedBrightnessRawByID: [UInt32: UInt16] = [:]

    init(transport: any DDCTransport) {
        self.transport = transport
    }

    func configureDisplay(
        _ displayID: UInt32,
        supportsMuteCode: Bool,
        initialHardwareMuted: Bool,
        initialBrightnessRaw: UInt16?
    ) {
        supportsMuteCodeByID[displayID] = supportsMuteCode
        isHardwareMutedByID[displayID] = initialHardwareMuted
        if let initialBrightnessRaw {
            lastConfirmedBrightnessRawByID[displayID] = initialBrightnessRaw
        } else {
            lastConfirmedBrightnessRawByID.removeValue(forKey: displayID)
        }
    }

    func executeExplicitMute(_ muted: Bool, for displayID: UInt32) async throws {
        let muteRaw: UInt16 = muted ? 1 : 2
        try await transport.writeVCP(.audioMute, rawValue: muteRaw, for: displayID)
        isHardwareMutedByID[displayID] = muted
    }

    func executeWrite(displayID: UInt32, code: VCPFeatureCode, rawValue: UInt16) async throws {
        switch code {
        case .brightness:
            if rawValue == 0, lastConfirmedBrightnessRawByID[displayID] == 0 {
                return
            }
            try await transport.writeVCP(.brightness, rawValue: rawValue, for: displayID)
            lastConfirmedBrightnessRawByID[displayID] = rawValue

        case .speakerVolume:
            let supportsMuteCode = supportsMuteCodeByID[displayID] == true
            if supportsMuteCode {
                if rawValue == 0 {
                    try await transport.writeVCP(.speakerVolume, rawValue: 0, for: displayID)
                    try await transport.writeVCP(.audioMute, rawValue: 1, for: displayID)
                    isHardwareMutedByID[displayID] = true
                } else {
                    if isHardwareMutedByID[displayID] == true {
                        try await transport.writeVCP(.audioMute, rawValue: 2, for: displayID)
                        isHardwareMutedByID[displayID] = false
                    }
                    try await transport.writeVCP(.speakerVolume, rawValue: rawValue, for: displayID)
                }
            } else {
                try await transport.writeVCP(.speakerVolume, rawValue: rawValue, for: displayID)
            }

        default:
            try await transport.writeVCP(code, rawValue: rawValue, for: displayID)
        }
    }
}

public struct CachedDisplayBounds: Sendable, Equatable {
    public let displayID: UInt32
    public let isBuiltIn: Bool
    public let isMain: Bool
    /// CoreGraphics global display coordinate rect (top-left origin matching `CGEvent.location`).
    /// Never populate this with `NSScreen.frame` (bottom-left AppKit coordinates).
    public let bounds: CGRect

    public init(displayID: UInt32, isBuiltIn: Bool, isMain: Bool, bounds: CGRect) {
        self.displayID = displayID
        self.isBuiltIn = isBuiltIn
        self.isMain = isMain
        self.bounds = bounds
    }
}

internal final class InterceptorTopologyCache: Sendable {
    private struct Snapshot: Sendable {
        var displayBounds: [CachedDisplayBounds] = []
        var externalDisplayIDs: Set<UInt32> = []
        var volumeCandidates: [DisplayAudioCandidate] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: Snapshot())

    func update(
        displayBounds: [CachedDisplayBounds],
        externalDisplayIDs: Set<UInt32>,
        volumeCandidates: [DisplayAudioCandidate]
    ) {
        lock.withLock { state in
            state.displayBounds = displayBounds
            state.externalDisplayIDs = externalDisplayIDs
            state.volumeCandidates = volumeCandidates
        }
    }

    func hasExternalDisplay() -> Bool {
        lock.withLock { !$0.externalDisplayIDs.isEmpty }
    }

    func currentVolumeCandidates() -> [DisplayAudioCandidate] {
        lock.withLock { $0.volumeCandidates }
    }

    func resolveBrightnessTargetDisplayID(at cgLocation: CGPoint) -> UInt32? {
        lock.withLock { state in
            Self.resolveBrightnessTargetDisplayID(at: cgLocation, in: state.displayBounds)
        }
    }

    static func resolveBrightnessTargetDisplayID(
        at cgLocation: CGPoint,
        in displays: [CachedDisplayBounds]
    ) -> UInt32? {
        guard !displays.isEmpty else { return nil }

        // 1. Hit-test pre-cached CGDisplayBounds (top-left origin, identical to CGEvent.location).
        //    If mirrored displays overlap a point and include the built-in display, prefer native pass-through.
        if cgLocation.x.isFinite && cgLocation.y.isFinite {
            let matching = displays.filter {
                !$0.bounds.isNull && !$0.bounds.isEmpty && $0.bounds.contains(cgLocation)
            }
            if !matching.isEmpty {
                if matching.contains(where: \.isBuiltIn) {
                    return nil
                }
                return matching[0].displayID
            }
        }

        // 2. Coordinate miss fallback:
        //    Only when no built-in display exists (e.g. headless/desktop Mac mini) and at least one
        //    external display is online, fall back to the preferred external display.
        if displays.contains(where: \.isBuiltIn) {
            return nil
        }

        if let mainExternal = displays.first(where: { !$0.isBuiltIn && $0.isMain }) {
            return mainExternal.displayID
        }
        return displays.first(where: { !$0.isBuiltIn })?.displayID
    }
}

public actor FormaDisplayModule: FormaModule, DisplayControlling {
    private struct DisplayRuntimeRecord: Sendable {
        var capability: DisplayCapability
        var snapshot: DisplayControlSnapshot
        var maxRawByCode: [VCPFeatureCode: UInt16]
        var preMuteVolume: Double?
        var mutedViaZeroVolume: Bool
    }

    private enum PendingHotkeyHardwareOp: Sendable {
        case setBrightness(sliderValue: Double, split: HybridBrightnessMapping.SplitResult?, isSoftwareFallback: Bool)
        case setVolume(rawTarget: UInt16)
        case setMuted(muted: Bool, usesHardwareMuteCode: Bool, restoreVolumeRaw: UInt16?)
    }

    private static let hotkeyDefaultsKey = "forma.display.hotkeyConfiguration"
    private static let softwareBrightnessKeyPrefix = "forma.display.softwareBrightness."

    public nonisolated let moduleID: FormaModuleID = .display

    private let eventBus: FormaEventBus
    private let transport: any DDCTransport
    private let ddcExecutor: CoalescedDDCExecutor
    private let userDefaults: UserDefaults
    private let sleepWakeCenter: NotificationCenter
    private let wakeRecoveryDelay: Duration
    private let enumerateOnlineDisplays: @Sendable () async -> [DisplayCapability]
    private let readDisplayBounds: @Sendable (UInt32) -> CGRect
    private let isAccessibilityTrusted: @Sendable () -> Bool
    private let isInputMonitoringTrusted: @Sendable () -> Bool
    private let readDefaultAudioOutput: (@Sendable () -> AudioOutputDeviceDescriptor?)?
    private let readDefaultAudioOutputID: (@Sendable () -> UInt32?)?
    private let writeCoalescer: DDCWriteCoalescer

    private var moduleEnabled = false
    private var currentRuntimeState: ModuleRuntimeState = .stopped
    private var currentSamplingMode: SamplingMode = .idle
    private var recordsByID: [UInt32: DisplayRuntimeRecord] = [:]
    private var orderedDisplayIDs: [UInt32] = []
    private var hotkeyConfig: DisplayHotkeyConfiguration
    private var latestHotkeyStatus = DisplayHotkeyStatus()

    private var activeForceProbeTask: Task<[DisplayCapability], Never>?
    private var volumeRecheckTask: Task<Void, Never>?
    private var volumeRecheckAttempts = 0
    private var controllerInitTask: Task<Void, Never>?
    private var eventBusTask: Task<Void, Never>?
    private var syncHooksGeneration: UInt64 = 0

    private var stateSubscribers: [UUID: AsyncStream<DisplayControlSnapshot>.Continuation] = [:]
    private var hotkeyStatusSubscribers: [UUID: AsyncStream<DisplayHotkeyStatus>.Continuation] = [:]

    private var softwareDimmer: SoftwareDimmingController?
    private var osdController: DisplayOSDWindowController?
    private var hotplugMonitor: DisplayHotplugMonitor?
    private var sleepWakeMonitor: DisplaySleepWakeMonitor?
    private var audioOutputObserver: DefaultAudioOutputObserver?
    private var mediaKeyInterceptor: MediaKeyInterceptor?
    private var topologyCache: InterceptorTopologyCache?
    internal private(set) var lastPresentedOSDTargetForTesting: (displayID: UInt32, displayName: String, contextHint: String?)?

    public init(
        eventBus: FormaEventBus = FormaEventBus(),
        transport: any DDCTransport = IOAVServiceTransport(),
        coalesceInterval: Duration = .milliseconds(50),
        userDefaults: UserDefaults = .standard,
        sleepWakeCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        wakeRecoveryDelay: Duration = .milliseconds(1500),
        enumerateOnlineDisplays: @escaping @Sendable () async -> [DisplayCapability] = {
            await SystemCapabilityProbe.readOnlineDisplays()
        },
        readDisplayBounds: @escaping @Sendable (UInt32) -> CGRect = { displayID in
            CGDisplayBounds(displayID)
        },
        isAccessibilityTrusted: @escaping @Sendable () -> Bool = {
            AXIsProcessTrusted()
        },
        isInputMonitoringTrusted: @escaping @Sendable () -> Bool = {
            CGPreflightListenEventAccess()
        },
        readDefaultAudioOutput: (@Sendable () -> AudioOutputDeviceDescriptor?)? = nil,
        readDefaultAudioOutputID: (@Sendable () -> UInt32?)? = nil
    ) {
        self.eventBus = eventBus
        self.transport = transport
        let executor = CoalescedDDCExecutor(transport: transport)
        self.ddcExecutor = executor
        self.userDefaults = userDefaults
        self.sleepWakeCenter = sleepWakeCenter
        self.wakeRecoveryDelay = wakeRecoveryDelay
        self.enumerateOnlineDisplays = enumerateOnlineDisplays
        self.readDisplayBounds = readDisplayBounds
        self.isAccessibilityTrusted = isAccessibilityTrusted
        self.isInputMonitoringTrusted = isInputMonitoringTrusted
        self.readDefaultAudioOutput = readDefaultAudioOutput
        self.readDefaultAudioOutputID = readDefaultAudioOutputID
        self.hotkeyConfig = Self.loadSavedHotkeyConfiguration(from: userDefaults)

        self.writeCoalescer = DDCWriteCoalescer(minInterval: coalesceInterval) { displayID, code, rawValue in
            try await executor.executeWrite(displayID: displayID, code: code, rawValue: rawValue)
        }
    }

    // MARK: - FormaModule

    public var isEnabled: Bool {
        moduleEnabled
    }

    public var runtimeState: ModuleRuntimeState {
        currentRuntimeState
    }

    public var descriptor: FormaModuleDescriptor {
        let externalRecords = orderedDisplayIDs.compactMap { recordsByID[$0] }.filter { !$0.capability.isBuiltIn }
        let ddcCount = externalRecords.filter { $0.capability.controlMode == .hardwareDDC }.count
        let fallbackCount = externalRecords.filter { $0.capability.controlMode == .softwareGammaOverlay }.count

        let summary: String
        if !moduleEnabled {
            summary = "模块未启动"
        } else if externalRecords.isEmpty {
            summary = "当前无外接显示器在线"
        } else if fallbackCount == 0 {
            summary = "\(ddcCount) 台外接屏硬件 DDC/CI 在线"
        } else if ddcCount == 0 {
            summary = "\(fallbackCount) 台外接屏已启用软件遮罩调光兜底"
        } else {
            summary = "硬件 DDC \(ddcCount) 台 · 软件降级 \(fallbackCount) 台"
        }

        return FormaModuleDescriptor(
            id: .display,
            state: currentRuntimeState,
            milestoneTag: "DISP-003",
            statusSummary: summary
        )
    }

    public func start() async throws {
        moduleEnabled = true
        await ensureMainActorControllers()
        await startEventBusSubscriptionIfNeeded()
        _ = await refreshDisplays(forceProbe: true)
        await syncMainActorHooks()
        FormaLogger.display.info("FormaDisplayModule started (state=\(self.currentRuntimeState.rawValue, privacy: .public))")
    }

    public func stop() async {
        moduleEnabled = false
        currentSamplingMode = .idle
        syncHooksGeneration &+= 1
        eventBusTask?.cancel()
        eventBusTask = nil
        activeForceProbeTask?.cancel()
        activeForceProbeTask = nil
        volumeRecheckTask?.cancel()
        volumeRecheckTask = nil
        volumeRecheckAttempts = 0
        await writeCoalescer.cancelAll()

        let dimmer = softwareDimmer
        let osd = osdController
        let hotplug = hotplugMonitor
        let sleepWake = sleepWakeMonitor
        let audioObs = audioOutputObserver
        let interceptor = mediaKeyInterceptor

        await MainActor.run {
            hotplug?.stop()
            sleepWake?.stop()
            audioObs?.stop()
            interceptor?.stop()
            osd?.hideImmediately()
            dimmer?.resetAll()
        }

        await updateRuntimeState(.stopped)
        FormaLogger.display.info("FormaDisplayModule stopped and all overlays/hooks cleaned up")
    }

    private func startEventBusSubscriptionIfNeeded() async {
        guard eventBusTask == nil else { return }
        let stream = await eventBus.subscribe()
        guard moduleEnabled, eventBusTask == nil else { return }
        eventBusTask = Task { [weak self] in
            for await event in stream {
                if Task.isCancelled { break }
                await self?.handleEventBusEvent(event)
            }
        }
    }

    private func handleEventBusEvent(_ event: FormaEvent) async {
        guard moduleEnabled else { return }
        switch event {
        case .defaultAudioOutputChanged, .moduleStateChanged(.audio, .running):
            await ensureMainActorControllers()
            guard moduleEnabled else { return }
            if let audioObs = audioOutputObserver {
                await MainActor.run {
                    audioObs.refreshCacheNow()
                }
            }
            await syncMainActorHooks()
        default:
            break
        }
    }

    internal func cachedAudioOutputForTesting() async -> AudioOutputDeviceDescriptor? {
        audioOutputObserver?.latestCachedOutputDevice()
    }

    internal func resolvedHotkeyVolumeTargetDisplayIDForTesting() async -> UInt32? {
        guard let audioObs = audioOutputObserver, let cache = topologyCache else {
            return nil
        }
        return DefaultAudioOutputMatcher.matchedExternalDisplayID(
            defaultOutput: audioObs.resolveLatestOutputDevice(),
            volumeCapableDisplays: cache.currentVolumeCandidates()
        )
    }

    internal func resolvedCachedBrightnessTargetDisplayIDForTesting(at cgLocation: CGPoint) async -> UInt32? {
        topologyCache?.resolveBrightnessTargetDisplayID(at: cgLocation)
    }

    internal func processKeyboardEventForTesting(
        keyCode: CGKeyCode,
        keyDown: Bool,
        location: CGPoint,
        onBeforeCallback: @escaping @Sendable () -> Void = {},
        onAfterCallback: @escaping @Sendable () -> Void = {}
    ) async -> Bool? {
        guard let interceptor = mediaKeyInterceptor else { return false }
        return await MainActor.run {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: keyDown) else {
                return nil
            }
            event.location = location
            return interceptor.processEventViaCallbackForTesting(
                type: keyDown ? .keyDown : .keyUp,
                event: event,
                onBeforeCallback: onBeforeCallback,
                onAfterCallback: onAfterCallback
            )
        }
    }

    public func setSamplingMode(_ mode: SamplingMode) async {
        let previous = currentSamplingMode
        currentSamplingMode = mode
        FormaLogger.display.debug("Display sampling mode -> \(mode.rawValue, privacy: .public)")

        guard moduleEnabled else { return }
        await syncMainActorHooks()

        if (mode == .popoverOpen || mode == .detailWindowOpen), previous == .idle {
            await refreshStaleSnapshotsIfNeeded()
        }
    }

    // MARK: - DisplayControlling

    public func listDisplays() async -> [DisplayCapability] {
        if orderedDisplayIDs.isEmpty {
            return await refreshDisplays(forceProbe: true)
        }
        return orderedDisplayIDs.compactMap { recordsByID[$0]?.capability }
    }

    public func refreshDisplays(forceProbe: Bool) async -> [DisplayCapability] {
        if forceProbe {
            if let inFlight = activeForceProbeTask {
                return await inFlight.value
            }
            let task = Task { [weak self] () -> [DisplayCapability] in
                guard let self else { return [] }
                return await self.performRefreshDisplays(forceProbe: true)
            }
            activeForceProbeTask = task
            let result = await task.value
            activeForceProbeTask = nil
            return result
        }
        return await performRefreshDisplays(forceProbe: false)
    }

    private func performRefreshDisplays(forceProbe: Bool) async -> [DisplayCapability] {
        let rawDisplays = await enumerateOnlineDisplays()
        let externalIDs = rawDisplays.filter { !$0.isBuiltIn }.map(\.id)
        await transport.refreshServiceMap(externalDisplayIDs: externalIDs)

        var nextRecords: [UInt32: DisplayRuntimeRecord] = [:]
        var nextOrderedIDs: [UInt32] = []
        nextOrderedIDs.reserveCapacity(rawDisplays.count)

        for rawDisplay in rawDisplays {
            nextOrderedIDs.append(rawDisplay.id)

            if !forceProbe, let existing = recordsByID[rawDisplay.id] {
                let updatedCap = DisplayCapability(
                    id: rawDisplay.id,
                    name: rawDisplay.name,
                    isBuiltIn: rawDisplay.isBuiltIn,
                    isMain: rawDisplay.isMain,
                    pixelWidth: rawDisplay.pixelWidth,
                    pixelHeight: rawDisplay.pixelHeight,
                    logicalWidth: rawDisplay.logicalWidth,
                    logicalHeight: rawDisplay.logicalHeight,
                    refreshRateHz: rawDisplay.refreshRateHz,
                    controlMode: existing.capability.controlMode
                )
                var copied = existing
                copied.capability = updatedCap
                nextRecords[rawDisplay.id] = copied
                continue
            }

            let probedRecord = await probeDisplay(rawDisplay, previous: recordsByID[rawDisplay.id])
            nextRecords[rawDisplay.id] = probedRecord
        }

        let previousSnapshots = recordsByID.mapValues(\.snapshot)
        recordsByID = nextRecords
        orderedDisplayIDs = nextOrderedIDs

        let snapshotsToBroadcast = nextOrderedIDs.compactMap { id -> DisplayControlSnapshot? in
            guard let snapshot = nextRecords[id]?.snapshot,
                  Self.hasSubstantiveSnapshotChange(from: previousSnapshots[id], to: snapshot)
            else {
                return nil
            }
            return snapshot
        }

        let activeOverlayIDs = Set(
            nextRecords.values.compactMap { rec -> UInt32? in
                if rec.capability.controlMode == .softwareGammaOverlay || rec.snapshot.isSubZeroDimmingActive {
                    return rec.capability.id
                }
                return nil
            }
        )
        if let dimmer = softwareDimmer {
            await MainActor.run {
                dimmer.reconcile(activeOverlayDisplayIDs: activeOverlayIDs)
            }
        }

        for snapshot in snapshotsToBroadcast {
            broadcastSnapshot(snapshot)
        }

        if moduleEnabled {
            let externalModes = nextRecords.values.filter { !$0.capability.isBuiltIn }.map(\.capability.controlMode)
            let computedState: ModuleRuntimeState
            if externalModes.contains(.softwareGammaOverlay) && !externalModes.contains(.hardwareDDC) {
                computedState = .degraded
            } else {
                computedState = .running
            }
            await updateRuntimeState(computedState)
            await syncMainActorHooks()
            scheduleVolumeRecheckIfNeeded()
        }

        return nextOrderedIDs.compactMap { nextRecords[$0]?.capability }
    }

    /// An external display whose DDC channel is matched but reports no volume (0x62) is far more often a
    /// transient wake/hot-replug miss than real hardware. Re-probe a bounded number of times so the user
    /// never has to restart the app to get display volume back.
    private func scheduleVolumeRecheckIfNeeded() {
        let needsRecheck = recordsByID.values.contains { rec in
            !rec.capability.isBuiltIn
                && rec.snapshot.ddcServiceMatched
                && !rec.snapshot.supportsHardwareVolume
        }
        guard needsRecheck else {
            volumeRecheckAttempts = 0
            volumeRecheckTask?.cancel()
            volumeRecheckTask = nil
            return
        }
        guard volumeRecheckTask == nil, volumeRecheckAttempts < 4 else { return }

        let delays: [Duration] = [.seconds(2), .seconds(6), .seconds(15), .seconds(40)]
        let delay = delays[min(volumeRecheckAttempts, delays.count - 1)]
        volumeRecheckAttempts += 1
        volumeRecheckTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            await self.runVolumeRecheck()
        }
    }

    private func runVolumeRecheck() async {
        volumeRecheckTask = nil
        guard moduleEnabled else { return }
        FormaLogger.display.info("Re-probing display DDC volume support (attempt \(self.volumeRecheckAttempts))")
        _ = await refreshDisplays(forceProbe: true)
        await eventBus.publish(.displayTopologyChanged)
    }

    public func readState(for displayID: UInt32) async throws -> DisplayControlSnapshot {
        if orderedDisplayIDs.isEmpty {
            _ = await refreshDisplays(forceProbe: true)
        }
        guard let record = recordsByID[displayID] else {
            throw FormaError.invalidParameter("未找到显示器 #\(displayID)")
        }
        return record.snapshot
    }

    public func setBrightness(_ value: Double, for displayID: UInt32) async throws {
        try await applyBrightness(value, for: displayID, source: .userSlider)
    }

    private func applyBrightness(
        _ value: Double,
        for displayID: UInt32,
        source: DisplayUpdateSource
    ) async throws {
        guard let record = recordsByID[displayID] else {
            throw FormaError.invalidParameter("未找到显示器 #\(displayID)")
        }
        guard !record.capability.isBuiltIn else {
            throw FormaError.capabilityUnsupported("内置屏幕请使用 macOS 原生背光控制")
        }

        let clamped = min(max(value, 0.0), 1.0)

        if record.capability.controlMode == .hardwareDDC, record.snapshot.supportsHardwareBrightness {
            let maxRaw = record.maxRawByCode[.brightness] ?? 100
            let split = HybridBrightnessMapping.evaluate(
                sliderValue: clamped,
                maxHardwareRaw: maxRaw,
                subZeroEnabled: hotkeyConfig.allowSubZeroSoftwareDimming,
                minimumVisibility: hotkeyConfig.subZeroMinimumVisibility
            )

            updateRecordSnapshot(for: displayID) { current in
                let updatedVCP = Self.updatingVCPEntry(
                    in: current.snapshot.vcpCapabilities,
                    code: .brightness,
                    currentRaw: split.hardwareRaw
                )
                current.snapshot = DisplayControlSnapshot(
                    displayID: displayID,
                    controlMode: .hardwareDDC,
                    brightness: split.clampedSlider,
                    contrast: current.snapshot.contrast,
                    volume: current.snapshot.volume,
                    inputSource: current.snapshot.inputSource,
                    isMuted: current.snapshot.isMuted,
                    muteStrategyNote: current.snapshot.muteStrategyNote,
                    isSubZeroDimmingActive: split.isSubZero,
                    hardwareBrightnessRaw: split.hardwareRaw,
                    vcpCapabilities: updatedVCP,
                    ddcServiceMatched: current.snapshot.ddcServiceMatched,
                    updateSource: source,
                    updatedAt: Date()
                )
            }

            if hotkeyConfig.allowSubZeroSoftwareDimming {
                await ensureMainActorControllers()
                if let dimmer = softwareDimmer {
                    await MainActor.run {
                        if split.isSubZero {
                            dimmer.applyOverlayOpacity(split.softwareOverlayOpacity, for: displayID)
                        } else {
                            dimmer.removeOverlay(for: displayID)
                        }
                    }
                }
            } else if let dimmer = softwareDimmer {
                await MainActor.run {
                    dimmer.removeOverlay(for: displayID)
                }
            }

            try await writeCoalescer.submit(displayID: displayID, code: .brightness, rawValue: split.hardwareRaw)
        } else {
            saveSoftwareBrightness(clamped, for: displayID)
            updateRecordSnapshot(for: displayID) { current in
                current.snapshot = DisplayControlSnapshot(
                    displayID: displayID,
                    controlMode: .softwareGammaOverlay,
                    brightness: clamped,
                    contrast: nil,
                    volume: current.snapshot.volume,
                    inputSource: current.snapshot.inputSource,
                    isMuted: current.snapshot.isMuted,
                    muteStrategyNote: current.snapshot.muteStrategyNote,
                    isSubZeroDimmingActive: false,
                    hardwareBrightnessRaw: nil,
                    vcpCapabilities: current.snapshot.vcpCapabilities,
                    ddcServiceMatched: current.snapshot.ddcServiceMatched,
                    updateSource: source,
                    updatedAt: Date()
                )
            }

            await ensureMainActorControllers()
            if let dimmer = softwareDimmer {
                await MainActor.run {
                    dimmer.applyBrightness(clamped, for: displayID)
                }
            }
        }
    }

    public func setContrast(_ value: Double, for displayID: UInt32) async throws {
        guard let record = recordsByID[displayID] else {
            throw FormaError.invalidParameter("未找到显示器 #\(displayID)")
        }
        guard record.snapshot.supportsHardwareContrast else {
            throw FormaError.capabilityUnsupported("\(record.capability.name) 不支持 DDC 对比度 (0x12)")
        }

        let clamped = min(max(value, 0.0), 1.0)
        let maxRaw = record.maxRawByCode[.contrast] ?? 100
        let rawTarget = DDCProtocol.rawValue(fromNormalized: clamped, max: maxRaw)

        updateRecordSnapshot(for: displayID) { current in
            let updatedVCP = Self.updatingVCPEntry(
                in: current.snapshot.vcpCapabilities,
                code: .contrast,
                currentRaw: rawTarget
            )
            current.snapshot = DisplayControlSnapshot(
                displayID: displayID,
                controlMode: current.snapshot.controlMode,
                brightness: current.snapshot.brightness,
                contrast: clamped,
                volume: current.snapshot.volume,
                inputSource: current.snapshot.inputSource,
                isMuted: current.snapshot.isMuted,
                muteStrategyNote: current.snapshot.muteStrategyNote,
                isSubZeroDimmingActive: current.snapshot.isSubZeroDimmingActive,
                hardwareBrightnessRaw: current.snapshot.hardwareBrightnessRaw,
                vcpCapabilities: updatedVCP,
                ddcServiceMatched: current.snapshot.ddcServiceMatched,
                updateSource: .userSlider,
                updatedAt: Date()
            )
        }

        try await writeCoalescer.submit(displayID: displayID, code: .contrast, rawValue: rawTarget)
    }

    public func setVolume(_ value: Double, for displayID: UInt32) async throws {
        try await applyVolume(value, for: displayID, source: .userSlider)
    }

    private func applyVolume(
        _ value: Double,
        for displayID: UInt32,
        source: DisplayUpdateSource
    ) async throws {
        guard let record = recordsByID[displayID] else {
            throw FormaError.invalidParameter("未找到显示器 #\(displayID)")
        }
        guard record.snapshot.supportsHardwareVolume else {
            throw FormaError.capabilityUnsupported("\(record.capability.name) 不支持 DDC 硬件音量 (0x62)")
        }

        let clamped = min(max(value, 0.0), 1.0)
        let maxRaw = record.maxRawByCode[.speakerVolume] ?? 100
        let rawTarget = HardwareVolumeMapping.rawValue(fromNormalized: clamped, max: maxRaw)
        let supportsMuteCode = record.snapshot.supportsHardwareMuteCode

        updateRecordSnapshot(for: displayID) { current in
            if clamped > 0.02 {
                current.preMuteVolume = clamped
                current.mutedViaZeroVolume = false
            } else if rawTarget == 0 {
                current.mutedViaZeroVolume = true
            }
            var updatedVCP = Self.updatingVCPEntry(
                in: current.snapshot.vcpCapabilities,
                code: .speakerVolume,
                currentRaw: rawTarget
            )
            if supportsMuteCode {
                updatedVCP = Self.updatingVCPEntry(
                    in: updatedVCP,
                    code: .audioMute,
                    currentRaw: rawTarget == 0 ? 1 : 2
                )
            }
            current.snapshot = DisplayControlSnapshot(
                displayID: displayID,
                controlMode: current.snapshot.controlMode,
                brightness: current.snapshot.brightness,
                contrast: current.snapshot.contrast,
                volume: rawTarget == 0 ? 0.0 : clamped,
                inputSource: current.snapshot.inputSource,
                isMuted: rawTarget == 0,
                muteStrategyNote: current.snapshot.muteStrategyNote,
                isSubZeroDimmingActive: current.snapshot.isSubZeroDimmingActive,
                hardwareBrightnessRaw: current.snapshot.hardwareBrightnessRaw,
                vcpCapabilities: updatedVCP,
                ddcServiceMatched: current.snapshot.ddcServiceMatched,
                updateSource: source,
                updatedAt: Date()
            )
        }

        try await writeCoalescer.submit(displayID: displayID, code: .speakerVolume, rawValue: rawTarget)
    }

    public func setMuted(_ muted: Bool, for displayID: UInt32) async throws {
        try await applyMuted(muted, for: displayID, source: .userSlider)
    }

    private func applyMuted(
        _ muted: Bool,
        for displayID: UInt32,
        source: DisplayUpdateSource
    ) async throws {
        // Cancel any pending/sleeping speakerVolume coalescer slot FIRST so a trailing volume write
        // cannot overwrite mute 50ms later!
        await writeCoalescer.cancelAndDrain(displayID: displayID, code: .speakerVolume)

        guard let record = recordsByID[displayID] else {
            throw FormaError.invalidParameter("未找到显示器 #\(displayID)")
        }
        guard record.snapshot.supportsHardwareVolume || record.snapshot.supportsHardwareMuteCode else {
            throw FormaError.capabilityUnsupported("\(record.capability.name) 不支持 DDC 扬声器静音控制")
        }

        if record.snapshot.supportsHardwareMuteCode {
            let muteRaw: UInt16 = muted ? 1 : 2
            let currentVol = record.snapshot.volume ?? 0.5
            let restoredVol = (!muted && currentVol <= 0.005) ? (record.preMuteVolume ?? 0.35) : currentVol
            let maxRaw = record.maxRawByCode[.speakerVolume] ?? 100

            updateRecordSnapshot(for: displayID) { current in
                if muted {
                    if currentVol > 0.02 {
                        current.preMuteVolume = currentVol
                    }
                    current.mutedViaZeroVolume = false
                } else {
                    current.mutedViaZeroVolume = false
                }
                let updatedVCP = Self.updatingVCPEntry(
                    in: current.snapshot.vcpCapabilities,
                    code: .audioMute,
                    currentRaw: muteRaw
                )
                current.snapshot = DisplayControlSnapshot(
                    displayID: displayID,
                    controlMode: current.snapshot.controlMode,
                    brightness: current.snapshot.brightness,
                    contrast: current.snapshot.contrast,
                    volume: restoredVol,
                    inputSource: current.snapshot.inputSource,
                    isMuted: muted,
                    muteStrategyNote: "硬件 VCP 0x8D",
                    isSubZeroDimmingActive: current.snapshot.isSubZeroDimmingActive,
                    hardwareBrightnessRaw: current.snapshot.hardwareBrightnessRaw,
                    vcpCapabilities: updatedVCP,
                    ddcServiceMatched: current.snapshot.ddcServiceMatched,
                    updateSource: source,
                    updatedAt: Date()
                )
            }

            try await ddcExecutor.executeExplicitMute(muted, for: displayID)

            if !muted && currentVol <= 0.005 && record.snapshot.supportsHardwareVolume {
                let rawVol = HardwareVolumeMapping.rawValue(fromNormalized: restoredVol, max: maxRaw)
                try await writeCoalescer.submit(displayID: displayID, code: .speakerVolume, rawValue: rawVol)
            }
        } else {
            let maxRaw = record.maxRawByCode[.speakerVolume] ?? 100
            if muted {
                let currentVol = record.snapshot.volume ?? 0.5
                let savedVol = currentVol > 0.02 ? currentVol : (record.preMuteVolume ?? 0.35)
                updateRecordSnapshot(for: displayID) { current in
                    current.preMuteVolume = savedVol
                    current.mutedViaZeroVolume = false
                    let updatedVCP = Self.updatingVCPEntry(
                        in: current.snapshot.vcpCapabilities,
                        code: .speakerVolume,
                        currentRaw: 0
                    )
                    current.snapshot = DisplayControlSnapshot(
                        displayID: displayID,
                        controlMode: current.snapshot.controlMode,
                        brightness: current.snapshot.brightness,
                        contrast: current.snapshot.contrast,
                        volume: 0.0,
                        inputSource: current.snapshot.inputSource,
                        isMuted: true,
                        muteStrategyNote: "经 0x62 归零静音",
                        isSubZeroDimmingActive: current.snapshot.isSubZeroDimmingActive,
                        hardwareBrightnessRaw: current.snapshot.hardwareBrightnessRaw,
                        vcpCapabilities: updatedVCP,
                        ddcServiceMatched: current.snapshot.ddcServiceMatched,
                        updateSource: source,
                        updatedAt: Date()
                    )
                }
                try await writeCoalescer.submit(displayID: displayID, code: .speakerVolume, rawValue: 0)
            } else {
                let restored = record.preMuteVolume ?? 0.35
                let rawTarget = HardwareVolumeMapping.rawValue(fromNormalized: restored, max: maxRaw)
                updateRecordSnapshot(for: displayID) { current in
                    current.mutedViaZeroVolume = false
                    let updatedVCP = Self.updatingVCPEntry(
                        in: current.snapshot.vcpCapabilities,
                        code: .speakerVolume,
                        currentRaw: rawTarget
                    )
                    current.snapshot = DisplayControlSnapshot(
                        displayID: displayID,
                        controlMode: current.snapshot.controlMode,
                        brightness: current.snapshot.brightness,
                        contrast: current.snapshot.contrast,
                        volume: restored,
                        inputSource: current.snapshot.inputSource,
                        isMuted: false,
                        muteStrategyNote: "经 0x62 归零静音",
                        isSubZeroDimmingActive: current.snapshot.isSubZeroDimmingActive,
                        hardwareBrightnessRaw: current.snapshot.hardwareBrightnessRaw,
                        vcpCapabilities: updatedVCP,
                        ddcServiceMatched: current.snapshot.ddcServiceMatched,
                        updateSource: source,
                        updatedAt: Date()
                    )
                }
                try await writeCoalescer.submit(displayID: displayID, code: .speakerVolume, rawValue: rawTarget)
            }
        }
    }

    public func setInputSource(_ inputCode: UInt16, for displayID: UInt32) async throws {
        guard let record = recordsByID[displayID] else {
            throw FormaError.invalidParameter("未找到显示器 #\(displayID)")
        }
        guard record.snapshot.supportsInputSourceSwitch else {
            throw FormaError.capabilityUnsupported("\(record.capability.name) 不支持 DDC 输入源切换 (0x60)")
        }

        let normalizedCode = DisplayInputSourcePreset.normalizedCode(inputCode)
        try await transport.writeVCP(.inputSource, rawValue: normalizedCode, for: displayID)

        updateRecordSnapshot(for: displayID) { current in
            let updatedVCP = Self.updatingVCPEntry(
                in: current.snapshot.vcpCapabilities,
                code: .inputSource,
                currentRaw: normalizedCode
            )
            current.snapshot = DisplayControlSnapshot(
                displayID: displayID,
                controlMode: current.snapshot.controlMode,
                brightness: current.snapshot.brightness,
                contrast: current.snapshot.contrast,
                volume: current.snapshot.volume,
                inputSource: normalizedCode,
                isMuted: current.snapshot.isMuted,
                muteStrategyNote: current.snapshot.muteStrategyNote,
                isSubZeroDimmingActive: current.snapshot.isSubZeroDimmingActive,
                hardwareBrightnessRaw: current.snapshot.hardwareBrightnessRaw,
                vcpCapabilities: updatedVCP,
                ddcServiceMatched: current.snapshot.ddcServiceMatched,
                updateSource: .userSlider,
                updatedAt: Date()
            )
        }
    }

    public func hotkeyConfiguration() async -> DisplayHotkeyConfiguration {
        hotkeyConfig
    }

    public func updateHotkeyConfiguration(_ configuration: DisplayHotkeyConfiguration) async {
        let wasSubZeroEnabled = hotkeyConfig.allowSubZeroSoftwareDimming
        let wasMinVisibility = hotkeyConfig.subZeroMinimumVisibility
        hotkeyConfig = configuration
        saveHotkeyConfiguration(configuration)

        if wasSubZeroEnabled != configuration.allowSubZeroSoftwareDimming {
            await handleSubZeroModeToggle(
                wasEnabled: wasSubZeroEnabled,
                nextEnabled: configuration.allowSubZeroSoftwareDimming
            )
        } else if configuration.allowSubZeroSoftwareDimming,
                  abs(wasMinVisibility - configuration.subZeroMinimumVisibility) > 0.0001 {
            await refreshActiveSubZeroOverlays()
        }

        await ensureMainActorControllers()
        await syncMainActorHooks()
    }

    public func refreshPermissionsAndHooks() async {
        guard moduleEnabled else { return }
        await ensureMainActorControllers()
        if let audioObs = audioOutputObserver {
            await MainActor.run { audioObs.refreshCacheNow() }
        }
        await syncMainActorHooks()
    }

    public func promptAccessibilityPermission() async {
        await ensureMainActorControllers()
        if let interceptor = mediaKeyInterceptor {
            await MainActor.run {
                interceptor.requestInteractiveAccessibilityPrompt()
            }
        }
        await syncMainActorHooks()
    }

    public func hotkeyStatus() async -> DisplayHotkeyStatus {
        if let interceptor = mediaKeyInterceptor {
            let status = await MainActor.run { interceptor.currentStatus() }
            latestHotkeyStatus = status
            return status
        }
        return latestHotkeyStatus
    }

    public func hotkeyStatusUpdates() async -> AsyncStream<DisplayHotkeyStatus> {
        let id = UUID()
        var captured: AsyncStream<DisplayHotkeyStatus>.Continuation?
        let stream = AsyncStream<DisplayHotkeyStatus>(bufferingPolicy: .bufferingNewest(16)) { continuation in
            captured = continuation
        }
        if let continuation = captured {
            hotkeyStatusSubscribers[id] = continuation
            continuation.yield(latestHotkeyStatus)
            continuation.onTermination = { @Sendable [weak self] _ in
                Task {
                    await self?.removeHotkeyStatusSubscriber(id: id)
                }
            }
        }
        return stream
    }

    public func previewOSD(
        style: DisplayOSDStyle,
        kind: DisplayOSDPreviewKind,
        for displayID: UInt32?
    ) async {
        await ensureMainActorControllers()
        let resolvedID = resolveTargetExternalDisplayID(preferred: displayID)
        let record = resolvedID.flatMap { recordsByID[$0] }
        let name = record?.capability.name ?? "外接显示器"
        let externalCount = recordsByID.values.filter { !$0.capability.isBuiltIn }.count

        let isSubZero: Bool
        if case let .brightness(val) = kind,
           record?.capability.controlMode == .hardwareDDC,
           hotkeyConfig.allowSubZeroSoftwareDimming,
           val < HybridBrightnessMapping.subZeroSplitThreshold {
            isSubZero = true
        } else {
            isSubZero = false
        }

        let resolvedKind: DisplayOSDPreviewKind
        if case .muted(false) = kind {
            let restored = record?.preMuteVolume ?? record?.snapshot.volume ?? 0.5
            resolvedKind = .volume(restored)
        } else {
            resolvedKind = kind
        }

        let contextHint = makeOSDContextHint(
            displayName: name,
            externalDisplayCount: externalCount,
            isSubZero: isSubZero
        )

        if let osd = osdController {
            await MainActor.run {
                osd.present(
                    style: style,
                    kind: resolvedKind,
                    displayName: name,
                    contextHint: contextHint,
                    targetDisplayID: resolvedID
                )
            }
        }
    }

    public func stateUpdates() async -> AsyncStream<DisplayControlSnapshot> {
        let id = UUID()
        var captured: AsyncStream<DisplayControlSnapshot>.Continuation?
        let stream = AsyncStream<DisplayControlSnapshot>(bufferingPolicy: .bufferingNewest(32)) { continuation in
            captured = continuation
        }
        if let continuation = captured {
            stateSubscribers[id] = continuation
            continuation.onTermination = { @Sendable [weak self] _ in
                Task {
                    await self?.removeStateSubscriber(id: id)
                }
            }
        }
        return stream
    }

    // MARK: - Internal Probe, Sub-Zero Transition & Reentrancy-Safe Hotkeys

    /// Internal test hook for verifying rapid reentrant media key bursts deterministically.
    func handleMediaKeyCommandForTesting(_ command: MediaKeyCommand, preferredDisplayID: UInt32? = nil) async {
        await handleMediaKeyCommand(command, preferredDisplayID: preferredDisplayID)
    }

    private func handleMediaKeyCommand(_ command: MediaKeyCommand, preferredDisplayID: UInt32?) async {
        // Step 1: Synchronously compute & commit the optimistic state BEFORE any `await` suspension point!
        // This guarantees rapid back-to-back keypresses never read stale brightness/volume/mute state.
        guard moduleEnabled else { return }

        let targetID: UInt32?
        if let preferredDisplayID {
            if let preferredRecord = recordsByID[preferredDisplayID], !preferredRecord.capability.isBuiltIn {
                targetID = preferredDisplayID
            } else {
                return
            }
        } else {
            targetID = resolveTargetExternalDisplayID(preferred: nil)
        }

        guard let targetID,
              let record = recordsByID[targetID]
        else {
            return
        }

        let externalCount = recordsByID.values.filter { !$0.capability.isBuiltIn }.count
        let displayName = record.capability.name

        let osdKind: DisplayOSDPreviewKind
        let osdHint: String?
        let hardwareOp: PendingHotkeyHardwareOp

        switch command {
        case let .brightnessUp(fine), let .brightnessDown(fine):
            let isUp: Bool
            if case .brightnessUp = command { isUp = true } else { isUp = false }

            let next = MediaKeyStepCalculator.nextValue(
                current: record.snapshot.brightness ?? 0.5,
                isUp: isUp,
                fineStep: fine
            )

            if record.capability.controlMode == .hardwareDDC, record.snapshot.supportsHardwareBrightness {
                let maxRaw = record.maxRawByCode[.brightness] ?? 100
                let split = HybridBrightnessMapping.evaluate(
                    sliderValue: next,
                    maxHardwareRaw: maxRaw,
                    subZeroEnabled: hotkeyConfig.allowSubZeroSoftwareDimming,
                    minimumVisibility: hotkeyConfig.subZeroMinimumVisibility
                )

                updateRecordSnapshot(for: targetID) { current in
                    let updatedVCP = Self.updatingVCPEntry(
                        in: current.snapshot.vcpCapabilities,
                        code: .brightness,
                        currentRaw: split.hardwareRaw
                    )
                    current.snapshot = DisplayControlSnapshot(
                        displayID: targetID,
                        controlMode: .hardwareDDC,
                        brightness: split.clampedSlider,
                        contrast: current.snapshot.contrast,
                        volume: current.snapshot.volume,
                        inputSource: current.snapshot.inputSource,
                        isMuted: current.snapshot.isMuted,
                        muteStrategyNote: current.snapshot.muteStrategyNote,
                        isSubZeroDimmingActive: split.isSubZero,
                        hardwareBrightnessRaw: split.hardwareRaw,
                        vcpCapabilities: updatedVCP,
                        ddcServiceMatched: current.snapshot.ddcServiceMatched,
                        updateSource: .hotkey,
                        updatedAt: Date()
                    )
                }

                osdKind = .brightness(split.clampedSlider)
                osdHint = makeOSDContextHint(
                    displayName: displayName,
                    externalDisplayCount: externalCount,
                    isSubZero: split.isSubZero
                )
                hardwareOp = .setBrightness(sliderValue: split.clampedSlider, split: split, isSoftwareFallback: false)
            } else {
                saveSoftwareBrightness(next, for: targetID)
                updateRecordSnapshot(for: targetID) { current in
                    current.snapshot = DisplayControlSnapshot(
                        displayID: targetID,
                        controlMode: .softwareGammaOverlay,
                        brightness: next,
                        contrast: nil,
                        volume: current.snapshot.volume,
                        inputSource: current.snapshot.inputSource,
                        isMuted: current.snapshot.isMuted,
                        muteStrategyNote: current.snapshot.muteStrategyNote,
                        isSubZeroDimmingActive: false,
                        hardwareBrightnessRaw: nil,
                        vcpCapabilities: current.snapshot.vcpCapabilities,
                        ddcServiceMatched: current.snapshot.ddcServiceMatched,
                        updateSource: .hotkey,
                        updatedAt: Date()
                    )
                }

                osdKind = .brightness(next)
                osdHint = makeOSDContextHint(displayName: displayName, externalDisplayCount: externalCount, isSubZero: false)
                hardwareOp = .setBrightness(sliderValue: next, split: nil, isSoftwareFallback: true)
            }

        case let .volumeUp(fine), let .volumeDown(fine):
            guard record.snapshot.supportsHardwareVolume else { return }
            let isUp: Bool
            if case .volumeUp = command { isUp = true } else { isUp = false }

            // Symmetrical macOS native behavior when muted:
            // If muted via Mute button at e.g. 50%, step relative to 50% (+ -> 55%, - -> 45%);
            // if muted because volume was stepped all the way to 0%, step relative to 0%.
            let baseVol: Double
            if record.snapshot.isMuted == true {
                if record.mutedViaZeroVolume {
                    baseVol = 0.0
                } else {
                    let candidate = max(record.snapshot.volume ?? 0.0, record.preMuteVolume ?? 0.0)
                    baseVol = candidate > 0.01 ? candidate : 0.0
                }
            } else {
                baseVol = record.snapshot.volume ?? 0.5
            }

            let next = MediaKeyStepCalculator.nextValue(current: baseVol, isUp: isUp, fineStep: fine)
            let maxRaw = record.maxRawByCode[.speakerVolume] ?? 100
            let rawTarget = HardwareVolumeMapping.rawValue(fromNormalized: next, max: maxRaw)
            let supportsMuteCode = record.snapshot.supportsHardwareMuteCode

            updateRecordSnapshot(for: targetID) { current in
                if next > 0.02 {
                    current.preMuteVolume = next
                    current.mutedViaZeroVolume = false
                } else if rawTarget == 0 {
                    current.mutedViaZeroVolume = true
                }
                var updatedVCP = Self.updatingVCPEntry(
                    in: current.snapshot.vcpCapabilities,
                    code: .speakerVolume,
                    currentRaw: rawTarget
                )
                if supportsMuteCode {
                    updatedVCP = Self.updatingVCPEntry(
                        in: updatedVCP,
                        code: .audioMute,
                        currentRaw: rawTarget == 0 ? 1 : 2
                    )
                }
                current.snapshot = DisplayControlSnapshot(
                    displayID: targetID,
                    controlMode: current.snapshot.controlMode,
                    brightness: current.snapshot.brightness,
                    contrast: current.snapshot.contrast,
                    volume: rawTarget == 0 ? 0.0 : next,
                    inputSource: current.snapshot.inputSource,
                    isMuted: rawTarget == 0,
                    muteStrategyNote: current.snapshot.muteStrategyNote,
                    isSubZeroDimmingActive: current.snapshot.isSubZeroDimmingActive,
                    hardwareBrightnessRaw: current.snapshot.hardwareBrightnessRaw,
                    vcpCapabilities: updatedVCP,
                    ddcServiceMatched: current.snapshot.ddcServiceMatched,
                    updateSource: .hotkey,
                    updatedAt: Date()
                )
            }

            osdKind = rawTarget == 0 ? .muted(true) : .volume(next)
            osdHint = makeOSDContextHint(displayName: displayName, externalDisplayCount: externalCount, isSubZero: false)
            hardwareOp = .setVolume(rawTarget: rawTarget)

        case .toggleMute:
            guard record.snapshot.supportsHardwareVolume || record.snapshot.supportsHardwareMuteCode else { return }
            let nextMute = !(record.snapshot.isMuted ?? false)
            let maxRaw = record.maxRawByCode[.speakerVolume] ?? 100
            let currentVol = record.snapshot.volume ?? 0.5
            let usesHWMute = record.snapshot.supportsHardwareMuteCode

            if nextMute {
                let savedVol = currentVol > 0.02 ? currentVol : (record.preMuteVolume ?? 0.35)
                updateRecordSnapshot(for: targetID) { current in
                    current.preMuteVolume = savedVol
                    current.mutedViaZeroVolume = false
                    var updatedVCP = current.snapshot.vcpCapabilities
                    if usesHWMute {
                        updatedVCP = Self.updatingVCPEntry(in: updatedVCP, code: .audioMute, currentRaw: 1)
                    } else {
                        updatedVCP = Self.updatingVCPEntry(in: updatedVCP, code: .speakerVolume, currentRaw: 0)
                    }
                    current.snapshot = DisplayControlSnapshot(
                        displayID: targetID,
                        controlMode: current.snapshot.controlMode,
                        brightness: current.snapshot.brightness,
                        contrast: current.snapshot.contrast,
                        volume: usesHWMute ? currentVol : 0.0,
                        inputSource: current.snapshot.inputSource,
                        isMuted: true,
                        muteStrategyNote: usesHWMute ? "硬件 VCP 0x8D" : "经 0x62 归零静音",
                        isSubZeroDimmingActive: current.snapshot.isSubZeroDimmingActive,
                        hardwareBrightnessRaw: current.snapshot.hardwareBrightnessRaw,
                        vcpCapabilities: updatedVCP,
                        ddcServiceMatched: current.snapshot.ddcServiceMatched,
                        updateSource: .hotkey,
                        updatedAt: Date()
                    )
                }

                osdKind = .muted(true)
                osdHint = makeOSDContextHint(displayName: displayName, externalDisplayCount: externalCount, isSubZero: false)
                hardwareOp = .setMuted(muted: true, usesHardwareMuteCode: usesHWMute, restoreVolumeRaw: nil)
            } else {
                let restoredVol = (!usesHWMute || currentVol <= 0.005)
                    ? (record.preMuteVolume ?? 0.35)
                    : currentVol
                let restoreRaw = HardwareVolumeMapping.rawValue(fromNormalized: restoredVol, max: maxRaw)
                let needsVolumeRestoreWrite = !usesHWMute || currentVol <= 0.005

                updateRecordSnapshot(for: targetID) { current in
                    current.mutedViaZeroVolume = false
                    var updatedVCP = current.snapshot.vcpCapabilities
                    if usesHWMute {
                        updatedVCP = Self.updatingVCPEntry(in: updatedVCP, code: .audioMute, currentRaw: 2)
                    }
                    if needsVolumeRestoreWrite {
                        updatedVCP = Self.updatingVCPEntry(in: updatedVCP, code: .speakerVolume, currentRaw: restoreRaw)
                    }
                    current.snapshot = DisplayControlSnapshot(
                        displayID: targetID,
                        controlMode: current.snapshot.controlMode,
                        brightness: current.snapshot.brightness,
                        contrast: current.snapshot.contrast,
                        volume: restoredVol,
                        inputSource: current.snapshot.inputSource,
                        isMuted: false,
                        muteStrategyNote: usesHWMute ? "硬件 VCP 0x8D" : "经 0x62 归零静音",
                        isSubZeroDimmingActive: current.snapshot.isSubZeroDimmingActive,
                        hardwareBrightnessRaw: current.snapshot.hardwareBrightnessRaw,
                        vcpCapabilities: updatedVCP,
                        ddcServiceMatched: current.snapshot.ddcServiceMatched,
                        updateSource: .hotkey,
                        updatedAt: Date()
                    )
                }

                // Show actual restored volume on OSD (never hardcoded 50%!)
                osdKind = .volume(restoredVol)
                osdHint = makeOSDContextHint(displayName: displayName, externalDisplayCount: externalCount, isSubZero: false)
                hardwareOp = .setMuted(
                    muted: false,
                    usesHardwareMuteCode: usesHWMute,
                    restoreVolumeRaw: needsVolumeRestoreWrite ? restoreRaw : nil
                )
            }
        }

        // Step 2: Present OSD and execute hardware I/O asynchronously
        await presentLiveOSD(
            kind: osdKind,
            displayName: displayName,
            contextHint: osdHint,
            displayID: targetID
        )

        do {
            switch hardwareOp {
            case let .setBrightness(sliderValue, split, isSoftwareFallback):
                if isSoftwareFallback {
                    await ensureMainActorControllers()
                    if let dimmer = softwareDimmer {
                        await MainActor.run {
                            dimmer.applyBrightness(sliderValue, for: targetID)
                        }
                    }
                } else if let split {
                    if hotkeyConfig.allowSubZeroSoftwareDimming {
                        await ensureMainActorControllers()
                        if let dimmer = softwareDimmer {
                            await MainActor.run {
                                if split.isSubZero {
                                    dimmer.applyOverlayOpacity(split.softwareOverlayOpacity, for: targetID)
                                } else {
                                    dimmer.removeOverlay(for: targetID)
                                }
                            }
                        }
                    } else if let dimmer = softwareDimmer {
                        await MainActor.run {
                            dimmer.removeOverlay(for: targetID)
                        }
                    }
                    try await writeCoalescer.submit(displayID: targetID, code: .brightness, rawValue: split.hardwareRaw)
                }

            case let .setVolume(rawTarget):
                try await writeCoalescer.submit(displayID: targetID, code: .speakerVolume, rawValue: rawTarget)

            case let .setMuted(muted, usesHardwareMuteCode, restoreVolumeRaw):
                await writeCoalescer.cancelAndDrain(displayID: targetID, code: .speakerVolume)
                if usesHardwareMuteCode {
                    try await ddcExecutor.executeExplicitMute(muted, for: targetID)
                    if let restoreVolumeRaw {
                        try await writeCoalescer.submit(displayID: targetID, code: .speakerVolume, rawValue: restoreVolumeRaw)
                    }
                } else {
                    let targetRaw = muted ? 0 : (restoreVolumeRaw ?? 35)
                    try await writeCoalescer.submit(displayID: targetID, code: .speakerVolume, rawValue: targetRaw)
                }
            }
        } catch {
            FormaLogger.display.error("Media key DDC write failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func refreshActiveSubZeroOverlays() async {
        guard let dimmer = softwareDimmer else { return }
        for id in orderedDisplayIDs {
            guard let record = recordsByID[id],
                  record.capability.controlMode == .hardwareDDC,
                  record.snapshot.isSubZeroDimmingActive,
                  let currentSlider = record.snapshot.brightness
            else {
                continue
            }

            let maxRaw = record.maxRawByCode[.brightness] ?? 100
            let split = HybridBrightnessMapping.evaluate(
                sliderValue: currentSlider,
                maxHardwareRaw: maxRaw,
                subZeroEnabled: true,
                minimumVisibility: hotkeyConfig.subZeroMinimumVisibility
            )
            await MainActor.run {
                dimmer.applyOverlayOpacity(split.softwareOverlayOpacity, for: id)
            }
        }
    }

    private func handleSubZeroModeToggle(wasEnabled: Bool, nextEnabled: Bool) async {
        for id in orderedDisplayIDs {
            guard let record = recordsByID[id],
                  !record.capability.isBuiltIn,
                  record.capability.controlMode == .hardwareDDC
            else {
                continue
            }

            let currentSlider = record.snapshot.brightness ?? 1.0
            let remappedSlider = HybridBrightnessMapping.remapSliderWhenTogglingSubZero(
                currentSlider: currentSlider,
                wasSubZeroEnabled: wasEnabled,
                nextSubZeroEnabled: nextEnabled
            )

            if !nextEnabled, let dimmer = softwareDimmer {
                await MainActor.run {
                    dimmer.removeOverlay(for: id)
                }
            }

            updateRecordSnapshot(for: id) { current in
                current.snapshot = DisplayControlSnapshot(
                    displayID: id,
                    controlMode: current.snapshot.controlMode,
                    brightness: remappedSlider,
                    contrast: current.snapshot.contrast,
                    volume: current.snapshot.volume,
                    inputSource: current.snapshot.inputSource,
                    isMuted: current.snapshot.isMuted,
                    muteStrategyNote: current.snapshot.muteStrategyNote,
                    isSubZeroDimmingActive: false,
                    hardwareBrightnessRaw: current.snapshot.hardwareBrightnessRaw,
                    vcpCapabilities: current.snapshot.vcpCapabilities,
                    ddcServiceMatched: current.snapshot.ddcServiceMatched,
                    updateSource: .hardwareProbe,
                    updatedAt: Date()
                )
            }
        }
    }

    private func probeDisplay(
        _ rawDisplay: DisplayCapability,
        previous: DisplayRuntimeRecord?
    ) async -> DisplayRuntimeRecord {
        if rawDisplay.isBuiltIn {
            let cap = DisplayCapability(
                id: rawDisplay.id,
                name: rawDisplay.name,
                isBuiltIn: true,
                isMain: rawDisplay.isMain,
                pixelWidth: rawDisplay.pixelWidth,
                pixelHeight: rawDisplay.pixelHeight,
                logicalWidth: rawDisplay.logicalWidth,
                logicalHeight: rawDisplay.logicalHeight,
                refreshRateHz: rawDisplay.refreshRateHz,
                controlMode: .nativeApple
            )
            let snapshot = DisplayControlSnapshot(
                displayID: rawDisplay.id,
                controlMode: .nativeApple,
                updateSource: .hardwareProbe,
                updatedAt: Date()
            )
            return DisplayRuntimeRecord(
                capability: cap,
                snapshot: snapshot,
                maxRawByCode: [:],
                preMuteVolume: nil,
                mutedViaZeroVolume: false
            )
        }

        let serviceMatched = await transport.hasMatchedService(for: rawDisplay.id)
        let codesToProbe: [VCPFeatureCode] = [
            .brightness,
            .speakerVolume,
            .audioMute,
            .inputSource
        ]

        var entries: [VCPProbeEntry] = []
        entries.reserveCapacity(codesToProbe.count)
        var maxRawByCode: [VCPFeatureCode: UInt16] = [:]
        var rawCurrentByCode: [VCPFeatureCode: UInt16] = [:]

        if serviceMatched {
            for code in codesToProbe {
                // Wake / hot-replug can make the monitor's DDC engine answer late or with garbage once.
                // Never let a single transient miss permanently downgrade a code: retry when the code is new
                // or was supported last time, and fall back to the previous good result as a last resort.
                let previousEntry = previous?.snapshot.vcpCapabilities.first(where: { $0.code == code })
                let attempts = (previousEntry == nil || previousEntry?.isSupported == true) ? 3 : 1
                var finalEntry: VCPProbeEntry?

                for attempt in 0..<attempts {
                    do {
                        let reply = try await transport.readVCP(code, for: rawDisplay.id)
                        if reply.isSupported(isContinuous: code.isContinuous) {
                            maxRawByCode[code] = reply.maxValue
                            rawCurrentByCode[code] = reply.currentValue
                            let seedNote = reply.checksumMatchedStandardSeed ? "DDC 实测支持" : "DDC 实测支持（兼容校验）"
                            finalEntry = VCPProbeEntry(
                                code: code,
                                isSupported: true,
                                currentRaw: reply.currentValue,
                                maxRaw: reply.maxValue,
                                note: seedNote
                            )
                            break
                        }
                        let reason = reply.resultCode != 0
                            ? "固件返回不支持 (rc=\(reply.resultCode))"
                            : "固件返回上限为 0"
                        finalEntry = VCPProbeEntry(
                            code: code,
                            isSupported: false,
                            currentRaw: reply.currentValue,
                            maxRaw: reply.maxValue,
                            note: reason
                        )
                    } catch {
                        finalEntry = VCPProbeEntry(code: code, isSupported: false, note: "I2C 无应答")
                    }
                    if attempt < attempts - 1 {
                        try? await Task.sleep(for: .milliseconds(300))
                    }
                }

                if finalEntry?.isSupported != true,
                   let previousEntry,
                   previousEntry.isSupported,
                   let prevMax = previousEntry.maxRaw,
                   prevMax > 0 {
                    let prevCurrent = previousEntry.currentRaw ?? 0
                    maxRawByCode[code] = prevMax
                    rawCurrentByCode[code] = prevCurrent
                    finalEntry = VCPProbeEntry(
                        code: code,
                        isSupported: true,
                        currentRaw: prevCurrent,
                        maxRaw: prevMax,
                        note: "沿用上次实测（本次读取未应答，稍后自动复检）"
                    )
                    FormaLogger.display.warning(
                        "DDC probe for \(code.hexText, privacy: .public) failed on #\(rawDisplay.id); keeping previous supported state"
                    )
                }

                entries.append(finalEntry ?? VCPProbeEntry(code: code, isSupported: false, note: "I2C 无应答"))
            }
        } else {
            for code in codesToProbe {
                entries.append(
                    VCPProbeEntry(
                        code: code,
                        isSupported: false,
                        note: "未匹配到 DCPAVServiceProxy 通道"
                    )
                )
            }
        }

        let supportsHWBrightness = entries.first(where: { $0.code == .brightness })?.isSupported == true
        let resolvedMode: DisplayControlMode = supportsHWBrightness ? .hardwareDDC : .softwareGammaOverlay

        let brightnessValue: Double
        let hwBrightnessRaw: UInt16?
        let isSubZeroActive: Bool

        if supportsHWBrightness,
           let cur = rawCurrentByCode[.brightness],
           let maxVal = maxRawByCode[.brightness], maxVal > 0 {
            if cur == 0,
               hotkeyConfig.allowSubZeroSoftwareDimming,
               let prev = previous?.snapshot,
               prev.isSubZeroDimmingActive,
               let prevBri = prev.brightness,
               prevBri < HybridBrightnessMapping.subZeroSplitThreshold {
                brightnessValue = prevBri
                isSubZeroActive = true
            } else {
                brightnessValue = HybridBrightnessMapping.sliderValue(
                    fromHardwareCurrent: cur,
                    max: maxVal,
                    subZeroEnabled: hotkeyConfig.allowSubZeroSoftwareDimming
                )
                isSubZeroActive = false
                if let dimmer = softwareDimmer {
                    await MainActor.run {
                        dimmer.removeOverlay(for: rawDisplay.id)
                    }
                }
            }
            hwBrightnessRaw = cur
        } else {
            let savedSoft = loadSoftwareBrightness(for: rawDisplay.id)
            brightnessValue = savedSoft
            hwBrightnessRaw = nil
            isSubZeroActive = false
            if moduleEnabled {
                await ensureMainActorControllers()
                if let dimmer = softwareDimmer {
                    await MainActor.run {
                        dimmer.applyBrightness(savedSoft, for: rawDisplay.id)
                    }
                }
            }
        }

        let volumeValue: Double?
        if let cur = rawCurrentByCode[.speakerVolume], let maxVal = maxRawByCode[.speakerVolume], maxVal > 0 {
            volumeValue = HardwareVolumeMapping.normalizedValue(current: cur, max: maxVal)
        } else {
            volumeValue = nil
        }

        let inputValue = rawCurrentByCode[.inputSource].map { DisplayInputSourcePreset.normalizedCode($0) }

        let supportsMuteCode = entries.first(where: { $0.code == .audioMute })?.isSupported == true
        let supportsVolumeCode = entries.first(where: { $0.code == .speakerVolume })?.isSupported == true

        let mutedState: Bool?
        let muteNote: String?
        let isZeroMuted: Bool
        if supportsMuteCode, let rawMute = rawCurrentByCode[.audioMute] {
            let rawMuted = (rawMute & 0x00FF) == 1
            let zeroVol = volumeValue != nil && (volumeValue ?? 1.0) <= 0.001
            mutedState = rawMuted || zeroVol
            isZeroMuted = zeroVol && !rawMuted
            muteNote = "硬件 VCP 0x8D"
        } else if supportsVolumeCode, let vol = volumeValue {
            mutedState = vol <= 0.001
            isZeroMuted = vol <= 0.001
            muteNote = "经 0x62 归零静音"
        } else {
            mutedState = nil
            isZeroMuted = false
            muteNote = nil
        }

        await ddcExecutor.configureDisplay(
            rawDisplay.id,
            supportsMuteCode: supportsMuteCode,
            initialHardwareMuted: mutedState == true && supportsMuteCode,
            initialBrightnessRaw: hwBrightnessRaw
        )

        let capability = DisplayCapability(
            id: rawDisplay.id,
            name: rawDisplay.name,
            isBuiltIn: false,
            isMain: rawDisplay.isMain,
            pixelWidth: rawDisplay.pixelWidth,
            pixelHeight: rawDisplay.pixelHeight,
            logicalWidth: rawDisplay.logicalWidth,
            logicalHeight: rawDisplay.logicalHeight,
            refreshRateHz: rawDisplay.refreshRateHz,
            controlMode: resolvedMode
        )

        let snapshot = DisplayControlSnapshot(
            displayID: rawDisplay.id,
            controlMode: resolvedMode,
            brightness: brightnessValue,
            contrast: nil,
            volume: volumeValue,
            inputSource: inputValue,
            isMuted: mutedState,
            muteStrategyNote: muteNote,
            isSubZeroDimmingActive: isSubZeroActive,
            hardwareBrightnessRaw: hwBrightnessRaw,
            vcpCapabilities: entries,
            ddcServiceMatched: serviceMatched,
            updateSource: .hardwareProbe,
            updatedAt: Date()
        )

        let preservedPreMute = previous?.preMuteVolume ?? ((volumeValue ?? 0) > 0.02 ? volumeValue : 0.35)
        FormaLogger.display.info(
            "Probed display '\(rawDisplay.name, privacy: .public)' (#\(rawDisplay.id)): mode=\(resolvedMode.rawValue, privacy: .public), matchedDCP=\(serviceMatched)"
        )

        return DisplayRuntimeRecord(
            capability: capability,
            snapshot: snapshot,
            maxRawByCode: maxRawByCode,
            preMuteVolume: preservedPreMute,
            mutedViaZeroVolume: previous?.mutedViaZeroVolume ?? isZeroMuted
        )
    }

    private func makeOSDContextHint(
        displayName: String,
        externalDisplayCount: Int,
        isSubZero: Bool
    ) -> String? {
        if isSubZero {
            return externalDisplayCount > 1 ? "\(displayName) · 硬件 0% + 软件超暗" : "硬件 0% + 软件超暗"
        }
        if externalDisplayCount > 1 {
            return displayName
        }
        return nil
    }

    private func presentLiveOSD(
        kind: DisplayOSDPreviewKind,
        displayName: String,
        contextHint: String?,
        displayID: UInt32
    ) async {
        lastPresentedOSDTargetForTesting = (displayID: displayID, displayName: displayName, contextHint: contextHint)
        let style = hotkeyConfig.osdStyle
        guard let osd = osdController else { return }
        await MainActor.run {
            osd.present(
                style: style,
                kind: kind,
                displayName: displayName,
                contextHint: contextHint,
                targetDisplayID: displayID
            )
        }
    }

    private func resolveTargetExternalDisplayID(preferred: UInt32?) -> UInt32? {
        if let preferred, let record = recordsByID[preferred], !record.capability.isBuiltIn {
            return preferred
        }
        if let mainExternal = orderedDisplayIDs.first(where: { id in
            guard let rec = recordsByID[id] else { return false }
            return !rec.capability.isBuiltIn && rec.capability.isMain
        }) {
            return mainExternal
        }
        return orderedDisplayIDs.first { id in
            if let rec = recordsByID[id] {
                return !rec.capability.isBuiltIn
            }
            return false
        }
    }

    private func refreshStaleSnapshotsIfNeeded() async {
        let now = Date()
        for id in orderedDisplayIDs {
            guard let record = recordsByID[id],
                  !record.capability.isBuiltIn,
                  record.capability.controlMode == .hardwareDDC,
                  !record.snapshot.isSubZeroDimmingActive,
                  now.timeIntervalSince(record.snapshot.updatedAt) > 15.0
            else {
                continue
            }

            if let reply = try? await transport.readVCP(.brightness, for: id),
               reply.isSupported(isContinuous: true),
               reply.maxValue > 0 {
                let freshSlider = HybridBrightnessMapping.sliderValue(
                    fromHardwareCurrent: reply.currentValue,
                    max: reply.maxValue,
                    subZeroEnabled: hotkeyConfig.allowSubZeroSoftwareDimming
                )
                updateRecordSnapshot(for: id) { current in
                    current.maxRawByCode[.brightness] = reply.maxValue
                    let updatedVCP = Self.updatingVCPEntry(
                        in: current.snapshot.vcpCapabilities,
                        code: .brightness,
                        currentRaw: reply.currentValue
                    )
                    current.snapshot = DisplayControlSnapshot(
                        displayID: id,
                        controlMode: current.snapshot.controlMode,
                        brightness: freshSlider,
                        contrast: current.snapshot.contrast,
                        volume: current.snapshot.volume,
                        inputSource: current.snapshot.inputSource,
                        isMuted: current.snapshot.isMuted,
                        muteStrategyNote: current.snapshot.muteStrategyNote,
                        isSubZeroDimmingActive: false,
                        hardwareBrightnessRaw: reply.currentValue,
                        vcpCapabilities: updatedVCP,
                        ddcServiceMatched: current.snapshot.ddcServiceMatched,
                        updateSource: .hardwareProbe,
                        updatedAt: now
                    )
                }
            }
        }
    }

    // MARK: - Reentrancy-Guarded MainActor Controller Bootstrap

    private func ensureMainActorControllers() async {
        if softwareDimmer != nil {
            return
        }
        if let existingInit = controllerInitTask {
            await existingInit.value
            return
        }

        let initTask = Task { [weak self] in
            guard let self else { return }
            await self.performMainActorControllerBootstrap()
        }
        controllerInitTask = initTask
        await initTask.value
        controllerInitTask = nil
    }

    private func performMainActorControllerBootstrap() async {
        guard softwareDimmer == nil else { return }

        let axCheck = isAccessibilityTrusted
        let listenCheck = isInputMonitoringTrusted
        let audioOutputReader = readDefaultAudioOutput
        let audioOutputIDReader = readDefaultAudioOutputID
        let wakeCenter = sleepWakeCenter
        let wakeDelay = wakeRecoveryDelay

        let created = await MainActor.run { () -> (
            SoftwareDimmingController,
            DisplayOSDWindowController,
            DisplayHotplugMonitor,
            DisplaySleepWakeMonitor,
            DefaultAudioOutputObserver,
            MediaKeyInterceptor,
            InterceptorTopologyCache
        ) in
            let dimmer = SoftwareDimmingController()
            let osd = DisplayOSDWindowController()
            let cache = InterceptorTopologyCache()
            let audioObs = DefaultAudioOutputObserver(
                readDevice: audioOutputReader,
                readDeviceID: audioOutputIDReader
            )

            let hotplug = DisplayHotplugMonitor { [weak self] in
                guard let self else { return }
                _ = await self.refreshDisplays(forceProbe: true)
                await self.syncMainActorHooks()
                await self.eventBus.publish(.displayTopologyChanged)
            }

            let sleepWake = DisplaySleepWakeMonitor(
                wakeRecoveryDelay: wakeDelay,
                notificationCenter: wakeCenter,
                onWillSleep: { [weak self] in
                    await self?.eventBus.publish(.systemWillSleep)
                },
                onDidWake: { [weak self] in
                    await self?.handleSystemWakeRecovery()
                }
            )

            let interceptor = MediaKeyInterceptor(
                isAccessibilityTrusted: axCheck,
                isInputMonitoringTrusted: listenCheck,
                hasControllableExternalDisplay: {
                    cache.hasExternalDisplay()
                },
                resolveBrightnessTargetDisplayID: { cgLocation in
                    cache.resolveBrightnessTargetDisplayID(at: cgLocation)
                },
                resolveVolumeTargetDisplayID: {
                    // Pure lock-protected cache read — zero synchronous CoreAudio IPC on the EventTap thread.
                    DefaultAudioOutputMatcher.matchedExternalDisplayID(
                        defaultOutput: audioObs.latestCachedOutputDevice(),
                        volumeCapableDisplays: cache.currentVolumeCandidates()
                    )
                },
                onVolumeKeyBypassed: {
                    // Async coalesced self-heal on background listenerQueue (zero IPC on EventTap thread).
                    audioObs.verifyCacheInBackground()
                },
                onCommand: { [weak self] cmd, displayID in
                    switch cmd {
                    case .volumeUp, .volumeDown, .toggleMute:
                        audioObs.verifyCacheInBackground()
                    case .brightnessUp, .brightnessDown:
                        break
                    }
                    Task {
                        await self?.handleMediaKeyCommand(cmd, preferredDisplayID: displayID)
                    }
                },
                onStatusChanged: { [weak self] status in
                    Task {
                        await self?.publishHotkeyStatus(status)
                    }
                }
            )
            return (dimmer, osd, hotplug, sleepWake, audioObs, interceptor, cache)
        }

        self.softwareDimmer = created.0
        self.osdController = created.1
        self.hotplugMonitor = created.2
        self.sleepWakeMonitor = created.3
        self.audioOutputObserver = created.4
        self.mediaKeyInterceptor = created.5
        self.topologyCache = created.6
    }

    private func handleSystemWakeRecovery() async {
        guard moduleEnabled else { return }
        FormaLogger.display.info("System/screen wake detected; refreshing IOAVService map and media key hooks")
        await eventBus.publish(.systemDidWake)
        volumeRecheckAttempts = 0
        if let audioObs = audioOutputObserver {
            await MainActor.run { audioObs.refreshCacheNow() }
        }
        _ = await refreshDisplays(forceProbe: true)
        await syncMainActorHooks()
        await eventBus.publish(.displayTopologyChanged)
    }

    private func syncMainActorHooks() async {
        guard let hotplug = hotplugMonitor,
              let sleepWake = sleepWakeMonitor,
              let audioObs = audioOutputObserver,
              let interceptor = mediaKeyInterceptor,
              let cache = topologyCache
        else {
            return
        }

        let displayBounds = orderedDisplayIDs.compactMap { id -> CachedDisplayBounds? in
            guard let rec = recordsByID[id] else { return nil }
            return CachedDisplayBounds(
                displayID: rec.capability.id,
                isBuiltIn: rec.capability.isBuiltIn,
                isMain: rec.capability.isMain,
                bounds: readDisplayBounds(rec.capability.id)
            )
        }
        let externalIDs = Set(
            recordsByID.values
                .filter { !$0.capability.isBuiltIn }
                .map(\.capability.id)
        )
        let volumeCandidates = orderedDisplayIDs.compactMap { id -> DisplayAudioCandidate? in
            guard let rec = recordsByID[id],
                  !rec.capability.isBuiltIn,
                  rec.snapshot.supportsHardwareVolume || rec.snapshot.supportsHardwareMuteCode
            else {
                return nil
            }
            return DisplayAudioCandidate(displayID: rec.capability.id, name: rec.capability.name)
        }

        var effectiveConfig = hotkeyConfig
        if volumeCandidates.isEmpty {
            effectiveConfig.interceptVolumeKeys = false
        }
        let enabled = moduleEnabled
        syncHooksGeneration &+= 1
        let expectedGeneration = syncHooksGeneration

        let currentStatus = await MainActor.run { () -> DisplayHotkeyStatus in
            cache.update(
                displayBounds: displayBounds,
                externalDisplayIDs: externalIDs,
                volumeCandidates: volumeCandidates
            )

            if enabled {
                hotplug.start()
                sleepWake.start()
                audioObs.start()
            } else {
                hotplug.stop()
                sleepWake.stop()
                audioObs.stop()
            }
            interceptor.applyConfiguration(effectiveConfig, moduleEnabled: enabled)
            return interceptor.currentStatus()
        }

        guard expectedGeneration == syncHooksGeneration else { return }
        publishHotkeyStatus(currentStatus)
    }

    private func publishHotkeyStatus(_ status: DisplayHotkeyStatus) {
        latestHotkeyStatus = status
        for continuation in hotkeyStatusSubscribers.values {
            continuation.yield(status)
        }
    }

    private func updateRecordSnapshot(for displayID: UInt32, mutate: (inout DisplayRuntimeRecord) -> Void) {
        guard var record = recordsByID[displayID] else { return }
        mutate(&record)
        recordsByID[displayID] = record
        broadcastSnapshot(record.snapshot)
    }

    private func broadcastSnapshot(_ snapshot: DisplayControlSnapshot) {
        for continuation in stateSubscribers.values {
            continuation.yield(snapshot)
        }
    }

    private static func hasSubstantiveSnapshotChange(
        from previous: DisplayControlSnapshot?,
        to next: DisplayControlSnapshot
    ) -> Bool {
        guard let previous else { return true }
        return previous.displayID != next.displayID
            || previous.controlMode != next.controlMode
            || previous.brightness != next.brightness
            || previous.contrast != next.contrast
            || previous.volume != next.volume
            || previous.inputSource != next.inputSource
            || previous.isMuted != next.isMuted
            || previous.muteStrategyNote != next.muteStrategyNote
            || previous.isSubZeroDimmingActive != next.isSubZeroDimmingActive
            || previous.hardwareBrightnessRaw != next.hardwareBrightnessRaw
            || previous.vcpCapabilities != next.vcpCapabilities
            || previous.ddcServiceMatched != next.ddcServiceMatched
            || previous.updateSource != next.updateSource
    }

    private func removeStateSubscriber(id: UUID) {
        stateSubscribers.removeValue(forKey: id)
    }

    private func removeHotkeyStatusSubscriber(id: UUID) {
        hotkeyStatusSubscribers.removeValue(forKey: id)
    }

    private func updateRuntimeState(_ nextState: ModuleRuntimeState) async {
        guard currentRuntimeState != nextState else { return }
        currentRuntimeState = nextState
        await eventBus.publish(.moduleStateChanged(.display, nextState))
    }

    private static func updatingVCPEntry(
        in entries: [VCPProbeEntry],
        code: VCPFeatureCode,
        currentRaw: UInt16
    ) -> [VCPProbeEntry] {
        entries.map { entry in
            guard entry.code == code else { return entry }
            return VCPProbeEntry(
                code: entry.code,
                isSupported: entry.isSupported,
                currentRaw: currentRaw,
                maxRaw: entry.maxRaw,
                note: entry.note
            )
        }
    }

    private static func loadSavedHotkeyConfiguration(from defaults: UserDefaults) -> DisplayHotkeyConfiguration {
        guard let data = defaults.data(forKey: hotkeyDefaultsKey),
              let decoded = try? JSONDecoder().decode(DisplayHotkeyConfiguration.self, from: data)
        else {
            return DisplayHotkeyConfiguration()
        }
        return decoded
    }

    private func saveHotkeyConfiguration(_ config: DisplayHotkeyConfiguration) {
        if let data = try? JSONEncoder().encode(config) {
            userDefaults.set(data, forKey: Self.hotkeyDefaultsKey)
        }
    }

    private func loadSoftwareBrightness(for displayID: UInt32) -> Double {
        let key = "\(Self.softwareBrightnessKeyPrefix)\(displayID)"
        guard userDefaults.object(forKey: key) != nil else {
            return 1.0
        }
        let value = userDefaults.double(forKey: key)
        return min(max(value, 0.0), 1.0)
    }

    private func saveSoftwareBrightness(_ value: Double, for displayID: UInt32) {
        let key = "\(Self.softwareBrightnessKeyPrefix)\(displayID)"
        userDefaults.set(value, forKey: key)
    }
}
