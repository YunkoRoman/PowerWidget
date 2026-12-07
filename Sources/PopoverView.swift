import SwiftUI
import ServiceManagement

enum Palette {
    static let amber = Color(red: 1.0, green: 0.62, blue: 0.04)
    static let teal = Color(red: 0.12, green: 0.65, blue: 0.76)
    static let ember = Color(red: 0.91, green: 0.27, blue: 0.16)
    static let green = Color(red: 0.10, green: 0.62, blue: 0.32)
    static let muted = Color.secondary
}

private struct ContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct PopoverView: View {
    @ObservedObject var store: PowerStore
    /// Tallest the window may be on the current screen; taller content scrolls.
    var maxHeight: CGFloat = 800
    @State private var tab = 0
    @State private var contentHeight: CGFloat = PopoverView.lastContentHeight
    private static var lastContentHeight: CGFloat = 720   // remembered between openings so the window does not resize on open

    static let width: CGFloat = 400
    private static let footerHeight: CGFloat = 58

    var body: some View {
        let scrollMax = max(maxHeight - Self.footerHeight, 160)
        VStack(spacing: 0) {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    ringsRow
                    if tab == 3 { preferencesTab } else {
                    Picker("", selection: $tab) {
                        Text("Живлення").tag(0)
                        Text("Інструменти").tag(1)
                        Text("Буфер").tag(2)
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    if tab == 1 {
                        toolsTab
                    } else if tab == 2 {
                        clipboardTab
                    } else if let t = store.t {
                        content(t)
                    } else {
                        Text(store.batteryPresent ? "Немає даних про живлення." : "На цьому Маку немає батареї, показувати нічого.")
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                    }
                }
                .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 8)
                .frame(width: Self.width, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .background(GeometryReader { g in Color.clear.preference(key: ContentHeightKey.self, value: g.size.height) })
            }
            .onPreferenceChange(ContentHeightKey.self) { h in
                if h > 0 { contentHeight = h; Self.lastContentHeight = h }
            }
            .frame(width: Self.width, height: min(contentHeight, scrollMax))
            footer
                .padding(.horizontal, 16).padding(.bottom, 12)
        }
        .frame(width: Self.width)
    }

    // MARK: rings (CPU, memory, disk) above the tabs

    var ringsRow: some View {
        HStack(spacing: 0) {
            ring("cpu", "CPU", store.sys.cpu)
            ring("memorychip", "MEM", store.sys.mem)
            ring("internaldrive", "DISK", store.sys.disk)
        }
    }

    func ring(_ symbol: String, _ label: String, _ percent: Double?) -> some View {
        let f = min(max((percent ?? 0) / 100, 0), 1)
        let color: Color = f >= 0.9 ? Palette.ember : (f >= 0.7 ? Palette.amber : Palette.green)
        return VStack(spacing: 6) {
            ZStack {
                Circle().stroke(Color.primary.opacity(0.12), lineWidth: 7)
                Circle().trim(from: 0, to: percent == nil ? 0 : max(f, 0.015))
                    .stroke(color, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                VStack(spacing: 1) {
                    Image(systemName: symbol).font(.system(size: 15))
                    Text(label).font(.system(size: 10, weight: .medium))
                }
            }
            .frame(width: 66, height: 66)
            Text(percent.map { "\(Int($0.rounded()))%" } ?? "—")
                .font(.system(size: 12, weight: .semibold)).monospacedDigit()
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label): \(percent.map { "\(Int($0.rounded()))%" } ?? "немає даних")")
    }

    // MARK: tools tab

    /// A tool row: text on the left, the switch always pinned to the right edge (a bare Toggle drifts to the middle when the text changes).
    func toolRow<Sub: View>(_ title: String, isOn: Binding<Bool>, @ViewBuilder subtitle: () -> Sub) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13))
                subtitle()
            }
            Spacer(minLength: 8)
            Toggle("", isOn: isOn).toggleStyle(.switch).labelsHidden()
        }
        .padding(.vertical, 8)
    }

    func hint(_ s: String, strong: Bool = false) -> some View {
        Text(s).font(.system(size: 10, weight: strong ? .semibold : .regular))
            .foregroundStyle(strong ? Palette.ember : Color.secondary).fixedSize(horizontal: false, vertical: true)
    }

    var toolsTab: some View {
        VStack(alignment: .leading, spacing: 0) {
            toolRow("Заборона сну", isOn: Binding(get: { store.sleepGuard.isOn }, set: { store.setPreventSleep($0) })) {
                hint("Екран і Мак не засинатимуть, поки ввімкнено. Вимикається при виході з додатка.")
            }
            Divider().opacity(0.6)

            toolRow("Очищення клавіатури", isOn: Binding(get: { store.keyboardLock.isOn }, set: { store.setKeyboardLock($0) })) {
                if store.keyboardLock.isOn {
                    hint("Клавіатура вимкнена, залишилось \(store.lockRemaining / 60):\(String(format: "%02d", store.lockRemaining % 60)). Миша й трекпад працюють.", strong: true)
                } else {
                    hint("Вимикає всі клавіші на 2 хвилини, щоб їх протерти. Миша й трекпад працюють.")
                }
            }
            if let msg = store.lockMessage {
                VStack(alignment: .leading, spacing: 6) {
                    Text(msg).font(.system(size: 11)).foregroundStyle(Palette.ember).fixedSize(horizontal: false, vertical: true)
                    Button("Відкрити налаштування") { NSWorkspace.shared.open(KeyboardLock.settingsURL) }.controlSize(.small)
                }
                .padding(.bottom, 8)
            }
            Divider().opacity(0.6)

            if let b = store.brightness {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Яскравість зовнішнього монітора").font(.system(size: 13))
                        Spacer()
                        Text("\(Int(b.rounded()))%").font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
                    }
                    HStack(spacing: 8) {
                        Image(systemName: "sun.min").foregroundStyle(.secondary)
                        Slider(value: Binding(get: { store.brightness ?? b }, set: { store.setBrightness($0) }), in: 0...100)
                        Image(systemName: "sun.max").foregroundStyle(.secondary)
                    }
                    hint("Керує монітором через DDC (приватний інтерфейс macOS). Працює не з усіма моніторами та кабелями.")
                    if store.canSwitchInput {
                        Text("Вхід монітора").font(.system(size: 13)).padding(.top, 4)
                        HStack(spacing: 8) {
                            ForEach(store.monitorInputs, id: \.self) { input in
                                Button(monitorInputName(input)) { store.switchMonitor(to: input) }
                            }
                        }
                        .controlSize(.small)
                        if store.switchFailed {
                            Text("Монітор не прийняв команду перемикання.").font(.system(size: 11)).foregroundStyle(Palette.ember)
                        }
                        hint("Монітор не повідомляє, який вхід активний. Якщо він не слухається з іншого входу, поверніть його джойстиком монітора.")
                    }
                }
                .padding(.vertical, 8)
                Divider().opacity(0.6)
            }
        }
        .onAppear { store.refreshBrightness() }
    }

    // MARK: preferences

    var preferencesTab: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button { tab = 0 } label: { Label("Назад", systemImage: "chevron.left").font(.system(size: 12)) }.buttonStyle(.plain)
                Spacer()
                Text("Налаштування").font(.system(size: 13, weight: .semibold))
                Spacer()
                Text("Назад").font(.system(size: 12)).hidden()
            }
            .padding(.bottom, 10)
            Text("Скорочення клавіш").font(.system(size: 11)).foregroundStyle(.secondary).padding(.bottom, 4)
            Divider().opacity(0.6)
            ForEach(PowerStore.shortcutTitles, id: \.id) { entry in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(entry.title).font(.system(size: 13))
                        Spacer(minLength: 8)
                        ShortcutRecorder(current: { store.shortcuts[entry.id] },
                                         onStart: { store.suspendShortcuts() },
                                         onSet: { store.setShortcut(entry.id, $0) })
                    }
                    if let msg = store.shortcutMessages[entry.id] {
                        Text(msg).font(.system(size: 10)).foregroundStyle(Palette.ember).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 8)
                Divider().opacity(0.6)
            }
            toolRow("Запускати при вході в систему", isOn: Binding(get: { store.launchAtLogin }, set: { store.setLaunchAtLogin($0) })) {
                hint("Додає PowerWidget в «Елементи входу» macOS. Вимкнути можна тут або в Системних налаштуваннях.")
            }
            if let msg = store.loginMessage {
                VStack(alignment: .leading, spacing: 6) {
                    Text(msg).font(.system(size: 11)).foregroundStyle(Palette.ember).fixedSize(horizontal: false, vertical: true)
                    Button("Відкрити елементи входу") { SMAppService.openSystemSettingsLoginItems() }.controlSize(.small)
                }
                .padding(.bottom, 8)
            }
            Divider().opacity(0.6)
            hint("Клацніть по полю й натисніть комбінацію: ⌘⇧ + клавіша або дві з ⌘ ⌥ ⌃ (одиночні ⌘C, ⌘V, ⌥S тощо не дозволені, щоб не ламати набір тексту). Esc скасовує, кошик стирає. Якщо замість нашої дії відкривається інша програма (наприклад OneMenu), змініть комбінацію тут або там.")
                .padding(.top, 8)
        }
    }

    // MARK: clipboard history tab

    var clipboardTab: some View {
        VStack(alignment: .leading, spacing: 0) {
            toolRow("Історія буфера обміну", isOn: Binding(get: { store.clipboardOn }, set: { store.setClipboardHistory($0) })) {
                hint("Увімкнено за замовчуванням. Запам'ятовує скопійований текст (до 20 записів). Зберігається між запусками у файлі лише для вас (Application Support). «Очистити історію» стирає й файл. Паролі з менеджерів паролів пропускаються.")
            }
            if let msg = store.shortcutMessages["clipboard"] {
                Text(msg).font(.system(size: 11)).foregroundStyle(Palette.ember).fixedSize(horizontal: false, vertical: true).padding(.bottom, 8)
            } else if let sc = store.shortcuts["clipboard"] {
                Text("Окреме вікно з пошуком: \(shortcutText(sc)) з будь-якої програми. Змінити можна в налаштуваннях (шестерня внизу).")
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.bottom, 8)
            } else {
                Text("Скорочення для окремого вікна не задано. Задайте його в налаштуваннях (шестерня внизу).")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.bottom, 8)
            }
            Divider().opacity(0.6)
            if store.clipboardOn {
                if store.clips.isEmpty {
                    Text("Поки порожньо. Скопіюйте щось, і воно з'явиться тут.")
                        .font(.system(size: 12)).foregroundStyle(.secondary).padding(.vertical, 12)
                } else {
                    ForEach(store.clips) { item in clipRow(item) }
                }
            }
            if store.hasStoredHistory {
                Button(store.clipboardOn ? "Очистити історію" : "Видалити збережену історію") { store.clearClipboardHistory() }
                    .controlSize(.small).padding(.top, 10)
            }
        }
    }

    func clipRow(_ item: ClipItem) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { store.copyBack(item) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(clipPreview(item.text)).font(.system(size: 12)).lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(store.copiedID == item.id ? "Скопійовано назад у буфер" : item.date.formatted(date: .omitted, time: .shortened))
                            .font(.system(size: 10)).foregroundStyle(store.copiedID == item.id ? Palette.green : Color.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Клацніть, щоб скопіювати назад")
                Button { store.removeClip(item.id) } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Видалити запис")
            }
            .padding(.vertical, 7)
            Divider().opacity(0.5)
        }
    }

    @ViewBuilder func content(_ t: Telemetry) -> some View {
        let d = Tenths(t)
        let onAC = t.external
        let state = store.state

        HStack {
            Text("Живлення").font(.system(size: 13, weight: .semibold))
            Spacer()
            if onAC, let w = t.adapterRatedW {
                let kind = (t.adapterName?.lowercased().contains("pd") ?? false) ? " · USB-PD" : ""
                Text("Зарядка \(w) Вт\(kind)").font(.system(size: 11)).foregroundStyle(.secondary)
                    .padding(.horizontal, 8).padding(.vertical, 2).background(Capsule().fill(Color.primary.opacity(0.07)))
            }
        }

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .lastTextBaseline, spacing: 6) {
                Text(fmt(d.loadT)).font(.system(size: 52, weight: .semibold)).monospacedDigit()
                    .lineLimit(1).fixedSize()
                Text("Вт споживає Мак").font(.system(size: 14)).foregroundStyle(.secondary).lineLimit(1)
            }
            chip(state: state, onAC: onAC, batT: d.batT)
        }

        if onAC && state != .holding { flowBar(d: d, state: state) }

        VStack(spacing: 0) {
            if onAC { row(Palette.amber, "Із зарядки", fmt(d.inT)) }
            // The state comes from a 30 s average, the numbers are live. In "holding" the live battery share can still be
            // a few tenths of a watt either way: show it, so that the rows always add up (in = load + battery).
            if state == .discharging { row(Palette.ember, "З батареї", fmt(d.batT)) }
            else if state == .charging { row(Palette.green, "У батарею", fmt(d.batT)) }
            else if d.batT < 0 { row(Palette.ember, "З батареї (коливання)", fmt(d.batT)) }
            else if d.batT > 0 { row(Palette.green, "У батарею (коливання)", fmt(d.batT)) }
            row(Palette.teal, "Мак споживає", fmt(d.loadT))
            if onAC { row(nil, "Втрати в адаптері", fmt(d.lossT), dim: true, last: true) }
        }
        .font(.system(size: 13)).monospacedDigit()

        if onAC, let cap = t.adapterRatedW, let pct = t.adapterLoadPct {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Навантаження на адаптер")
                    Spacer()
                    Text("\(fmt(d.inT)) з \(cap) Вт · \(pct)%").monospacedDigit()
                }.font(.system(size: 11)).foregroundStyle(.secondary)
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.09))
                        Capsule().fill(Palette.amber).frame(width: g.size.width * CGFloat(min(max(pct, 0), 100)) / 100)
                    }
                }.frame(height: 6)
            }
        }

        if let f = store.forecast { forecastTile(f) }

        if onAC { chargerSection(t) }

        batterySection(t)

        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Останні 15 хвилин")
                Spacer()
                legend(Palette.teal, "Мак")
                if onAC { legend(Palette.amber, "Зарядка") }
            }.font(.system(size: 11)).foregroundStyle(.secondary)
            HistoryChart(history: store.history, limitW: onAC ? t.adapterCapW : nil)
                .frame(height: 100)
            TimelineView(.periodic(from: .now, by: 1)) { tl in
                let age = max(0, Int(tl.date.timeIntervalSince(t.date)))
                Text(store.isLive ? "Живі дані, оновлюються щосекунди." : "Дані macOS оновлює раз на хвилину. Прочитано \(age) с тому.")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    func forecastTile(_ f: Forecast) -> some View {
        let empty = f.kind == .toEmpty
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(empty ? "Розрядиться через" : "Зарядиться через").font(.system(size: 11)).foregroundStyle(.secondary)
                Text("≈ " + fmtDuration(f.minutes)).font(.system(size: 20, weight: .semibold)).monospacedDigit()
            }
            Spacer(minLength: 8)
            Text(empty ? "при \(String(format: "%.1f", f.watts)) Вт з батареї" : "при +\(String(format: "%.1f", f.watts)) Вт, біля 100% буде повільніше")
                .font(.system(size: 10)).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 10).fill((empty ? Palette.ember : Palette.green).opacity(0.12)))
    }

    @ViewBuilder func chargerSection(_ t: Telemetry) -> some View {
        if let v = t.adapterVoltage, let a = t.adapterCurrent, v > 0, a > 0 {
            VStack(alignment: .leading, spacing: 8) {
                Text("Що видає зарядка").font(.system(size: 11)).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    tile("Вольтаж", String(format: "%.1f В", Double(v) / 1000), t.inVoltageMV > 0 ? String(format: "на вході Мака %.2f В", Double(t.inVoltageMV) / 1000) : "")
                    tile("Струм", String(format: "%.2f А", Double(a) / 1000), t.inCurrentMA > 0 ? String(format: "зараз %.2f А", Double(t.inCurrentMA) / 1000) : "")
                }
                Text("Велике число: що зарядка дозволила Маку. Дрібне: що тече зараз.")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder func batterySection(_ t: Telemetry) -> some View {
        if store.batteryPresent && (t.maxMAh > 0 || t.cycles > 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Батарея")
                    Spacer()
                    if t.maxMAh > 0 { Text("\(t.nowMAh) з \(t.maxMAh) мАг").monospacedDigit() }
                }.font(.system(size: 11)).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    if let h = t.healthPct { tile("Здоров'я", "\(h)%", t.designMAh > 0 ? "заводська \(t.designMAh) мАг" : "") }
                    if t.cycles > 0 { tile("Цикли", "\(t.cycles)", t.designCycles > 0 ? "з \(t.designCycles)" : "") }
                }
                HStack(spacing: 8) {
                    if let c = t.tempC { tile("Температура", String(format: "%.1f °C", c), "") }
                    if t.voltageMV > 0 { tile("Напруга", String(format: "%.2f В", Double(t.voltageMV) / 1000), "") }
                }
            }
        }
    }

    func tile(_ title: String, _ value: String, _ sub: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 11)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 16, weight: .semibold)).monospacedDigit()
            if !sub.isEmpty { Text(sub).font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
    }

    func legend(_ c: Color, _ s: String) -> some View {
        HStack(spacing: 4) { Capsule().fill(c).frame(width: 10, height: 2); Text(s) }
    }

    /// The status chip carries the same colored dot as the menu bar, so the dot's color can always be matched to a state.
    @ViewBuilder func chip(state: BatState, onAC: Bool, batT: Int) -> some View {
        if !onAC {
            chipText("Від батареї", Color.primary.opacity(0.07), .primary, dot: Color(nsColor: DotStyle.style(.battery).color))
        } else if state == .discharging {
            chipText("Батарея додає \(fmt(batT)) Вт: зарядці не вистачає", Palette.ember.opacity(0.14), Color(red: 0.62, green: 0.15, blue: 0.06), dot: Color(nsColor: DotStyle.style(.notEnough).color))
        } else if state == .charging {
            chipText("Заряджається, у батарею \(fmt(batT)) Вт", Palette.green.opacity(0.14), Color(red: 0.05, green: 0.40, blue: 0.2), dot: Color(nsColor: DotStyle.style(.charging).color))
        } else {
            chipText("Батарея утримує заряд", Color.primary.opacity(0.07), .primary, dot: Color(nsColor: DotStyle.style(.holding).color))
        }
    }

    func chipText(_ s: String, _ bg: Color, _ fg: Color, dot: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(dot).frame(width: 8, height: 8)
            Text(s).font(.system(size: 11, weight: .semibold)).foregroundStyle(fg)
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 8).fill(bg)).fixedSize()
    }

    func flowBar(d: Tenths, state: BatState) -> some View {
        let discharging = state == .discharging
        let a = discharging ? d.inT : d.loadT
        let b = abs(d.batT)
        return VStack(alignment: .leading, spacing: 6) {
            Text(discharging ? "Звідки Мак бере \(fmt(d.loadT)) Вт" : "Куди йде \(fmt(d.inT)) Вт із зарядки")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            GeometryReader { g in
                let total = CGFloat(max(a + b, 1))
                HStack(spacing: 2) {
                    RoundedRectangle(cornerRadius: 5).fill(discharging ? Palette.amber : Palette.teal)
                        .frame(width: max(g.size.width * CGFloat(a) / total - 1, 2))
                    RoundedRectangle(cornerRadius: 5).fill(discharging ? Palette.ember : Palette.green)
                        .frame(width: max(g.size.width * CGFloat(b) / total - 1, 2))
                }
            }.frame(height: 10)
        }
    }

    func row(_ dot: Color?, _ label: String, _ value: String, dim: Bool = false, last: Bool = false) -> some View {
        VStack(spacing: 0) {
            HStack {
                HStack(spacing: 8) {
                    if let dot { RoundedRectangle(cornerRadius: 3).fill(dot).frame(width: 9, height: 9) }
                    else { RoundedRectangle(cornerRadius: 3).strokeBorder(Color.gray, lineWidth: 1.5).frame(width: 9, height: 9) }
                    Text(label)
                }
                Spacer()
                Text(value + " Вт").fontWeight(dim ? .regular : .semibold)
            }
            .foregroundStyle(dim ? Color.secondary : Color.primary)
            .padding(.vertical, 6)
            if !last { Divider().opacity(0.6) }
        }
    }

    var footer: some View {
        VStack(spacing: 10) {
            Divider()
            HStack {
                Text(footerText).font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button { tab = (tab == 3 ? 0 : 3) } label: { Image(systemName: tab == 3 ? "gearshape.fill" : "gearshape") }
                    .buttonStyle(.plain).help("Налаштування").accessibilityLabel("Налаштування")
                Button("Вийти  ⌘Q") { NSApp.terminate(nil) }
                    .keyboardShortcut("q").controlSize(.small)
            }
        }
    }

    var footerText: String {
        guard let t = store.t else { return "—" }
        let d = Tenths(t)
        if !t.external { return "\(t.percent)% · розряджається \(fmt(d.loadT)) Вт" }
        switch store.state {
        case .charging: return "\(t.percent)% · заряджається +\(fmt(d.batT)) Вт"
        case .discharging: return "\(t.percent)% · розряджається \(fmt(d.batT)) Вт"
        case .holding: return "\(t.percent)% · утримує заряд"
        }
    }
}

struct HistoryChart: View {
    let history: [Sample]
    let limitW: Double?

    static func yMax(_ h: [Sample], _ limit: Double?) -> Double {
        let peak = h.map { Double(max($0.loadMW, $0.inMW)) / 1000 }.max() ?? 0
        return ceil(max(peak, limit ?? 0, 6) * 1.1 / 6) * 6
    }

    var body: some View {
        let yMax = Self.yMax(history, limitW)
        HStack(alignment: .top, spacing: 6) {
            VStack(alignment: .trailing) {
                Text("\(Int(yMax))"); Spacer(); Text("\(Int(yMax / 2))"); Spacer(); Text("0")
            }
            .font(.system(size: 10)).foregroundStyle(.secondary).monospacedDigit().frame(width: 22)
            TimelineView(.periodic(from: .now, by: 5)) { tl in
                Canvas { ctx, size in draw(ctx, size, tl.date, yMax) }
            }
        }
    }

    func draw(_ ctx: GraphicsContext, _ size: CGSize, _ now: Date, _ yMax: Double) {
        let span = PowerStore.historySpan
        let t0 = now.addingTimeInterval(-span)
        func X(_ d: Date) -> CGFloat { CGFloat(d.timeIntervalSince(t0) / span) * size.width }
        func Y(_ mw: Int) -> CGFloat { size.height - CGFloat(Double(mw) / 1000 / yMax) * size.height }

        for f in [0.0, 0.5, 1.0] {
            var p = Path(); let y = size.height * CGFloat(f)
            p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y))
            ctx.stroke(p, with: .color(.primary.opacity(f == 1 ? 0.15 : 0.07)), lineWidth: 1)
        }
        if let lim = limitW {
            var p = Path(); let y = Y(Int(lim * 1000))
            p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y))
            ctx.stroke(p, with: .color(Palette.amber.opacity(0.75)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        }

        // split into runs; a gap longer than 3 minutes (sleep) breaks the line
        var runs: [[Sample]] = []
        for s in history where s.date >= t0.addingTimeInterval(-180) {
            if let last = runs.last?.last, s.date.timeIntervalSince(last.date) <= 180 { runs[runs.count - 1].append(s) }
            else { runs.append([s]) }
        }
        for run in runs {
            for (a, b) in zip(run, run.dropFirst()) {
                var q = Path()
                q.move(to: CGPoint(x: X(a.date), y: Y(a.loadMW))); q.addLine(to: CGPoint(x: X(b.date), y: Y(b.loadMW)))
                q.addLine(to: CGPoint(x: X(b.date), y: Y(b.inMW))); q.addLine(to: CGPoint(x: X(a.date), y: Y(a.inMW))); q.closeSubpath()
                let fromBattery = a.loadMW + b.loadMW > a.inMW + b.inMW
                ctx.fill(q, with: .color((fromBattery ? Palette.ember : Palette.green).opacity(0.28)))
            }
            for (sel, color) in [(\Sample.inMW, Palette.amber), (\Sample.loadMW, Palette.teal)] {
                if limitW == nil && sel == \Sample.inMW { continue }
                var p = Path()
                for (i, s) in run.enumerated() {
                    let pt = CGPoint(x: X(s.date), y: Y(s[keyPath: sel]))
                    i == 0 ? p.move(to: pt) : p.addLine(to: pt)
                }
                ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
            }
            if let last = run.last {
                let c = CGPoint(x: X(last.date), y: Y(last.loadMW))
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - 3, y: c.y - 3, width: 6, height: 6)), with: .color(Palette.teal))
            }
        }
    }
}


/// Field that records a new shortcut: click, press a combination. Esc cancels, the bin clears.
/// Only one field records at a time; starting another cancels the first.
struct ShortcutRecorder: View {
    let current: () -> Shortcut?              // read fresh each time, so a cancel never brings back a deleted shortcut
    let onStart: () -> Void
    let onSet: (Shortcut?) -> Void
    @State private var recording = false
    @State private var monitor: Any?
    private static var cancelActive: (() -> Void)?

    var body: some View {
        let now = current()
        HStack(spacing: 6) {
            Button(action: { recording ? stop(nil, apply: false) : start() }) {
                Text(recording ? "Натисніть комбінацію…" : (now.map(shortcutText) ?? "Не задано"))
                    .font(.system(size: 12, weight: .medium)).monospacedDigit()
                    .foregroundStyle(recording ? Color.accentColor : (now == nil ? Color.secondary : Color.primary))
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(recording ? 0.14 : 0.07)))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(recording ? Color.accentColor : Color.clear, lineWidth: 1))
            }
            .buttonStyle(.plain)
            Button { onSet(nil) } label: { Image(systemName: "trash").foregroundStyle(.secondary) }
                .buttonStyle(.plain).disabled(now == nil || recording).opacity(now == nil || recording ? 0.35 : 1)
                .accessibilityLabel("Стерти скорочення")
        }
        .onDisappear { if recording { stop(nil, apply: false) } }
    }

    private func start() {
        Self.cancelActive?()                 // a second recorder would otherwise leave the first one swallowing keys
        recording = true
        onStart()
        Self.cancelActive = { stop(nil, apply: false) }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            if e.keyCode == 53 { stop(nil, apply: false); return nil }           // escape
            let f = e.modifierFlags
            var m: UInt32 = 0
            if f.contains(.command) { m |= modCmd }
            if f.contains(.option) { m |= modOpt }
            if f.contains(.control) { m |= modCtrl }
            if f.contains(.shift) { m |= modShift }
            let sc = Shortcut(key: UInt32(e.keyCode), mods: m)
            if isValidShortcut(sc) { stop(sc, apply: true) } else { NSSound.beep() }
            return nil
        }
    }

    private func stop(_ sc: Shortcut?, apply: Bool) {
        guard recording else { return }
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        recording = false
        Self.cancelActive = nil
        if apply { onSet(sc) } else { onSet(current()) }       // re-registers everything that was suspended
    }
}
