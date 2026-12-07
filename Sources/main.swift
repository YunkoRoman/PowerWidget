import AppKit
import SwiftUI
import Combine
import Carbon.HIToolbox

enum DotStyle {
    static func style(_ k: MenuKind) -> (color: NSColor, period: Double, label: String) {
        switch k {
        case .charging: return (.systemGreen, 2.4, "Батарея заряджається")
        case .notEnough: return (.systemRed, 1.0, "Зарядці не вистачає, батарея додає енергію")
        case .holding: return (.systemBlue, 3.2, "Зарядка підключена, батарея утримує заряд")
        case .battery: return (.systemYellow, 2.8, "Працює від батареї")
        case .unknown: return (.systemGray, 0, "Немає даних")
        }
    }
}

/// The pulsing dot is the status item's own image, replaced ~10 times per second by a timer (a once-set image that only redraws got cached by the button and never pulsed). Because it is the button's image
/// (not a custom layer), macOS dims it on an inactive display like every other menu bar icon.
/// A continuous Core Animation pulse made the window server use ~20% more CPU; ~10 frames per second costs little.
final class Pulser {
    private weak var button: NSStatusBarButton?
    private var current: MenuKind?
    private var timer: Timer?
    private var kind: MenuKind?
    private var frames: [NSImage] = []
    private var shown = -1
    private let activeShare = 0.7      // the ring expands during 70% of the period and rests for the remaining 30%

    init(button: NSStatusBarButton?) { self.button = button }

    /// Pre-rendered bitmap (44 px for a 22 pt image), so swapping frames never runs drawing code again.
    private static func image(_ color: NSColor, ring x: Double?) -> NSImage {
        let px = 44
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let c = NSPoint(x: Double(px) / 2, y: Double(px) / 2)
        if let x {
            let f = 1 - (1 - x) * (1 - x)                           // ease-out: fast start, gentle finish
            let rad = 9.0 * (1 + 1.1 * f)
            let ring = NSBezierPath(ovalIn: NSRect(x: c.x - rad, y: c.y - rad, width: rad * 2, height: rad * 2))
            ring.lineWidth = 3
            color.withAlphaComponent(0.9 * (1 - x)).setStroke()
            ring.stroke()
        }
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: c.x - 9, y: c.y - 9, width: 18, height: 18)).fill()
        NSGraphicsContext.restoreGraphicsState()
        rep.size = NSSize(width: 22, height: 22)
        let img = NSImage(size: rep.size)
        img.addRepresentation(rep)
        img.isTemplate = false
        return img
    }

    func show(_ kind: MenuKind) {
        guard kind != current else { return }
        current = kind
        self.kind = kind
        timer?.invalidate(); timer = nil
        let st = DotStyle.style(kind)
        let n = max(Int(st.period * activeShare * 10), 4)
        frames = (0..<n).map { Self.image(st.color, ring: Double($0) / Double(n - 1)) } + [Self.image(st.color, ring: nil)]
        shown = -1
        setFrame(n)                                   // resting dot
        guard st.period > 0 else { return }

        let start = Date()
        let t = Timer(timeInterval: 1.0 / 10, repeats: true) { [weak self] _ in
            guard let self else { return }
            let phase = Date().timeIntervalSince(start).truncatingRemainder(dividingBy: st.period) / st.period
            let rest = self.frames.count - 1
            self.setFrame(phase >= self.activeShare ? rest : Int(phase / self.activeShare * Double(rest - 1)))
        }
        t.tolerance = 0.01
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Stops the 10 fps timer while nobody can see the dot (display asleep, screen locked); shows the resting dot.
    func pause() {
        timer?.invalidate(); timer = nil
        if !frames.isEmpty { setFrame(frames.count - 1) }
    }

    func resume() {
        guard timer == nil, let k = kind else { return }
        current = nil
        show(k)
    }

    private func setFrame(_ i: Int) {
        guard i != shown, i < frames.count else { return }
        shown = i
        button?.image = frames[i]
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    let store = PowerStore()
    var item: NSStatusItem!
    let popover = NSPopover()
    var sub: AnyCancellable?
    var pulser: Pulser!
    var clipPanel: ClipPanelController!

    func applicationDidFinishLaunching(_ n: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let b = item.button {
            b.imagePosition = .imageOnly
            pulser = Pulser(button: b)
            b.target = self
            b.action = #selector(toggle)
        }
        popover.behavior = .transient
        popover.delegate = self
        sub = store.$menu.sink { [weak self] m in self?.render(m) }
        clipPanel = ClipPanelController(store: store)
        let ws = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            ws.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in self?.pulser.pause() }
        }
        for n in [NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            ws.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in self?.pulser.resume() }
        }
        let dc = DistributedNotificationCenter.default()
        dc.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in self?.pulser.pause() }
        dc.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in self?.pulser.resume() }
        store.hotKeys.actions = [
            "clipboard": { [weak self] in self?.clipPanel.toggle() },
            "popover": { [weak self] in self?.toggle() },
            "sleep": { [weak self] in if let s = self?.store { s.setPreventSleep(!s.sleepGuard.isOn) } },
        ]
        store.start()
    }

    func render(_ m: MenuState) {
        pulser.show(m.kind)
        let label = DotStyle.style(m.kind).label
        item.button?.toolTip = label
        item.button?.setAccessibilityLabel(label)
    }

    @objc func toggle() {
        guard let b = item.button else { return }
        if popover.isShown { popover.performClose(nil); return }
        store.refresh()
        // the SwiftUI content exists only while the popover is open, so a closed popover costs no memory or CPU
        // tallest window that fits the screen the click happened on (below the menu bar, above the Dock); longer content scrolls
        let screen = b.window?.screen ?? NSScreen.main
        let maxH = (screen?.visibleFrame.height ?? 700) - 30
        popover.contentViewController = NSHostingController(rootView: PopoverView(store: store, maxHeight: maxH))
        store.visible = true
        popover.show(relativeTo: b.bounds, of: b, preferredEdge: .minY)
        NSApp.activate(ignoringOtherApps: true)
    }

    func popoverDidClose(_ notification: Notification) {
        store.visible = false
        popover.contentViewController = nil
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
