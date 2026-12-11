# FORMA · 系统架构与安全边界设计

> 本文档定义 `FORMA` 的构建策略、模块边界、核心公共协议与特权 XPC 安全规范，作为各专项对话的架构基线。

## 1. 双轨渐进构建策略

工程采用 **SwiftPM-First 双轨架构**：所有业务模块（`FormaCore` ~ `FormaAutomation`）与单元测试统一维护于顶层 `Package.swift`，根目录原生 Xcode 工程 `FORMA.xcodeproj` 直接引用本地 SwiftPM Package（**零业务代码重写**）：

1. **Phase A（SwiftPM 极速编译与单测通道）**
   - 顶层 `Package.swift` 管理全部业务模块（`FormaCore` ~ `FormaAutomation`）、主可执行目标 `FormaApp` 与 7 个 Swift Testing 测试目标。
   - 基线部署目标设为 **macOS 15.0+**（原生涵盖 `MenuBarExtra`、`SMAppService`、Swift `Observation` 及 macOS 14.2+ `CATapDescription`），并通过 `#available(macOS 26.0, *)` 渐进适配最新 Liquid Glass 视觉材质。
   - 提供轻量脚本 `Scripts/build-dev-app.sh` 用于快速组装本地 `.build/FORMA.app` 调试包（日常实机运行与发版统一使用下方 Release 安装脚本）。
2. **Phase B（Xcode 签名发版与系统扩展通道）**
   - 已接入 `Xcode.app`（`FORMA.xcodeproj`）并提供一键签名安装脚本 `Scripts/install-release-app.sh`，统一构建 Apple Development 签名 Release 包并安装至 `/Applications/FORMA.app`。
   - 挂载两个需要签名与系统注册的原生 Target：
     - `FormaThermalHelper`（**已落地并实机闭环**）：`SMAppService.daemon` 特权 XPC 服务（含 `LaunchDaemons` plist 与 Code Signing Requirement）。
     - `FormaWidgets`（**Phase 3 待挂载**）：`WidgetKit` 桌面与通知中心小组件扩展（通过 App Group `group.com.forma.shared` 读取低频状态快照，经 `AppIntents` 触发场景切换）。

## 2. 模块依赖拓扑

严格遵守单向无环依赖：所有功能模块仅依赖 `FormaCore`，禁止功能模块之间直接耦合；跨模块编排由 `FormaAutomation` 与 `FormaApp` 经 `FormaCore` 协议完成。

```mermaid
flowchart TD
    App["FormaApp (MenuBarExtra & Windows)"]
    UI["FormaUI (Design System & Views)"]
    Auto["FormaAutomation (Smart Scenes)"]
    Disp["FormaDisplay (DDC/CI & OSD)"]
    Thrm["FormaThermal (SMC Read & XPC Client)"]
    Aud["FormaAudio (CoreAudio & CATap)"]
    Sys["FormaSystem (Metrics, Power & Devices)"]
    Core["FormaCore (Protocols, Capabilities, Events)"]
    Helper["FormaThermalHelper (Privileged XPC Daemon)"]
    Widget["FormaWidgets (WidgetKit Extension)"]

    App --> UI
    App --> Auto
    App --> Disp
    App --> Thrm
    App --> Aud
    App --> Sys
    App --> Core

    UI --> Core
    Auto --> Core
    Disp --> Core
    Thrm --> Core
    Aud --> Core
    Sys --> Core

    Thrm -. "NSXPCConnection (Signed)" .-> Helper
    Widget -. "App Group Snapshot / AppIntents" .-> App
```

## 3. `FormaCore` 核心公共协议草案

`FormaCore` 为整个应用提供稳定的数据契约与生命周期管理：

- **动态能力矩阵（`HardwareCapabilities`）**
  - 应用启动及硬件热插拔时探测并广播真实能力：`machineModel`、`chipName`、`performanceCoreCount`、`efficiencyCoreCount`、`hasBattery`、`fanCount`、`audioInputAvailable`、`externalDisplays: [DisplayCapability]`、`helperStatus`、`accessibilityGranted`。
  - 所有 UI 模块严格依据该矩阵决定显隐与降级文案（例如 Mac mini `hasBattery == false` 时完全隐藏电池健康模块）。
- **按需生命周期协议（`FormaModule`）**
  - 属性：`moduleID: FormaModuleID`、`isEnabled: Bool`
  - 方法：`start() async`、`stop() async`、`setSamplingMode(_ mode: SamplingMode) async`（支持 `.idle` / `.menuBarVisible` / `.popoverOpen` / `.detailWindowOpen`）
  - **硬性约束**：`isEnabled == false` 时必须彻底停止定时器、监听回调与底层采样，确保零额外 CPU/电量开销。
- **跨模块事件流（`FormaEventBus`）**
  - 基于 `AsyncStream<FormaEvent>` 广播硬件与系统事件：`displayTopologyChanged`、`defaultAudioOutputChanged`、`thermalStateChanged`、`powerAssertionChanged`、`systemWillSleep`、`systemDidWake`。
- **领域服务协议（供 `FormaUI` 与 `FormaAutomation` 面向接口编程）**
  - `DisplayControlling`：读取/调节亮度、对比度、显示器音量、输入源，区分 `.hardwareDDC` 与 `.softwareGammaOverlay`。原生媒体键接管强制采用独立后台 `CFRunLoop` 线程的 `.cgSessionEventTap`，以每次直查 `tccd` 的 `AXIsProcessTrusted()` 配合权限变更/前台切换/进程退出看门狗即时自毁（严禁 `.cghidEventTap`、严禁使用进程内永久缓存的 `CGPreflightPostEventAccess()` 做运行时门控、严禁 `IOHIDManagerOpen` 及主进程内重置 TCC，杜绝 macOS 26/27 WindowServer 全局点击假死）。
  - `ThermalControlling`：读取实时温度与风扇转速；切换温控模式（`.systemAuto` / `.preset` / `.customCurve` / `.fixedRPM`），支持核心均温/热点聚合（`ThermalTemperatureAggregation`）与柔和/均衡/灵敏三档线性平滑阻尼（`ThermalSmoothingProfile`，EMA 滤波 + 非对称斜率限速 + 写入死区）。
  - `AudioControlling`：切换输入输出设备、读写设备音量（含 HDMI 联动策略）、控制单应用音频分流增益与静音。
  - `PowerAndSystemControlling`：防休眠断言管理、轻量硬件指标快照、蓝牙外设电量与外接卷安全推出。

## 4. 三层原生界面分层

1. **菜单栏控制中心（`MenuBarExtra`, `.window` 样式）**
   - 承载 90% 高频操作：顶部显示器亮度与主音量滑块（可展开单应用音量）、中部温控胶囊 / 防休眠 / Smart Scenes 磁贴、底部极简状态条与设置入口。
   - 弹窗关闭后自动降级采样频率至菜单栏指标所需的最低粒度。
2. **主控制台与系统设置窗口（`NavigationSplitView`）**
   - 按需打开，关闭即释放高开销视图资源；承载温控曲线可视化编辑、多显示器 DDC 能力诊断与映射、场景规则编辑、权限状态体检与开机自启配置。
3. **桌面小组件（`WidgetKit`，Phase B）**
   - 仅做低频状态一瞥（核心温度、内存压力、存储余量、电池状态）与一键场景/防休眠切换，不强塞高频实时滑块。

## 5. 特权 XPC 风扇控制安全边界（`FormaThermalHelper`）

为绝对守住硬件安全底线，风扇写入链路强制满足以下规范：

- **最小权限与最小接口**：Helper 仅通过 `SMAppService.daemon` 注册，只暴露 4 个白名单 XPC 方法：`setFanTargetRPM(fanIndex:targetRPM:withReply:)`、`restoreSystemAutoControl(withReply:)`、`heartbeat(withReply:)` 与只读状态探针 `pingStatus(withReply:)`，**严禁提供任意 SMC Key 读写接口**。
- **调用方鉴权与同签名热更新**：
  - Helper 在 `NSXPCListenerDelegate` 中基于连接 `auditToken` 校验调用方代码签名（Team ID + `com.forma.app` Bundle ID + Hardened Runtime，拒绝未签名、弱化 DYLD 标志或非本应用进程连接）。
  - Helper 启动时记录自身签名与可执行文件指纹；检测到磁盘上替换为同 Team ID、同 Bundle ID、具备完整 Hardened Runtime 且非 Release→`get-task-allow` 降级的新版二进制时，旧 Helper 自动恢复 SMC 原生自动温控并优雅自退出，由 `launchd` 拉起新版，客户端捕获重连资格后自动完成无感切换。
- **安全极值硬钳位与异步写回核验（Hard Clamping & Settle Verification）**：Helper 启动时自行从硬件读取每个风扇的真实 `F0Mn`（最低安全转速）与 `F0Mx`（最高转速），任何写入请求强制钳位至 `[F0Mn, F0Mx]`，**绝对禁止写入 `0` RPM 或低于硬件下限的值**；写入 AppleSMC 后执行异步落盘收敛回读校验（适配 Apple M4 SMC 异步写延迟，`50ms × 28` 轮询收敛）。
- **多源故障看门狗（Watchdog）**：
  - 处于非自动模式时，主 App 每 `2s` 发送一次 `heartbeat()`。
  - 触发以下任一条件时，Helper **立即自动写回 SMC 系统原生自动控制**：
    1. 连续 `5s` 未收到有效心跳；
    2. XPC 连接触发 `interruptionHandler` 或 `invalidationHandler`（主 App 崩溃或退出）；
    3. 收到系统休眠通知（`IORegisterForSystemPower`）；
    4. 温度传感器读数异常、超温阈值（硬件保护上限）或连续采样失败。
