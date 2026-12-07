import Foundation

var failed = 0
func check(_ ok: Bool, _ msg: String) { if !ok { failed += 1; print("FAIL: \(msg)") } else { print("ok:   \(msg)") } }

// Real values captured on this Mac on 2026-12-02 (plugged in, battery covering the gap).
let real: [String: Any] = [
    "ExternalConnected": true, "CurrentCapacity": 100, "UpdateTime": 1796200977,
    "PowerTelemetryData": ["SystemPowerIn": 17419, "SystemLoad": 19142, "BatteryPower": -1723, "AdapterEfficiencyLoss": 626],
    "AdapterDetails": ["Watts": 20, "AdapterVoltage": 12000, "Current": 1670, "Description": "pd charger", "IsWireless": false],
]
let t = parseTelemetry(real)!
check(t.batMW == -1723, "negative battery power parsed from signed int")
let u = parseTelemetry(["PowerTelemetryData": ["SystemLoad": 19142, "SystemPowerIn": 17419, "BatteryPower": NSNumber(value: UInt64(18446744073709549893))]])!
check(u.batMW == -1723, "ioreg-style unsigned 64-bit pattern also becomes -1723")
let d = Tenths(t)
check(d.inT == 174 && d.loadT == 191 && d.batT == -17 && d.lossT == 6, "tenths: in 17.4, load 19.1, battery -1.7, loss 0.6")
check(d.inT - d.loadT == d.batT, "rows add up after rounding")
check(fmt(d.loadT) == "19.1" && fmt(-17) == "1.7" && fmt(100) == "10.0", "formatting keeps one decimal")
check(t.adapterRatedW == 20 && t.adapterLoadPct == 87, "adapter 20 W, load 87%")
check(nextState(prev: .holding, batMW: -1723) == .discharging, "discharging detected")
check(nextState(prev: .discharging, batMW: -200) == .discharging, "hysteresis keeps discharging at -200 mW")
check(nextState(prev: .discharging, batMW: -100) == .holding, "leaves discharging below 150 mW")
check(nextState(prev: .holding, batMW: 1620) == .charging, "charging detected from positive battery power")
check(nextState(prev: .holding, batMW: 250) == .holding, "small values stay holding")

// Charger voltage/current: negotiated contract and what the Mac actually receives (values from today).
let vi = parseTelemetry(["PowerTelemetryData": ["SystemLoad": 19142, "SystemPowerIn": 17419, "SystemVoltageIn": 10852, "SystemCurrentIn": 1605],
    "AdapterDetails": ["AdapterVoltage": 12000, "Current": 1670]])!
check(vi.adapterVoltage == 12000 && vi.adapterCurrent == 1670, "negotiated 12 V / 1670 mA parsed")
check(vi.inVoltageMV == 10852 && vi.inCurrentMA == 1605, "measured input 10.852 V / 1605 mA parsed")

// Battery health, real values from this Mac (System Settings says 81%).
let hp = parseTelemetry(["PowerTelemetryData": ["SystemLoad": 1000], "DesignCapacity": 4382, "AppleRawMaxCapacity": 3589,
    "AppleRawCurrentCapacity": 3559, "CycleCount": 360, "DesignCycleCount9C": 1000, "Temperature": 3068, "Voltage": 12447])!
check(hp.healthPct == 81, "health 3589/4382 -> 81% like System Settings")
check(hp.cycles == 360 && hp.designCycles == 1000 && hp.nowMAh == 3559, "cycles and capacity parsed")
check(abs((hp.tempC ?? 0) - 30.68) < 0.001 && hp.voltageMV == 12447, "temperature 30.68 C and voltage")
check(parseTelemetry(["PowerTelemetryData": ["SystemLoad": 1]])!.healthPct == nil, "health unknown when fields missing")

// Live SMC overlay (PSTR 25.80 W, PDTR 16.52 W measured today).
let live = applyLive(t, loadW: 25.80, inW: 16.52, now: Date())
check(live.loadMW == 25800 && live.inMW == 16520 && live.batMW == -9280, "live: load 25.8, in 16.52, battery -9.28 W")
var unplugged = t; unplugged.external = false
let liveBat = applyLive(unplugged, loadW: 4.9, inW: 16.52, now: Date())
check(liveBat.inMW == 0 && liveBat.batMW == -4900, "live on battery: input forced to 0")
check(applyLive(t, loadW: 5, inW: nil, now: Date()).inMW == 17419, "missing PDTR falls back to ioreg input")

// Forecast: 3 cells, 3617 mAh -> 41.2 Wh pack.
let f1 = estimateTime(percent: 99, maxMAh: 3617, cells: 3, avgBatMW: -11537, state: .discharging)!
check(f1.kind == .toEmpty && abs(f1.minutes - 212) <= 1, "discharging 99% at 11.5 W -> about 3 h 32 min")
let f2 = estimateTime(percent: 50, maxMAh: 3617, cells: 3, avgBatMW: 10000, state: .charging)!
check(f2.kind == .toFull && abs(f2.minutes - 124) <= 1, "charging 50% at +10 W -> about 2 h 04 min")
check(estimateTime(percent: 100, maxMAh: 3617, cells: 3, avgBatMW: 5000, state: .charging) == nil, "no 'to full' at 100%")
check(estimateTime(percent: 80, maxMAh: 3617, cells: 3, avgBatMW: 50, state: .holding) == nil, "no forecast while holding charge")
check(estimateTime(percent: 80, maxMAh: 0, cells: 3, avgBatMW: -5000, state: .discharging) == nil, "no forecast without capacity data")
check(fmtDuration(212) == "3 год 32 хв" && fmtDuration(45) == "45 хв" && fmtDuration(1500) == "понад 24 год", "duration formatting")
check(parseTelemetry(["PowerTelemetryData": ["SystemLoad": 1], "BatteryData": ["CellVoltage": [4165, 4159, 4150]]])!.cells == 3, "cell count from BatteryData")

// Unplugging: samples from the charger period must not drag the average (this caused the delayed forecast).
let t0 = Date(timeIntervalSince1970: 1_800_000_000)
let hist = [Sample(date: t0.addingTimeInterval(-60), loadMW: 10000, inMW: 20000),      // charging +10 W
            Sample(date: t0.addingTimeInterval(-30), loadMW: 10000, inMW: 20000),
            Sample(date: t0.addingTimeInterval(2), loadMW: 8000, inMW: 0),          // after unplug: -8 W
            Sample(date: t0.addingTimeInterval(4), loadMW: 9000, inMW: 0)]
let now = t0.addingTimeInterval(5)
check(averageBattery(history: hist, now: now, since: .distantPast, window: 120, fallback: 0) > 0, "without a reset the old charging samples win (the bug)")
check(averageBattery(history: hist, now: now, since: t0, window: 120, fallback: 0) == -8500, "after unplug only new samples count: -8.5 W")
check(averageBattery(history: [], now: now, since: t0, window: 120, fallback: -7300) == -7300, "no samples yet: use the instant value")

// CPU usage from tick deltas.
check(cpuPercent(prev: CPUTicks(busy: 100, total: 1000), now: CPUTicks(busy: 150, total: 1200)) == 25, "cpu: 50 busy of 200 ticks = 25%")
check(cpuPercent(prev: CPUTicks(busy: 5, total: 10), now: CPUTicks(busy: 5, total: 10)) == nil, "cpu: no elapsed ticks gives nil")
check(cpuPercent(prev: CPUTicks(busy: 0, total: 0), now: CPUTicks(busy: 300, total: 200)) == 100, "cpu: capped at 100%")

// Clipboard history list.
let c0 = Date(timeIntervalSince1970: 1_800_000_000)
var clips = addClip([], text: "one", now: c0)
clips = addClip(clips, text: "two", now: c0)
check(clips.map(\.text) == ["two", "one"], "clips: newest first")
clips = addClip(clips, text: "one", now: c0)
check(clips.map(\.text) == ["one", "two"], "clips: a repeated text moves to the top, no duplicate")
check(addClip(clips, text: "  \n ", now: c0) == clips, "clips: blank text ignored")
check(addClip(clips, text: String(repeating: "x", count: 20_001), now: c0) == clips, "clips: huge text ignored")
var many: [ClipItem] = []
for i in 0..<30 { many = addClip(many, text: "item \(i)", now: c0) }
check(many.count == 20 && many.first?.text == "item 29", "clips: limited to 20, newest kept")
check(clipPreview("  hello\n   world  ") == "hello world", "preview collapses whitespace")
check(clipPreview(String(repeating: "a", count: 200)).count == 91, "preview is cut with an ellipsis")

// Clipboard window: source app and search.
let src = addClip([], text: "Hello World", now: c0, appName: "Safari", appPath: "/Applications/Safari.app")
let src2 = addClip(src, text: "other note", now: c0, appName: "Terminal")
check(src2.first?.appName == "Terminal" && src2.last?.appPath == "/Applications/Safari.app", "clips remember the source app")
check(filterClips(src2, query: "hello").count == 1, "search is case-insensitive")
check(filterClips(src2, query: "terminal").count == 1, "search also matches the app name")
check(filterClips(src2, query: "  ").count == 2 && filterClips(src2, query: "zzz").isEmpty, "empty query shows all, no match shows none")

// Clipboard history survives a restart (JSON round trip).
let saved = addClip(addClip([], text: "Привіт\nрядок 2", now: c0, appName: "Safari", appPath: "/Applications/Safari.app"), text: "two", now: c0)
let reloaded = try? JSONDecoder().decode([ClipItem].self, from: JSONEncoder().encode(saved))
check(reloaded == saved, "clips: save and load give the same list")

// Shortcuts.
check(shortcutText(Shortcut(key: 9, mods: modCmd | modShift)) == "⇧⌘V", "shortcut text: Cmd+Shift+V")
check(shortcutText(Shortcut(key: 49, mods: modCtrl | modOpt)) == "⌃⌥Space", "shortcut text: Ctrl+Opt+Space")
check(!isValidShortcut(Shortcut(key: 9, mods: modShift)) && !isValidShortcut(Shortcut(key: 9, mods: 0)), "a shortcut needs Cmd, Opt or Ctrl")
check(!isValidShortcut(Shortcut(key: 9, mods: modCmd)) && !isValidShortcut(Shortcut(key: 8, mods: modCmd)), "plain Cmd+V and Cmd+C are refused")
check(!isValidShortcut(Shortcut(key: 1, mods: modOpt)) && !isValidShortcut(Shortcut(key: 8, mods: modCtrl)), "plain Option+key and Control+key are refused")
check(isValidShortcut(Shortcut(key: 9, mods: modCmd | modShift)) && isValidShortcut(Shortcut(key: 49, mods: modCtrl | modOpt)), "Cmd+Shift+V and Ctrl+Opt+Space are valid")
check(isValidShortcut(Shortcut(key: 111, mods: modCmd)) && !isValidShortcut(Shortcut(key: 111, mods: 0)), "an F key needs one modifier")
let sc = Shortcut(key: 9, mods: modCmd | modShift)
check((try? JSONDecoder().decode([String: Shortcut].self, from: JSONEncoder().encode(["clipboard": sc])))?["clipboard"] == sc, "shortcuts survive saving")

// On battery: no adapter fields, input is zero.
let bat = parseTelemetry(["ExternalConnected": false, "CurrentCapacity": 64,
    "PowerTelemetryData": ["SystemPowerIn": 0, "SystemLoad": 8200, "BatteryPower": -8200, "AdapterEfficiencyLoss": 0],
    "AdapterDetails": ["FamilyCode": 0]])!
check(bat.adapterRatedW == nil && bat.adapterLoadPct == nil && !bat.external, "on battery: adapter fields absent")
check(parseTelemetry(["CurrentCapacity": 50]) == nil, "no telemetry dictionary gives nil")

// DDC packets: brightness (standard source 0x51) and the LG input switch (source 0x50).
check(ddcSetPacket(code: 0x10, value: 50) == [0x84, 0x03, 0x10, 0x00, 0x32, 0x9A], "ddc: brightness packet")
check(ddcSetPacket(code: 0xF4, value: 0x90, source: 0x50) == [0x84, 0x03, 0xF4, 0x00, 0x90, 0xDD], "ddc: LG HDMI 1 packet")
check(ddcSetPacket(code: 0x10, value: 0x1234)[3...4] == [0x12, 0x34], "ddc: 16-bit value is big endian")

// Monitor inputs from the capabilities string (the real WK95U answer, with the trailing garbage cut off by the reader).
let caps = "(prot(monitor)type(lcd)model(WK95U)cmds(01 02 03 0C E3 F3)vcp(02 04 10 12 14(05 08 0B ) 60(11 12 0F 10 ) AC F4 F5(01 02))mccs_ver(2.1))"
check(parseCapsInputs(caps) == [0x11, 0x12, 0x0F, 0x10], "caps: inputs listed by the monitor")
check(parseCapsInputs("(vcp(10 12))").isEmpty && parseCapsInputs("").isEmpty, "caps: no input list")
check(parseCapsInputs("vcp(160(AA) 60(0F))") == [0x0F], "caps: only the real 60 feature")
check([0x11, 0x12, 0x0F, 0x10].compactMap(lgInputValue) == [0x90, 0x91, 0xD0] && lgInputValue(0x1B) == nil, "lg: vendor input values, phantom 0x10 skipped")

print(failed == 0 ? "ALL PASSED" : "\(failed) FAILED")
exit(failed == 0 ? 0 : 1)
