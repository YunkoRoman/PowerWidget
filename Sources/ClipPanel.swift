import SwiftUI
import AppKit
import Carbon.HIToolbox

/// Global shortcuts through Carbon's RegisterEventHotKey: needs no permissions. Several can be registered, each by name.
final class HotKeys {
    private var refs: [String: EventHotKeyRef] = [:]
    private var names: [UInt32: String] = [:]
    private var nextID: UInt32 = 1
    private var handler: EventHandlerRef?
    var actions: [String: () -> Void] = [:]

    private func installHandler() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, ud in
            guard let ud, let event else { return noErr }
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            let me = Unmanaged<HotKeys>.fromOpaque(ud).takeUnretainedValue()
            if let name = me.names[id.id] { me.actions[name]?() }
            return noErr
        }, 1, &spec, me, &handler)
    }

    /// Replaces the shortcut registered under `name` (nil removes it). Returns nil on success or a message.
    @discardableResult
    func set(_ name: String, _ sc: Shortcut?) -> String? {
        installHandler()
        if let old = refs.removeValue(forKey: name) { UnregisterEventHotKey(old) }
        guard let sc else { return nil }
        let id = nextID; nextID += 1
        var ref: EventHotKeyRef?
        let st = RegisterEventHotKey(sc.key, sc.mods, EventHotKeyID(signature: 0x50575744, id: id), GetApplicationEventTarget(), 0, &ref)
        guard st == noErr, let ref else { return "Скорочення \(shortcutText(sc)) не вдалося зареєструвати: його вже займає система або інша програма." }
        refs[name] = ref; names[id] = name
        return nil
    }

    /// While the user records a new shortcut, ours must not fire.
    func suspend() { for r in refs.values { UnregisterEventHotKey(r) }; refs = [:] }
}

enum ClipAction: CaseIterable {
    case paste, pastePlain, delete
    var title: String { switch self { case .paste: "Вставити"; case .pastePlain: "Вставити як звичайний текст"; case .delete: "Видалити" } }
    var hint: String { switch self { case .paste: "O"; case .pastePlain: "P"; case .delete: "Delete" } }
}

final class ClipPanelModel: ObservableObject {
    @Published var query = ""
    @Published var selected = 0
    @Published var menuOpen = false      // action menu under the selected row
    @Published var menuIndex = 0
    var onAction: (ClipItem, ClipAction) -> Void = { _, _ in }
    @Published var items: [ClipItem] = []
    @Published var enabled = false
    var onEnable: () -> Void = {}

    var filtered: [ClipItem] { filterClips(items, query: query) }

    func move(_ delta: Int) {
        let n = filtered.count
        guard n > 0 else { return }
        selected = min(max(selected + delta, 0), n - 1)
    }

    var selectedItem: ClipItem? {
        let list = filtered
        return selected >= 0 && selected < list.count ? list[selected] : nil
    }

    func openMenu() { if selectedItem != nil { menuIndex = 0; menuOpen = true } }

    func runMenu(_ action: ClipAction) {
        guard let item = selectedItem else { return }
        menuOpen = false
        onAction(item, action)
    }
}

private final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// The clipboard window opened by the global shortcut. It is created when opened and destroyed when closed, so it costs nothing in between.
final class ClipPanelController {
    private let store: PowerStore
    private var panel: KeyPanel?
    private var monitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var previousApp: NSRunningApplication?
    let model = ClipPanelModel()

    init(store: PowerStore) { self.store = store }

    var isShown: Bool { panel != nil }

    func toggle() { isShown ? hide() : show() }

    func show() {
        guard panel == nil else { return }
        previousApp = NSWorkspace.shared.frontmostApplication
        model.query = ""; model.selected = 0; model.menuOpen = false
        model.items = store.clips
        model.enabled = store.clipboardOn
        model.onAction = { [weak self] item, action in self?.perform(action, on: item) }
        model.onEnable = { [weak self] in
            guard let self else { return }
            self.store.setClipboardHistory(true)
            self.model.enabled = true
        }

        let size = NSSize(width: 580, height: 540)
        let p = KeyPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .fullSizeContentView],
                         backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isReleasedWhenClosed = false
        p.contentView = NSHostingView(rootView: ClipPanelView(model: model))

        // on the screen where the mouse is, centered horizontally, in the upper part
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        if let f = screen?.visibleFrame {
            p.setFrameOrigin(NSPoint(x: f.midX - size.width / 2, y: f.maxY - size.height - f.height * 0.12))
        }
        panel = p
        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)

        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self else { return e }
            if self.model.menuOpen {
                let n = ClipAction.allCases.count
                switch e.keyCode {
                case 125: self.model.menuIndex = min(self.model.menuIndex + 1, n - 1)
                case 126: self.model.menuIndex = max(self.model.menuIndex - 1, 0)
                case 36, 76: self.model.runMenu(ClipAction.allCases[self.model.menuIndex])
                case 53: self.model.menuOpen = false                 // escape closes the menu first
                case 31: self.model.runMenu(.paste)                  // O
                case 35: self.model.runMenu(.pastePlain)             // P
                case 51, 117: self.model.runMenu(.delete)            // backspace, forward delete
                default: break
                }
                return nil                                           // nothing leaks into the search field while the menu is open
            }
            switch e.keyCode {
            case 125: self.model.move(1); return nil                 // down
            case 126: self.model.move(-1); return nil                // up
            case 36, 76: self.model.openMenu(); return nil           // return, enter
            case 53: self.hide(); return nil                         // escape
            default: return e
            }
        }
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: p, queue: .main) { [weak self] _ in
            self?.hide(restoreFocus: false)
        }
    }

    /// Paste puts the text on the clipboard, returns focus to the app that was in front and presses Cmd+V there.
    /// Our history stores plain text only, so "Вставити" and "як звичайний текст" currently give the same result.
    private func perform(_ action: ClipAction, on item: ClipItem) {
        switch action {
        case .delete:
            store.removeClip(item.id)
            model.items = store.clips
            model.selected = min(model.selected, max(model.filtered.count - 1, 0))
        case .paste, .pastePlain:
            store.copyBack(item)
            // paste only into the app the panel was opened from: never into ourselves, and never into whatever else happens to be in front
            let target = previousApp.flatMap { $0.processIdentifier == getpid() || $0.isTerminated ? nil : $0 }
            let trusted = AXIsProcessTrusted()
            hide()
            guard trusted else {
                // without the Accessibility permission the text stays on the clipboard; the system asks for the permission
                _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
                return
            }
            guard let target else { return }
            Self.waitUntilFront(target, triesLeft: 20) { Self.pressCommandV() }
        }
    }

    /// Calls `then` once `app` is really the frontmost app (checked every 50 ms, up to 1 s); gives up silently otherwise.
    private static func waitUntilFront(_ app: NSRunningApplication, triesLeft: Int, then: @escaping () -> Void) {
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier { then(); return }
        guard triesLeft > 0, !app.isTerminated else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { waitUntilFront(app, triesLeft: triesLeft - 1, then: then) }
    }

    private static func pressCommandV() {
        let src = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: down)
            e?.flags = .maskCommand
            e?.post(tap: .cghidEventTap)
        }
    }

    func hide(restoreFocus: Bool = true) {
        guard let p = panel else { return }
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        if let o = resignObserver { NotificationCenter.default.removeObserver(o); resignObserver = nil }
        panel = nil
        p.contentView = nil
        p.orderOut(nil)
        if restoreFocus { previousApp?.activate() }
        previousApp = nil
    }
}

struct ClipPanelView: View {
    @ObservedObject var model: ClipPanelModel
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Пошук (↑ ↓ вибір, Enter відкриває меню, Esc закриває)", text: $model.query)
                    .textFieldStyle(.plain).font(.system(size: 15)).focused($searchFocused)
                    .onChange(of: model.query) { _ in model.selected = 0 }
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(Capsule().fill(.regularMaterial))

            if !model.enabled {
                VStack(spacing: 10) {
                    Text("Історія буфера обміну вимкнена.").font(.system(size: 14, weight: .semibold))
                    Text("Увімкніть її, і все, що ви копіюєте далі, з'являтиметься тут.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                    Button("Увімкнути історію") { model.onEnable() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.filtered.isEmpty {
                Text(model.items.isEmpty ? "Поки порожньо. Скопіюйте щось, і воно з'явиться тут." : "Нічого не знайдено.")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(Array(model.filtered.enumerated()), id: \.element.id) { i, item in
                                VStack(spacing: 6) {
                                    card(item, selected: i == model.selected)
                                        .onTapGesture { model.selected = i; model.menuOpen ? (model.menuOpen = false) : model.openMenu() }
                                    if model.menuOpen && i == model.selected { actionMenu }
                                }
                                .id(item.id)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .onChange(of: model.selected) { i in
                        let list = model.filtered
                        if i < list.count { withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo(list[i].id, anchor: .center) } }
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 580, height: 540)
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(.ultraThinMaterial))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Color.white.opacity(0.35), lineWidth: 1))
        .onAppear { searchFocused = true }
    }

    var actionMenu: some View {
        VStack(spacing: 6) {
            ForEach(Array(ClipAction.allCases.enumerated()), id: \.offset) { i, action in
                HStack {
                    Text(action.title).font(.system(size: 14))
                    Spacer()
                    Text(action.hint).font(.system(size: 13)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(i == model.menuIndex ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.06)))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(i == model.menuIndex ? Color.accentColor : Color.clear, lineWidth: 1.5))
                .contentShape(Rectangle())
                .onTapGesture { model.menuIndex = i; model.runMenu(action) }
            }
        }
        .padding(.leading, 12)
    }

    func card(_ item: ClipItem, selected: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(item.text.prefix(400))
                .font(.system(size: 14)).lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                if let path = item.appPath {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: 18, height: 18)
                }
                Text(item.appName ?? "").font(.system(size: 12, weight: .medium))
                Spacer()
                Text(item.date.formatted(date: .omitted, time: .shortened)).font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(selected ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 1.5))
        .contentShape(Rectangle())
    }
}
