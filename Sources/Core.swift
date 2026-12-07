import Foundation
import IOKit

struct Sample { let date: Date; let loadMW: Int; let inMW: Int }

enum BatState { case charging, discharging, holding }

struct Telemetry {
    var inMW = 0          // power entering the Mac from the adapter
    var loadMW = 0        // what the Mac uses
    var batMW = 0         // > 0 = into battery, < 0 = out of battery
    var lossMW = 0        // adapter loss, on top of inMW
    var adapterWatts: Int?
    var adapterVoltage: Int?   // mV
    var adapterCurrent: Int?   // mA
    var adapterName: String?
    var wireless = false
    var percent = 0
    var external = false
    var updateTime = 0
    var designMAh = 0
    var maxMAh = 0
    var nowMAh = 0
    var cycles = 0
    var designCycles = 0
    var tempC: Double?
    var voltageMV = 0
    var cells = 0
    var inVoltageMV = 0    // measured at the Mac's port
    var inCurrentMA = 0
    var date = Date()

    /// Negotiated adapter capacity in watts, if known.
    var adapterCapW: Double? {
        if let v = adapterVoltage, let c = adapterCurrent, v > 0, c > 0 { return Double(v) * Double(c) / 1_000_000 }
        if let w = adapterWatts, w > 0 { return Double(w) }
        return nil
    }
    /// Same figure as System Settings: current full-charge capacity vs. factory capacity, rounded down.
    var healthPct: Int? { designMAh > 0 && maxMAh > 0 ? maxMAh * 100 / designMAh : nil }
    var adapterRatedW: Int? { adapterWatts ?? adapterCapW.map { Int($0.rounded()) } }
    var adapterLoadPct: Int? {
        guard let cap = adapterCapW, cap > 0 else { return nil }
        return Int((Double(inMW) / 1000 / cap * 100).rounded())
    }
}

func intValue(_ v: Any?) -> Int? {
    guard let n = v as? NSNumber else { return nil }
    return Int(truncatingIfNeeded: n.int64Value)
}

func parseTelemetry(_ p: [String: Any], now: Date = Date()) -> Telemetry? {
    guard let t = p["PowerTelemetryData"] as? [String: Any], let load = intValue(t["SystemLoad"]) else { return nil }
    var r = Telemetry()
    r.date = now
    r.loadMW = load
    r.inMW = intValue(t["SystemPowerIn"]) ?? 0
    r.batMW = intValue(t["BatteryPower"]) ?? (r.inMW - load)
    r.lossMW = intValue(t["AdapterEfficiencyLoss"]) ?? 0
    r.inVoltageMV = intValue(t["SystemVoltageIn"]) ?? 0
    r.inCurrentMA = intValue(t["SystemCurrentIn"]) ?? 0
    r.percent = intValue(p["CurrentCapacity"]) ?? 0
    r.external = (p["ExternalConnected"] as? Bool) ?? false
    r.updateTime = intValue(p["UpdateTime"]) ?? 0
    r.designMAh = intValue(p["DesignCapacity"]) ?? 0
    r.maxMAh = intValue(p["AppleRawMaxCapacity"]) ?? 0
    r.nowMAh = intValue(p["AppleRawCurrentCapacity"]) ?? 0
    r.cycles = intValue(p["CycleCount"]) ?? 0
    r.designCycles = intValue(p["DesignCycleCount9C"]) ?? 0
    r.tempC = intValue(p["Temperature"]).map { Double($0) / 100 }
    r.voltageMV = intValue(p["Voltage"]) ?? 0
    r.cells = ((p["BatteryData"] as? [String: Any])?["CellVoltage"] as? [Any])?.count ?? 0
    if let a = p["AdapterDetails"] as? [String: Any] {
        r.adapterWatts = intValue(a["Watts"])
        r.adapterVoltage = intValue(a["AdapterVoltage"])
        r.adapterCurrent = intValue(a["Current"])
        r.adapterName = a["Description"] as? String
        r.wireless = (a["IsWireless"] as? Bool) ?? false
    }
    return r
}

/// Whole numbers in tenths of a watt, rounded first so the rows always add up on screen.
struct Tenths {
    let inT: Int, loadT: Int, batT: Int, lossT: Int, wallT: Int
    init(_ t: Telemetry) {
        func r(_ mw: Int) -> Int { Int((Double(mw) / 100).rounded()) }
        inT = r(t.inMW); loadT = r(t.loadMW); lossT = r(t.lossMW)
        batT = inT - loadT
        wallT = inT + lossT
    }
}

func fmt(_ tenths: Int) -> String {
    let a = abs(tenths)
    return "\(a / 10).\(a % 10)"
}

/// Overlay live SMC readings (watts) on the slower ioreg snapshot. Battery power follows from the identity load = in - battery.
func applyLive(_ base: Telemetry, loadW: Double, inW: Double?, now: Date) -> Telemetry {
    var r = base
    r.date = now
    r.loadMW = max(0, Int((loadW * 1000).rounded()))
    r.inMW = base.external ? max(0, Int(((inW ?? Double(base.inMW) / 1000) * 1000).rounded())) : 0
    r.batMW = r.inMW - r.loadMW
    return r
}

struct Forecast {
    enum Kind { case toFull, toEmpty }
    let kind: Kind
    let minutes: Int
    let watts: Double   // average power the estimate is based on
}

/// Time to 0% or 100% from the percentage the user sees, the full-charge capacity and the average battery power.
/// A Li-ion cell is about 3.8 V nominal; MacBooks have 3 cells (11.4 V), which gives the pack's real watt-hours.
/// Charging slows down near 100%, so "to full" is an optimistic estimate.
func estimateTime(percent: Int, maxMAh: Int, cells: Int, avgBatMW: Int, state: BatState) -> Forecast? {
    guard maxMAh > 0 else { return nil }
    let fullWh = Double(maxMAh) * Double(cells > 0 ? cells : 3) * 3.8 / 1000
    switch state {
    case .discharging where avgBatMW < -100:
        let w = Double(-avgBatMW) / 1000
        return Forecast(kind: .toEmpty, minutes: Int((Double(percent) / 100 * fullWh / w * 60).rounded()), watts: w)
    case .charging where avgBatMW > 100 && percent < 100:
        let w = Double(avgBatMW) / 1000
        return Forecast(kind: .toFull, minutes: Int((Double(100 - percent) / 100 * fullWh / w * 60).rounded()), watts: w)
    default:
        return nil
    }
}

func fmtDuration(_ minutes: Int) -> String {
    if minutes >= 24 * 60 { return "понад 24 год" }
    if minutes < 60 { return "\(max(minutes, 1)) хв" }
    return "\(minutes / 60) год \(minutes % 60) хв"
}

/// Average battery power (input minus load, mW) over the last `window` seconds, counting only samples since `since`
/// (the last plug/unplug). With no such samples, the latest instantaneous value is used.
func averageBattery(history: [Sample], now: Date, since: Date, window: TimeInterval, fallback: Int) -> Int {
    let from = max(now.addingTimeInterval(-window), since)
    let xs = history.filter { $0.date >= from }
    return xs.isEmpty ? fallback : xs.map { $0.inMW - $0.loadMW }.reduce(0, +) / xs.count
}

struct ClipItem: Identifiable, Equatable, Codable {
    var id = UUID()
    var text: String
    var date: Date
    var appName: String? = nil      // where it was copied from
    var appPath: String? = nil      // bundle path, used to load the app icon when shown
}

/// Newest first, no duplicates (a repeated text moves to the top), blank or huge texts are ignored.
func addClip(_ list: [ClipItem], text: String, now: Date, limit: Int = 20, maxChars: Int = 20_000, appName: String? = nil, appPath: String? = nil) -> [ClipItem] {
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.count <= maxChars else { return list }
    var out = list.filter { $0.text != text }
    out.insert(ClipItem(text: text, date: now, appName: appName, appPath: appPath), at: 0)
    return Array(out.prefix(limit))
}

/// Search in the clipboard window: case-insensitive match in the text or the app name.
func filterClips(_ list: [ClipItem], query: String) -> [ClipItem] {
    let q = query.trimmingCharacters(in: .whitespaces)
    guard !q.isEmpty else { return list }
    return list.filter { $0.text.localizedCaseInsensitiveContains(q) || ($0.appName?.localizedCaseInsensitiveContains(q) ?? false) }
}

/// One-line preview: whitespace and line breaks collapsed, cut with an ellipsis.
func clipPreview(_ s: String, max: Int = 90) -> String {
    let one = s.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    return one.count > max ? String(one.prefix(max)) + "…" : one
}

/// A global keyboard shortcut: macOS virtual key code plus Carbon modifier mask.
struct Shortcut: Codable, Equatable {
    var key: UInt32
    var mods: UInt32
}
let modCmd: UInt32 = 256, modShift: UInt32 = 512, modOpt: UInt32 = 2048, modCtrl: UInt32 = 4096

/// A global shortcut must not steal ordinary typing or the standard editing keys: Cmd+C, Cmd+V, Option+S and the like are refused.
/// Valid: two of Command/Option/Control, Command+Shift (for example Cmd+Shift+V), or any single modifier with an F key.
func isValidShortcut(_ s: Shortcut) -> Bool {
    let main = [modCmd, modOpt, modCtrl].filter { s.mods & $0 != 0 }.count
    let fKeys: Set<UInt32> = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
    if main == 0 { return false }
    if fKeys.contains(s.key) { return true }
    return main >= 2 || (s.mods & modCmd != 0 && s.mods & modShift != 0)
}

func keyName(_ code: UInt32) -> String {
    let t: [UInt32: String] = [0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E",
        15: "R", 16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0",
        30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 36: "↩", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/",
        45: "N", 46: "M", 47: ".", 48: "⇥", 49: "Space", 50: "`", 51: "⌫", 123: "←", 124: "→", 125: "↓", 126: "↑",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12"]
    return t[code] ?? "key \(code)"
}

/// "⌃⌥⇧⌘V" in the order macOS shows modifiers.
func shortcutText(_ s: Shortcut) -> String {
    (s.mods & modCtrl != 0 ? "⌃" : "") + (s.mods & modOpt != 0 ? "⌥" : "") + (s.mods & modShift != 0 ? "⇧" : "") + (s.mods & modCmd != 0 ? "⌘" : "") + keyName(s.key)
}

struct CPUTicks { var busy: UInt64; var total: UInt64 }

/// CPU usage in percent between two tick snapshots, nil if no time passed.
func cpuPercent(prev: CPUTicks, now: CPUTicks) -> Double? {
    let dt = now.total &- prev.total
    guard dt > 0, now.busy >= prev.busy else { return nil }
    return min(100, Double(now.busy - prev.busy) / Double(dt) * 100)
}

func nextState(prev: BatState, batMW: Int) -> BatState {
    switch prev {
    case .charging where batMW >= 150: return .charging
    case .discharging where batMW <= -150: return .discharging
    default:
        if batMW > 300 { return .charging }
        if batMW < -300 { return .discharging }
        return .holding
    }
}

final class BatteryReader {
    private let service: io_service_t
    private var port: IONotificationPortRef?
    private var note: io_object_t = 0
    var onChange: (() -> Void)?

    init() {
        service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
    }

    var available: Bool { service != 0 }

    func read() -> Telemetry? {
        guard service != 0 else { return nil }
        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let dict = props?.takeRetainedValue() as? [String: Any] else { return nil }
        return parseTelemetry(dict)
    }

    /// A single cheap key read, so plugging in or unplugging can be noticed every second.
    func externalConnected() -> Bool? {
        guard service != 0 else { return nil }
        guard let v = IORegistryEntryCreateCFProperty(service, "ExternalConnected" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else { return nil }
        return v as? Bool
    }

    func startNotifications() {
        guard service != 0, port == nil else { return }
        port = IONotificationPortCreate(kIOMainPortDefault)
        IONotificationPortSetDispatchQueue(port, DispatchQueue.main)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOServiceAddInterestNotification(port, service, kIOGeneralInterest, { refcon, _, _, _ in
            guard let refcon else { return }
            Unmanaged<BatteryReader>.fromOpaque(refcon).takeUnretainedValue().onChange?()
        }, ctx, &note)
    }
}

// MARK: DDC/CI packets

/// DDC/CI "set VCP feature" packet: length, opcode 0x03, code, 16-bit value, checksum.
/// `source` is the I2C sub-address the packet is sent from (0x51 is the standard one, LG's vendor commands use 0x50);
/// the checksum starts from the destination address 0x6E XOR the source.
func ddcSetPacket(code: UInt8, value: UInt16, source: UInt8 = 0x51) -> [UInt8] {
    var pkt: [UInt8] = [0x84, 0x03, code, UInt8(value >> 8), UInt8(value & 0xFF)]
    pkt.append(pkt.reduce(UInt8(0x6E) ^ source, ^))
    return pkt
}

// MARK: monitor input

/// Input ports a monitor lists in its DDC capabilities string: `... 60(11 12 0F 10) ...` are standard VCP 0x60 values.
func parseCapsInputs(_ caps: String) -> [Int] {
    guard let r = caps.range(of: #"\b60\(([0-9A-Fa-f ]*)\)"#, options: .regularExpression) else { return [] }
    let inner = caps[r].dropFirst(3).dropLast()
    return inner.split(separator: " ").compactMap { Int($0, radix: 16) }
}

/// Short name of a standard VCP 0x60 input value.
func monitorInputName(_ v: Int) -> String {
    switch v {
    case 0x0F: return "DP 1"
    case 0x10: return "DP 2"
    case 0x11: return "HDMI 1"
    case 0x12: return "HDMI 2"
    case 0x1B: return "USB-C"
    default: return "вхід \(v)"
    }
}

/// LG vendor value (VCP 0xF4) that selects the given standard input; nil if unknown. 0x10 is deliberately absent: the WK95U lists
/// a second DisplayPort in its capabilities but has none (HDMI x2, one DisplayPort, headphone out), so no button for it.
/// The standard input write (VCP 0x60) is ignored by LG, and so is the standard read (it answers a fixed value whatever is plugged in).
func lgInputValue(_ v: Int) -> UInt16? {
    switch v {
    case 0x11: return 0x90
    case 0x12: return 0x91
    case 0x0F: return 0xD0
    default: return nil
    }
}
