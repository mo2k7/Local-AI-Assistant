#if os(macOS)
import Carbon
import CoreGraphics
import Foundation

/// Posts one event. A seam so tests record events instead of posting them.
protocol EventPosting: Sendable {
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

    /// `combo` (R39 vocabulary) → key code + flags on the CURRENT keyboard
    /// layout (Ruling 55a). Named keys use fixed virtual key codes; character
    /// keys are looked up in `layout` (shift added for shifted characters).
    /// Nil when the combo is not in the vocabulary or the layout can't type the
    /// character: never a guessed or US key.
    static func resolve(_ combo: String, layout: any KeyboardLayoutProviding) async -> Combo? {
        guard let parsed = KeyVocabulary.parse(combo) else { return nil }
        if let code = KeyVocabulary.namedKeyCodes[parsed.key] {
            return Combo(keyCode: code, flags: parsed.flags)
        }
        let character: Character = parsed.key == "plus" ? "+" : Character(parsed.key)
        guard let stroke = await layout.keyStroke(for: character) else { return nil }
        var flags = parsed.flags
        if stroke.shift { flags.insert(.maskShift) }
        return Combo(keyCode: stroke.keyCode, flags: flags)
    }
}

/// The key-name vocabulary of Ruling 39 (task-3-report.md; Python
/// `actions.KEY_MODIFIERS` / `KEY_NAMES`). The backend folds aliases before it
/// builds the payload, so only canonical names are accepted here.
enum KeyVocabulary {
    static let modifiers = ["cmd", "ctrl", "option", "shift", "fn"]
    static let modifierFlags: [String: CGEventFlags] = [
        "cmd": .maskCommand, "ctrl": .maskControl, "option": .maskAlternate, "shift": .maskShift,
        "fn": .maskSecondaryFn,
    ]
    static let namedKeys: [String] = [
        "return", "keypad_enter", "tab", "space", "delete", "forward_delete", "escape",
        "home", "end", "pageup", "pagedown", "up", "down", "left", "right", "help", "plus",
    ] + (1...20).map { "f\($0)" }
    static let characterKeys: [String] = "abcdefghijklmnopqrstuvwxyz0123456789".map(String.init)
        + "`-=[]\\;',./~!@#$%^&*()_{}|:\"<>?".map(String.init)
    static let keyNames: [String] = namedKeys + characterKeys
    private static let keyNameSet = Set(keyNames)

    /// Fixed virtual key codes for the named keys ("plus" is a character key).
    static let namedKeyCodes: [String: CGKeyCode] = {
        var m: [String: CGKeyCode] = [
            "return": 36, "keypad_enter": 76, "tab": 48, "space": 49, "delete": 51, "forward_delete": 117,
            "escape": 53, "home": 115, "end": 119, "pageup": 116, "pagedown": 121, "up": 126, "down": 125,
            "left": 123, "right": 124, "help": 114,
        ]
        let fkeys: [CGKeyCode] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111,
                                  105, 107, 113, 106, 64, 79, 80, 90]
        for (i, code) in fkeys.enumerated() { m["f\(i + 1)"] = code }
        return m
    }()

    struct Parsed: Equatable {
        let flags: CGEventFlags
        let key: String
    }

    /// Zero or more distinct modifiers, then exactly one key, joined by "+".
    static func parse(_ combo: String) -> Parsed? {
        let parts = combo.lowercased().split(separator: "+", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard let key = parts.last, keyNameSet.contains(key), !parts.contains(where: \.isEmpty) else { return nil }
        var flags: CGEventFlags = []
        var seen: Set<String> = []
        for part in parts.dropLast() {
            guard let flag = modifierFlags[part], seen.insert(part).inserted else { return nil }
            flags.insert(flag)
        }
        return Parsed(flags: flags, key: key)
    }
}

/// One key on the current keyboard layout.
struct KeyStroke: Equatable, Sendable {
    let keyCode: CGKeyCode
    /// The character needs shift on this layout (e.g. "#" on US).
    let shift: Bool
}

/// Which key types a character on the current input source.
protocol KeyboardLayoutProviding: Sendable {
    func keyStroke(for character: Character) async -> KeyStroke?
}

/// The current keyboard layout via Text Input Sources + `UCKeyTranslate`,
/// cached per input-source id. Input sources without a Unicode key layout
/// (some input methods) yield no keys, so character keys are refused there.
struct SystemKeyboardLayout: KeyboardLayoutProviding {
    func keyStroke(for character: Character) async -> KeyStroke? {
        await MainActor.run { Self.currentTable()[character] }
    }

    @MainActor private static var cache: [String: [Character: KeyStroke]] = [:]

    @MainActor static func currentTable() -> [Character: KeyStroke] {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() else { return [:] }
        let id: String = {
            guard let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return "" }
            return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
        }()
        if let cached = cache[id] { return cached }
        guard let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return [:] }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return [:] }
        var table: [Character: KeyStroke] = [:]
        bytes.withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { layout in
            for shift in [false, true] {
                let modifiers: UInt32 = shift ? UInt32((shiftKey >> 8) & 0xFF) : 0
                for code in 0..<UInt16(128) {
                    var dead: UInt32 = 0
                    var length = 0
                    var chars = [UniChar](repeating: 0, count: 4)
                    let status = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), modifiers,
                                                UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask),
                                                &dead, chars.count, &length, &chars)
                    guard status == noErr, length == 1,
                          let scalar = Unicode.Scalar(chars[0]) else { continue }
                    let ch = Character(scalar)
                    if table[ch] == nil { table[ch] = KeyStroke(keyCode: CGKeyCode(code), shift: shift) }
                }
            }
        }
        cache[id] = table
        return table
    }
}
#endif
