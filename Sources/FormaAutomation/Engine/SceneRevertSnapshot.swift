import FormaCore
import Foundation

struct DisplayBrightnessRevertEntry: Sendable, Equatable {
    let displayID: UInt32
    let displayName: String
    let previousSliderBrightness: Double
    let wasSubZeroAllowedAtCapture: Bool
}

struct AudioVolumeRevertEntry: Sendable, Equatable {
    let deviceUID: String
    let deviceName: String
    let previousVolume: Double?
    let previousMuted: Bool
}

struct AudioDefaultOutputRevertEntry: Sendable, Equatable {
    let deviceUID: String
    let deviceName: String
}

struct SceneRevertSnapshot: Sendable, Equatable {
    let sourceSceneID: UUID
    let sourceSceneName: String
    var displayEntries: [DisplayBrightnessRevertEntry]
    var audioDefaultOutput: AudioDefaultOutputRevertEntry?
    var audioVolumeEntries: [AudioVolumeRevertEntry]
    var sleepAssertionMode: SleepAssertionMode?
    var thermalMode: ThermalControlMode?
    let capturedAt: Date

    var hasAnyRestorableChange: Bool {
        !displayEntries.isEmpty
            || audioDefaultOutput != nil
            || !audioVolumeEntries.isEmpty
            || sleepAssertionMode != nil
            || thermalMode != nil
    }

    mutating func recordDisplayIfAbsent(_ entry: DisplayBrightnessRevertEntry) {
        guard !displayEntries.contains(where: { $0.displayID == entry.displayID }) else { return }
        displayEntries.append(entry)
    }

    mutating func recordAudioDefaultOutputIfAbsent(_ entry: AudioDefaultOutputRevertEntry) {
        if audioDefaultOutput == nil {
            audioDefaultOutput = entry
        }
    }

    mutating func recordAudioVolumeIfAbsent(_ entry: AudioVolumeRevertEntry) {
        guard !audioVolumeEntries.contains(where: { $0.deviceUID == entry.deviceUID }) else { return }
        audioVolumeEntries.append(entry)
    }

    mutating func recordSleepAssertionIfAbsent(_ mode: SleepAssertionMode) {
        if sleepAssertionMode == nil {
            sleepAssertionMode = mode
        }
    }

    mutating func recordThermalModeIfAbsent(_ mode: ThermalControlMode) {
        if thermalMode == nil {
            thermalMode = mode
        }
    }

    func mergedPreservingOriginalBaseline(with newer: SceneRevertSnapshot) -> SceneRevertSnapshot {
        var merged = self
        for entry in newer.displayEntries {
            merged.recordDisplayIfAbsent(entry)
        }
        if let output = newer.audioDefaultOutput {
            merged.recordAudioDefaultOutputIfAbsent(output)
        }
        for entry in newer.audioVolumeEntries {
            merged.recordAudioVolumeIfAbsent(entry)
        }
        if let sleepMode = newer.sleepAssertionMode {
            merged.recordSleepAssertionIfAbsent(sleepMode)
        }
        if let thermMode = newer.thermalMode {
            merged.recordThermalModeIfAbsent(thermMode)
        }
        return merged
    }
}
