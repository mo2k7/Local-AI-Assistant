#if os(macOS)
import CoreGraphics
import Foundation

/// Posts one event. A seam so tests record events instead of posting them.
protocol EventPosting {
    func post(_ event: CGEvent)
}

struct HIDEventPoster: EventPosting {
    func post(_ event: CGEvent) { event.post(tap: .cghidEventTap) }
}

/// Builders for the executor's synthetic input. Every event:
/// - comes from a PRIVATE event source (never `.hidSystemState`, so the
///   owner's held modifiers never leak into it and it is never mistaken for
///   hardware input), whose `localEventsSuppressionInterval` is 0 so posting
///   never suppresses the owner's real mouse/keyboard (owner input = take over);
/// - carries `LiveInput.syntheticTag` in `eventSourceUserData`, which is how the
///   owner-input monitor tells our events from the owner's.
enum SyntheticEvents {
    static func makeSource() -> CGEventSource? {
        guard let source = CGEventSource(stateID: .privateState) else { return nil }
        source.localEventsSuppressionInterval = 0
        source.userData = LiveInput.syntheticTag
        return source
    }

    private static func tagged(_ event: CGEvent?) -> CGEvent? {
        event?.setIntegerValueField(.eventSourceUserData, value: LiveInput.syntheticTag)
        return event
    }

    static func mouse(_ type: CGEventType, at point: CGPoint, button: CGMouseButton, clickState: Int64 = 1,
                      source: CGEventSource?) -> CGEvent? {
        let e = tagged(CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button))
        e?.setIntegerValueField(.mouseEventClickState, value: clickState)
        return e
    }

    static func key(_ code: CGKeyCode, down: Bool, flags: CGEventFlags, source: CGEventSource?) -> CGEvent? {
        let e = tagged(CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down))
        e?.flags = flags
        return e
    }

    /// Key events carrying `chunk` (≤ 20 UTF-16 units) as their Unicode string.
    static func unicode(_ chunk: [UniChar], down: Bool, source: CGEventSource?) -> CGEvent? {
        let e = tagged(CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down))
        var units = chunk
        e?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
        e?.flags = []
        return e
    }

    static func scroll(lines vertical: Int32, horizontal: Int32, at point: CGPoint, source: CGEventSource?) -> CGEvent? {
        let e = tagged(CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2,
                               wheel1: vertical, wheel2: horizontal, wheel3: 0))
        e?.location = point
        return e
    }

    // MARK: Keys

    struct Combo: Equatable {
        let keyCode: CGKeyCode
        let flags: CGEventFlags
    }

    static let modifiers: [String: CGEventFlags] = [
        "cmd": .maskCommand, "command": .maskCommand,
        "shift": .maskShift,
        "option": .maskAlternate, "opt": .maskAlternate, "alt": .maskAlternate,
        "ctrl": .maskControl, "control": .maskControl,
        "fn": .maskSecondaryFn,
    ]

    /// US-ANSI virtual key codes.
    static let keyCodes: [String: CGKeyCode] = {
        var m: [String: CGKeyCode] = [
            "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11,
            "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "o": 31, "u": 32, "i": 34, "p": 35,
            "l": 37, "j": 38, "k": 40, "n": 45, "m": 46,
            "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "9": 25, "7": 26, "8": 28, "0": 29,
            "=": 24, "-": 27, "]": 30, "[": 33, "'": 39, ";": 41, "\\": 42, ",": 43, "/": 44, ".": 47,
            "`": 50,
            "return": 36, "enter": 36, "kp_enter": 76, "keypad_enter": 76, "tab": 48, "space": 49,
            "delete": 51, "backspace": 51, "forwarddelete": 117, "forward_delete": 117,
            "escape": 53, "esc": 53,
            "home": 115, "end": 119, "pageup": 116, "page_up": 116, "pagedown": 121, "page_down": 121,
            "left": 123, "right": 124, "down": 125, "up": 126,
        ]
        let fkeys: [CGKeyCode] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
        for (i, code) in fkeys.enumerated() { m["f\(i + 1)"] = code }
        return m
    }()

    /// `cmd+shift+4` → key code + flags. Nil for an unknown name, no key, or
    /// more than one non-modifier key: never a wrong key.
    static func parseCombo(_ combo: String) -> Combo? {
        let parts = combo.lowercased().split(separator: "+", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        // "cmd++" style: a trailing empty part means the "+" key, which we don't map.
        guard !parts.isEmpty, !parts.contains(where: \.isEmpty) else { return nil }
        var flags: CGEventFlags = []
        var key: CGKeyCode?
        for part in parts {
            if let f = modifiers[part] { flags.insert(f); continue }
            guard key == nil, let code = keyCodes[part] else { return nil }
            key = code
        }
        guard let key else { return nil }
        return Combo(keyCode: key, flags: flags)
    }
}
#endif
