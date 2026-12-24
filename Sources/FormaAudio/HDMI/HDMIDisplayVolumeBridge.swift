import FormaCore
import Foundation

public struct HDMIVolumeResolution: Sendable, Equatable {
    public let volumeControl: AudioVolumeControlCapability
    public let volume: Double?
    public let isMuted: Bool
    public let canMute: Bool

    public init(
        volumeControl: AudioVolumeControlCapability,
        volume: Double?,
        isMuted: Bool,
        canMute: Bool
    ) {
        self.volumeControl = volumeControl
        self.volume = volume
        self.isMuted = isMuted
        self.canMute = canMute
    }
}

public enum HDMIDisplayVolumeBridge {
    public static func matchExternalDisplay(
        audioDeviceName: String,
        displays: [DisplayCapability]
    ) -> DisplayCapability? {
        let externals = displays.filter { !$0.isBuiltIn }
        guard !externals.isEmpty else { return nil }

        let trimmedAudio = audioDeviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedAudio.isEmpty {
            if let exact = externals.first(where: {
                $0.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    .caseInsensitiveCompare(trimmedAudio) == .orderedSame
            }) {
                return exact
            }

            if let partial = externals.first(where: { candidate in
                let candidateName = candidate.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !candidateName.isEmpty else { return false }
                return trimmedAudio.localizedCaseInsensitiveContains(candidateName)
                    || candidateName.localizedCaseInsensitiveContains(trimmedAudio)
            }) {
                return partial
            }
        }

        if externals.count == 1 {
            return externals[0]
        }

        return nil
    }

    public static func resolve(
        audioDeviceName: String,
        displayController: (any DisplayControlling)?
    ) async -> HDMIVolumeResolution {
        await resolveWithSnapshot(
            audioDeviceName: audioDeviceName,
            displayController: displayController
        ).resolution
    }

    static func resolveWithSnapshot(
        audioDeviceName: String,
        displayController: (any DisplayControlling)?
    ) async -> (resolution: HDMIVolumeResolution, snapshot: DisplayControlSnapshot?) {
        guard let displayController else {
            return (
                HDMIVolumeResolution(
                    volumeControl: .unsupportedFixedLevel(reason: "未注入显示器控制服务，HDMI 输出保持固定数字电平"),
                    volume: nil,
                    isMuted: false,
                    canMute: false
                ),
                nil
            )
        }

        let displays = await displayController.listDisplays()
        guard let matchedDisplay = matchExternalDisplay(audioDeviceName: audioDeviceName, displays: displays) else {
            return (
                HDMIVolumeResolution(
                    volumeControl: .unsupportedFixedLevel(reason: "未匹配到对应外接显示器，HDMI 输出保持固定数字电平"),
                    volume: nil,
                    isMuted: false,
                    canMute: false
                ),
                nil
            )
        }

        guard let snapshot = try? await displayController.readState(for: matchedDisplay.id) else {
            return (
                HDMIVolumeResolution(
                    volumeControl: .unsupportedFixedLevel(reason: "\(matchedDisplay.name) 状态暂不可读，保持固定数字电平"),
                    volume: nil,
                    isMuted: false,
                    canMute: false
                ),
                nil
            )
        }

        if snapshot.supportsHardwareVolume {
            return (
                HDMIVolumeResolution(
                    volumeControl: .hardwareDDC(displayID: matchedDisplay.id, displayName: matchedDisplay.name),
                    volume: snapshot.volume ?? 0.5,
                    isMuted: snapshot.isMuted ?? false,
                    canMute: true
                ),
                snapshot
            )
        }

        return (
            HDMIVolumeResolution(
                volumeControl: .unsupportedFixedLevel(reason: "\(matchedDisplay.name) 不支持硬件音量 (DDC 0x62)，当前为固定数字电平"),
                volume: nil,
                isMuted: snapshot.isMuted ?? false,
                canMute: false
            ),
            snapshot
        )
    }
}
