<p align="center">
  <img src="assets/icon.png" alt="LogiSwitch Icon" width="96" height="96" />
</p>

<h1 align="center">LogiSwitch</h1>

<p align="center">
  <strong>Native, zero-dependency, event-driven Logitech Easy-Switch synchronizer for macOS and Windows.</strong>
</p>

<p align="center">
  <a href="https://github.com/Soloer/logi-switch/actions/workflows/ci.yml"><img src="https://github.com/Soloer/logi-switch/actions/workflows/ci.yml/badge.svg" alt="CI" /></a>
  <a href="https://github.com/Soloer/logi-switch/releases/latest"><img src="https://img.shields.io/github/v/release/Soloer/logi-switch?color=38bdf8" alt="Release" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-2dd4bf.svg" alt="MIT License" /></a>
</p>

<p align="center">
  English | <a href="README_ZH.md">简体中文</a>
</p>

Switch your Logitech MX mouse and keyboard together across machines with **a single global hotkey** or **by pressing the physical Easy-Switch channel button (`1` / `2` / `3`) on your keyboard** — completely offline, across separate networks, corporate VPNs, VLANs, or air-gapped hosts, with **0.00% idle CPU** and **zero polling timers**.

---

## Why LogiSwitch?

Logitech's official **Logi Flow** requires every computer to sit on the same LAN/subnet, open local network ports, and run heavy Logi Options+ background daemons. If your work Mac is behind a corporate VPN or isolated VLAN while your Windows PC is on another network, Flow cannot connect.

**LogiSwitch** bypasses the network entirely. It speaks **Logitech HID++ 2.0 `ChangeHost` (`0x1814`)** directly to your peripherals via OS-native HID APIs (`IOKit` on macOS, `Win32 SetupAPI/HID` on Windows):

- **Works across any network boundary** — no Wi-Fi, no LAN discovery, no open ports, no cloud account.
- **Zero-polling, 0.00% idle CPU** — pure OS kernel & hardware interrupt driven; never sends periodic RF pings that drain mouse batteries.
- **Sub-10ms pre-warmed switching** — device descriptors and `ChangeHost (0x1814)` feature indices are cached on arrival; switching fires a single raw HID++ packet.
- **Zero runtime dependencies** — no Python, no Electron, no Node.js, no .NET SDK, no Homebrew packages.
  - **macOS**: Pure Swift (`AppKit` + `IOKit` + `Carbon`), compiles via Apple's built-in `swiftc` into a ~250 KB native menu-bar app.
  - **Windows**: Pure C# 5.0 (`WinForms` + Win32 P/Invoke), compiles on-device via Windows' built-in `.NET Framework 4.x csc.exe` into a ~30 KB tray binary.
- **Mixed receivers & mismatched channels supported** — works even if your keyboard and mouse use incompatible receivers (e.g. 1st-gen MX Keys on Unifying + MX Anywhere 3S on Logi Bolt) or sit on different Easy-Switch slots.

---

## Architecture

```mermaid
flowchart LR
    subgraph macOS["macOS (Swift · IOKit + Carbon)"]
        M1["IOHIDManager Kernel Push<br/>(DeviceMatching / DeviceRemoval)"] --> M2["Pre-Warmed Cache<br/>(0x1814 Feature Index)"]
        M3["Carbon RegisterEventHotKey"] --> M2
        M2 --> M4["Single-Packet IOHIDDeviceSetReport<br/>(ChangeHost 0x1814 · <10ms)"]
    end

    subgraph Windows["Windows (C# 5.0 · Win32 HID)"]
        W1["USB Receiver 0x41 Hardware IRQ<br/>(OVERLAPPED ReadFile + WaitForMultipleObjects)"] --> W2["Pre-Warmed Cache<br/>(0x1814 Feature Index)"]
        W3["Win32 RegisterHotKey + WM_DEVICECHANGE"] --> W2
        W2 --> W4["Single-Packet WriteFile<br/>(ChangeHost 0x1814 · <10ms)"]
    end

    M4 -. "No LAN / No Wi-Fi" .- W4
```

### How Physical Keyboard Follow Works Without Polling
- **macOS (Bluetooth LE)**: Registers persistent `IOHIDManager` kernel matching/removal callbacks (without calling global `IOHIDManagerOpen`, avoiding permission errors on Apple internal HID devices). When you tap Easy-Switch on your keyboard, the BLE HID device leaves the Mac; the kernel wakes `LogiSwitch` immediately, checks a brief coalesce window (35 ms default, so turning off Bluetooth doesn't false-trigger), and fires a single pre-warmed `ChangeHost` packet to your mouse. `NSWorkspace` sleep/wake notifications prevent lid-close false triggers.
- **Windows (Unifying & Logi Bolt USB Receivers)**: Performs a safe Read-Modify-Write on HID++ 1.0 Receiver Register `0x00` (setting bit 8: Wireless Notifications) and blocks a lightweight background thread inside the OS kernel (`OVERLAPPED ReadFile` + `WaitForMultipleObjects`). When your keyboard switches hosts, the receiver firmware emits a hardware `0x41` Device Connection interrupt (`byte[4] & 0x40 != 0`), waking `LogiSwitch` immediately to switch your mouse. `WM_DEVICECHANGE` handles USB hotplug and `SystemEvents.PowerModeChanged` guards sleep/resume.

---

## Support Matrix

Any Logitech device supporting **HID++ 2.0 feature `0x1814` (`ChangeHost`)** is supported (e.g., MX Master 3 / 3S, MX Anywhere 3 / 3S, MX Vertical, Lift, M720 Triathlon, MX Keys / MX Keys S / MX Mechanical, K380 / K780 / Ergo K860).

| Feature | macOS (Bluetooth LE) | macOS (USB Receiver) | Windows (USB Receiver: Unifying / Bolt) | Windows (Bluetooth LE) |
| :--- | :---: | :---: | :---: | :---: |
| **Global Hotkey Switch** (`Ctrl+Alt+` `~`, etc.) | ✅ Supported | ✅ Supported | ✅ Supported | ✅ Supported |
| **Physical Easy-Switch Keyboard Follow** | ✅ Kernel `IOHIDManager` removal | 🚧 Planned (PR welcome) | ✅ Hardware `0x41` IRQ | 🚧 Planned (PR welcome)\* |
| **Launch at Login / Startup** | ✅ `LaunchAgent` | ✅ `LaunchAgent` | ✅ `HKCU\...\Run` | ✅ `HKCU\...\Run` |
| **Idle CPU Usage** | `0.00%` | `0.00%` | `0.00%` | `0.00%` |

> \* **Note on Windows direct Bluetooth LE**: Windows 10/11 keeps disconnected BLE HID device nodes present in `SetupDiGetClassDevs`, so `0x41` hardware disconnect interrupts are only available on Unifying / Logi Bolt USB receivers. If your keyboard connects to Windows via direct Bluetooth LE, global hotkeys still work natively; contributions adding WinRT / `CM_Register_Notification` BLE connection-state tracking are welcome (see [CONTRIBUTING.md](CONTRIBUTING.md)).

---

## Quick Start

Assume a typical 2-machine setup:
- **Channel `1`** = Windows PC
- **Channel `2`** = Mac

*(Your channels can be anything — even different numbers for mouse vs. keyboard — and are configured in `config.json`.)*

### macOS (13.0+)

**Prerequisite**: Apple Command Line Tools (`swiftc`). If not already installed, run `xcode-select --install`.

1. Clone this repository:
   ```bash
   git clone https://github.com/Soloer/logi-switch.git
   cd logi-switch
   ```
2. Build and install (copies to `/Applications/LogiSwitch.app`, creates default config, enables LaunchAgent):
   ```bash
   bash macos/install.command
   ```
   *(Or double-click `macos/install.command` in Finder.)*
3. **Grant Input Monitoring (first run only)**:
   - Open **System Settings -> Privacy & Security -> Input Monitoring** and enable **LogiSwitch**.
   - Click the `⇄` icon in the menu bar -> **Quit LogiSwitch**, then reopen `/Applications/LogiSwitch.app`.
4. Click `⇄` -> **Edit config.json** to verify the target channel (default switches to Channel `1`), then click **Reload config.json**.

### Windows (10 / 11)

**Prerequisite**: None. Uses Windows' built-in `.NET Framework 4.x` compiler (`csc.exe`) and requires **no administrator privileges**.

1. Clone or download this repository to your Windows machine.
2. Double-click `windows\install.bat`.
   - Compiles `windows\src\*.cs` directly to `%LOCALAPPDATA%\LogiSwitch\LogiSwitch.exe`.
   - Copies `windows\config.example.json` to `%LOCALAPPDATA%\LogiSwitch\config.json` (only if one does not already exist).
   - Adds startup entry under `HKCU\Software\Microsoft\Windows\CurrentVersion\Run`.
   - Launches the `⇄` tray icon.
3. Right-click the `⇄` tray icon -> **Edit config.json** to verify the target channel (default switches to Channel `2`), then click **Reload config.json**.

---

## Configuration (`config.json`)

- **macOS**: `~/Library/Application Support/LogiSwitch/config.json`
- **Windows**: `%LOCALAPPDATA%\LogiSwitch\config.json`

### Standard Example (Mac on Ch 2 -> switch to Windows on Ch 1)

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

### Asymmetric Channels / Multi-Device Example

Target resolution follows strict precedence: **longest device-name substring match** > **device kind (`mouse` / `keyboard`)** > **`default` / `*`**.

For example, if your `MX Anywhere 3S` pairs with your Windows host on Channel `3`, while your `MX Keys` pairs with Windows on Channel `1`:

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

### Supported Hotkey Tokens
- **Modifiers**: `ctrl` / `control`, `alt` / `option` / `opt`, `shift`, `cmd` / `command` / `win` / `super` / `meta`
- **Keys**: `a`–`z`, `0`–`9`, `f1`–`f20`, `grave` / `` ` `` / `~`, `tab`, `space`, `enter`, `esc`, `backspace`, `left`, `right`, `up`, `down`, `minus`, `equal`, `lbracket`, `rbracket`, `backslash`, `semicolon`, `quote`, `comma`, `period`, `slash`

---

## Troubleshooting

### macOS: `kIOReturnNotPermitted` after rebuilding
Ad-hoc code signatures (`codesign --sign -`) bind macOS TCC Input Monitoring permissions to the binary's CDHash. After recompiling from source, reset the stale TCC entry and re-enable **LogiSwitch**:

```bash
tccutil reset ListenEvent com.logiswitch.app
```

Then quit `LogiSwitch`, reopen it, and re-toggle it in **System Settings -> Privacy & Security -> Input Monitoring**.

### macOS: `kIOReturnExclusiveAccess`
Another process (typically **Logi Options+**) has opened an exclusive handle on the HID interface. Quit Logi Options+ and retry.

### Windows: Keyboard Easy-Switch follow does not trigger
1. Right-click the tray icon -> **Open LogiSwitch.log** and check whether `Enabled receiver 0x41 wireless notifications` and `IRQ 0x41:` lines appear when you press Easy-Switch.
2. Confirm your keyboard is connected via a **Logitech Unifying or Logi Bolt USB receiver** on Windows (see the Support Matrix above for direct BLE).
3. Click **Refresh Device Cache** in the tray menu once while both keyboard and mouse are active on Windows so both slots are cached.

### Windows: SmartScreen / Antivirus notice
Because `install.bat` compiles `LogiSwitch.exe` locally from plain C# source files without a paid Authenticode certificate, Windows Defender may occasionally inspect newly built executables. All source code is short, self-contained, and auditable under [`windows/src/`](windows/src/).

---

## Uninstall

- **macOS**: Run `bash macos/uninstall.command` (or double-click it in Finder).
- **Windows**: Double-click `windows\uninstall.bat` (and optionally delete `%LOCALAPPDATA%\LogiSwitch`).

---

## Repository Structure

```text
logi-switch/
├── .github/workflows/
│   ├── ci.yml                       # macOS Universal + Windows csc.exe CI
│   └── release.yml                  # Automated GitHub Releases on v* tags
├── assets/
│   ├── icon.png                     # 1024x1024 master app icon
│   └── icon.ico                     # Multi-resolution Windows icon (DIB + PNG)
├── macos/
│   ├── Sources/
│   │   ├── HIDPP.swift              # IOKit HID++ 2.0 client & KernelHIDWatcher
│   │   ├── ConfigAndHotkeys.swift   # JSON config & Carbon global hotkeys
│   │   └── main.swift               # Menu-bar app, template icon & sleep guards
│   ├── build.sh                     # Compiles native/universal .app & AppIcon.icns
│   ├── install.command              # One-step build, install & LaunchAgent setup
│   ├── uninstall.command            # Clean uninstaller
│   └── config.example.json
├── windows/
│   ├── src/
│   │   ├── AppLog.cs                # Thread-safe file logger
│   │   ├── Native.cs                # Win32 SetupAPI / HID / Kernel32 / User32 P/Invoke
│   │   ├── HidPP.cs                 # HID++ 2.0 discovery, Reg 0x00 setup & single-packet switch
│   │   ├── InterruptWatcher.cs      # Passive OVERLAPPED ReadFile 0x41 IRQ listener
│   │   ├── Config.cs                # JSON config & HKCU Run startup helper
│   │   ├── TrayApp.cs               # System tray UI, global hotkeys, hotplug & power guards
│   │   └── Program.cs               # Single-instance entry point
│   ├── install.bat                  # Zero-dependency csc.exe build, install & startup setup
│   ├── uninstall.bat                # Clean uninstaller
│   └── config.example.json
├── CONTRIBUTING.md
├── LICENSE
├── README.md
└── README_ZH.md
```

## License

Released under the [MIT License](LICENSE).
