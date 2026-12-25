<p align="center">
  <img src="assets/icon.png" alt="LogiSwitch Icon" width="96" height="96" />
</p>

<h1 align="center">LogiSwitch</h1>

<p align="center">
  <strong>原生、零依赖、事件驱动的罗技 Easy-Switch 键鼠联动切换工具（支持 macOS 与 Windows）。</strong>
</p>

<p align="center">
  <a href="https://github.com/Soloer/logi-switch/actions/workflows/ci.yml"><img src="https://github.com/Soloer/logi-switch/actions/workflows/ci.yml/badge.svg" alt="CI" /></a>
  <a href="https://github.com/Soloer/logi-switch/releases/latest"><img src="https://img.shields.io/github/v/release/Soloer/logi-switch?color=38bdf8" alt="Release" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-2dd4bf.svg" alt="MIT License" /></a>
</p>

<p align="center">
  <a href="README.md">English</a> | 简体中文
</p>

无需同一局域网、无需 Wi-Fi、无需 Logi Options+ / Logi Flow——只需**一个全局快捷键**，或直接按键盘上的 **Easy-Switch 实体频道键（`1` / `2` / `3`）**，即可让罗技 MX 键盘和鼠标瞬间联动切换主机。全程 **0.00% 空闲 CPU 占用、零定时器轮询**。

---

## 为什么做 LogiSwitch？

官方的 **Logi Flow** 要求两台电脑处于同一局域网/子网、开放本地通信端口，并常驻体积庞大的 Logi Options+ 后台服务。一旦你的办公 Mac 连着公司 VPN 或隔离 VLAN，而另一台 Windows 主机在别的网络里，Flow 就会彻底失灵。

**LogiSwitch** 完全不走网络，直接通过操作系统原生 HID 接口（macOS `IOKit` / Windows `Win32 SetupAPI & HID`）向设备发送 **罗技 HID++ 2.0 `ChangeHost` (`0x1814`)** 硬件指令：

- **真正跨局域网 / 跨 VPN / 断网可用** — 零网络流量、零端口占用、无需登录账号。
- **极致事件驱动，0.00% 空闲 CPU** — 彻底消灭后台定时器与周期性 RF 轮询，不额外消耗鼠标电量。
- **<10ms 预热瞬切** — 设备接入时自动探测并缓存 `ChangeHost (0x1814)` 特性索引与报告长度，切换时只发一帧原始报文。
- **零外部运行时依赖** — 不需要 Python、Electron、Node.js、.NET SDK 或任何第三方库：
  - **macOS**：纯 Swift（`AppKit` + `IOKit` + `Carbon`），调用系统自带 `swiftc` 编译为约 250 KB 的原生菜单栏程序。
  - **Windows**：纯 C# 5.0（`WinForms` + Win32 P/Invoke），直接调用 Windows 内置 `.NET Framework 4.x csc.exe` 编译为约 30 KB 的托盘程序。
- **兼容混搭接收器与不对称频道号** — 即使键盘和鼠标使用不兼容的接收器（如初代 MX Keys 用 Unifying + MX Anywhere 3S 用 Logi Bolt），或两端绑定的频道号不同，也能精确映射切换。

---

## 架构原理

```mermaid
flowchart LR
    subgraph macOS["macOS (Swift · IOKit + Carbon)"]
        M1["IOHIDManager 内核回调<br/>(DeviceMatching / DeviceRemoval)"] --> M2["设备预热缓存<br/>(0x1814 特性索引)"]
        M3["Carbon RegisterEventHotKey"] --> M2
        M2 --> M4["单报文 IOHIDDeviceSetReport<br/>(ChangeHost 0x1814 · <10ms)"]
    end

    subgraph Windows["Windows (C# 5.0 · Win32 HID)"]
        W1["USB 接收器 0x41 硬件中断<br/>(OVERLAPPED ReadFile + WaitForMultipleObjects)"] --> W2["设备预热缓存<br/>(0x1814 特性索引)"]
        W3["Win32 RegisterHotKey + WM_DEVICECHANGE"] --> W2
        W2 --> W4["单报文 WriteFile<br/>(ChangeHost 0x1814 · <10ms)"]
    end

    M4 -. "零网络 / 跨局域网" .- W4
```

### 如何做到“零轮询”监听实体频道键？
- **macOS（蓝牙直连）**：常驻注册 `IOHIDManager` 内核设备接入/移除回调（刻意不调用全局 `IOHIDManagerOpen`，避免在苹果内置 HID 设备上触发权限报错）。当你按下键盘 Easy-Switch 切走时，蓝牙 HID 设备立即从 macOS 断开，内核实时唤醒 `LogiSwitch`；经过极短防误触合并窗口（默认 35ms，防止直接关闭系统蓝牙时误触发）后，立刻向已预热的鼠标直发单帧 `ChangeHost` 指令。同时监听 `NSWorkspace` 休眠/唤醒通知，防止合盖误切。
- **Windows（Unifying / Logi Bolt USB 接收器）**：对接收器 HID++ 1.0 寄存器 `0x00` 执行安全的“读-改-写”开启无线状态通知位（Bit 8），并让监听线程通过 `OVERLAPPED ReadFile` + `WaitForMultipleObjects` 深度休眠在操作系统内核中。当你按键盘切走时，接收器硬件主动推送 `0x41` Device Connection 中断报文（`byte[4] & 0x40 != 0`），零延迟唤醒 `LogiSwitch` 切换鼠标；同时通过 `WM_DEVICECHANGE` 支持 USB 热插拔，通过 `SystemEvents.PowerModeChanged` 防止休眠误触发。

---

## 支持矩阵

支持所有实现 **HID++ 2.0 `ChangeHost` (`0x1814`)** 协议的罗技多设备键鼠（如 MX Master 3 / 3S、MX Anywhere 3 / 3S、MX Vertical、Lift、M720 Triathlon、MX Keys / MX Keys S / MX Mechanical、K380 / K780 / Ergo K860 等）。

| 功能 | macOS（蓝牙直连 BLE） | macOS（USB 接收器） | Windows（USB 接收器：Unifying / Bolt） | Windows（蓝牙直连 BLE） |
| :--- | :---: | :---: | :---: | :---: |
| **全局快捷键一键双切**（如 `Ctrl+Alt+~`） | ✅ 支持 | ✅ 支持 | ✅ 支持 | ✅ 支持 |
| **按键盘 Easy-Switch 实体键，鼠标自动跟随** | ✅ 内核 `IOHIDManager` 事件 | 🚧 规划中（欢迎 PR） | ✅ 接收器 `0x41` 硬件中断 | 🚧 规划中（欢迎 PR）\* |
| **开机自动启动** | ✅ `LaunchAgent` | ✅ `LaunchAgent` | ✅ `HKCU\...\Run` | ✅ `HKCU\...\Run` |
| **空闲 CPU 占用** | `0.00%` | `0.00%` | `0.00%` | `0.00%` |

> \* **关于 Windows 蓝牙直连说明**：Windows 10/11 即使在蓝牙键盘切走后，仍会将 BLE HID 设备节点保留在 `SetupDiGetClassDevs` 中，因此硬件级 `0x41` 断连中断仅适用于 Unifying / Logi Bolt USB 接收器。如果 Windows 端键盘走蓝牙直连，全局快捷键依然可正常秒切；欢迎社区贡献基于 WinRT / `CM_Register_Notification` 的 Windows BLE 断连监听（见 [CONTRIBUTING.md](CONTRIBUTING.md)）。

---

## 快速安装

假设常见双机通道规划如下：
- **通道 `1`** = Windows 电脑
- **通道 `2`** = Mac 电脑

*（你的通道号可以是任意组合，甚至键盘和鼠标不同频道号，改一下 `config.json` 即可。）*

### macOS（13.0 及以上）

**前提**：已安装 Apple Command Line Tools（`swiftc`）；若未安装请先在终端执行 `xcode-select --install`。

1. 克隆仓库：
   ```bash
   git clone https://github.com/Soloer/logi-switch.git
   cd logi-switch
   ```
2. 一键编译并安装（编译原生 App、安装到 `/Applications/LogiSwitch.app`、初始化配置并开启开机自启）：
   ```bash
   bash macos/install.command
   ```
   *（或在访达中直接双击 `macos/install.command`。）*
3. **首次授权「输入监控」**：
   - 前往 **系统设置 -> 隐私与安全性 -> 输入监控**，勾选 **LogiSwitch**。
   - 点击屏幕右上角菜单栏 `⇄` 图标 -> **Quit LogiSwitch**，再从「应用程序」重新打开一次即可生效。
4. 点击 `⇄` -> **Edit config.json** 核对目标通道号（默认切到通道 `1`），修改后点击 **Reload config.json** 立即生效。

### Windows（10 / 11）

**前提**：无任何依赖！直接调用 Windows 自带的 `.NET Framework 4.x` 编译器（`csc.exe`），**不需要管理员权限**。

1. 克隆或下载本仓库到 Windows 电脑。
2. 双击运行 `windows\install.bat`：
   - 自动将 `windows\src\*.cs` 编译为 `%LOCALAPPDATA%\LogiSwitch\LogiSwitch.exe`。
   - 若尚无配置文件，自动复制 `windows\config.example.json` 为 `config.json`（升级覆盖安装不会冲掉已有配置）。
   - 写入当前用户开机自启（`HKCU\Software\Microsoft\Windows\CurrentVersion\Run`）并启动托盘图标 `⇄`。
3. 右键点击右下角托盘 `⇄` 图标 -> **Edit config.json** 核对目标通道号（默认切到通道 `2`），保存后点击 **Reload config.json**。

---

## 配置文件说明（`config.json`）

- **macOS**：`~/Library/Application Support/LogiSwitch/config.json`
- **Windows**：`%LOCALAPPDATA%\LogiSwitch\config.json`

### 标准配置示例（Mac 在通道 2 -> 切往通道 1 的 Windows）

```json
{
  "hotkeys": {
    "ctrl+alt+grave": {
      "mouse": 1,
      "keyboard": 1
    },
    "ctrl+alt+1": {
      "mouse": 1,
      "keyboard": 1
    }
  },
  "follow_keyboard": {
    "enabled": true,
    "target": {
      "mouse": 1
    },
    "confirm_ms": 35
  },
  "cooldown_ms": 900
}
```

### 不对称通道号 / 按设备名精确匹配示例

目标通道匹配优先级：**最长设备名子串匹配** > **设备类型（`mouse` / `keyboard`）** > **`default` / `*`**。

例如你的 `MX Anywhere 3S` 绑在 Windows 的通道 `3`，而 `MX Keys` 绑在 Windows 的通道 `1`：

```json
{
  "hotkeys": {
    "ctrl+alt+grave": {
      "anywhere": 3,
      "mx keys": 1
    }
  },
  "follow_keyboard": {
    "enabled": true,
    "target": {
      "anywhere": 3
    },
    "confirm_ms": 35
  },
  "cooldown_ms": 900
}
```

### 支持的快捷键名称
- **修饰键**：`ctrl` / `control`、`alt` / `option` / `opt`、`shift`、`cmd` / `command` / `win` / `super` / `meta`
- **主键**：`a`–`z`、`0`–`9`、`f1`–`f20`、`grave` / `` ` `` / `~`、`tab`、`space`、`enter`、`esc`、`backspace`、`left`、`right`、`up`、`down`、`minus`、`equal`、`lbracket`、`rbracket`、`backslash`、`semicolon`、`quote`、`comma`、`period`、`slash`

---

## 常见问题排查

### macOS：重新编译安装后报错 `kIOReturnNotPermitted`
本地自签名（`codesign --sign -`）会将 macOS TCC「输入监控」权限绑定到二进制的 CDHash。如果你修改源码并重新编译，请先清除旧 TCC 记录后重新勾选 **LogiSwitch**：

```bash
tccutil reset ListenEvent com.logiswitch.app
```

然后退出并重新打开 `LogiSwitch`，在 **系统设置 -> 隐私与安全性 -> 输入监控** 中重新开启即可。

### macOS：提示 `kIOReturnExclusiveAccess`
其他程序（通常是 **Logi Options+**）独占打开了该设备的 HID 接口，退出 Logi Options+ 后重试即可。

### Windows：按键盘 Easy-Switch 实体键时鼠标没有跟随
1. 右键托盘 `⇄` -> **Open LogiSwitch.log**，查看日志中是否有 `Enabled receiver 0x41 wireless notifications` 以及按键切换时是否出现 `IRQ 0x41:` 记录。
2. 确认 Windows 端键盘连接在 **Unifying 或 Logi Bolt USB 接收器**上（直连蓝牙见上方支持矩阵）。
3. 当键鼠都处于 Windows 端在线状态时，点一次托盘菜单里的 **Refresh Device Cache** 确保设备槽位已被预热缓存。

### Windows：杀毒软件 / SmartScreen 提示
由于 `install.bat` 是直接在本机用微软自带的 `csc.exe` 源码编译生成未购买商业签名的 `.exe`，部分安全软件可能会首次扫描。全部 Windows 源码均在 [`windows/src/`](windows/src/) 下完全公开，简短易审计。

---

## 卸载方式

- **macOS**：运行 `bash macos/uninstall.command`（或在访达中双击）。
- **Windows**：双击 `windows\uninstall.bat`（如需彻底清理配置与日志，可手动删除 `%LOCALAPPDATA%\LogiSwitch`）。

---

## 开源协议

基于 [MIT License](LICENSE) 开源。
