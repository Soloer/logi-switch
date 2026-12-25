import AppKit
import Foundation
import IOKit.hid

final class HIDWorker {
    private var thread: Thread?
    private let cond = NSCondition()
    private var queue: [() -> Void] = []

    func start() {
        let t = Thread { [weak self] in
            guard let self = self else { return }
            while true {
                self.cond.lock()
                while self.queue.isEmpty {
                    self.cond.wait()
                }
                let task = self.queue.removeFirst()
                self.cond.unlock()
                task()
            }
        }
        t.name = "LogiSwitchHIDWorker"
        t.start()
        self.thread = t
    }

    func async(_ block: @escaping () -> Void) {
        cond.lock()
        queue.append(block)
        cond.signal()
        cond.unlock()
    }
}

final class LaunchAgentHelper {
    static let label = "com.logiswitch.app"

    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static var isEnabled: Bool {
        FileManager.default.fileExists(atPath: plistURL.path)
    }

    static func setEnabled(_ enabled: Bool) {
        let url = plistURL
        if !enabled {
            try? FileManager.default.removeItem(at: url)
            return
        }
        let execPath = Bundle.main.executablePath ?? ProcessInfo.processInfo.arguments[0]
        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": [execPath],
            "RunAtLoad": true,
            "KeepAlive": false,
            "ProcessType": "Interactive",
        ]
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
            try? data.write(to: url, options: .atomic)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var config = SwitchConfig.loadOrCreate()
    private var hotkeyMgr: CarbonHotkeyManager!
    private var hidWatcher: KernelHIDWatcher!
    private let worker = HIDWorker()

    private var permissionGranted = false
    private var isSleeping = false
    private var lastManualSwitchMono: TimeInterval = -1e9

    // Pre-warmed device cache keyed by HID device ObjectIdentifier -> [LogitechDevice]
    private var cachedByRef: [ObjectIdentifier: [LogitechDevice]] = [:]
    private var lastStatusLine: String = "Ready (Kernel Event-Driven)"

    func applicationDidFinishLaunching(_ notification: Notification) {
        worker.start()
        AppLog.write("=== LogiSwitch macOS started (pid=\(ProcessInfo.processInfo.processIdentifier), kernel event-driven, zero timers) ===")

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let btn = statusItem.button {
            btn.image = makeMenuBarIcon()
            btn.imagePosition = .imageOnly
            btn.toolTip = "LogiSwitch — Event-Driven Logitech HID++ Switcher"
        }

        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        // Native macOS sleep/wake notifications prevent false triggers during lid-close or sleep.
        let wsnc = NSWorkspace.shared.notificationCenter
        wsnc.addObserver(self, selector: #selector(onWillSleep), name: NSWorkspace.willSleepNotification, object: nil)
        wsnc.addObserver(self, selector: #selector(onDidWake), name: NSWorkspace.didWakeNotification, object: nil)

        hotkeyMgr = CarbonHotkeyManager { [weak self] expr, targets in
            self?.handleHotkeyTrigger(expr: expr, targets: targets)
        }
        hotkeyMgr.register(hotkeys: config.hotkeys)

        let access = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)
        permissionGranted = (access == kIOHIDAccessTypeGranted)
        AppLog.write("Input Monitoring permission: \(permissionGranted ? "GRANTED" : "NOT_GRANTED(\(access.rawValue))")")
        if !permissionGranted {
            IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
            lastStatusLine = "Grant Input Monitoring and restart"
        }

        // Pure kernel-push IOHIDManager callbacks — zero timers, 0.00% idle CPU.
        hidWatcher = KernelHIDWatcher(
            onArrive: { [weak self] devRef, info in
                self?.handleDeviceArrived(devRef: devRef, info: info)
            },
            onRemove: { [weak self] devRef, info in
                self?.handleDeviceRemoved(devRef: devRef, info: info)
            }
        )
        hidWatcher.start()
    }

    @objc private func onWillSleep() {
        isSleeping = true
        AppLog.write("System going to sleep -> pausing follow triggers")
    }

    @objc private func onDidWake() {
        AppLog.write("System woke -> resuming follow triggers in 3.5s")
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self] in
            self?.isSleeping = false
        }
    }

    private func handleDeviceArrived(devRef: IOHIDDevice, info: HIDInterfaceInfo) {
        AppLog.write("Kernel event [arrived]: \(info.productName) (\(info.interfaceKind))")
        guard permissionGranted else { return }
        scheduleArrivalProbe(devRef: devRef, info: info, attempt: 0)
    }

    /// Bounded arrival-handshake retries (0.15s -> 0.65s -> 1.5s) in case BLE GATT descriptors
    /// are still settling on reconnect. Purely event-triggered, zero background polling.
    private func scheduleArrivalProbe(devRef: IOHIDDevice, info: HIDInterfaceInfo, attempt: Int) {
        let delays: [TimeInterval] = [0.15, 0.65, 1.50]
        guard attempt < delays.count else { return }
        let key = ObjectIdentifier(devRef)
        DispatchQueue.main.asyncAfter(deadline: .now() + delays[attempt]) { [weak self] in
            guard let self = self else { return }
            guard self.hidWatcher.isAttached(devRef) else { return }
            if attempt > 0, let existing = self.cachedByRef[key], !existing.isEmpty { return }
            self.worker.async {
                let (devs, warns) = probeSingleHIDDevice(devRef, info: info)
                DispatchQueue.main.async {
                    guard self.hidWatcher.isAttached(devRef) else { return }
                    if !devs.isEmpty {
                        self.cachedByRef[key] = devs
                        self.lastStatusLine = "Ready (\(self.allCachedDevices.count) cached)"
                    } else if let w = warns.first {
                        self.lastStatusLine = w
                    } else if attempt + 1 < delays.count {
                        AppLog.write("Arrival probe retry #\(attempt + 1) scheduled for \(info.productName)")
                        self.scheduleArrivalProbe(devRef: devRef, info: info, attempt: attempt + 1)
                    }
                }
            }
        }
    }

    private func handleDeviceRemoved(devRef: IOHIDDevice, info: HIDInterfaceInfo) {
        let key = ObjectIdentifier(devRef)
        cachedByRef.removeValue(forKey: key)
        worker.async {
            HIDCallbackRegistry.retire(devRef)
        }
        AppLog.write("Kernel event [removed]: \(info.productName) (\(info.interfaceKind))")

        guard config.followKeyboard.enabled, permissionGranted, !isSleeping else { return }
        guard info.interfaceKind == "keyboard" else { return }

        let now = ProcessInfo.processInfo.systemUptime
        if (now - lastManualSwitchMono) < Double(max(config.cooldownMs, 1200)) / 1000.0 {
            return
        }

        // Tiny coalesce window (default 35ms): if Bluetooth itself was toggled off, mouse removal arrives within ~5ms.
        let coalesceSec = Double(min(max(config.followKeyboard.confirmMs, 20), 500)) / 1000.0
        DispatchQueue.main.asyncAfter(deadline: .now() + coalesceSec) { [weak self] in
            guard let self = self, !self.isSleeping else { return }
            let stillHasKeyboard = self.hidWatcher.liveInterfaces.contains { $0.interfaceKind == "keyboard" }
            if stillHasKeyboard { return }

            let mouseCandidates = self.allCachedDevices.filter { $0.kind == "mouse" }
            if mouseCandidates.isEmpty {
                let liveHasMouse = self.hidWatcher.liveInterfaces.contains { $0.interfaceKind == "mouse" || $0.isReceiver }
                if !liveHasMouse {
                    AppLog.write("Mouse also disconnected (Bluetooth likely turned off), skipping follow")
                    return
                }
                self.reprobeAndSwitch(
                    targets: self.config.followKeyboard.target,
                    allowedKinds: ["mouse"],
                    reason: "keyboard \(info.productName) left"
                )
                return
            }

            AppLog.write("Follow triggered: \(info.productName) left host -> switching mouse \(self.config.followKeyboard.target)")
            self.lastManualSwitchMono = ProcessInfo.processInfo.systemUptime
            self.performFastSwitch(
                snapshot: mouseCandidates,
                targets: self.config.followKeyboard.target,
                allowedKinds: ["mouse"],
                reason: "keyboard \(info.productName) left"
            )
        }
    }

    private var allCachedDevices: [LogitechDevice] {
        cachedByRef.values.flatMap { $0 }
    }

    private func handleHotkeyTrigger(expr: String, targets: [String: Int]) {
        let now = ProcessInfo.processInfo.systemUptime
        if (now - lastManualSwitchMono) < Double(config.cooldownMs) / 1000.0 { return }
        lastManualSwitchMono = now

        let snapshot = allCachedDevices
        if snapshot.isEmpty {
            reprobeAndSwitch(targets: targets, allowedKinds: nil, reason: "hotkey \(expr)")
        } else {
            performFastSwitch(snapshot: snapshot, targets: targets, allowedKinds: nil, reason: "hotkey \(expr)")
        }
    }

    private func performFastSwitch(
        snapshot: [LogitechDevice],
        targets: [String: Int],
        allowedKinds: Set<String>?,
        reason: String
    ) {
        lastStatusLine = "Switching (\(reason))..."
        worker.async {
            let (switched, warnings) = fastSwitchDevices(cached: snapshot, targets: targets, allowedKinds: allowedKinds)
            DispatchQueue.main.async {
                if !switched.isEmpty {
                    self.lastStatusLine = "Switched: " + switched.joined(separator: " | ")
                } else if let w = warnings.first {
                    self.lastStatusLine = "Warn: \(w)"
                } else {
                    self.lastStatusLine = "No matching online device"
                }
            }
        }
    }

    private func reprobeAndSwitch(targets: [String: Int], allowedKinds: Set<String>?, reason: String) {
        let pairs = hidWatcher.livePairs
        lastStatusLine = "Probing & switching (\(reason))..."
        worker.async {
            var discovered: [LogitechDevice] = []
            for (ref, info) in pairs {
                let (devs, _) = probeSingleHIDDevice(ref, info: info)
                discovered.append(contentsOf: devs)
            }
            let (switched, warnings) = fastSwitchDevices(cached: discovered, targets: targets, allowedKinds: allowedKinds)
            DispatchQueue.main.async {
                if !switched.isEmpty {
                    self.lastStatusLine = "Switched: " + switched.joined(separator: " | ")
                } else if let w = warnings.first {
                    self.lastStatusLine = "Warn: \(w)"
                } else {
                    self.lastStatusLine = "No matching online device"
                }
            }
        }
    }

    private func refreshAllCachedAsync() {
        let pairs = hidWatcher.livePairs
        worker.async {
            var newMap: [ObjectIdentifier: [LogitechDevice]] = [:]
            var allWarnings: [String] = []
            for (ref, info) in pairs {
                let (devs, warns) = probeSingleHIDDevice(ref, info: info)
                if !devs.isEmpty { newMap[ObjectIdentifier(ref)] = devs }
                allWarnings.append(contentsOf: warns)
            }
            DispatchQueue.main.async {
                var filtered: [ObjectIdentifier: [LogitechDevice]] = [:]
                for (k, devs) in newMap {
                    if let first = devs.first, self.hidWatcher.isAttached(first.deviceRef) {
                        filtered[k] = devs
                    }
                }
                self.cachedByRef = filtered
                let count = self.allCachedDevices.count
                if count > 0 {
                    self.lastStatusLine = "Ready (\(count) cached)"
                } else if let w = allWarnings.first {
                    self.lastStatusLine = w
                } else {
                    self.lastStatusLine = "No Logitech devices on this host"
                }
            }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let access = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)
        permissionGranted = (access == kIOHIDAccessTypeGranted)

        let titleItem = NSMenuItem(title: "LogiSwitch (Kernel Event-Driven)", action: nil, keyEquivalent: "")
        titleItem.isEnabled = false
        menu.addItem(titleItem)

        let statusLineItem = NSMenuItem(title: "Status: \(lastStatusLine)", action: nil, keyEquivalent: "")
        statusLineItem.isEnabled = false
        menu.addItem(statusLineItem)

        if !permissionGranted {
            let permItem = NSMenuItem(
                title: "⚠ Grant Input Monitoring Permission...",
                action: #selector(onOpenInputMonitoring),
                keyEquivalent: ""
            )
            permItem.target = self
            menu.addItem(permItem)
        }

        menu.addItem(.separator())

        let devs = allCachedDevices
        if devs.isEmpty {
            let emptyItem = NSMenuItem(title: "Devices: (waiting or click Refresh)", action: nil, keyEquivalent: "")
            emptyItem.isEnabled = false
            menu.addItem(emptyItem)
        } else {
            for dev in devs {
                let item = NSMenuItem(
                    title: "• \(dev.name)  [Ch \(dev.currentChannel)/\(dev.numHosts) · Cached]",
                    action: nil,
                    keyEquivalent: ""
                )
                item.isEnabled = false
                menu.addItem(item)
            }
        }

        menu.addItem(.separator())

        let firstHotkey = config.hotkeys.keys.sorted().first ?? "ctrl+alt+grave"
        let switchItem = NSMenuItem(
            title: "Switch Now (\(firstHotkey))",
            action: #selector(onSwitchNow),
            keyEquivalent: ""
        )
        switchItem.target = self
        menu.addItem(switchItem)

        let refreshItem = NSMenuItem(title: "Refresh Device Cache", action: #selector(onRefresh), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        menu.addItem(.separator())

        let followItem = NSMenuItem(
            title: "Follow Keyboard Easy-Switch",
            action: #selector(onToggleFollowKeyboard),
            keyEquivalent: ""
        )
        followItem.target = self
        followItem.state = config.followKeyboard.enabled ? .on : .off
        menu.addItem(followItem)

        let launchItem = NSMenuItem(
            title: "Launch at Login",
            action: #selector(onToggleLaunchAtLogin),
            keyEquivalent: ""
        )
        launchItem.target = self
        launchItem.state = LaunchAgentHelper.isEnabled ? .on : .off
        menu.addItem(launchItem)

        menu.addItem(.separator())

        let editCfgItem = NSMenuItem(title: "Edit config.json", action: #selector(onOpenConfig), keyEquivalent: "")
        editCfgItem.target = self
        menu.addItem(editCfgItem)

        let reloadCfgItem = NSMenuItem(title: "Reload config.json", action: #selector(onReloadConfig), keyEquivalent: "")
        reloadCfgItem.target = self
        menu.addItem(reloadCfgItem)

        let openLogItem = NSMenuItem(title: "Open LogiSwitch.log", action: #selector(onOpenLog), keyEquivalent: "")
        openLogItem.target = self
        menu.addItem(openLogItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit LogiSwitch", action: #selector(onQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    @objc private func onSwitchNow() {
        let targets = config.hotkeys.values.first ?? ["mouse": 1, "keyboard": 1]
        lastManualSwitchMono = ProcessInfo.processInfo.systemUptime
        let snapshot = allCachedDevices
        if snapshot.isEmpty {
            reprobeAndSwitch(targets: targets, allowedKinds: nil, reason: "menu-click")
        } else {
            performFastSwitch(snapshot: snapshot, targets: targets, allowedKinds: nil, reason: "menu-click")
        }
    }

    @objc private func onRefresh() { refreshAllCachedAsync() }

    @objc private func onToggleFollowKeyboard() {
        config.followKeyboard.enabled.toggle()
        config.save()
    }

    @objc private func onToggleLaunchAtLogin() {
        LaunchAgentHelper.setEnabled(!LaunchAgentHelper.isEnabled)
    }

    @objc private func onOpenConfig() {
        _ = SwitchConfig.loadOrCreate()
        NSWorkspace.shared.open(SwitchConfig.configURL)
    }

    @objc private func onReloadConfig() {
        config = SwitchConfig.loadOrCreate()
        hotkeyMgr.register(hotkeys: config.hotkeys)
        lastStatusLine = "Reloaded config.json"
    }

    @objc private func onOpenLog() {
        AppLog.write("Opened log file")
        NSWorkspace.shared.open(AppLog.logURL)
    }

    @objc private func onOpenInputMonitoring() {
        IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func onQuit() { NSApplication.shared.terminate(nil) }

    /// Crisp 18x18pt Retina template icon (auto-adapts to macOS Light & Dark menu bar).
    private func makeMenuBarIcon() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: false) { _ in
            NSColor.black.setStroke()
            NSColor.black.setFill()

            // Upper arrow (->)
            let top = NSBezierPath()
            top.lineWidth = 1.65
            top.lineCapStyle = .round
            top.lineJoinStyle = .round
            top.move(to: NSPoint(x: 2.5, y: 12.2))
            top.line(to: NSPoint(x: 15.2, y: 12.2))
            top.move(to: NSPoint(x: 12.2, y: 15.0))
            top.line(to: NSPoint(x: 15.2, y: 12.2))
            top.line(to: NSPoint(x: 12.2, y: 9.4))
            top.stroke()

            // Lower arrow (<-)
            let bot = NSBezierPath()
            bot.lineWidth = 1.65
            bot.lineCapStyle = .round
            bot.lineJoinStyle = .round
            bot.move(to: NSPoint(x: 15.5, y: 5.8))
            bot.line(to: NSPoint(x: 2.8, y: 5.8))
            bot.move(to: NSPoint(x: 5.8, y: 8.6))
            bot.line(to: NSPoint(x: 2.8, y: 5.8))
            bot.line(to: NSPoint(x: 5.8, y: 3.0))
            bot.stroke()

            return true
        }
        img.isTemplate = true
        return img
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
