import FormaAutomation
import FormaCore
import Foundation
import os

final class IsolatedDefaultsBox: Sendable {
    let suiteName: String
    nonisolated(unsafe) let defaults: UserDefaults

    init() {
        let name = "com.forma.tests.automation.\(UUID().uuidString)"
        self.suiteName = name
        self.defaults = UserDefaults(suiteName: name)!
        self.defaults.removePersistentDomain(forName: name)
    }

    deinit {
        defaults.removePersistentDomain(forName: suiteName)
    }
}

final class ControllableClock: Sendable {
    private let lock: OSAllocatedUnfairLock<Date>

    init(initial: Date = Date(timeIntervalSince1970: 1_764_740_000)) {
        self.lock = OSAllocatedUnfairLock(initialState: initial)
    }

    func now() -> Date {
        lock.withLock { $0 }
    }

    func set(_ date: Date) {
        lock.withLock { $0 = date }
    }

    func advance(by seconds: TimeInterval) {
        lock.withLock { $0 = $0.addingTimeInterval(seconds) }
    }
}

actor MockDisplayController: DisplayControlling {
    struct BrightnessWriteCall: Sendable, Equatable {
        let displayID: UInt32
        let sliderValue: Double
    }

    private var displaysByID: [UInt32: (capability: DisplayCapability, snapshot: DisplayControlSnapshot)] = [:]
    private var orderedIDs: [UInt32] = []
    private var hotkeyConfig = DisplayHotkeyConfiguration()
    private(set) var brightnessWriteCalls: [BrightnessWriteCall] = []
    private var injectedWriteError: FormaError?
    private var listDisplaysDelay: Duration?
    private var setBrightnessDelay: Duration?
    private var duplicateCapabilitiesOverride: [DisplayCapability]?
    private var activeBrightnessWrites = 0
    private(set) var maxConcurrentBrightnessWrites = 0

    init() {}

    func configureExternalDisplay(
        id: UInt32 = 101,
        name: String = "External 4K Display",
        controlMode: DisplayControlMode = .hardwareDDC,
        supportsBrightnessVCP: Bool = true,
        brightness: Double = 0.80
    ) {
        let cap = DisplayCapability(
            id: id,
            name: name,
            isBuiltIn: false,
            isMain: true,
            pixelWidth: 3840,
            pixelHeight: 2160,
            logicalWidth: 1920,
            logicalHeight: 1080,
            refreshRateHz: 120.0,
            controlMode: controlMode
        )
        let rawCurrent = UInt16((min(max(brightness, 0.0), 1.0) * 100.0).rounded())
        let snap = DisplayControlSnapshot(
            displayID: id,
            controlMode: controlMode,
            brightness: brightness,
            vcpCapabilities: [
                VCPProbeEntry(
                    code: .brightness,
                    isSupported: supportsBrightnessVCP,
                    currentRaw: rawCurrent,
                    maxRaw: 100
                )
            ],
            ddcServiceMatched: controlMode == .hardwareDDC
        )
        if !orderedIDs.contains(id) {
            orderedIDs.append(id)
        }
        displaysByID[id] = (cap, snap)
    }

    func configureBuiltInDisplay(id: UInt32 = 1) {
        let cap = DisplayCapability(
            id: id,
            name: "Built-in Retina Display",
            isBuiltIn: true,
            isMain: false,
            pixelWidth: 3024,
            pixelHeight: 1964,
            logicalWidth: 1512,
            logicalHeight: 982,
            refreshRateHz: 120.0,
            controlMode: .nativeApple
        )
        let snap = DisplayControlSnapshot(displayID: id, controlMode: .nativeApple, brightness: 0.75)
        if !orderedIDs.contains(id) {
            orderedIDs.insert(id, at: 0)
        }
        displaysByID[id] = (cap, snap)
    }

    func removeDisplay(id: UInt32) {
        orderedIDs.removeAll { $0 == id }
        displaysByID.removeValue(forKey: id)
    }

    func setInjectedWriteError(_ error: FormaError?) {
        injectedWriteError = error
    }

    func setListDisplaysDelay(_ delay: Duration?) {
        listDisplaysDelay = delay
    }

    func setBrightnessWriteDelay(_ delay: Duration?) {
        setBrightnessDelay = delay
    }

    func setDuplicateCapabilitiesOverride(_ caps: [DisplayCapability]?) {
        duplicateCapabilitiesOverride = caps
    }

    func listDisplays() async -> [DisplayCapability] {
        if let listDisplaysDelay {
            try? await Task.sleep(for: listDisplaysDelay)
        }
        if let duplicateCapabilitiesOverride {
            return duplicateCapabilitiesOverride
        }
        return orderedIDs.compactMap { displaysByID[$0]?.capability }
    }

    func readState(for displayID: UInt32) async throws -> DisplayControlSnapshot {
        guard let entry = displaysByID[displayID] else {
            throw FormaError.invalidParameter("未找到显示器 #\(displayID)")
        }
        return entry.snapshot
    }

    func setBrightness(_ value: Double, for displayID: UInt32) async throws {
        activeBrightnessWrites += 1
        maxConcurrentBrightnessWrites = max(maxConcurrentBrightnessWrites, activeBrightnessWrites)
        defer {
            activeBrightnessWrites -= 1
        }

        if let setBrightnessDelay {
            try? await Task.sleep(for: setBrightnessDelay)
        }
        if let injectedWriteError {
            throw injectedWriteError
        }
        guard var entry = displaysByID[displayID] else {
            throw FormaError.invalidParameter("未找到显示器 #\(displayID)")
        }
        let clamped = min(max(value, 0.0), 1.0)
        brightnessWriteCalls.append(BrightnessWriteCall(displayID: displayID, sliderValue: clamped))

        let isSubZero = hotkeyConfig.allowSubZeroSoftwareDimming && clamped < 0.25
        entry.snapshot = DisplayControlSnapshot(
            displayID: displayID,
            controlMode: entry.capability.controlMode,
            brightness: clamped,
            isSubZeroDimmingActive: isSubZero,
            vcpCapabilities: entry.snapshot.vcpCapabilities,
            ddcServiceMatched: entry.snapshot.ddcServiceMatched,
            updateSource: .userSlider
        )
        displaysByID[displayID] = entry
    }

    func setContrast(_ value: Double, for displayID: UInt32) async throws {}
    func setVolume(_ value: Double, for displayID: UInt32) async throws {}
    func setInputSource(_ inputCode: UInt16, for displayID: UInt32) async throws {}

    func hotkeyConfiguration() async -> DisplayHotkeyConfiguration {
        hotkeyConfig
    }

    func updateHotkeyConfiguration(_ configuration: DisplayHotkeyConfiguration) async {
        hotkeyConfig = configuration
    }
}

actor MockAudioController: AudioControlling {
    struct VolumeWriteCall: Sendable, Equatable {
        let uid: String
        let volume: Double
    }

    struct MuteWriteCall: Sendable, Equatable {
        let uid: String
        let muted: Bool
    }

    private var outputDevices: [AudioDeviceInfo] = []
    private(set) var setDefaultCalls: [String] = []
    private(set) var volumeWriteCalls: [VolumeWriteCall] = []
    private(set) var muteWriteCalls: [MuteWriteCall] = []

    init() {}

    func configureMacMiniBaseline(
        defaultUID: String = "bt-studio-speaker",
        bluetoothVolume: Double = 0.60,
        hdmiVolume: Double = 0.70,
        builtInVolume: Double = 0.45,
        includeBluetooth: Bool = true
    ) {
        var devices: [AudioDeviceInfo] = []
        if includeBluetooth {
            devices.append(
                AudioDeviceInfo(
                    id: 10,
                    uid: "bt-studio-speaker",
                    name: "Studio BT Speaker",
                    direction: .output,
                    transport: .bluetooth,
                    volume: bluetoothVolume,
                    isMuted: false,
                    isDefault: defaultUID == "bt-studio-speaker",
                    volumeControl: .nativeCoreAudio
                )
            )
        }
        devices.append(
            AudioDeviceInfo(
                id: 11,
                uid: "hdmi-external-4k",
                name: "External 4K Display",
                direction: .output,
                transport: .hdmi,
                volume: hdmiVolume,
                isMuted: false,
                isDefault: defaultUID == "hdmi-external-4k",
                volumeControl: .hardwareDDC(displayID: 101, displayName: "External 4K Display")
            )
        )
        devices.append(
            AudioDeviceInfo(
                id: 12,
                uid: "builtin-mac-mini",
                name: "Mac mini扬声器",
                direction: .output,
                transport: .builtIn,
                volume: builtInVolume,
                isMuted: false,
                isDefault: defaultUID == "builtin-mac-mini",
                volumeControl: .nativeCoreAudio
            )
        )
        outputDevices = devices
    }

    func setCustomOutputDevices(_ devices: [AudioDeviceInfo]) {
        outputDevices = devices
    }

    func listDevices(direction: AudioDeviceDirection) async throws -> [AudioDeviceInfo] {
        direction == .output ? outputDevices : []
    }

    func setDefaultDevice(uid: String, direction: AudioDeviceDirection) async throws {
        guard direction == .output else { return }
        guard outputDevices.contains(where: { $0.uid == uid }) else {
            throw FormaError.invalidParameter("未知音频设备 \(uid)")
        }
        setDefaultCalls.append(uid)
        outputDevices = outputDevices.map { dev in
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
    }

    func setDeviceVolume(_ volume: Double, deviceUID: String) async throws {
        guard let idx = outputDevices.firstIndex(where: { $0.uid == deviceUID }) else {
            throw FormaError.invalidParameter("未知音频设备 \(deviceUID)")
        }
        let dev = outputDevices[idx]
        if case let .unsupportedFixedLevel(reason) = dev.volumeControl {
            throw FormaError.capabilityUnsupported(reason)
        }
        let clamped = min(max(volume, 0.0), 1.0)
        volumeWriteCalls.append(VolumeWriteCall(uid: deviceUID, volume: clamped))
        // Matches real CoreAudio / FormaAudioModule behavior: writing non-zero volume auto-unmutes a muted device!
        let updatedMuted = clamped > 0.0005 ? false : dev.isMuted
        outputDevices[idx] = AudioDeviceInfo(
            id: dev.id,
            uid: dev.uid,
            name: dev.name,
            direction: dev.direction,
            transport: dev.transport,
            volume: clamped,
            isMuted: updatedMuted,
            isDefault: dev.isDefault,
            sampleRateHz: dev.sampleRateHz,
            volumeControl: dev.volumeControl,
            canMute: dev.canMute
        )
    }

    func setDeviceMuted(_ muted: Bool, deviceUID: String) async throws {
        guard let idx = outputDevices.firstIndex(where: { $0.uid == deviceUID }) else {
            throw FormaError.invalidParameter("未知音频设备 \(deviceUID)")
        }
        let dev = outputDevices[idx]
        muteWriteCalls.append(MuteWriteCall(uid: deviceUID, muted: muted))
        outputDevices[idx] = AudioDeviceInfo(
            id: dev.id,
            uid: dev.uid,
            name: dev.name,
            direction: dev.direction,
            transport: dev.transport,
            volume: dev.volume,
            isMuted: muted,
            isDefault: dev.isDefault,
            sampleRateHz: dev.sampleRateHz,
            volumeControl: dev.volumeControl,
            canMute: dev.canMute
        )
    }
    func listAppAudioChannels() async throws -> [AppAudioChannel] { [] }
    func setAppAudioGain(_ gain: Double, pid: Int32) async throws {}
    func setAppAudioMuted(_ muted: Bool, pid: Int32) async throws {}

    func currentSnapshot() async -> AudioStateSnapshot {
        AudioStateSnapshot(outputDevices: outputDevices)
    }
}

actor MockThermalController: ThermalControlling {
    private var mode: ThermalControlMode = .systemAuto
    private var helperStatus: HelperStatus
    private var pressure: SystemThermalPressure = .nominal
    private var subscribers: [UUID: AsyncStream<ThermalSnapshot>.Continuation] = [:]
    private(set) var setModeCalls: [ThermalControlMode] = []
    private(set) var restoreAutoCallCount: Int = 0

    init(helperConnected: Bool = false, initialPressure: SystemThermalPressure = .nominal) {
        self.helperStatus = helperConnected ? .connected : .notInstalled
        self.pressure = initialPressure
    }

    func emitThermalPressure(_ nextPressure: SystemThermalPressure) {
        pressure = nextPressure
        let snap = makeSnapshot()
        for continuation in subscribers.values {
            continuation.yield(snap)
        }
    }

    func setHelperConnected(_ connected: Bool) {
        helperStatus = connected ? .connected : .notInstalled
    }

    func readSnapshot() async throws -> ThermalSnapshot {
        makeSnapshot()
    }

    func currentSnapshot() async -> ThermalSnapshot {
        makeSnapshot()
    }

    func setMode(_ newMode: ThermalControlMode) async throws {
        setModeCalls.append(newMode)
        if newMode != .systemAuto && helperStatus != .connected {
            throw FormaError.helperConnectionFailed(
                reason: "Phase 1 特权 XPC 风扇助手尚未安装，已保持系统自动温控"
            )
        }
        mode = newMode
    }

    func restoreSystemAutoControl() async throws {
        restoreAutoCallCount += 1
        mode = .systemAuto
    }

    func stateUpdates() async -> AsyncStream<ThermalSnapshot> {
        let id = UUID()
        var captured: AsyncStream<ThermalSnapshot>.Continuation?
        let stream = AsyncStream<ThermalSnapshot>(bufferingPolicy: .bufferingNewest(16)) { cont in
            captured = cont
        }
        if let cont = captured {
            subscribers[id] = cont
            cont.onTermination = { @Sendable [weak self] _ in
                Task {
                    await self?.removeSubscriber(id: id)
                }
            }
        }
        return stream
    }

    private func removeSubscriber(id: UUID) {
        subscribers.removeValue(forKey: id)
    }

    private func makeSnapshot() -> ThermalSnapshot {
        ThermalSnapshot(
            sensors: [
                ThermalSensorReading(id: "smc:Tp01", label: "CPU", celsius: 48.0, category: .cpu)
            ],
            fans: [
                FanReading(index: 0, currentRPM: 1850, minimumSafeRPM: 1000, maximumSafeRPM: 4900)
            ],
            mode: mode,
            helperStatus: helperStatus,
            thermalPressure: pressure,
            smcConnected: true,
            iohidSensorCount: 1,
            timestamp: Date()
        )
    }
}

actor MockPowerController: PowerAndSystemControlling {
    private var mode: SleepAssertionMode
    private(set) var setCalls: [SleepAssertionMode] = []

    init(initialMode: SleepAssertionMode = .inactive) {
        self.mode = initialMode
    }

    func readMetricsSnapshot() async throws -> SystemMetricsSnapshot {
        SystemMetricsSnapshot(
            performanceCoreUsage: 0.2,
            efficiencyCoreUsage: 0.1,
            memoryUsedBytes: 8_000_000_000,
            memoryTotalBytes: 24_000_000_000
        )
    }

    func currentSleepAssertionMode() async -> SleepAssertionMode {
        mode
    }

    func setSleepAssertionMode(_ newMode: SleepAssertionMode) async throws {
        setCalls.append(newMode)
        mode = newMode
    }

    func listExternalVolumes() async throws -> [ExternalVolumeInfo] { [] }
    func ejectVolume(mountPath: String) async throws {}
}
