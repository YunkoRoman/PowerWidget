# PowerWidget — design (short)

> Historical design and decision log. The current state of the app is described in `../README.md`. Superseded here: the menu bar number (now only a pulsing dot), `LSUIElement` (the app has a Dock-less accessory policy and a Launchpad icon), the location (`~/Desktop/Projects/PowerWidget`), ad-hoc signing (now a local certificate), the 1 Hz "not needed" polling note (live SMC source at 1 s).

## Intent
User is curious to see, in real time, how much power the MacBook draws and where it goes (adapter in -> system / battery / adapter loss). Informational only; no decision attached.

## Goals
- Live number in the menu bar (watts from the wall), updated ~1/s.
- Click opens a popover: breakdown (adapter in, system load, battery charge/discharge, adapter loss), adapter rating (e.g. 20 W), battery %, and a live graph of the last ~5 minutes.
- No third-party dependencies, no sudo.

## Non-goals
- Per-component (CPU/GPU/ANE) or per-process power (needs `powermetrics` + sudo). Possible later.
- Real WidgetKit desktop widget (needs Xcode + signing; Xcode not installed).
- Long-term history, alerts, App Store distribution.

## Anti-goals
- Must not itself burn noticeable CPU/battery (target: well under 1% CPU).
- No Dock icon, no windows left open.

## Constraints
- macOS 15.7, arm64, only Command Line Tools (`swiftc` available, no Xcode).
- Data source: IORegistry `AppleSmartBattery` -> `PowerTelemetryData` (SystemPowerIn, SystemLoad, BatteryPower, AdapterEfficiencyLoss, all in mW) plus `AdapterDetails.Watts`. Values like BatteryPower are unsigned-64 bit patterns of negative numbers; must be reinterpreted as Int64.

## Approaches considered
1. SwiftBar plugin (Python): fast, but third-party dependency, no graph, 1-2 s refresh.
2. **Own Swift menu bar app (chosen by user):** live, graph, no dependencies; more code and local ad-hoc code signing.
3. Local web dashboard: nice charts, but a browser tab, not a widget.

## Design (my calls, open to correction)
- Single-file Swift app built with `swiftc`, AppKit `NSStatusItem` + `NSPopover` with SwiftUI content (graph via SwiftUI Charts or a hand-drawn Path if Charts is awkward without Xcode).
- Reads IORegistry directly via IOKit (no spawning `ioreg`), timer 1 s; timer slows down when popover closed is NOT needed, the read is cheap.
- Menu bar text: `17.4W`; when battery discharging while plugged in, show a small marker (e.g. `▼`) since the charger can't keep up. On battery power, show system load instead.
- `LSUIElement` = true (no Dock icon). Quit item in popover.
- Lives in `~/PowerWidget/` (source, build script, `PowerWidget.app`), ad-hoc signed (`codesign -s -`).
- Optional autostart at login via a LaunchAgent plist, installed by a script only if the user wants it.
- Tests: a small pure function for parsing/sign-fixing telemetry, checked against the real values captured today (SystemPowerIn 17419, BatteryPower 18446744073709549893 -> -1723).

## Left to the builder
Exact layout/colors of the popover, graph styling, icon, handling of Macs without PowerTelemetryData (show "—").

## Decisions after logic audit (2026-12-02, opus review, measured on this Mac)
1. **Telemetry refreshes once per 60 s** (`UpdateTime` steps by 60), not 1 Hz. Do not poll at 1 s. Re-read on `IOServiceAddInterestNotification(kIOGeneralInterest)` on AppleSmartBattery + 30 s safety timer + on wake + when the popover opens; add a history sample only when `UpdateTime` changed. UI says how old the data is. Graph covers 15 min (5 min would be ~5 points). A faster SMC source (PSTR) is a later spike, not v1.
2. Menu bar number = `SystemLoad` (what the Mac uses), so it does not jump when unplugging. Unit "Вт" everywhere.
3. Power identity (exact in every sample): `SystemLoad = SystemPowerIn - BatteryPower`, `BatteryPower > 0` = charging. All in mW. Show tenths of a watt; compute battery as `inT - loadT` of the rounded values so rows always add up.
4. State from sign of `BatteryPower`, not `IsCharging`: charging if > +300 mW, discharging if < -300 mW, else holding; leave a state only when |bat| < 150 mW.
5. `SystemPowerIn` is measured at the Mac's port; adapter loss is on top. Label "Із зарядки" (not "з розетки"); wall draw ~= in + loss, shown as an estimate.
6. Adapter load % = `SystemPowerIn / (AdapterVoltage x Current)`, fallback `Watts`; bar capped at 100%. On battery adapter fields are absent: hide adapter rows and limit line. Never use `WallEnergyEstimate`, `TimeRemaining`, `NotChargingReason`.
7. State-dependent copy: chip and rows say "Батарея додає X" only when discharging, "У батарею X" when charging, "утримує заряд" when holding; bar is "Звідки" vs "Куди йде".
8. Menu bar: monospaced digits, fixed item width, reserved slot for the triangle. No AppleSmartBattery / no PowerTelemetryData: show "—".
9. Values arrive from IOKit as signed numbers (use `NSNumber.int64Value`); history keyed by timestamp, gaps drawn as breaks.

## Phase 2: tools tab (OneMenu-like), as built (2026-12-02)
User has OneMenu and wanted similar features in the popover with CPU/memory on top. Built in steps, each agreed in chat:
1. Rings for CPU / memory / disk above the tabs; tabs "Живлення" | "Інструменти" | "Буфер"; "Заборона сну" (IOPMAssertion, off by default, released on quit).
2. Keyboard cleaning: CGEventTap, Accessibility permission. Failsafe 2 min counted from a deadline (not timer ticks), released on sleep and session switch, App Nap held off while locked.
3. Clipboard history: on by default, persisted to Application Support (user's request after first being memory-only), concealed types skipped, search window on a global shortcut with an action menu (paste / paste plain / delete), auto-paste only into the app the window came from.
4. External monitor brightness over DDC (private IOAVService); verified read and same-value write on an LG HDR 4K; per-monitor maximum.
5. Preferences: configurable global shortcuts (Carbon, no permission needed to register), conflict and unsafe-combination checks.
6. Local code-signing certificate so the Accessibility permission survives rebuilds.
Dropped by the user: window manager (built, then removed). Shelved: 80% charge limit.
Opus review (2026-12-02) found 12 issues; all fixed: history deletable when off, paste target, deadline-based failsafe, unsafe shortcuts refused, history excluded from backups and written 0600, shortcut recorder state, per-monitor DDC scaling, memory counter overflow, timers in common run-loop mode, pulse paused when unseen, redraws throttled to ~0.8 s.
Definitions: CPU = busy ticks / total ticks between two samples; memory used = app (internal - purgeable) + wired + compressed pages, like Activity Monitor; disk = used share of "/" counting purgeable space as available.
