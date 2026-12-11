# 安全策略 · Security Policy

`FORMA` 在本地执行硬件 I/O、原生媒体键监听与特权风扇控制，以下是仓库内的核心安全边界与隐私承诺。

## 1. 本地零联网与零遥测

- **零网络上报**：`FORMA` 不包含任何分析 SDK、广告框架、崩溃上传或后台联网逻辑；全部硬件读数与用户配置均仅保存在本机内存与沙盒外本地 `UserDefaults`。
- **透明系统权限**：
  - **辅助功能（Accessibility）**：仅用于独立后台线程 `.cgSessionEventTap` 接管屏幕亮度与音频媒体键；每轮按键均通过无缓存 `AXIsProcessTrusted()` 实时校验，一旦权限被撤销或应用退出即自动销毁 Tap，杜绝 `WindowServer` 全局点击阻塞。
  - **系统音频捕获（Audio Capture）**：仅在某应用被调低音量或静音时通过 macOS 原生 `CATapDescription` 按需挂载零拷贝分流；不录制、不解码、不落盘任何音频样本；恢复 `100%` 未静音、退出或休眠时立即卸载。
  - **后台登录项与特权守护进程（`SMAppService.daemon`）**：默认仅作**只读 SMC 监测**；仅在用户主动批准后注册 `FormaThermalHelper`，用于将目标风扇转速写入 AppleSMC。

## 2. 特权 XPC 守护进程（`FormaThermalHelper`）安全边界

1. **最小白名单接口**：Helper 仅暴露 4 个专用 XPC 方法（`setFanTargetRPM`、`restoreSystemAutoControl`、`heartbeat`、`pingStatus`），**不提供**任意 SMC Key 读写接口。
2. **调用方签名鉴权**：`NSXPCListenerDelegate` 通过连接 `auditToken` 严格校验调用方的 Apple Developer Team ID、`com.forma.app` Bundle Identifier 与 Hardened Runtime 标志，拒绝任何未签名、携带弱化 DYLD 标志或非授权进程的 XPC 连接；同签名热更新时自动恢复系统温控后优雅退出。
3. **硬件安全上下限钳位**：Helper 启动时直读硬件真实 `F0Mn`（最低安全转速）与 `F0Mx`（最高转速），任何外部转速请求强制钳位至 `[F0Mn, F0Mx]`，**绝对禁止停转风扇（`0 RPM`）或低于硬件最低安全转速**；写入 SMC 后执行异步落盘回读收敛校验。
4. **多源故障看门狗（Watchdog）**：处于非系统自动模式时，主应用每 `2s` 发送心跳；一旦出现连续 `5s` 心跳超时、XPC 断连 / 主应用崩溃、系统休眠（`IORegisterForSystemPower`）或传感器异常/高温红线，Helper **立即自动写回 macOS 原生 SMC 自动温控**。

## 3. 报告安全漏洞

如果你发现了涉及特权 Helper 权限校验、SMC 写入安全边界、TCC 权限看门狗或潜在提权风险的漏洞：

- **请勿直接在公开 Issue 中披露利用细节**；
- 请通过 GitHub Private Vulnerability Reporting 提交报告：  
  https://github.com/theyutang/FORMA/security/advisories/new
