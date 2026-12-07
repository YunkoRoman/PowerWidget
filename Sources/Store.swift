import Foundation
import ServiceManagement
import AppKit
import Combine

/// What the menu bar dot shows. Changes only when the situation changes, so the menu bar is almost never redrawn.
enum MenuKind { case unknown, battery, holding, charging, notEnough }
struct MenuState: Equatable { var kind = MenuKind.unknown }

func smcFloat(_ key: String) -> Double? {
    var v = 0.0
    return smc_read_float(key, &v) ? v : nil
}

final class PowerStore: ObservableObject {
    @Published var menu = MenuState()

    // These change every second, so they are plain properties: the popover is told about them only while it is open.
    private(set) var t: Telemetry?
    private(set) var state: BatState = .holding
    private(set) var history: [Sample] = []
    private(set) var isLive = false
    private(set) var batteryPresent = true
    /// Battery power averaged over the last 2 minutes (a single second jumps around too much for a time estimate).
    var forecast: Forecast? {
        guard let t else { return nil }
        let avg = averageBattery(history: history, now: Date(), since: sourceChange, window: 120, fallback: t.batMW)
        return estimateTime(percent: t.percent, maxMAh: t.maxMAh, cells: t.cells, avgBatMW: avg, state: state)
    }
    private(set) var sys = SysSnapshot()
    let sleepGuard = SleepGuard()
    private(set) var clips: [ClipItem] = []
    private(set) var clipboardOn = false
    // keyboard shortcuts (Preferences)
    static let shortcutTitles: [(id: String, title: String)] = [
        ("clipboard", "Вікно історії буфера"), ("popover", "Відкрити віджет"), ("sleep", "Заборона сну: увімк/вимк")
    ]
    static let shortcutDefaults: [String: Shortcut] = ["clipboard": Shortcut(key: 9, mods: modCmd | modShift)]
    private(set) var shortcuts: [String: Shortcut] = {
        if let d = UserDefaults.standard.data(forKey: "shortcuts"), let m = try? JSONDecoder().decode([String: Shortcut].self, from: d) { return m }
        return PowerStore.shortcutDefaults
    }()
    private(set) var shortcutMessages: [String: String] = [:]
    let hotKeys = HotKeys()
    private(set) var copiedID: UUID?
    private var clipTimer: Timer?
    /// History file: ~/Library/Application Support/PowerWidget/clipboard.json, readable only by the user.
    private static let clipsURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("PowerWidget")
        return dir.appendingPathComponent("clipboard.json")
    }()
    private func loadClips() {
        guard let data = try? Data(contentsOf: Self.clipsURL), let list = try? JSONDecoder().decode([ClipItem].self, from: data) else { return }
        clips = Array(list.prefix(20))
    }
    /// True when there is something to delete: history in memory or a file left on disk (for example after switching the history off).
    var hasStoredHistory: Bool { !clips.isEmpty || FileManager.default.fileExists(atPath: Self.clipsURL.path) }

    private func saveClips() {
        let fm = FileManager.default, url = Self.clipsURL, dir = url.deletingLastPathComponent()
        if clips.isEmpty { try? fm.removeItem(at: url); return }
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)     // also tightens a folder created earlier with wider rights
        var folder = dir
        var rv = URLResourceValues(); rv.isExcludedFromBackup = true                  // copied text does not go into Time Machine
        try? folder.setResourceValues(rv)
        guard let data = try? JSONEncoder().encode(clips) else { return }
        // the temporary file is created with 0600 from the start, then swapped in
        let tmp = dir.appendingPathComponent("clipboard.json.tmp")
        guard fm.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
        if fm.fileExists(atPath: url.path) { _ = try? fm.replaceItemAt(url, withItemAt: tmp) } else { try? fm.moveItem(at: tmp, to: url) }
    }
    private var lastPasteboardChange = NSPasteboard.general.changeCount
    // external monitor brightness (DDC)
    private(set) var brightness: Double?          // percent; nil = no external monitor answered
    private let ddcQueue = DispatchQueue(label: "ddc", qos: .utility)
    private var ddcDevices: [(av: CFTypeRef, max: Int)] = []     // touched on ddcQueue only
    private var pendingPercent: Double?                          // touched on the main thread only
    private var lastBrightnessWrite = Date.distantPast
    private(set) var canSwitchInput = false       // an LG monitor answered, so the "hand over to HDMI 1" button is shown
    private(set) var switchFailed = false
    private(set) var activeInput: Int?            // standard VCP 0x60 value, nil if the monitor did not say
    private var macInput: Int {                   // the input the Mac is plugged into, remembered while it is the active one
        get { UserDefaults.standard.object(forKey: "macMonitorInput") as? Int ?? 0x0F }
        set { UserDefaults.standard.set(newValue, forKey: "macMonitorInput") }
    }
    /// What the switch button will do now.
    var switchTarget: (value: UInt16, label: String, input: Int) { lgSwitchTarget(current: activeInput, macInput: macInput) }
    let keyboardLock = KeyboardLock()
    var lockRemaining: Int { max(Int(lockDeadline.timeIntervalSinceNow.rounded(.up)), 0) }
    private var lockDeadline = Date.distantPast      // the failsafe counts real time, not timer ticks
    private var lockActivity: NSObjectProtocol?
    private(set) var lockMessage: String?
    private var lockTimer: Timer?
    static let lockSeconds = 120     // failsafe: the keyboard comes back on its own
    private var sysTimer: Timer?
    private var lastRedraw = Date.distantPast
    private var redrawPending = false
    /// The two 1 s sources (system sampling and power ticks) run on unaligned timers; this merges them into at most one redraw per ~0.8 s.
    private func requestRedraw() {
        guard visible else { return }
        let wait = 0.8 - Date().timeIntervalSince(lastRedraw)
        if wait <= 0 { lastRedraw = Date(); objectWillChange.send(); return }
        guard !redrawPending else { return }
        redrawPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self else { return }
            self.redrawPending = false
            if self.visible { self.lastRedraw = Date(); self.objectWillChange.send() }
        }
    }
    private var lastTicks: CPUTicks?

    var visible = false {
        didSet {
            guard visible != oldValue else { return }
            if visible { objectWillChange.send(); startSampling() } else { stopSampling() }
        }
    }

    /// Switching off only stops recording; stored history stays until it is cleared. Passwords from password managers are skipped (they mark their copies as concealed/transient).
    func setClipboardHistory(_ on: Bool) {
        clipTimer?.invalidate(); clipTimer = nil
        clipboardOn = on
        UserDefaults.standard.set(on, forKey: "clipboardHistory")      // the choice sticks between launches
        if on {
            if clips.isEmpty { loadClips() }
            lastPasteboardChange = NSPasteboard.general.changeCount      // do not capture what is already there
            let t = Timer(timeInterval: 0.7, repeats: true) { [weak self] _ in self?.pollPasteboard() }
            t.tolerance = 0.3
            RunLoop.main.add(t, forMode: .common)
            clipTimer = t
        }
        objectWillChange.send()
    }

    func clearClipboardHistory() { clips = []; saveClips(); objectWillChange.send() }
    func removeClip(_ id: UUID) { clips.removeAll { $0.id == id }; saveClips(); objectWillChange.send() }

    func copyBack(_ item: ClipItem) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(item.text, forType: .string)
        lastPasteboardChange = pb.changeCount                              // our own write is not a new entry
        clips = addClip(clips, text: item.text, now: Date(), appName: item.appName, appPath: item.appPath)
        copiedID = clips.first?.id
        saveClips()
        objectWillChange.send()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.copiedID = nil
            if self?.visible == true { self?.objectWillChange.send() }
        }
    }

    private func pollPasteboard() {
        let pb = NSPasteboard.general
        guard pb.changeCount != lastPasteboardChange else { return }
        lastPasteboardChange = pb.changeCount
        let types = Set((pb.types ?? []).map(\.rawValue))
        let secret: Set<String> = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType",
                                   "com.agilebits.onepassword", "de.petermaurer.TransientPasteboardType"]
        guard types.isDisjoint(with: secret), let text = pb.string(forType: .string) else { return }
        let app = NSWorkspace.shared.frontmostApplication
        let new = addClip(clips, text: text, now: Date(), appName: app?.localizedName, appPath: app?.bundleURL?.path)
        if new != clips {
            clips = new
            saveClips()
            if visible { objectWillChange.send() }
        }
    }

    private func registerShortcut(_ id: String) {
        let msg = hotKeys.set(id, shortcuts[id])
        if let msg { shortcutMessages[id] = msg } else { shortcutMessages[id] = nil }
    }

    func registerAllShortcuts() { for t in Self.shortcutTitles { registerShortcut(t.id) } }

    /// nil clears it. A combination already used by another of our actions is refused.
    func setShortcut(_ id: String, _ sc: Shortcut?) {
        if let sc, let other = shortcuts.first(where: { $0.key != id && $0.value == sc }),
           let title = Self.shortcutTitles.first(where: { $0.id == other.key })?.title {
            resumeShortcuts()
            shortcutMessages[id] = "\(shortcutText(sc)) уже призначено для «\(title)»."
            objectWillChange.send()
            return
        }
        shortcuts[id] = sc
        if let d = try? JSONEncoder().encode(shortcuts) { UserDefaults.standard.set(d, forKey: "shortcuts") }
        resumeShortcuts()
        objectWillChange.send()
    }

    func suspendShortcuts() { hotKeys.suspend() }
    func resumeShortcuts() { registerAllShortcuts() }

    /// Reads every external monitor in the background (a DDC read takes ~50 ms) and remembers each one's own maximum.
    func refreshBrightness() {
        ddcQueue.async { [weak self] in
            let found = ExternalDisplay.services().compactMap { av in ExternalDisplay.read(av).map { (av: av, max: $0.max, cur: $0.current) } }
            self?.ddcDevices = found.map { (av: $0.av, max: $0.max) }
            let lg = !found.isEmpty && ExternalDisplay.hasLG()
            let input = lg ? found.first.flatMap { ExternalDisplay.readInput($0.av) } : nil
            let percent = found.first.map { Double($0.cur) * 100 / Double($0.max) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.canSwitchInput = lg
                self.activeInput = input
                if let input, input != 0x11, input != 0x12 { self.macInput = input }
                guard Date().timeIntervalSince(self.lastBrightnessWrite) > 2 else { self.objectWillChange.send(); return }   // a slider move is newer than this read
                self.brightness = percent
                self.objectWillChange.send()
            }
        }
    }

    /// Switches to the opposite input (see `lgSwitchTarget`). Shows a hint when no monitor accepted the command.
    func switchMonitorInput() {
        switchFailed = false
        let target = switchTarget
        ddcQueue.async { [weak self] in
            guard let self else { return }
            var ok = false
            for d in self.ddcDevices where ExternalDisplay.switchLG(d.av, value: target.value) { ok = true }
            DispatchQueue.main.async {
                self.switchFailed = !ok
                if ok { self.activeInput = target.input }
                self.objectWillChange.send()
            }
        }
    }

    /// Slider moves are coalesced: only the latest value is written, so the monitor is not flooded.
    func setBrightness(_ percent: Double) {
        brightness = percent
        lastBrightnessWrite = Date()
        let idle = pendingPercent == nil
        pendingPercent = percent
        objectWillChange.send()
        guard idle else { return }
        ddcQueue.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self else { return }
            var value: Double?
            DispatchQueue.main.sync { value = self.pendingPercent; self.pendingPercent = nil }
            guard let value else { return }
            for d in self.ddcDevices { ExternalDisplay.write(d.av, value: Int((value / 100 * Double(d.max)).rounded())) }   // scaled per monitor
        }
    }

    // MARK: launch at login (a Login Item registered through SMAppService; visible and removable in System Settings → General → Login Items)
    private(set) var loginMessage: String?

    var launchAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    func setLaunchAtLogin(_ on: Bool) {
        loginMessage = nil
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            loginMessage = "Не вдалося змінити автозапуск: \(error.localizedDescription)"
        }
        if on && SMAppService.mainApp.status == .requiresApproval {
            loginMessage = "macOS просить підтвердити: Системні налаштування → Основні → Елементи входу, увімкніть PowerWidget."
        }
        objectWillChange.send()
    }

    func setKeyboardLock(_ on: Bool) {
        lockTimer?.invalidate(); lockTimer = nil
        if on {
            lockMessage = keyboardLock.start()
            if keyboardLock.isOn {
                lockDeadline = Date().addingTimeInterval(TimeInterval(Self.lockSeconds))
                // keep the timer punctual while the keyboard is dead (App Nap could stretch it)
                lockActivity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "Keyboard cleaning failsafe")
                let t = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                    guard let self else { return }
                    if Date() >= self.lockDeadline { self.setKeyboardLock(false) } else { self.requestRedraw() }
                }
                t.tolerance = 0.2
                RunLoop.main.add(t, forMode: .common)
                lockTimer = t
            }
        } else {
            keyboardLock.stop()
            lockMessage = nil
            if let a = lockActivity { ProcessInfo.processInfo.endActivity(a); lockActivity = nil }
        }
        objectWillChange.send()
    }

    func setPreventSleep(_ on: Bool) {
        sleepGuard.set(on)
        objectWillChange.send()
    }

    /// CPU, memory and disk are sampled only while the popover is open, so the closed app costs nothing for them.
    private func startSampling() {
        lastTicks = SystemStats.cpuTicks()
        sampleSystem()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.sampleSystem() }
        t.tolerance = 0.2
        RunLoop.main.add(t, forMode: .common)          // keeps ticking while a slider is dragged or the list is scrolled
        sysTimer = t
    }

    private func stopSampling() {
        sysTimer?.invalidate(); sysTimer = nil
        lastTicks = nil
    }

    private func sampleSystem() {
        var snap = sys
        if let now = SystemStats.cpuTicks() {
            if let prev = lastTicks, let p = cpuPercent(prev: prev, now: now) { snap.cpu = p }
            lastTicks = now
        }
        snap.mem = SystemStats.memoryPercent()
        snap.disk = SystemStats.diskPercent()
        sys = snap
        requestRedraw()
    }

    static let historySpan: TimeInterval = 15 * 60
    private let reader = BatteryReader()
    private var base: Telemetry?
    private var baseDate = Date.distantPast
    private var lastUpdateTime = -1
    private var lastSample = Date.distantPast
    private var recentBat: [Int] = []
    private var lastExternal: Bool?
    private var sourceChange = Date.distantPast
    private var timer: Timer?
    private var smcOK = false

    func start() {
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                if self?.keyboardLock.isOn == true { self?.setKeyboardLock(false) }      // never leave the keyboard locked across sleep or a user switch
            }
        }
        registerAllShortcuts()
        // history is on by default; it stays off only if the user switched it off
        if UserDefaults.standard.object(forKey: "clipboardHistory") as? Bool ?? true { setClipboardHistory(true) }
        batteryPresent = reader.available
        smcOK = smcFloat("PSTR") != nil
        reader.onChange = { [weak self] in self?.refresh() }
        reader.startNotifications()
        // 1 s with the live SMC source, otherwise the slow ioreg data (new value once a minute) every 30 s
        timer = Timer.scheduledTimer(withTimeInterval: smcOK ? 1 : 30, repeats: true) { [weak self] _ in self?.tick() }
        timer?.tolerance = smcOK ? 0.4 : 10
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
        }
        refresh()
    }

    /// Full read of the AppleSmartBattery registry entry.
    func refresh() {
        guard let b = reader.read() else {
            t = nil
            if menu != MenuState() { menu = MenuState() }
            if visible { objectWillChange.send() }
            return
        }
        base = b
        baseDate = Date()
        compose(b)
    }

    private func tick() {
        // one cheap key read per second catches plugging in or unplugging at once
        guard let b = base, Date().timeIntervalSince(baseDate) < 10, reader.externalConnected() == b.external else { refresh(); return }
        compose(b)
    }

    private func compose(_ b: Telemetry) {
        var new = b
        var live = false
        if smcOK, let load = smcFloat("PSTR"), load > 0.05, load < 300 {
            new = applyLive(b, loadW: load, inW: b.external ? smcFloat("PDTR") : 0, now: Date())
            live = true
        }
        isLive = live

        // plugged in or unplugged: old samples describe the other situation, so start averaging from scratch
        if lastExternal != new.external {
            lastExternal = new.external
            sourceChange = Date()
            recentBat.removeAll()
            state = .holding
        }

        // state from a 30 s average so the arrow does not flicker when load hovers around the charger's power
        let window = live ? 30 : 1
        recentBat.append(new.batMW)
        if recentBat.count > window { recentBat.removeFirst(recentBat.count - window) }
        state = nextState(prev: state, batMW: recentBat.reduce(0, +) / recentBat.count)

        let now = Date()
        if live {
            if now.timeIntervalSince(lastSample) >= 2 {
                lastSample = now
                history.append(Sample(date: now, loadMW: new.loadMW, inMW: new.inMW))
            }
        } else if new.updateTime != lastUpdateTime {
            lastUpdateTime = new.updateTime
            history.append(Sample(date: now, loadMW: new.loadMW, inMW: new.inMW))
        }
        let cutoff = now.addingTimeInterval(-Self.historySpan - 180)
        if let first = history.first, first.date < cutoff { history.removeAll { $0.date < cutoff } }
        t = new

        let m = MenuState(kind: !new.external ? .battery : (state == .discharging ? .notEnough : (state == .charging ? .charging : .holding)))
        if m != menu { menu = m }
        requestRedraw()
    }
}
