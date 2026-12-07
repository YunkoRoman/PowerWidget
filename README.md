# PowerWidget

macOS menu bar app for a MacBook (Apple Silicon, macOS 13+): how much power the Mac draws and where it goes, battery data and forecast, CPU/MEM/DISK rings, and a few small tools. No third-party dependencies, no sudo, no Xcode: it is built with `swiftc` from the Command Line Tools.

The interface is in Ukrainian. Current state: 2026-12-02.

## What it does

**Menu bar.** Only a pulsing coloured dot, no numbers. It is the status item's own image, so macOS dims it on an inactive display like any other icon.

| Colour | Meaning |
|---|---|
| green | battery is charging |
| red | charger cannot keep up: the battery adds energy while plugged in |
| blue | plugged in, battery holds its charge |
| yellow | running on battery |
| grey | no data |

The tooltip says the same in words. The pulse stops while the display sleeps or the screen is locked.

**Popover** (click the dot; 400 pt wide, scrolls when taller than the screen). CPU / MEM / DISK rings on top, a pinned footer with battery state, a gear for preferences and Quit. Three tabs:

- **Живлення:** watts the Mac uses, where they come from (adapter / battery), adapter loss, adapter rating, voltage and amperage, battery health, cycles, temperature, forecast "time to full / empty", a 15-minute graph.
- **Інструменти:**
  - *Заборона сну*: keeps the display and Mac awake (IOPMAssertion), released on quit.
  - *Очищення клавіатури*: swallows every key (event tap) for at most 2 minutes so the keys can be wiped; mouse and trackpad keep working. Releases itself on timeout, sleep and user switch. Needs the Accessibility permission.
  - *Яскравість зовнішнього монітора*: slider over DDC/CI, shown only if a monitor answers. Uses private IOAVService calls, so it may stop working after a macOS update.
  - *Вхід монітора*: shown under the slider only if an LG monitor (EDID vendor `GSM`) answers. One button per input: the list comes from the monitor's DDC capabilities string (`60(11 12 0F 10)` on the WK95U), read once. The WK95U lists a fourth input (`10`) that does not exist physically (it has HDMI x2, one DisplayPort and a headphone jack), so only HDMI 1, HDMI 2 and DP get buttons. LG ignores the standard input write (VCP `0x60`), so it sends LG's vendor command (VCP `0xF4`, sub-address `0x50`): `0x90` HDMI 1, `0x91` HDMI 2, `0xD0` DP (the DP value is from LG-owner reports, not yet tried here). The active input is not shown: an LG answers the standard read with a fixed value (it said DisplayPort 1 while the Mac was on HDMI 1). Ported from the [Linux version](https://github.com/YunkoRoman/PowerWidget-linux). Limit: the monitor may hear the Mac only while the Mac's input is active, so switching back may need the monitor's joystick.
- **Буфер:** clipboard history, on by default. Text only, up to 20 entries, newest first, with the source app. Password-manager copies (concealed/transient pasteboard types) are skipped.
  - Saved to `~/Library/Application Support/PowerWidget/clipboard.json` (file 0600, folder 0700, excluded from Time Machine), so it survives restarts. The text is stored unencrypted. "Очистити історію" / "Видалити збережену історію" removes the entries and the file.
  - A separate search window opens with a global shortcut (default `⇧⌘V`): type to search, ↑/↓ choose, Enter (or a click) opens an action menu: Вставити (`O`), Вставити як звичайний текст (`P`), Видалити (`Delete`). Paste presses ⌘V in the app the window was opened from (needs Accessibility).

**Preferences** (gear): the switch "Запускати при вході в систему" (a Login Item through `SMAppService`, off by default; visible in System Settings → General → Login Items), and global shortcuts for "Вікно історії буфера", "Відкрити віджет", "Заборона сну". Click a field, press a combination. Single ⌘C, ⌘V, ⌥S and similar are refused; ⌘⇧+key, two of ⌘⌥⌃, or an F key with one modifier are allowed. If another app (for example OneMenu) owns the same combination, macOS reports no error and that app may win: change it in either app.

Not built, by decision: window manager (removed on request), charge limit to 80% (shelved; the SMC key `CHTE` exists but writing needs root, or macOS 26.4+ has it natively).

## Data sources

- **IORegistry `AppleSmartBattery`:** `PowerTelemetryData` (SystemPowerIn, SystemLoad, BatteryPower, AdapterEfficiencyLoss, SystemVoltageIn, SystemCurrentIn; mW/mV/mA, refreshed once per 60 s), `AdapterDetails`, capacity, cycles, temperature, cell count. Values are read as signed `Int64`.
- **AppleSMC** (`Sources/SMC.c`, no root): `PSTR` (system power), `PDTR` (DC input), `PPBR` (battery power), updated every second. This is the live source between the minute snapshots.
- **Identity:** `SystemLoad = SystemPowerIn − BatteryPower`; `BatteryPower > 0` means charging.
- **State:** charging if the battery power is above +300 mW, discharging below −300 mW, otherwise holding; a state is left only when |bat| < 150 mW. Computed from a 30-sample average. The averaging windows reset on plug/unplug.
- **Forecast:** `percent × maxMAh × cells × 3.8 V / 1000` divided by the 2-minute average power; charging slows near 100%.
- **CPU** from host tick deltas, **MEM** = (internal − purgeable) + wired + compressed pages like Activity Monitor, **DISK** = used share of `/` counting purgeable space as free.

## Layout

```
Sources/Core.swift        pure logic and models (tested): telemetry, state, forecast, clipboard list, shortcuts
Sources/System.swift      CPU/MEM/DISK, sleep assertion
Sources/Store.swift       PowerStore: sampling, state, clipboard, shortcuts, lock, brightness
Sources/PopoverView.swift SwiftUI popover, tabs, preferences, shortcut recorder
Sources/ClipPanel.swift   global hotkeys (Carbon), clipboard search window
Sources/Tools.swift       keyboard lock (CGEventTap)
Sources/Display.swift     DDC brightness
Sources/SMC.c / SMC.h     AppleSMC float reads
Sources/main.swift        status item, pulsing dot, app delegate
Tests/main.swift          62 checks
Tools/                    make-icon.swift, make-signing-cert.sh, measure.sh
docs/                     design notes and decisions
```

## Build, test, measure

```
./build.sh                 # builds PowerWidget.app, signs it, copies it to ~/Applications (Launchpad); --no-install skips the copy
swiftc Sources/Core.swift Tests/main.swift -o /tmp/pwtests && /tmp/pwtests   # expect ALL PASSED
Tools/measure.sh [sec]     # disk, memory, CPU, wakeups of the running app
Tools/make-signing-cert.sh # one time, see below
```

**Signing and permissions.** macOS ties the Accessibility permission to the code signature. An ad-hoc signature changes with every build and resets the permission. `Tools/make-signing-cert.sh` creates a self-signed certificate "PowerWidget Local Signing" in its own keychain (`~/Library/Keychains/powerwidget-signing.keychain-db`, empty password); trust it once with

```
security add-trusted-cert -r trustRoot -p codeSign -k ~/Library/Keychains/powerwidget-signing.keychain-db <cert.pem>
```

`build.sh` then signs with it, temporarily adding that keychain to the search list and restoring the list afterwards. After the first signed build, grant PowerWidget in System Settings → Privacy & Security → Accessibility (remove and re-add the entry if the switch is on but nothing works). Later rebuilds keep the permission.

## Resource budget

The app has to stay tiny. Baseline on the M1 Air with the popover closed: disk ≈ 0.56 MB, memory ≈ 12 MB, CPU ≈ 2.5% (almost all of it is the 10 fps dot animation; a Core Animation pulse cost the window server +20% and was rejected), ≈0 wakeups per second when the screen is off. With the popover open: ≈ 45–60 MB and a few percent CPU. Rules: popover content exists only while open; 1 s system sampling runs only while open; the clipboard poll (0.7 s) is the only always-on work besides the power tick; rerun `Tools/measure.sh` after every change.

## Known limits

- Live behaviour of tabs, shortcut recorder, auto-paste and the dot on a second display is checked by the owner by eye; automated checks cover logic, the file format, signing and resource use.
- The clipboard shortcut and the OneMenu shortcut can collide (see Preferences).
- Clipboard text on disk is not encrypted; rely on FileVault.
- Launch at login is a switch in Preferences and is off until you turn it on; it registers the copy that is running (use the one in `~/Applications`).
- `docs/` keeps the original design and audit decisions; where they disagree with this file (menu bar number, `LSUIElement`, project location), this file is current.
