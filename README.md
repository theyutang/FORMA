<div align="center">

# FORMA

**原生态、轻量、零模拟的 macOS 统一硬件控制中心**

[![Version](https://img.shields.io/badge/Version-0.2.1-green.svg)](#版本与更新日志)
[![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg)](./LICENSE)
[![Platform: macOS 15+](https://img.shields.io/badge/macOS-15.0%2B%20%7C%2026%2B%20Liquid%20Glass-black.svg)](#技术栈与系统要求)
[![Swift 6](https://img.shields.io/badge/Swift-6.0%20Strict%20Concurrency-F05138.svg)](#技术栈与系统要求)

</div>

---

`FORMA` 使用纯原生 **Swift 6 + SwiftUI + AppKit** 构建，把外接显示器硬件调光、CoreAudio 与单应用混音、AppleSMC 风扇温控、防休眠与系统指标、以及跨模块 **Smart Scenes** 场景联动收进一个克制轻量的菜单栏控制中心。

> **核心原则**：只做真实硬件可调通、可验证的能力——绝不用虚假滑块或默认观感遮罩伪装硬件控制；不支持的能力会经动态能力矩阵自动隐藏或明确标注降级原因。

---

## 界面预览

> 以下截图均采用脱敏演示数据渲染自真实 SwiftUI 视图组件。

<table>
  <tr>
    <td width="34%" valign="top" align="center">
      <strong>菜单栏控制中心</strong><br/><br/>
      <img src="./docs/images/popover-control-center.png" alt="FORMA 菜单栏控制中心" width="280"/>
    </td>
    <td width="66%" valign="top" align="center">
      <strong>主控制台 · 菜单栏多指标 & 外观定制</strong><br/><br/>
      <img src="./docs/images/console-menubar-metrics.png" alt="FORMA 菜单栏多指标与外观定制" width="560"/>
      <br/><br/>
      <strong>主控制台 · AppleSMC 温控与特权风扇控制</strong><br/><br/>
      <img src="./docs/images/console-thermal-curve.png" alt="FORMA 温控与风扇控制" width="560"/>
    </td>
  </tr>
</table>

---

## 核心特性

### 显示器硬件控制（`FormaDisplay`）
- **真硬件 DDC/CI 控制**：基于 Apple Silicon `IOAVService`（`DCPAVServiceProxy`）直接读写外接显示器亮度（`0x10`）、硬件音量（`0x62`）、静音（`0x8D`）与输入源（`0x60`）。
- **原生媒体键接管与桌面 OSD**：独立后台 `CFRunLoop` 线程上的 `.cgSessionEventTap` 拦截亮度与音量按键，配合实时无缓存 `AXIsProcessTrusted()` 权限看门狗，断权即自毁，杜绝全局点击假死；桌面悬浮调节条（OSD）采用随系统深浅色与高对比度模式自适应的原生单色样式。
- **反回弹并发控制与可选超暗模式**：拖拽节流 + 释放后防回弹锁；默认纯硬件调节，设置中可选开启 `0%` 硬件背光下探后的软件超暗遮罩。

### 音频与单应用独立混音（`FormaAudio`）
- **纯事件驱动 CoreAudio 管理**：快速切换输出/输入设备并记忆每台设备的独立音量，支持无输入设备边界、行序稳定与防停流闪烁。
- **HDMI 音量桥接**：外接 HDMI 音频输出自动桥接至对应显示器 DDC `0x62`/`0x8D`，切入未记忆 HDMI 设备时仅作只读同步，不越权改写显示器音量。
- **原生零锁单应用音量（`CATapDescription`）**：应用维持 `100%` 未静音时零 Tap 挂载、零 CPU 开销；仅在衰减或静音时按需挂载，支持蓝牙 AVRCP 7-bit 节流与一键复位。

### 温度监控与特权风扇控制（`FormaThermal` + `FormaThermalHelper`）
- **AppleSMC + IOHID 实时遥测**：汇总展示 `CPU` / `GPU` / `SoC` / `SSD` 温度及风扇真实转速范围 `[F0Mn, F0Mx]`，支持「核心均温（默认）」与「核心峰值」两种控速口径。
- **特权 XPC 隔离与硬件死线**：默认纯只读安全启动；主动调速强制经 `SMAppService.daemon` 独立特权 Helper 执行（调用方 `auditToken` 签名校验、严格钳位至硬件 `[F0Mn, F0Mx]` 绝不停转、`5s` 心跳/断连/休眠/高温看门狗自动回退系统自动温控）。
- **四键快切与平滑/定速策略**：支持「系统自动」「积极散热 / 高负载开发两档预设」「自定义曲线（支持单调约束、回落迟滞与 `105°C` 应急满速红线）」以及「固定转速（立即切达 + 50 RPM 步进）」；预设切换采用两阶段渐进滑行与三档线性滤波，避免转速抽风。

### 系统看板、外设与防休眠（`FormaSystem`）
- **轻量性能指标**：Apple Silicon P-Core / E-Core 分簇占用率、内存压力与实时网络上下行速率（支持顶部菜单栏 9 种指标、3 套零抖动等宽外观方案）。
- **防休眠断言与外设工具**：基于 `IOPMAssertion` 管理整机/显示器防休眠（支持按定时或前台应用联动）；按需读取蓝牙设备电量、安全推出外接磁盘卷、查看监听端口。

### Smart Scenes 跨模块自动化（`FormaAutomation`）
- **事件驱动触发器**：外接屏插拔、定时计划、系统热压力跃迁、特定应用启停与手动一键切换。
- **无损回滚与透明执行报告**：记录动作前多域硬件状态并支持一键恢复；针对降级或跳过的动作如实汇报原因，绝不静默伪造成功。

---

## 模块架构

所有业务模块仅单向依赖 `FormaCore` 暴露的协议、能力矩阵与 `FormaEventBus`，模块间零直接耦合：

```text
FORMA/
├── FORMA.xcodeproj/                 # 原生 Xcode 工程（引用顶层 SwiftPM Package）
├── Package.swift                    # SwiftPM 工程与 7 个 Swift Testing 测试目标
├── Sources/
│   ├── FormaCore/                   # 领域模型、能力探测协议、事件流、结构化日志
│   ├── FormaUI/                     # 设计系统、菜单栏控制面板、主控制台、设置页
│   ├── FormaDisplay/                # IOAVService DDC/CI、热键接管与 Liquid Glass OSD
│   ├── FormaThermal/                # AppleSMC 采集、曲线/阻尼模型、XPC 客户端
│   ├── FormaAudio/                  # CoreAudio、HDMI DDC 桥接、CATap 单应用混音
│   ├── FormaSystem/                 # P/E 核监控、IOPMAssertion、蓝牙与存储工具
│   ├── FormaAutomation/             # Smart Scenes 规则存储、执行引擎与快照回滚
│   └── FormaApp/                    # 应用生命周期、MenuBarExtra、窗口管理
├── Helper/FormaThermalHelper/       # SMAppService 特权 XPC 风扇控制守护进程
├── LaunchDaemons/                   # 守护进程 LaunchDaemon 描述文件
├── Scripts/                         # Dev 与 Signed Release 打包安装脚本
├── Tests/                           # 对应 7 个模块的单元测试与回归套件
└── docs/ARCHITECTURE.md             # 详细系统架构与 XPC 安全边界说明
```

更多模块协议、生命周期约定与 XPC 鉴权细节，请参阅 [docs/ARCHITECTURE.md](./docs/ARCHITECTURE.md)。

---

## 技术栈与系统要求

- **系统要求**：macOS 15.0 Sequoia 及以上（在 macOS 26 / Tahoe 及以上自动渐进启用原生 Liquid Glass 材质），支持标准 `⌘,` 快捷键打开控制台与设置。
- **硬件支持**：Apple Silicon Mac（支持 Intel/Universal 扩展；无电池、无风扇、无音频输入或不支持 DDC 的机型/显示器将自动降级或隐藏对应模块）
- **工具链**：Swift 6.0+ / Xcode（含 Swift Testing，不依赖任何第三方网络或 UI 库）

---

## 编译、测试与运行

### 1. 运行全量单元测试（SwiftPM）

```bash
swift test --disable-xctest
```

### 2. 快速构建本地开发包（无需配置特权 Helper）

```bash
./Scripts/build-dev-app.sh
open .build/FORMA.app
```

> 本地开发包可完整体验显示器 DDC/CI、CoreAudio/CATap、系统监控、Smart Scenes 及**只读**温度/风扇监控。

### 3. 构建签名 Release 版并启用主动风扇控制（需 Apple Development 证书与 Xcode）

```bash
./Scripts/install-release-app.sh
```

脚本会自动检索本机 keychain 中的 `Apple Development` 签名证书与对应 Team ID，通过 `xcodebuild` 编译签名版 `FORMA.app`（含嵌入式 `FormaThermalHelper` 守护进程）并安装至 `/Applications/FORMA.app`。安装后在「设置 → 温控」点击注册并在系统「登录项与扩展」中批准即可解锁主动调速。

---

## 许可协议与品牌保护 · License & Brand Notice

本项目源码采用 **[GNU General Public License v3.0 (GPLv3)](./LICENSE)** 开源发布。

- **开源传染性（Copyleft）**：任何基于、修改、衍生或重打包本仓库源码（全部或部分）并对外分发二进制产物的项目，**必须**同样在 GPLv3 协议下完整公开全部衍生代码（含任何新增或修改的界面、XPC Helper、构建脚本与适配层）。
- **App Store 上架不兼容声明**：由于 Apple App Store 的分发行条款与 DRM 限制同 GPLv3 第 6 条不兼容，**禁止将本项目源码或其衍生作品封装后发布至 Mac App Store**（原版权人明确授予的额外书面授权除外）。
- **品牌名称与视觉资产保留（GPLv3 §7 附加条款）**：`LICENSE` 中的源码授权**不包含**对项目名称 **`FORMA`**、菜单栏四宫格 Bento 品牌标志（`MenuBarBrandIcon`）以及应用图标（`Resources/AppIcon.icns`）的商标或商业复用授权。任何第三方公开衍生/分发版本**必须修改应用名称、Bundle Identifier 与应用图标**，不得以 `FORMA` 或“官方版/马甲版”名义上架、分发或误导用户。

如发现闭源商用、换皮马甲包或未履行 GPLv3 源码公开义务的分发行为，版权人保留依据 GPLv3 终止授权并依法维权的权利。更多安全说明请查看 [SECURITY.md](./SECURITY.md)。

---

## 版本与更新日志

### `v0.2.1`（2026-12-25）

- **热键零 IPC 与多屏亮度键路由**：`.cgSessionEventTap` 回调内彻底移除同步 CoreAudio 查询，改为纯内存锁缓存 + 后台队列节流自愈；预缓存左上角原点 `CGDisplayBounds`，亮度键按鼠标所在屏幕精准路由，位于内置屏时自动放行给 macOS 原生，双外接屏不再仅控首台。
- **HDMI 亮度拖动防音频风暴**：`FormaAudio` 按 `displayID` 缓存音频字段指纹，外接屏刷新去重广播，彻底消除拖动亮度滑块引发的音频子系统重建与闪烁；锁定 HDMI 切换记忆策略（绝不写 `0x8D` 静音寄存器，仅在记忆开启、已有记忆且当前未静音时按 `> 0.015` 死区恢复 `0x62`）。
- **多风扇安全回退与 XPC 取消加固**：特权 Helper 改为独立写入队列与共享收敛轮询，双风扇部分失败时尽力回退全部风扇并汇总报错、保障看门狗心跳不被慢写入饿死；XPC 客户端支持调用方 `Task` 取消即时返回（含发出前拦截），默认超时放宽至 `8s` 覆盖极端双风扇回滚窗口。
- **滑块盾牌、探测取消与两阶段启停**：`FormaAppState` 收口全部 16 处异步快照回写统一经过防回弹盾牌，切设备与静音操作补齐代际/取消保护，能力探测与强制重探共享取消槽；排队切温控不再闪现被放弃的中间态，无风扇/未探测完机型不再误报缺失助手权限；应用改为两阶段并发启动（4 硬件模块先并发、自动化基线后启动）与 `1.80s` 优先级退出清理窗口，去除启动路径裸 `try?` 吞错。
- **温控预设主键解耦**：引入稳定英文主键 `ThermalPresetID` 并统一 `ThermalControlMode.displayName`、场景存储迁移与执行器/曲线编辑器归一化，兼容旧中文名与历史静音预设自动回落系统自动，避免展示层漏出原始内部 ID。

### `v0.2.0`（2026-12-12）

- **音频与键盘按键协同修复**：在蓝牙音箱与外接 HDMI 显示器之间切换默认输出设备时，自动校验系统默认输出音频类型并实时重算热键监听条件，解决切回 HDMI 音频后键盘音量键失灵的问题。
- **桌面 OSD 与控制台 HIG 对齐**：
  - 桌面悬浮亮度/音量条改为随系统明暗与高对比度自适应的 macOS 原生黑白单色样式。
  - 修复控制台详情页横向溢出及 `ScrollView` 布局循环跳动问题，统一全卡片对齐与开关排版。
  - 接入 `⌘,` 打开设置窗口、确认框支持 `Esc` 取消，技术诊断参数收敛进默认折叠区，全界面文案通俗化整理。
- **温控面板精简**：移除与原生自动控温高度重合的「静音均衡」预设（历史场景或请求自动无感回落系统自动），菜单栏弹窗精简为「自动 / 积极 / 高载 / 定速」四键，温控读数卡片标签统一为 `CPU` / `GPU` / `SoC` / `SSD`。

### `v0.1.0`（2026-12-11）

- 首个 GPLv3 公开版本：包含显示硬件 DDC/CI、CoreAudio 与 `CATapDescription` 单应用调音、AppleSMC 只读与特权 XPC 风扇曲线控制、系统多指标顶栏监控及 Smart Scenes 跨模块场景引擎。
