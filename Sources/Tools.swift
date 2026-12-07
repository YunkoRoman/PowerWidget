import Cocoa
import ApplicationServices

/// "Keyboard cleaning": swallows every key press (including media keys) while on, so the keys can be wiped.
/// Needs the Accessibility permission. Mouse and trackpad keep working, so it can always be switched off from the popover.
final class KeyboardLock {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private(set) var isOn = false

    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!

    /// Returns nil when the lock is on, or a message saying what is missing.
    func start() -> String? {
        if isOn { return nil }
        guard AXIsProcessTrusted() else {
            // shows the system's own permission prompt; the user decides
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            return "Потрібен дозвіл «Спеціальні можливості» для PowerWidget. Увімкніть його в налаштуваннях і спробуйте ще раз."
        }
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, CGEventType(rawValue: 14)!]   // 14 = media/system keys
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: mask, callback: { _, type, event, refcon in
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {   // the system switched the tap off: switch it back on
                if let refcon, let t = Unmanaged<KeyboardLock>.fromOpaque(refcon).takeUnretainedValue().tap {
                    CGEvent.tapEnable(tap: t, enable: true)
                }
                return Unmanaged.passUnretained(event)
            }
            return nil   // swallow the key
        }, userInfo: me) else {
            return "Не вдалося перехопити клавіатуру. Перевірте дозвіл «Спеціальні можливості»."
        }
        tap = t
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        isOn = true
        return nil
    }

    func stop() {
        guard isOn else { return }
        if let t = tap { CGEvent.tapEnable(tap: t, enable: false); CFMachPortInvalidate(t) }
        if let s = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
        tap = nil; source = nil; isOn = false
    }
}
