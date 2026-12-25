import Foundation
import Carbon

struct FollowKeyboardConfig: Codable {
    var enabled: Bool
    var target: [String: Int]
    var confirmMs: Int

    enum CodingKeys: String, CodingKey {
        case enabled
        case target
        case confirmMs = "confirm_ms"
    }

    init(enabled: Bool = true, target: [String: Int] = ["mouse": 1], confirmMs: Int = 35) {
        self.enabled = enabled
        self.target = target
        self.confirmMs = confirmMs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? true
        self.target = (try? c.decode([String: Int].self, forKey: .target)) ?? ["mouse": 1]
        self.confirmMs = (try? c.decode(Int.self, forKey: .confirmMs)) ?? 35
    }
}

struct SwitchConfig: Codable {
    var hotkeys: [String: [String: Int]]
    var followKeyboard: FollowKeyboardConfig
    var cooldownMs: Int

    enum CodingKeys: String, CodingKey {
        case hotkeys
        case followKeyboard = "follow_keyboard"
        case cooldownMs = "cooldown_ms"
    }

    init(hotkeys: [String: [String: Int]], followKeyboard: FollowKeyboardConfig, cooldownMs: Int) {
        self.hotkeys = hotkeys
        self.followKeyboard = followKeyboard
        self.cooldownMs = cooldownMs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.hotkeys = (try? c.decode([String: [String: Int]].self, forKey: .hotkeys)) ?? [:]
        self.followKeyboard = (try? c.decode(FollowKeyboardConfig.self, forKey: .followKeyboard)) ?? FollowKeyboardConfig()
        self.cooldownMs = max(100, (try? c.decode(Int.self, forKey: .cooldownMs)) ?? 900)
    }

    static func defaultMac() -> SwitchConfig {
        return SwitchConfig(
            hotkeys: [
                "ctrl+alt+grave": ["mouse": 1, "keyboard": 1],
                "ctrl+alt+1": ["mouse": 1, "keyboard": 1],
            ],
            followKeyboard: FollowKeyboardConfig(
                enabled: true,
                target: ["mouse": 1],
                confirmMs: 35
            ),
            cooldownMs: 900
        )
    }

    static var configURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport.appendingPathComponent("LogiSwitch", isDirectory: true).appendingPathComponent("config.json")
    }

    static func loadOrCreate() -> SwitchConfig {
        let url = configURL
        if let data = try? Data(contentsOf: url),
           let cfg = try? JSONDecoder().decode(SwitchConfig.self, from: data) {
            return cfg
        }
        let cfg = defaultMac()
        cfg.save()
        return cfg
    }

    func save() {
        let url = SwitchConfig.configURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(self) {
            try? data.write(to: url, options: .atomic)
        }
    }
}

private let CARBON_KEYCODES: [String: UInt32] = [
    "a": 0x00, "s": 0x01, "d": 0x02, "f": 0x03, "h": 0x04, "g": 0x05,
    "z": 0x06, "x": 0x07, "c": 0x08, "v": 0x09, "b": 0x0B, "q": 0x0C,
    "w": 0x0D, "e": 0x0E, "r": 0x0F, "y": 0x10, "t": 0x11,
    "1": 0x12, "2": 0x13, "3": 0x14, "4": 0x15, "6": 0x16, "5": 0x17,
    "equal": 0x18, "=": 0x18, "9": 0x19, "7": 0x1A, "minus": 0x1B, "-": 0x1B,
    "8": 0x1C, "0": 0x1D, "rbracket": 0x1E, "]": 0x1E, "o": 0x1F, "u": 0x20,
    "lbracket": 0x21, "[": 0x21, "i": 0x22, "p": 0x23, "enter": 0x24, "return": 0x24,
    "l": 0x25, "j": 0x26, "quote": 0x27, "'": 0x27, "k": 0x28, "semicolon": 0x29, ";": 0x29,
    "backslash": 0x2A, "\\": 0x2A, "comma": 0x2B, ",": 0x2B, "slash": 0x2C, "/": 0x2C,
    "n": 0x2D, "m": 0x2E, "period": 0x2F, ".": 0x2F,
    "tab": 0x30, "space": 0x31, "grave": 0x32, "`": 0x32, "~": 0x32, "tilde": 0x32,
    "backspace": 0x33, "esc": 0x35, "escape": 0x35,
    "f1": 0x7A, "f2": 0x78, "f3": 0x63, "f4": 0x76, "f5": 0x60, "f6": 0x61,
    "f7": 0x62, "f8": 0x64, "f9": 0x65, "f10": 0x6D, "f11": 0x67, "f12": 0x6F,
    "f13": 0x69, "f14": 0x6B, "f15": 0x71, "f16": 0x6A, "f17": 0x40, "f18": 0x4F,
    "f19": 0x50, "f20": 0x5A,
    "left": 0x7B, "right": 0x7C, "down": 0x7D, "up": 0x7E,
]

final class CarbonHotkeyManager {
    private var hotKeyRefs: [EventHotKeyRef] = []
    private var idToBinding: [UInt32: (String, [String: Int])] = [:]
    private var handlerRef: EventHandlerRef?
    private let onTrigger: (String, [String: Int]) -> Void

    init(onTrigger: @escaping (String, [String: Int]) -> Void) {
        self.onTrigger = onTrigger
        installHandler()
    }

    private func installHandler() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let cb: EventHandlerUPP = { _, eventRef, userData in
            guard let eventRef = eventRef, let userData = userData else { return noErr }
            let mgr = Unmanaged<CarbonHotkeyManager>.fromOpaque(userData).takeUnretainedValue()
            var hkID = EventHotKeyID()
            let status = GetEventParameter(
                eventRef,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hkID
            )
            if status == noErr, let binding = mgr.idToBinding[hkID.id] {
                mgr.onTrigger(binding.0, binding.1)
            }
            return noErr
        }
        InstallEventHandler(GetApplicationEventTarget(), cb, 1, &eventType, selfPtr, &handlerRef)
    }

    func unregisterAll() {
        for ref in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        idToBinding.removeAll()
    }

    func register(hotkeys: [String: [String: Int]]) {
        unregisterAll()
        var nextID: UInt32 = 1
        let sig: OSType = 0x4C475357 // 'LGSW'
        for (expr, targets) in hotkeys {
            guard let (keyCode, modifiers) = parseCarbonHotkey(expr) else { continue }
            var ref: EventHotKeyRef?
            let hkID = EventHotKeyID(signature: sig, id: nextID)
            let status = RegisterEventHotKey(keyCode, modifiers, hkID, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let validRef = ref {
                hotKeyRefs.append(validRef)
                idToBinding[nextID] = (expr, targets)
                nextID += 1
            }
        }
    }

    private func parseCarbonHotkey(_ expr: String) -> (UInt32, UInt32)? {
        let tokens = expr.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        var mods: UInt32 = 0
        var keyCode: UInt32? = nil
        for tok in tokens {
            switch tok {
            case "ctrl", "control": mods |= UInt32(controlKey)
            case "alt", "option", "opt": mods |= UInt32(optionKey)
            case "shift": mods |= UInt32(shiftKey)
            case "cmd", "command", "super", "win", "meta": mods |= UInt32(cmdKey)
            default:
                if let code = CARBON_KEYCODES[tok] {
                    keyCode = code
                } else {
                    return nil
                }
            }
        }
        guard let k = keyCode else { return nil }
        return (k, mods)
    }

    deinit {
        unregisterAll()
        if let h = handlerRef {
            RemoveEventHandler(h)
        }
    }
}
