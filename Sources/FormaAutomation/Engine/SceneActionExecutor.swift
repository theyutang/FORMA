import FormaCore
import Foundation

struct SceneExecutionOutput: Sendable {
    let report: SceneExecutionReport
    let capturedRevertSnapshot: SceneRevertSnapshot
}

enum SceneActionExecutor {
    /// Mirrors FormaDisplay's sub-zero split threshold (0.25) using pure FormaCore contracts so that
    /// even if a user manually enabled sub-zero dimming in settings, Smart Scenes ALWAYS writes pure
    /// hardware DDC brightness without activating any software overlay.
    private static let subZeroSliderSplitThreshold: Double = 0.25
    private static let brightnessChangeEpsilon: Double = 0.002
    private static let volumeChangeEpsilon: Double = 0.0005

    private struct AudioDeviceBaselineState: Sendable {
        let name: String
        let volume: Double?
        let isMuted: Bool
    }

    private struct PreExecutionBaseline: Sendable {
        var displaySnapshotsByID: [UInt32: (name: String, snapshot: DisplayControlSnapshot)] = [:]
        var displaySubZeroAllowed: Bool = false
        var defaultAudioOutput: AudioDefaultOutputRevertEntry?
        var audioStatesByUID: [String: AudioDeviceBaselineState] = [:]
        var sleepAssertionMode: SleepAssertionMode?
        var thermalMode: ThermalControlMode?
    }

    static func execute(
        scene: SmartScene,
        origin: SceneExecutionOrigin,
        executedAt: Date,
        displayController: (any DisplayControlling)?,
        audioController: (any AudioControlling)?,
        thermalController: (any ThermalControlling)?,
        powerController: (any PowerAndSystemControlling)?
    ) async -> SceneExecutionOutput {
        let baseline = await capturePreExecutionBaseline(
            for: scene.actions,
            displayController: displayController,
            audioController: audioController,
            thermalController: thermalController,
            powerController: powerController
        )

        var revertSnapshot = SceneRevertSnapshot(
            sourceSceneID: scene.id,
            sourceSceneName: scene.name,
            displayEntries: [],
            audioDefaultOutput: nil,
            audioVolumeEntries: [],
            sleepAssertionMode: nil,
            thermalMode: nil,
            capturedAt: executedAt
        )

        var results: [SceneActionResult] = []
        results.reserveCapacity(scene.actions.count)

        for action in scene.actions {
            if Task.isCancelled {
                results.append(
                    SceneActionResult(
                        action: action,
                        outcome: .skipped(reason: "场景执行已取消")
                    )
                )
                continue
            }

            let outcome = await executeSingleAction(
                action,
                baseline: baseline,
                revertSnapshot: &revertSnapshot,
                displayController: displayController,
                audioController: audioController,
                thermalController: thermalController,
                powerController: powerController
            )
            results.append(SceneActionResult(action: action, outcome: outcome))
        }

        let report = SceneExecutionReport(
            sceneID: scene.id,
            sceneName: scene.name,
            origin: origin,
            actionResults: results,
            canRevert: revertSnapshot.hasAnyRestorableChange,
            executedAt: executedAt
        )
        return SceneExecutionOutput(report: report, capturedRevertSnapshot: revertSnapshot)
    }

    static func revert(
        snapshot: SceneRevertSnapshot,
        executedAt: Date,
        displayController: (any DisplayControlling)?,
        audioController: (any AudioControlling)?,
        thermalController: (any ThermalControlling)?,
        powerController: (any PowerAndSystemControlling)?
    ) async -> SceneExecutionReport {
        var results: [SceneActionResult] = []

        // 1. Restore external display brightness per display ID
        for entry in snapshot.displayEntries {
            let syntheticAction = SceneAction.setExternalDisplayBrightness(
                brightness: pureHardwareNormalized(
                    fromSlider: entry.previousSliderBrightness,
                    subZeroAllowed: entry.wasSubZeroAllowedAtCapture
                ),
                displayNameContains: entry.displayName
            )
            if Task.isCancelled {
                results.append(SceneActionResult(action: syntheticAction, outcome: .skipped(reason: "场景回滚已取消")))
                continue
            }
            let outcome = await revertDisplayEntry(entry, displayController: displayController)
            results.append(SceneActionResult(action: syntheticAction, outcome: outcome))
        }

        // 2. Restore audio volumes & mute states for non-previous-default devices first (e.g. HDMI display volume before switching away)
        let previousDefaultUID = snapshot.audioDefaultOutput?.deviceUID
        for volumeEntry in snapshot.audioVolumeEntries where volumeEntry.deviceUID != previousDefaultUID {
            let syntheticAction = SceneAction.setMasterVolume(clampUnit(volumeEntry.previousVolume ?? 0.0))
            if Task.isCancelled {
                results.append(SceneActionResult(action: syntheticAction, outcome: .skipped(reason: "场景回滚已取消")))
                continue
            }
            let outcome = await revertAudioVolumeEntry(volumeEntry, audioController: audioController)
            results.append(SceneActionResult(action: syntheticAction, outcome: outcome))
        }

        // 3. Restore previous default audio output device
        if let outputEntry = snapshot.audioDefaultOutput {
            let syntheticAction = SceneAction.switchAudioOutput(
                nameContains: outputEntry.deviceName,
                transport: nil
            )
            if Task.isCancelled {
                results.append(SceneActionResult(action: syntheticAction, outcome: .skipped(reason: "场景回滚已取消")))
            } else {
                let outcome = await revertAudioDefaultOutput(outputEntry, audioController: audioController)
                results.append(SceneActionResult(action: syntheticAction, outcome: outcome))
            }
        }

        // 4. Restore volume & mute state on the restored default output device (after switch so volume memory recall never clobbers it)
        if let previousDefaultUID {
            for volumeEntry in snapshot.audioVolumeEntries where volumeEntry.deviceUID == previousDefaultUID {
                let syntheticAction = SceneAction.setMasterVolume(clampUnit(volumeEntry.previousVolume ?? 0.0))
                if Task.isCancelled {
                    results.append(SceneActionResult(action: syntheticAction, outcome: .skipped(reason: "场景回滚已取消")))
                    continue
                }
                let outcome = await revertAudioVolumeEntry(volumeEntry, audioController: audioController)
                results.append(SceneActionResult(action: syntheticAction, outcome: outcome))
            }
        }

        // 5. Restore sleep assertion mode
        if let sleepMode = snapshot.sleepAssertionMode {
            let syntheticAction = SceneAction.setSleepAssertion(sleepMode)
            if Task.isCancelled {
                results.append(SceneActionResult(action: syntheticAction, outcome: .skipped(reason: "场景回滚已取消")))
            } else {
                let outcome = await revertSleepAssertion(sleepMode, powerController: powerController)
                results.append(SceneActionResult(action: syntheticAction, outcome: outcome))
            }
        }

        // 6. Restore thermal control mode
        if let thermalMode = snapshot.thermalMode {
            let syntheticAction = SceneAction.setThermalMode(thermalMode)
            if Task.isCancelled {
                results.append(SceneActionResult(action: syntheticAction, outcome: .skipped(reason: "场景回滚已取消")))
            } else {
                let outcome = await revertThermalMode(thermalMode, thermalController: thermalController)
                results.append(SceneActionResult(action: syntheticAction, outcome: outcome))
            }
        }

        return SceneExecutionReport(
            sceneID: snapshot.sourceSceneID,
            sceneName: snapshot.sourceSceneName,
            origin: .revert,
            actionResults: results,
            canRevert: false,
            executedAt: executedAt
        )
    }

    // MARK: - Read-Only Pre-Execution Snapshot

    private static func capturePreExecutionBaseline(
        for actions: [SceneAction],
        displayController: (any DisplayControlling)?,
        audioController: (any AudioControlling)?,
        thermalController: (any ThermalControlling)?,
        powerController: (any PowerAndSystemControlling)?
    ) async -> PreExecutionBaseline {
        var baseline = PreExecutionBaseline()
        guard !Task.isCancelled else { return baseline }

        let touchesDisplay = actions.contains {
            if case .setExternalDisplayBrightness = $0 { return true }
            return false
        }
        let touchesAudio = actions.contains {
            switch $0 {
            case .switchAudioOutput, .setMasterVolume, .capMasterVolume:
                return true
            default:
                return false
            }
        }
        let touchesSleep = actions.contains {
            if case .setSleepAssertion = $0 { return true }
            return false
        }
        let touchesThermal = actions.contains {
            if case .setThermalMode = $0 { return true }
            return false
        }

        if touchesDisplay, let displayController {
            let config = await displayController.hotkeyConfiguration()
            baseline.displaySubZeroAllowed = config.allowSubZeroSoftwareDimming
            let displays = await displayController.listDisplays()
            for display in displays where !display.isBuiltIn {
                if let snap = try? await displayController.readState(for: display.id) {
                    baseline.displaySnapshotsByID[display.id] = (display.name, snap)
                }
            }
        }

        if touchesAudio, let audioController {
            let outputDevices = await currentOutputDevices(from: audioController)
            if let defaultOut = outputDevices.first(where: \.isDefault) ?? outputDevices.first {
                baseline.defaultAudioOutput = AudioDefaultOutputRevertEntry(
                    deviceUID: defaultOut.uid,
                    deviceName: defaultOut.name
                )
            }
            for device in outputDevices {
                let finiteVol = device.volume.flatMap { $0.isFinite ? clampUnit($0) : nil }
                baseline.audioStatesByUID[device.uid] = AudioDeviceBaselineState(
                    name: device.name,
                    volume: finiteVol,
                    isMuted: device.isMuted
                )
            }
        }

        if touchesSleep, let powerController {
            baseline.sleepAssertionMode = await powerController.currentSleepAssertionMode()
        }

        if touchesThermal, let thermalController {
            let current = await thermalController.currentSnapshot()
            if current.timestamp.timeIntervalSince1970 > 0 {
                baseline.thermalMode = current.mode
            } else if let read = try? await thermalController.readSnapshot() {
                baseline.thermalMode = read.mode
            } else {
                baseline.thermalMode = current.mode
            }
        }

        return baseline
    }

    // MARK: - Per-Action Execution

    private static func executeSingleAction(
        _ action: SceneAction,
        baseline: PreExecutionBaseline,
        revertSnapshot: inout SceneRevertSnapshot,
        displayController: (any DisplayControlling)?,
        audioController: (any AudioControlling)?,
        thermalController: (any ThermalControlling)?,
        powerController: (any PowerAndSystemControlling)?
    ) async -> SceneActionOutcome {
        switch action {
        case let .setExternalDisplayBrightness(brightness, displayNameContains):
            return await executeExternalDisplayBrightness(
                brightness: brightness,
                displayNameContains: displayNameContains,
                baseline: baseline,
                revertSnapshot: &revertSnapshot,
                displayController: displayController
            )
        case let .switchAudioOutput(nameContains, transport):
            return await executeSwitchAudioOutput(
                nameContains: nameContains,
                transport: transport,
                baseline: baseline,
                revertSnapshot: &revertSnapshot,
                audioController: audioController
            )
        case let .setMasterVolume(level):
            return await executeMasterVolume(
                targetLevel: level,
                capOnly: false,
                baseline: baseline,
                revertSnapshot: &revertSnapshot,
                audioController: audioController
            )
        case let .capMasterVolume(maxLevel):
            return await executeMasterVolume(
                targetLevel: maxLevel,
                capOnly: true,
                baseline: baseline,
                revertSnapshot: &revertSnapshot,
                audioController: audioController
            )
        case let .setSleepAssertion(mode):
            return await executeSleepAssertion(
                mode: mode,
                baseline: baseline,
                revertSnapshot: &revertSnapshot,
                powerController: powerController
            )
        case let .setThermalMode(mode):
            return await executeThermalMode(
                mode: mode,
                baseline: baseline,
                revertSnapshot: &revertSnapshot,
                thermalController: thermalController
            )
        }
    }

    private static func executeExternalDisplayBrightness(
        brightness: Double,
        displayNameContains: String?,
        baseline: PreExecutionBaseline,
        revertSnapshot: inout SceneRevertSnapshot,
        displayController: (any DisplayControlling)?
    ) async -> SceneActionOutcome {
        guard brightness.isFinite else {
            return .failed(reason: "目标亮度数值无效")
        }
        guard let displayController else {
            return .skipped(reason: "显示器控制服务未挂载")
        }

        let clampedHW = clampUnit(brightness)
        let allExternal = (await displayController.listDisplays()).filter { !$0.isBuiltIn }
        guard !allExternal.isEmpty else {
            return .skipped(reason: "当前无外接显示器在线")
        }

        let matchedDisplays: [DisplayCapability]
        if let filter = nonEmptyTrimmed(displayNameContains) {
            matchedDisplays = allExternal.filter { $0.name.localizedCaseInsensitiveContains(filter) }
            guard !matchedDisplays.isEmpty else {
                return .skipped(reason: "未检测到名称包含「\(filter)」的外接显示器")
            }
        } else {
            matchedDisplays = allExternal
        }

        let hotkeyConfig = await displayController.hotkeyConfiguration()
        let sliderValue = sliderValueForPureHardwareBrightness(
            clampedHW,
            subZeroAllowed: hotkeyConfig.allowSubZeroSoftwareDimming
        )

        var succeededCount = 0
        var degradedMessages: [String] = []
        var failedMessages: [String] = []

        for display in matchedDisplays {
            if Task.isCancelled {
                degradedMessages.append("外接屏「\(display.name)」：场景执行已取消")
                continue
            }

            do {
                let snap: DisplayControlSnapshot
                let subZeroAtSnap: Bool
                if let cached = baseline.displaySnapshotsByID[display.id]?.snapshot {
                    snap = cached
                    subZeroAtSnap = baseline.displaySubZeroAllowed
                } else {
                    snap = try await displayController.readState(for: display.id)
                    subZeroAtSnap = hotkeyConfig.allowSubZeroSoftwareDimming
                }

                // Reality First & Pure Hardware Only: never fall back to softwareGammaOverlay from Smart Scenes!
                guard display.controlMode == .hardwareDDC && snap.supportsHardwareBrightness else {
                    degradedMessages.append(
                        "外接屏「\(display.name)」不支持 DDC/CI 硬件背光（当前为\(display.controlMode.displayName)），按纯硬件原则跳过软件遮罩"
                    )
                    continue
                }

                let previousSlider = readableSliderBrightness(
                    from: snap,
                    subZeroAllowed: subZeroAtSnap
                )

                if let previousSlider {
                    let previousHW = pureHardwareNormalized(
                        fromSlider: previousSlider,
                        subZeroAllowed: subZeroAtSnap
                    )
                    let alreadyAtTarget = abs(previousHW - clampedHW) <= brightnessChangeEpsilon
                        && !snap.isSubZeroDimmingActive
                        && subZeroAtSnap == hotkeyConfig.allowSubZeroSoftwareDimming
                    if alreadyAtTarget {
                        succeededCount += 1
                        continue
                    }
                }

                try await displayController.setBrightness(sliderValue, for: display.id)
                succeededCount += 1

                if let previousSlider {
                    revertSnapshot.recordDisplayIfAbsent(
                        DisplayBrightnessRevertEntry(
                            displayID: display.id,
                            displayName: display.name,
                            previousSliderBrightness: previousSlider,
                            wasSubZeroAllowedAtCapture: subZeroAtSnap
                        )
                    )
                }
            } catch let error as FormaError {
                switch mapFormaError(error) {
                case let .degraded(reason):
                    degradedMessages.append(prefixDisplayNameIfNeeded(display.name, message: reason))
                case let .skipped(reason):
                    degradedMessages.append(prefixDisplayNameIfNeeded(display.name, message: reason))
                case let .failed(reason):
                    failedMessages.append(prefixDisplayNameIfNeeded(display.name, message: reason))
                case .succeeded:
                    break
                }
            } catch {
                failedMessages.append(prefixDisplayNameIfNeeded(display.name, message: error.localizedDescription))
            }
        }

        if succeededCount == 0 && !failedMessages.isEmpty {
            let allReasons = (failedMessages + degradedMessages).joined(separator: "；")
            return .failed(reason: allReasons)
        }
        if !degradedMessages.isEmpty || !failedMessages.isEmpty {
            var summaryParts: [String] = []
            if succeededCount > 0 {
                summaryParts.append("\(succeededCount) 台外接屏已生效")
            }
            summaryParts.append(contentsOf: degradedMessages)
            summaryParts.append(contentsOf: failedMessages)
            return .degraded(reason: summaryParts.joined(separator: "；"))
        }
        return .succeeded
    }

    private static func executeSwitchAudioOutput(
        nameContains: String?,
        transport: AudioTransportKind?,
        baseline: PreExecutionBaseline,
        revertSnapshot: inout SceneRevertSnapshot,
        audioController: (any AudioControlling)?
    ) async -> SceneActionOutcome {
        let cleanedName = nonEmptyTrimmed(nameContains)
        guard cleanedName != nil || transport != nil else {
            return .failed(reason: "未指定目标音频输出设备筛选条件")
        }
        guard let audioController else {
            return .skipped(reason: "音频控制服务未挂载")
        }

        let outputs = await currentOutputDevices(from: audioController)
        guard !outputs.isEmpty else {
            return .skipped(reason: "当前未检测到音频输出设备")
        }

        let candidates = outputs.filter { device in
            if let transport, device.transport != transport {
                return false
            }
            if let cleanedName, !device.name.localizedCaseInsensitiveContains(cleanedName) {
                return false
            }
            return true
        }

        guard let matched = candidates.first(where: \.isDefault) ?? candidates.first else {
            let criteriaText = describeAudioCriteria(nameContains: cleanedName, transport: transport)
            return .skipped(reason: "未找到在线的目标音频输出设备（\(criteriaText)）")
        }

        // Protect active playback streams when already default AND do NOT record a spurious revert entry!
        if matched.isDefault {
            return .succeeded
        }

        do {
            try await audioController.setDefaultDevice(uid: matched.uid, direction: .output)
            if let prev = baseline.defaultAudioOutput, prev.deviceUID != matched.uid {
                revertSnapshot.recordAudioDefaultOutputIfAbsent(prev)
            }
            return .succeeded
        } catch let error as FormaError {
            return mapFormaError(error)
        } catch {
            return .failed(reason: error.localizedDescription)
        }
    }

    private static func executeMasterVolume(
        targetLevel: Double,
        capOnly: Bool,
        baseline: PreExecutionBaseline,
        revertSnapshot: inout SceneRevertSnapshot,
        audioController: (any AudioControlling)?
    ) async -> SceneActionOutcome {
        guard targetLevel.isFinite else {
            return .failed(reason: "主音量目标参数无效")
        }
        guard let audioController else {
            return .skipped(reason: "音频控制服务未挂载")
        }

        let clampedTarget = clampUnit(targetLevel)
        let outputs = await currentOutputDevices(from: audioController)
        guard let defaultOut = outputs.first(where: \.isDefault) ?? outputs.first else {
            return .skipped(reason: "当前无默认音频输出设备在线")
        }

        if case let .unsupportedFixedLevel(reason) = defaultOut.volumeControl {
            return .degraded(reason: "输出设备「\(defaultOut.name)」不支持音量控制：\(reason)")
        }

        let liveVolume = defaultOut.volume.flatMap { $0.isFinite ? clampUnit($0) : nil }

        if capOnly {
            // Never unmute an already muted device when enforcing a maximum volume cap!
            if defaultOut.isMuted {
                return .skipped(reason: "当前输出设备已静音，保持静音状态")
            }
            guard let currentVol = liveVolume else {
                return .degraded(reason: "无法读取输出设备「\(defaultOut.name)」当前音量，已跳过限幅")
            }
            if currentVol <= clampedTarget + volumeChangeEpsilon {
                let currentPct = safePercentage(currentVol)
                let maxPct = safePercentage(clampedTarget)
                return .skipped(reason: "当前主音量 \(currentPct)% 已不高于 \(maxPct)%，保持原状")
            }
        } else if let currentVol = liveVolume {
            let willUnmuteMutedDevice = defaultOut.isMuted && clampedTarget > volumeChangeEpsilon
            if abs(currentVol - clampedTarget) <= volumeChangeEpsilon && !willUnmuteMutedDevice {
                return .succeeded
            }
        }

        let preBaseline = baseline.audioStatesByUID[defaultOut.uid]
        let preMutationVolume = preBaseline?.volume ?? liveVolume
        let preMutationMuted = preBaseline?.isMuted ?? defaultOut.isMuted

        do {
            try await audioController.setDeviceVolume(
                clampedTarget,
                deviceUID: defaultOut.uid,
                direction: .output
            )
            if preMutationVolume != nil || preMutationMuted != defaultOut.isMuted || defaultOut.isMuted {
                revertSnapshot.recordAudioVolumeIfAbsent(
                    AudioVolumeRevertEntry(
                        deviceUID: defaultOut.uid,
                        deviceName: defaultOut.name,
                        previousVolume: preMutationVolume,
                        previousMuted: preMutationMuted
                    )
                )
            }
            return .succeeded
        } catch let error as FormaError {
            return mapFormaError(error)
        } catch {
            return .failed(reason: error.localizedDescription)
        }
    }

    private static func executeSleepAssertion(
        mode: SleepAssertionMode,
        baseline: PreExecutionBaseline,
        revertSnapshot: inout SceneRevertSnapshot,
        powerController: (any PowerAndSystemControlling)?
    ) async -> SceneActionOutcome {
        guard let powerController else {
            return .skipped(reason: "系统电源与防休眠服务未挂载")
        }

        let previousMode: SleepAssertionMode
        if let cached = baseline.sleepAssertionMode {
            previousMode = cached
        } else {
            previousMode = await powerController.currentSleepAssertionMode()
        }

        if previousMode == mode {
            return .succeeded
        }

        do {
            try await powerController.setSleepAssertionMode(mode)
            revertSnapshot.recordSleepAssertionIfAbsent(previousMode)
            return .succeeded
        } catch let error as FormaError {
            return mapFormaError(error)
        } catch {
            return .failed(reason: error.localizedDescription)
        }
    }

    private static func executeThermalMode(
        mode: ThermalControlMode,
        baseline: PreExecutionBaseline,
        revertSnapshot: inout SceneRevertSnapshot,
        thermalController: (any ThermalControlling)?
    ) async -> SceneActionOutcome {
        let normalizedMode: ThermalControlMode
        switch mode {
        case .systemAuto:
            normalizedMode = .systemAuto
        case let .preset(name):
            guard let cleaned = nonEmptyTrimmed(name) else {
                return .failed(reason: "温控预设名称不能为空")
            }
            if ThermalPresetID.isLegacySilentPreset(cleaned) {
                normalizedMode = .systemAuto
            } else {
                normalizedMode = .preset(ThermalPresetID.canonicalID(for: cleaned))
            }
        case let .customCurve(name):
            guard let cleaned = nonEmptyTrimmed(name) else {
                return .failed(reason: "自定义温控曲线名称不能为空")
            }
            normalizedMode = .customCurve(cleaned)
        case let .fixedRPM(rpm):
            guard rpm >= 500 && rpm <= 15_000 else {
                return .failed(reason: "固定风扇转速参数超出安全范围（\(rpm) RPM）")
            }
            normalizedMode = .fixedRPM(rpm)
        }

        guard let thermalController else {
            return .skipped(reason: "温控与风扇服务未挂载")
        }

        let previousMode: ThermalControlMode
        if let cached = baseline.thermalMode {
            previousMode = cached
        } else {
            previousMode = (await thermalController.currentSnapshot()).mode
        }

        if previousMode == normalizedMode {
            return .succeeded
        }

        do {
            if normalizedMode == .systemAuto {
                try await thermalController.restoreSystemAutoControl()
            } else {
                try await thermalController.setMode(normalizedMode)
            }
            revertSnapshot.recordThermalModeIfAbsent(previousMode)
            return .succeeded
        } catch let error as FormaError {
            return mapFormaError(error)
        } catch {
            return .failed(reason: error.localizedDescription)
        }
    }

    // MARK: - Revert Helpers

    private static func revertDisplayEntry(
        _ entry: DisplayBrightnessRevertEntry,
        displayController: (any DisplayControlling)?
    ) async -> SceneActionOutcome {
        guard let displayController else {
            return .skipped(reason: "显示器控制服务未挂载")
        }

        let displays = await displayController.listDisplays()
        guard let display = displays.first(where: { $0.id == entry.displayID && !$0.isBuiltIn }) else {
            return .skipped(reason: "外接显示器「\(entry.displayName)」已离线，跳过亮度还原")
        }

        do {
            let snap = try await displayController.readState(for: display.id)
            guard display.controlMode == .hardwareDDC && snap.supportsHardwareBrightness else {
                return .degraded(reason: "外接显示器「\(display.name)」当前不支持硬件 DDC 背光还原")
            }

            let liveConfig = await displayController.hotkeyConfiguration()
            let sliderToRestore = remapSavedSliderForRevert(
                savedSlider: entry.previousSliderBrightness,
                wasSubZeroAllowed: entry.wasSubZeroAllowedAtCapture,
                liveSubZeroAllowed: liveConfig.allowSubZeroSoftwareDimming
            )
            try await displayController.setBrightness(sliderToRestore, for: display.id)
            return .succeeded
        } catch let error as FormaError {
            return mapFormaError(error)
        } catch {
            return .failed(reason: error.localizedDescription)
        }
    }

    private static func revertAudioDefaultOutput(
        _ entry: AudioDefaultOutputRevertEntry,
        audioController: (any AudioControlling)?
    ) async -> SceneActionOutcome {
        guard let audioController else {
            return .skipped(reason: "音频控制服务未挂载")
        }

        let outputs = await currentOutputDevices(from: audioController)
        guard let target = outputs.first(where: { $0.uid == entry.deviceUID }) else {
            return .skipped(reason: "原音频输出设备「\(entry.deviceName)」已离线，跳过切换还原")
        }

        if target.isDefault {
            return .succeeded
        }

        do {
            try await audioController.setDefaultDevice(uid: target.uid, direction: .output)
            return .succeeded
        } catch let error as FormaError {
            return mapFormaError(error)
        } catch {
            return .failed(reason: error.localizedDescription)
        }
    }

    private static func revertAudioVolumeEntry(
        _ entry: AudioVolumeRevertEntry,
        audioController: (any AudioControlling)?
    ) async -> SceneActionOutcome {
        guard let audioController else {
            return .skipped(reason: "音频控制服务未挂载")
        }

        let outputs = await currentOutputDevices(from: audioController)
        guard let target = outputs.first(where: { $0.uid == entry.deviceUID }) else {
            return .skipped(reason: "音频输出设备「\(entry.deviceName)」已离线，跳过音量还原")
        }

        if case let .unsupportedFixedLevel(reason) = target.volumeControl {
            return .degraded(reason: "音频输出设备「\(target.name)」不支持音量还原：\(reason)")
        }

        do {
            if let previousVolume = entry.previousVolume, previousVolume.isFinite {
                try await audioController.setDeviceVolume(
                    clampUnit(previousVolume),
                    deviceUID: target.uid,
                    direction: .output
                )
            }

            let refreshedOutputs = await currentOutputDevices(from: audioController)
            let postVolumeDevice = refreshedOutputs.first(where: { $0.uid == target.uid }) ?? target
            if postVolumeDevice.isMuted != entry.previousMuted && postVolumeDevice.canMute {
                try await audioController.setDeviceMuted(
                    entry.previousMuted,
                    deviceUID: target.uid,
                    direction: .output
                )
            }
            return .succeeded
        } catch let error as FormaError {
            return mapFormaError(error)
        } catch {
            return .failed(reason: error.localizedDescription)
        }
    }

    private static func revertSleepAssertion(
        _ mode: SleepAssertionMode,
        powerController: (any PowerAndSystemControlling)?
    ) async -> SceneActionOutcome {
        guard let powerController else {
            return .skipped(reason: "系统电源与防休眠服务未挂载")
        }
        do {
            try await powerController.setSleepAssertionMode(mode)
            return .succeeded
        } catch let error as FormaError {
            return mapFormaError(error)
        } catch {
            return .failed(reason: error.localizedDescription)
        }
    }

    private static func revertThermalMode(
        _ mode: ThermalControlMode,
        thermalController: (any ThermalControlling)?
    ) async -> SceneActionOutcome {
        guard let thermalController else {
            return .skipped(reason: "温控与风扇服务未挂载")
        }
        do {
            if mode == .systemAuto {
                try await thermalController.restoreSystemAutoControl()
            } else {
                try await thermalController.setMode(mode)
            }
            return .succeeded
        } catch let error as FormaError {
            return mapFormaError(error)
        } catch {
            return .failed(reason: error.localizedDescription)
        }
    }

    // MARK: - Pure Utility Helpers

    private static func currentOutputDevices(from audioController: any AudioControlling) async -> [AudioDeviceInfo] {
        let snap = await audioController.currentSnapshot()
        if !snap.outputDevices.isEmpty {
            return snap.outputDevices
        }
        return (try? await audioController.listDevices(direction: .output)) ?? []
    }

    private static func sliderValueForPureHardwareBrightness(_ hardwareBrightness: Double, subZeroAllowed: Bool) -> Double {
        let clamped = clampUnit(hardwareBrightness)
        guard subZeroAllowed else { return clamped }
        return subZeroSliderSplitThreshold + ((1.0 - subZeroSliderSplitThreshold) * clamped)
    }

    private static func pureHardwareNormalized(fromSlider slider: Double, subZeroAllowed: Bool) -> Double {
        let clamped = clampUnit(slider)
        guard subZeroAllowed else { return clamped }
        if clamped <= subZeroSliderSplitThreshold {
            return 0.0
        }
        return clampUnit((clamped - subZeroSliderSplitThreshold) / (1.0 - subZeroSliderSplitThreshold))
    }

    private static func readableSliderBrightness(
        from snapshot: DisplayControlSnapshot,
        subZeroAllowed: Bool
    ) -> Double? {
        if let slider = snapshot.brightness, slider.isFinite {
            return clampUnit(slider)
        }
        if let vcp = snapshot.vcpCapabilities.first(where: { $0.code == .brightness && $0.isSupported }),
           let cur = vcp.currentRaw,
           let maxRaw = vcp.maxRaw,
           maxRaw > 0 {
            let hwNorm = clampUnit(Double(cur) / Double(maxRaw))
            return sliderValueForPureHardwareBrightness(hwNorm, subZeroAllowed: subZeroAllowed)
        }
        return nil
    }

    private static func remapSavedSliderForRevert(
        savedSlider: Double,
        wasSubZeroAllowed: Bool,
        liveSubZeroAllowed: Bool
    ) -> Double {
        let clamped = clampUnit(savedSlider)
        guard wasSubZeroAllowed != liveSubZeroAllowed else { return clamped }
        if wasSubZeroAllowed && !liveSubZeroAllowed {
            return pureHardwareNormalized(fromSlider: clamped, subZeroAllowed: true)
        }
        return sliderValueForPureHardwareBrightness(clamped, subZeroAllowed: true)
    }

    private static func mapFormaError(_ error: FormaError) -> SceneActionOutcome {
        switch error {
        case let .moduleUnavailable(_, reason):
            return .skipped(reason: reason)
        case let .capabilityUnsupported(detail):
            return .degraded(reason: detail)
        case let .helperConnectionFailed(reason):
            return .degraded(reason: reason)
        case let .permissionDenied(permission):
            return .degraded(reason: "缺少系统权限：\(permission.displayName)")
        case .hardwareProbeFailed, .hardwareIOFailed, .safetyClampViolation, .invalidParameter:
            return .failed(reason: error.localizedDescription)
        }
    }

    private static func prefixDisplayNameIfNeeded(_ displayName: String, message: String) -> String {
        if message.contains(displayName) {
            return message
        }
        return "外接屏「\(displayName)」：\(message)"
    }

    private static func describeAudioCriteria(nameContains: String?, transport: AudioTransportKind?) -> String {
        switch (nameContains, transport) {
        case let (name?, kind?):
            return "名称含「\(name)」· \(kind.displayName)"
        case let (name?, nil):
            return "名称含「\(name)」"
        case let (nil, kind?):
            return kind.displayName
        case (nil, nil):
            return "未指定"
        }
    }

    private static func nonEmptyTrimmed(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func safePercentage(_ value: Double) -> Int {
        let unit = clampUnit(value)
        return Int((unit * 100.0).rounded())
    }

    static func clampUnit(_ value: Double, fallback: Double = 0.0) -> Double {
        guard value.isFinite else {
            let safeFallback = fallback.isFinite ? fallback : 0.0
            if safeFallback <= 0.0 { return 0.0 }
            if safeFallback >= 1.0 { return 1.0 }
            return safeFallback
        }
        if value <= 0.0 { return 0.0 }
        if value >= 1.0 { return 1.0 }
        return value
    }
}
