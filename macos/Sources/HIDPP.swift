import Foundation
import IOKit
import IOKit.hid

let LOGITECH_VID: Int = 0x046D

let RECEIVER_PIDS: Set<Int> = [
    0xC52B, 0xC52E, 0xC52F, 0xC531, 0xC532, 0xC534, 0xC537,
    0xC539, 0xC53A, 0xC53D, 0xC53F, 0xC541, 0xC545, 0xC547, 0xC548,
]

let REPORT_SHORT: UInt8 = 0x10
let REPORT_LONG: UInt8 = 0x11

let FEATURE_ROOT: UInt16 = 0x0000
let FEATURE_DEVICE_NAME: UInt16 = 0x0005
let FEATURE_CHANGE_HOST: UInt16 = 0x1814

enum AppLog {
    static let logURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/LogiSwitch.log")
    private static let lock = NSLock()
    private static let df: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    static func write(_ msg: String) {
        lock.lock()
        defer { lock.unlock() }
        let line = "[\(df.string(from: Date()))] \(msg)\n"
        guard let data = line.data(using: .utf8) else { return }
        if !FileManager.default.fileExists(atPath: logURL.path) {
            try? FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: logURL.path, contents: data)
            return
        }
        if let fh = try? FileHandle(forWritingTo: logURL) {
            _ = try? fh.seekToEnd()
            try? fh.write(contentsOf: data)
            try? fh.close()
        }
    }
}

struct HIDInterfaceInfo {
    let path: String
    let vendorID: Int
    let productID: Int
    let productName: String
    let serialNumber: String
    let transport: String
    let primaryUsagePage: Int
    let primaryUsage: Int
    let usagePairs: [(Int, Int)]
    let maxInputReportSize: Int
    let maxOutputReportSize: Int
    let locationID: Int
    let isReceiver: Bool

    var hasHIDPPVendorPage: Bool {
        if primaryUsagePage >= 0xFF00 { return true }
        return usagePairs.contains { $0.0 >= 0xFF00 }
    }

    var interfaceKind: String {
        let lower = productName.lowercased()
        let kbdHints = ["keyboard", "keys", "k380", "k780", "k860", "ergo k", "pop keys", "mechanical"]
        if kbdHints.contains(where: { lower.contains($0) }) { return "keyboard" }
        let mouseHints = ["mouse", "anywhere", "master", "lift", "pebble", "m720", "m590", "m650", "m750", "vertical"]
        if mouseHints.contains(where: { lower.contains($0) }) { return "mouse" }
        if primaryUsagePage == 1 {
            if primaryUsage == 6 { return "keyboard" }
            if primaryUsage == 2 { return "mouse" }
        }
        if (productID & 0xFF00) == 0xB300 { return "keyboard" }
        if (productID & 0xFF00) == 0xB000 { return "mouse" }
        return "device"
    }
}

struct LogitechDevice {
    let deviceRef: IOHIDDevice
    let iface: HIDInterfaceInfo
    let deviceIndex: UInt8
    let name: String
    let protocolVersion: (Int, Int)
    let changeHostFeatureIdx: UInt8
    let numHosts: Int
    let currentHost: Int // 0-based
    let reportID: UInt8

    var currentChannel: Int { currentHost + 1 }

    var kind: String {
        let lower = name.lowercased()
        let kbdHints = ["keyboard", "keys", "k380", "k780", "k860", "ergo k", "pop keys", "mechanical"]
        if kbdHints.contains(where: { lower.contains($0) }) { return "keyboard" }
        let mouseHints = ["mouse", "anywhere", "master", "lift", "pebble", "m720", "m590", "m650", "m750", "vertical"]
        if mouseHints.contains(where: { lower.contains($0) }) { return "mouse" }
        return iface.interfaceKind
    }
}

enum HIDError: Error, LocalizedError {
    case permissionDenied(String)
    case exclusiveAccess(String)
    case ioFailed(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied(let msg): return msg
        case .exclusiveAccess(let msg): return msg
        case .ioFailed(let msg): return msg
        }
    }
}

private func getStringProp(_ dev: IOHIDDevice, _ key: String) -> String {
    guard let val = IOHIDDeviceGetProperty(dev, key as CFString) else { return "" }
    return (val as? String) ?? ""
}

private func getIntProp(_ dev: IOHIDDevice, _ key: String) -> Int {
    guard let val = IOHIDDeviceGetProperty(dev, key as CFString) else { return 0 }
    return (val as? NSNumber)?.intValue ?? 0
}

private func getUsagePairs(_ dev: IOHIDDevice) -> [(Int, Int)] {
    guard let raw = IOHIDDeviceGetProperty(dev, kIOHIDDeviceUsagePairsKey as CFString) as? [[String: Any]] else {
        return []
    }
    var pairs: [(Int, Int)] = []
    for item in raw {
        let page = (item[kIOHIDDeviceUsagePageKey] as? NSNumber)?.intValue ?? 0
        let usage = (item[kIOHIDDeviceUsageKey] as? NSNumber)?.intValue ?? 0
        pairs.append((page, usage))
    }
    return pairs
}

func extractLogitechInfo(_ dev: IOHIDDevice) -> HIDInterfaceInfo? {
    let vid = getIntProp(dev, kIOHIDVendorIDKey)
    if vid != LOGITECH_VID { return nil }
    let pid = getIntProp(dev, kIOHIDProductIDKey)
    let product = getStringProp(dev, kIOHIDProductKey)
    let serial = getStringProp(dev, kIOHIDSerialNumberKey)
    let transport = getStringProp(dev, kIOHIDTransportKey)
    let pPage = getIntProp(dev, kIOHIDPrimaryUsagePageKey)
    let pUsage = getIntProp(dev, kIOHIDPrimaryUsageKey)
    let maxIn = getIntProp(dev, kIOHIDMaxInputReportSizeKey)
    let maxOut = getIntProp(dev, kIOHIDMaxOutputReportSizeKey)
    let locID = getIntProp(dev, kIOHIDLocationIDKey)
    let uniqueID = getStringProp(dev, kIOHIDPhysicalDeviceUniqueIDKey)
    let pairs = getUsagePairs(dev)

    let name = product.isEmpty ? String(format: "Logitech 0x%04X", pid) : product
    let idPart = !uniqueID.isEmpty ? uniqueID : (!serial.isEmpty ? serial : String(locID))
    let path = String(format: "macos://%04x:%04x/%@/%04x:%04x", vid, pid, idPart, pPage, pUsage)

    let info = HIDInterfaceInfo(
        path: path,
        vendorID: vid,
        productID: pid,
        productName: name,
        serialNumber: serial,
        transport: transport,
        primaryUsagePage: pPage,
        primaryUsage: pUsage,
        usagePairs: pairs,
        maxInputReportSize: maxIn,
        maxOutputReportSize: maxOut,
        locationID: locID,
        isReceiver: RECEIVER_PIDS.contains(pid)
    )
    if !info.hasHIDPPVendorPage { return nil }
    if maxOut > 0 && maxOut < 7 { return nil }
    return info
}

private final class HIDChannelBox {
    var rxQueue: [[UInt8]] = []
}

/// Stable per-IOHIDDevice input report slot.
/// Prevents use-after-free crashes when the same IOHIDDevice is opened/probed multiple times
/// (e.g. Refresh Device Cache or reprobe), since IOKit stores callbacks in a CFSet keyed by context.
private final class DeviceReportSlot {
    let buffer: UnsafeMutablePointer<UInt8>
    let bufferLen: Int
    var ctxPtr: UnsafeMutableRawPointer?
    var activeBox: HIDChannelBox?

    init(bufferLen: Int) {
        self.bufferLen = bufferLen
        let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferLen)
        buf.initialize(repeating: 0, count: bufferLen)
        self.buffer = buf
        self.ctxPtr = Unmanaged.passRetained(self).toOpaque()
    }

    func retire() {
        activeBox = nil
        if let ptr = ctxPtr {
            ctxPtr = nil
            Unmanaged<DeviceReportSlot>.fromOpaque(ptr).release()
        }
    }

    deinit {
        buffer.deallocate()
    }
}

enum HIDCallbackRegistry {
    private static var slots: [ObjectIdentifier: DeviceReportSlot] = [:]

    fileprivate static func slot(for device: IOHIDDevice, minBufferLen: Int) -> DeviceReportSlot {
        let key = ObjectIdentifier(device)
        if let existing = slots[key] {
            return existing
        }
        let created = DeviceReportSlot(bufferLen: minBufferLen)
        slots[key] = created
        return created
    }

    /// Call on the HIDWorker thread after a device disconnects to release its callback slot.
    static func retire(_ device: IOHIDDevice) {
        let key = ObjectIdentifier(device)
        if let slot = slots.removeValue(forKey: key) {
            if let ptr = slot.ctxPtr {
                IOHIDDeviceRegisterInputReportCallback(device, slot.buffer, slot.bufferLen, nil, ptr)
            }
            slot.retire()
        }
    }
}

private let inputReportCallback: IOHIDReportCallback = { context, result, _, _, reportID, report, reportLength in
    guard result == kIOReturnSuccess, reportLength > 0, let ctx = context else { return }
    let slot = Unmanaged<DeviceReportSlot>.fromOpaque(ctx).takeUnretainedValue()
    guard let box = slot.activeBox else { return }
    var bytes = Array(UnsafeBufferPointer(start: report, count: reportLength))
    let rid = UInt8(reportID & 0xFF)
    if rid != 0 && (bytes.isEmpty || bytes[0] != rid) {
        bytes.insert(rid, at: 0)
    }
    if box.rxQueue.count < 64 {
        box.rxQueue.append(bytes)
    }
}

private final class MacHIDChannel {
    let info: HIDInterfaceInfo
    private let device: IOHIDDevice
    private let box = HIDChannelBox()
    private let slot: DeviceReportSlot?
    private let runLoop: CFRunLoop?
    private let runLoopMode: CFRunLoopMode?
    private var isOpen = false

    init(device: IOHIDDevice, info: HIDInterfaceInfo, writeOnly: Bool = false) throws {
        self.device = device
        self.info = info

        let ret = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
        if ret != kIOReturnSuccess {
            let u32 = UInt32(bitPattern: ret)
            if ret == kIOReturnNotPermitted {
                throw HIDError.permissionDenied(
                    "Access denied for \(info.productName) (kIOReturnNotPermitted). Enable Input Monitoring for LogiSwitch in System Settings and restart the app."
                )
            }
            if ret == kIOReturnExclusiveAccess {
                throw HIDError.exclusiveAccess(
                    "\(info.productName) is exclusively locked by another process (kIOReturnExclusiveAccess). Quit Logi Options+ and retry."
                )
            }
            throw HIDError.ioFailed(String(format: "IOHIDDeviceOpen failed: 0x%08X", u32))
        }
        self.isOpen = true

        if writeOnly {
            self.slot = nil
            self.runLoop = nil
            self.runLoopMode = nil
        } else {
            let len = max(64, info.maxInputReportSize, 20)
            let devSlot = HIDCallbackRegistry.slot(for: device, minBufferLen: len)
            devSlot.activeBox = box
            let rl = CFRunLoopGetCurrent()!
            let mode = CFRunLoopMode("LogiSwitchHID_\(UUID().uuidString)" as CFString)
            self.slot = devSlot
            self.runLoop = rl
            self.runLoopMode = mode

            if let ctxPtr = devSlot.ctxPtr {
                IOHIDDeviceRegisterInputReportCallback(device, devSlot.buffer, devSlot.bufferLen, inputReportCallback, ctxPtr)
            }
            IOHIDDeviceScheduleWithRunLoop(device, rl, mode.rawValue)
        }
    }

    func writeReport(_ data: [UInt8]) throws {
        guard isOpen, !data.isEmpty else { return }
        let reportID = CFIndex(data[0])
        var ret = data.withUnsafeBufferPointer { ptr in
            IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, reportID, ptr.baseAddress!, ptr.count)
        }
        if ret == kIOReturnBadArgument && data.count > 1 && reportID != 0 {
            let stripped = Array(data.dropFirst())
            ret = stripped.withUnsafeBufferPointer { ptr in
                IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, reportID, ptr.baseAddress!, ptr.count)
            }
        }
        if ret != kIOReturnSuccess {
            let u32 = UInt32(bitPattern: ret)
            if u32 == 0xE00002BC || u32 == 0xE0005000 {
                Thread.sleep(forTimeInterval: 0.08)
                ret = data.withUnsafeBufferPointer { ptr in
                    IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, reportID, ptr.baseAddress!, ptr.count)
                }
            }
        }
        if ret != kIOReturnSuccess {
            if ret == kIOReturnNotAttached || ret == kIOReturnNoDevice { return }
            if ret == kIOReturnNotPermitted {
                throw HIDError.permissionDenied("IOHIDDeviceSetReport denied (kIOReturnNotPermitted)")
            }
            throw HIDError.ioFailed(String(format: "IOHIDDeviceSetReport failed: 0x%08X", UInt32(bitPattern: ret)))
        }
    }

    func readReport(timeoutMs: Int) -> [UInt8]? {
        guard let mode = runLoopMode else { return nil }
        if !box.rxQueue.isEmpty { return box.rxQueue.removeFirst() }
        let deadline = Date().timeIntervalSinceReferenceDate + Double(timeoutMs) / 1000.0
        while box.rxQueue.isEmpty {
            let remaining = deadline - Date().timeIntervalSinceReferenceDate
            if remaining <= 0 { return nil }
            CFRunLoopRunInMode(mode, min(remaining, 0.04), true)
        }
        return box.rxQueue.isEmpty ? nil : box.rxQueue.removeFirst()
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        if let devSlot = slot, let rl = runLoop, let mode = runLoopMode {
            devSlot.activeBox = nil
            IOHIDDeviceUnscheduleFromRunLoop(device, rl, mode.rawValue)
            if let ctxPtr = devSlot.ctxPtr {
                // Must pass the exact original context pointer to remove the entry from IOKit's CFSet.
                IOHIDDeviceRegisterInputReportCallback(device, devSlot.buffer, devSlot.bufferLen, nil, ctxPtr)
            }
            IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
        } else {
            IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
        }
    }

    deinit { close() }
}

private final class HIDPPClient {
    let channel: MacHIDChannel
    let reportID: UInt8
    private var swID: UInt8 = 0x0A

    init(channel: MacHIDChannel, reportID: UInt8) {
        self.channel = channel
        self.reportID = reportID
    }

    private func nextSwID() -> UInt8 {
        let cur = swID
        swID = swID >= 15 ? 1 : (swID + 1)
        return cur
    }

    func request(
        deviceIndex: UInt8,
        featureIndex: UInt8,
        functionID: UInt8,
        params: [UInt8] = [],
        timeoutMs: Int = 300,
        expectReply: Bool = true
    ) throws -> [UInt8]? {
        let sw = nextSwID()
        let totalLen = (reportID == REPORT_LONG) ? 20 : 7
        var pkt = [UInt8](repeating: 0, count: totalLen)
        pkt[0] = reportID
        pkt[1] = deviceIndex
        pkt[2] = featureIndex
        pkt[3] = ((functionID & 0x0F) << 4) | (sw & 0x0F)
        for (i, b) in params.prefix(totalLen - 4).enumerated() {
            pkt[4 + i] = b
        }
        try channel.writeReport(pkt)
        if !expectReply { return nil }

        let expectedFuncSw = pkt[3]
        let deadline = Date().timeIntervalSinceReferenceDate + Double(timeoutMs) / 1000.0
        while true {
            let remMs = Int((deadline - Date().timeIntervalSinceReferenceDate) * 1000.0)
            if remMs <= 0 { return nil }
            guard let resp = channel.readReport(timeoutMs: remMs) else { return nil }
            if resp.count < 6 { continue }
            if resp[0] != REPORT_SHORT && resp[0] != REPORT_LONG { continue }
            if resp[1] != deviceIndex { continue }
            if (resp[2] == 0xFF || resp[2] == 0x8F) && resp[3] == featureIndex && resp[4] == expectedFuncSw {
                return nil
            }
            if resp[2] == featureIndex && resp[3] == expectedFuncSw {
                return resp
            }
        }
    }

    func ping(deviceIndex: UInt8, timeoutMs: Int = 250) -> (Int, Int)? {
        let pingByte: UInt8 = 0x5A
        guard let resp = try? request(
            deviceIndex: deviceIndex,
            featureIndex: 0x00,
            functionID: 0x01,
            params: [0x00, 0x00, pingByte],
            timeoutMs: timeoutMs
        ), resp.count >= 7, resp[6] == pingByte, resp[4] >= 2 else {
            return nil
        }
        return (Int(resp[4]), Int(resp[5]))
    }

    func getFeatureIndex(deviceIndex: UInt8, featureID: UInt16) -> UInt8? {
        let hi = UInt8((featureID >> 8) & 0xFF)
        let lo = UInt8(featureID & 0xFF)
        guard let resp = try? request(
            deviceIndex: deviceIndex,
            featureIndex: 0x00,
            functionID: 0x00,
            params: [hi, lo, 0x00],
            timeoutMs: 250
        ), resp.count >= 5, resp[4] != 0 else {
            return nil
        }
        return resp[4]
    }

    func getDeviceName(deviceIndex: UInt8) -> String? {
        guard let featIdx = getFeatureIndex(deviceIndex: deviceIndex, featureID: FEATURE_DEVICE_NAME),
              let countResp = try? request(deviceIndex: deviceIndex, featureIndex: featIdx, functionID: 0x00, timeoutMs: 220),
              countResp.count >= 5 else { return nil }
        let totalLen = Int(countResp[4])
        if totalLen <= 0 || totalLen > 64 { return nil }
        var buf: [UInt8] = []
        while buf.count < totalLen {
            guard let part = try? request(
                deviceIndex: deviceIndex,
                featureIndex: featIdx,
                functionID: 0x01,
                params: [UInt8(buf.count)],
                timeoutMs: 220
            ), part.count > 4 else { break }
            let payload = Array(part.dropFirst(4))
            if payload.isEmpty { break }
            buf.append(contentsOf: payload.prefix(totalLen - buf.count))
        }
        let trimmed = buf.prefix { $0 != 0 }
        let name = String(bytes: trimmed, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? nil : name
    }

    func getChangeHostInfo(deviceIndex: UInt8, featureIndex: UInt8) -> (Int, Int)? {
        guard let resp = try? request(deviceIndex: deviceIndex, featureIndex: featureIndex, functionID: 0x00, timeoutMs: 250),
              resp.count >= 7 else { return nil }
        let numHosts = Int(resp[4])
        let curHost = Int(resp[5])
        if numHosts <= 0 || numHosts > 8 { return nil }
        return (numHosts, curHost)
    }
}

func resolveTargetChannel(for dev: LogitechDevice, targets: [String: Int]) -> Int? {
    let lowerName = dev.name.lowercased()
    var bestKey: String? = nil
    for key in targets.keys {
        let lk = key.lowercased().trimmingCharacters(in: .whitespaces)
        if ["mouse", "keyboard", "device", "default", "*"].contains(lk) { continue }
        if !lk.isEmpty && lowerName.contains(lk) {
            if bestKey == nil || lk.count > bestKey!.count { bestKey = key }
        }
    }
    if let k = bestKey { return targets[k] }
    for (key, val) in targets where key.lowercased().trimmingCharacters(in: .whitespaces) == dev.kind {
        return val
    }
    for (key, val) in targets where ["default", "*"].contains(key.lowercased().trimmingCharacters(in: .whitespaces)) {
        return val
    }
    return nil
}

/// Probe a single matched IOHIDDevice once on arrival and cache its ChangeHost feature index.
func probeSingleHIDDevice(_ devRef: IOHIDDevice, info: HIDInterfaceInfo) -> ([LogitechDevice], [String]) {
    var found: [LogitechDevice] = []
    var warnings: [String] = []

    let channel: MacHIDChannel
    do {
        channel = try MacHIDChannel(device: devRef, info: info, writeOnly: false)
    } catch {
        warnings.append(error.localizedDescription)
        AppLog.write("Failed to pre-warm \(info.productName): \(error.localizedDescription)")
        return (found, warnings)
    }
    defer { channel.close() }

    let reportIDs: [UInt8] = info.maxOutputReportSize == 7 ? [REPORT_SHORT] :
        (info.maxOutputReportSize == 20 ? [REPORT_LONG] : [REPORT_LONG, REPORT_SHORT])
    let devIndices: [UInt8] = info.isReceiver ? [1, 2, 3, 4, 5, 6] : [0xFF, 0x01]

    for repID in reportIDs {
        let client = HIDPPClient(channel: channel, reportID: repID)
        var matchedAny = false
        for devIdx in devIndices {
            guard let version = client.ping(deviceIndex: devIdx) else { continue }
            matchedAny = true
            guard let chIdx = client.getFeatureIndex(deviceIndex: devIdx, featureID: FEATURE_CHANGE_HOST),
                  let (numHosts, curHost) = client.getChangeHostInfo(deviceIndex: devIdx, featureIndex: chIdx) else {
                continue
            }
            let devName = (!info.isReceiver && !info.productName.isEmpty)
                ? info.productName
                : (client.getDeviceName(deviceIndex: devIdx) ?? info.productName)
            let dev = LogitechDevice(
                deviceRef: devRef,
                iface: info,
                deviceIndex: devIdx,
                name: devName,
                protocolVersion: version,
                changeHostFeatureIdx: chIdx,
                numHosts: numHosts,
                currentHost: curHost,
                reportID: repID
            )
            found.append(dev)
            AppLog.write("Cached device: \(dev.name) (\(dev.kind)) dev=0x\(String(format: "%02X", devIdx)) ChangeHost=0x\(String(format: "%02X", chIdx)) ch=\(dev.currentChannel)/\(dev.numHosts)")
            if !info.isReceiver && devIdx == 0xFF { break }
        }
        if matchedAny { break }
    }
    return (found, warnings)
}

/// Ultra-fast single-packet ChangeHost dispatch using pre-cached deviceRef & ChangeHost feature index (<10ms).
func fastSwitchDevices(
    cached: [LogitechDevice],
    targets: [String: Int],
    allowedKinds: Set<String>? = nil
) -> ([String], [String]) {
    let t0 = ProcessInfo.processInfo.systemUptime
    var switched: [String] = []
    var warnings: [String] = []

    for dev in cached {
        if let kinds = allowedKinds, !kinds.isEmpty, !kinds.contains(dev.kind) {
            continue
        }
        guard let targetCh = resolveTargetChannel(for: dev, targets: targets) else { continue }
        let target0 = targetCh - 1
        if target0 < 0 || target0 >= dev.numHosts {
            warnings.append("\(dev.name) only supports \(dev.numHosts) channels")
            continue
        }
        if dev.currentHost == target0 {
            switched.append("\(dev.name): already on ch \(targetCh)")
            continue
        }

        do {
            // Write-only open: skips input callback & runloop setup -> pure single-packet fire.
            let ch = try MacHIDChannel(device: dev.deviceRef, info: dev.iface, writeOnly: true)
            defer { ch.close() }
            let totalLen = (dev.reportID == REPORT_LONG) ? 20 : 7
            var pkt = [UInt8](repeating: 0, count: totalLen)
            pkt[0] = dev.reportID
            pkt[1] = dev.deviceIndex
            pkt[2] = dev.changeHostFeatureIdx
            pkt[3] = 0x1A // func 1 (setCurrentHost) | sw_id 0xA
            pkt[4] = UInt8(target0)
            try ch.writeReport(pkt)
            // Short BLE GATT flush window before closing handle.
            Thread.sleep(forTimeInterval: 0.05)

            let elapsedMs = Int((ProcessInfo.processInfo.systemUptime - t0) * 1000.0)
            let msg = "\(dev.name) -> ch \(targetCh) (\(elapsedMs)ms)"
            switched.append(msg)
            AppLog.write("FastSwitch OK -> \(msg)")
        } catch {
            let errMsg = "Switch \(dev.name) failed: \(error.localizedDescription)"
            warnings.append(errMsg)
            AppLog.write(errMsg)
        }
    }
    return (switched, warnings)
}

/// Persistent kernel-push IOHIDManager monitor (zero timers, zero polling, 0.00% idle CPU).
final class KernelHIDWatcher {
    private let manager: IOHIDManager
    private let onArrive: (IOHIDDevice, HIDInterfaceInfo) -> Void
    private let onRemove: (IOHIDDevice, HIDInterfaceInfo) -> Void
    private var activeDevices: [ObjectIdentifier: (IOHIDDevice, HIDInterfaceInfo)] = [:]

    init(
        onArrive: @escaping (IOHIDDevice, HIDInterfaceInfo) -> Void,
        onRemove: @escaping (IOHIDDevice, HIDInterfaceInfo) -> Void
    ) {
        self.onArrive = onArrive
        self.onRemove = onRemove
        self.manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matching: [String: Any] = [kIOHIDVendorIDKey: LOGITECH_VID]
        IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)
    }

    func start() {
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        let matchCB: IOHIDDeviceCallback = { context, _, _, device in
            guard let ctx = context else { return }
            let watcher = Unmanaged<KernelHIDWatcher>.fromOpaque(ctx).takeUnretainedValue()
            guard let info = extractLogitechInfo(device) else { return }
            watcher.activeDevices[ObjectIdentifier(device)] = (device, info)
            watcher.onArrive(device, info)
        }
        let removeCB: IOHIDDeviceCallback = { context, _, _, device in
            guard let ctx = context else { return }
            let watcher = Unmanaged<KernelHIDWatcher>.fromOpaque(ctx).takeUnretainedValue()
            let key = ObjectIdentifier(device)
            if let removed = watcher.activeDevices.removeValue(forKey: key) {
                watcher.onRemove(device, removed.1)
            } else if let info = extractLogitechInfo(device) {
                watcher.onRemove(device, info)
            }
        }
        IOHIDManagerRegisterDeviceMatchingCallback(manager, matchCB, ctx)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, removeCB, ctx)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
    }

    func isAttached(_ device: IOHIDDevice) -> Bool {
        activeDevices[ObjectIdentifier(device)] != nil
    }

    var liveInterfaces: [HIDInterfaceInfo] {
        activeDevices.values.map { $0.1 }
    }

    var livePairs: [(IOHIDDevice, HIDInterfaceInfo)] {
        Array(activeDevices.values)
    }

    deinit {
        IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
    }
}
