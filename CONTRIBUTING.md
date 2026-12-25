# Contributing to LogiSwitch

Thanks for considering contributing to **LogiSwitch**!

## Design Principles

Please keep pull requests aligned with these four core rules:

1. **Zero External Dependencies**
   - **macOS** must build cleanly with Apple's built-in `swiftc` and system frameworks (`AppKit`, `IOKit`, `Carbon`) — no CocoaPods, Carthage, or third-party Swift packages.
   - **Windows** must build cleanly with Windows' built-in `.NET Framework 4.x` compiler (`C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe`) — no NuGet packages or `.NET SDK` requirement.

2. **Zero Polling Timers**
   - Avoid background `Timer` loops or periodic HID++ RF pings. Use kernel callbacks, overlapped I/O interrupts, or OS device/power notifications so idle CPU remains `0.00%` and wireless battery life is unaffected.

3. **Strict C# 5.0 Compatibility on Windows**
   - Because Windows ships the C# 5.0 compiler inside `.NET Framework 4.x`, **all files in `windows/src/` must stick to C# 5.0 syntax**.
   - Avoid C# 6+ features:
     - No interpolated strings (`$"..."`) — use `string.Format(...)`
     - No null-conditional operators (`?.` / `?[]`)
     - No `nameof(...)`
     - No expression-bodied members (`=>` methods/properties)
     - No inline `out` variable declarations (`out int x`) — declare `int x;` beforehand
     - No `using static`
   - Keep `.bat` scripts pure ASCII with CRLF (`\r\n`) line endings and avoid `^` line continuations inside quoted commands.

4. **macOS Swift 6 & IOKit Safety**
   - Verify builds with `bash macos/build.sh` and `codesign --verify --deep --strict macos/LogiSwitch.app`.
   - Do **not** call global `IOHIDManagerOpen` on the watcher manager (it fails with `kIOReturnUnsupported` on Apple internal HID interfaces); schedule callbacks on the RunLoop and open only matched Logitech `IOHIDDevice` references.
   - Pin raw input-report buffers with `UnsafeMutablePointer<UInt8>.allocate` / `.deallocate()` rather than passing ephemeral Swift arrays to `IOHIDDeviceRegisterInputReportCallback`.
   - Check `kIOHIDDeviceUsagePairsKey` in addition to `kIOHIDPrimaryUsagePageKey`, as macOS Bluetooth LE HID devices often expose `0xFF43:0x0202` only inside usage pairs.

## High-Impact Contribution Ideas

- **Windows Direct Bluetooth LE Keyboard Follow**: Detecting BLE keyboard disconnect events on Windows 10/11 (e.g., via `CM_Register_Notification` / `DEVPKEY_Device_IsConnected` or WinRT `BluetoothLEDevice.ConnectionStatusChanged`) without requiring a USB receiver.
- **macOS USB Receiver `0x41` Interrupt Follow**: Listening for HID++ 1.0 `0x41` Device Connection reports on Logitech Unifying / Bolt receivers plugged into macOS via `IOHIDDeviceRegisterInputReportCallback` on the 7-byte short-report interface.
- **Linux Port**: Native `hidraw` + `udev` / `0x41` daemon with X11/Wayland hotkey integration.
- **Multi-Host Quick Switch Menu**: Displaying per-host channel switch entries (Ch 1 / Ch 2 / Ch 3) directly inside the tray/menu-bar dropdown.

## Submitting Changes

1. Fork the repository and create a feature branch.
2. Test on real Logitech HID++ 2.0 hardware when modifying protocol or OS HID layers.
3. Ensure no personal hostnames, serial numbers, or local paths are included in configs or comments.
4. Open a pull request describing your hardware setup (OS version, device models, connection transport) and test results.
