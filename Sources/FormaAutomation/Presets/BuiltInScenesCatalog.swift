import FormaCore
import Foundation

public enum BuiltInScenesCatalog {
    /// 1. 高负载 / 开发模式：开启防空闲休眠 + 切换积极散热预设（无特权 Helper 时温控诚实报 .degraded 且不阻断防休眠生效）
    public static var highLoadDevelopment: SmartScene {
        SmartScene(
            id: SmartScene.highLoadDevelopmentID,
            name: "高负载 / 开发模式",
            symbolName: "bolt.shield.fill",
            isBuiltIn: true,
            isEnabled: true,
            triggers: [.manual],
            actions: [
                .setSleepAssertion(.preventIdleSleep),
                .setThermalMode(.preset(ThermalPresetID.activeCooling))
            ],
            cooldownSeconds: 30.0
        )
    }

    /// 2. 深夜静谧模式：外接屏纯硬件亮度调至 20%（绝不强开软件超暗）+ 主音量限幅不高于 30%（超过才压低，低于则不动）
    public static var lateNightQuiet: SmartScene {
        SmartScene(
            id: SmartScene.lateNightQuietID,
            name: "深夜静谧模式",
            symbolName: "moon.stars.fill",
            isBuiltIn: true,
            isEnabled: true,
            triggers: [.manual],
            actions: [
                .setExternalDisplayBrightness(brightness: 0.20, displayNameContains: nil),
                .capMasterVolume(maxLevel: 0.30)
            ],
            cooldownSeconds: 30.0
        )
    }

    /// 3. 外接桌面就绪模式：外接显示器接入时自动恢复 65% 纯硬件亮度，并优先切回已连接的蓝牙音频输出设备
    public static var externalDesktopReady: SmartScene {
        SmartScene(
            id: SmartScene.externalDesktopReadyID,
            name: "外接桌面就绪模式",
            symbolName: "display.2",
            isBuiltIn: true,
            isEnabled: true,
            triggers: [
                .manual,
                .displayConnected(nameContains: nil)
            ],
            actions: [
                .setExternalDisplayBrightness(brightness: 0.65, displayNameContains: nil),
                .switchAudioOutput(nameContains: nil, transport: .bluetooth)
            ],
            cooldownSeconds: 15.0
        )
    }

    public static var defaultScenes: [SmartScene] {
        [
            highLoadDevelopment,
            lateNightQuiet,
            externalDesktopReady
        ]
    }
}
