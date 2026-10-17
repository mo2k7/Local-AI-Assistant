import AppKit
import CoreGraphics

enum ActionError: Error, Sendable { case notPermitted, failed(String) }

/// Executes a denormalised ComputerAction on the real Mac via CGEvent.
/// Coordinates are main-display GLOBAL points, top-left origin.
struct MacActionExecutor: Sendable {

    func execute(_ action: ComputerAction) async -> Result<Void, ActionError> {
        switch action {
        case let .move(x, y):
            return post { CGWarpMouseCursorPosition(CGPoint(x: x, y: y)) == .success ? () : nil } ?? .failure(.failed("move"))
        case let .click(x, y, button, count):
            return clickEvent(x: x, y: y, button: button, count: count)
        case let .typeText(x, y, text, pressEnter):
            if let x, let y { _ = clickEvent(x: x, y: y, button: .left, count: 1) }
            typeString(text)
            if pressEnter { keyTap(keyCode: 36, flags: []) } // return
            return .success(())
        case let .key(keys):
            return keyCombo(keys)
        case let .scroll(x, y, dx, dy):
            CGWarpMouseCursorPosition(CGPoint(x: x, y: y))
            let ev = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                             wheel1: Int32(dy), wheel2: Int32(dx), wheel3: 0)
            ev?.post(tap: .cghidEventTap)
            return .success(())
        case let .drag(fx, fy, tx, ty):
            return dragEvent(fromX: fx, fromY: fy, toX: tx, toY: ty)
        case let .openApp(name):
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: name)
                ?? appURL(named: name) {
                let cfg = NSWorkspace.OpenConfiguration()
                do { _ = try await NSWorkspace.shared.openApplication(at: url, configuration: cfg); return .success(()) }
                catch { return .failure(.failed("open_app: \(error.localizedDescription)")) }
            }
            return .failure(.failed("open_app: app not found '\(name)'"))
        case let .runShell(command):
            // No blocklist here: the backend only dispatches a run_shell after
            // the user approved this EXACT command in the approval prompt.
            return runShell(command)
        case let .wait(ms):
            try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
            return .success(())
        case let .navigate(urlString):
            // NSWorkspace.open honours ANY registered scheme (file:, smb:,
            // x-apple.systempreferences:, zoommtg:, ...). Only web URLs pass.
            guard let url = Self.validatedNavigateURL(urlString) else {
                return .failure(.failed("navigate: refused non-http(s) url"))
            }
            return NSWorkspace.shared.open(url) ? .success(()) : .failure(.failed("navigate: open failed"))
        }
    }

    // MARK: - URL policy

    private static let allowedNavigateSchemes: Set<String> = ["http", "https"]

    /// The ONLY URLs `navigate` may open: `http`/`https` with a non-empty host.
    /// A bare host ("example.com/path") gets `https://`. Anything that already
    /// names a scheme must be http(s) — mirrors `normalize_navigate_url` in
    /// `agent_host/computer_use/translate.py`. Fails closed (returns nil).
    static func validatedNavigateURL(_ raw: String) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if s.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) { return nil }
        if !hasExplicitScheme(s) { s = "https://" + s }
        guard let comps = URLComponents(string: s),
              let scheme = comps.scheme?.lowercased(),
              allowedNavigateSchemes.contains(scheme),
              let host = comps.host, !host.isEmpty,
              !host.contains(where: { $0.isWhitespace }),
              let url = comps.url,
              url.scheme?.lowercased() == scheme else {
            return nil
        }
        return url
    }

    /// RFC 3986 scheme prefix: ALPHA *( ALPHA / DIGIT / "+" / "-" / "." ) ":"
    private static func hasExplicitScheme(_ s: String) -> Bool {
        guard let colon = s.firstIndex(of: ":") else { return false }
        let candidate = s[s.startIndex..<colon]
        guard let first = candidate.unicodeScalars.first,
              CharacterSet.letters.contains(first), first.isASCII else { return false }
        return candidate.unicodeScalars.allSatisfy {
            $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "+" || $0 == "-" || $0 == ".")
        }
    }

    // MARK: - CGEvent helpers
    private func post(_ block: () -> Void?) -> Result<Void, ActionError>? {
        block(); return .success(())
    }
    private func cgButton(_ b: MouseButton) -> CGMouseButton { b == .right ? .right : (b == .middle ? .center : .left) }
    private func downType(_ b: MouseButton) -> CGEventType { b == .right ? .rightMouseDown : .leftMouseDown }
    private func upType(_ b: MouseButton) -> CGEventType { b == .right ? .rightMouseUp : .leftMouseUp }

    private func clickEvent(x: Int, y: Int, button: MouseButton, count: Int) -> Result<Void, ActionError> {
        let pt = CGPoint(x: x, y: y)
        for i in 1...max(1, count) {
            guard let down = CGEvent(mouseEventSource: nil, mouseType: downType(button), mouseCursorPosition: pt, mouseButton: cgButton(button)),
                  let up = CGEvent(mouseEventSource: nil, mouseType: upType(button), mouseCursorPosition: pt, mouseButton: cgButton(button)) else {
                return .failure(.failed("click event create"))
            }
            down.setIntegerValueField(.mouseEventClickState, value: Int64(i))
            up.setIntegerValueField(.mouseEventClickState, value: Int64(i))
            down.post(tap: .cghidEventTap); up.post(tap: .cghidEventTap)
        }
        return .success(())
    }

    private func dragEvent(fromX: Int, fromY: Int, toX: Int, toY: Int) -> Result<Void, ActionError> {
        let a = CGPoint(x: fromX, y: fromY), b = CGPoint(x: toX, y: toY)
        CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: a, mouseButton: .left)?.post(tap: .cghidEventTap)
        CGEvent(mouseEventSource: nil, mouseType: .leftMouseDragged, mouseCursorPosition: b, mouseButton: .left)?.post(tap: .cghidEventTap)
        CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: b, mouseButton: .left)?.post(tap: .cghidEventTap)
        return .success(())
    }

    private func typeString(_ s: String) {
        for scalarChunk in s.unicodeScalars.map({ String($0) }) {
            guard let ev = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true) else { continue }
            var utf16 = Array(scalarChunk.utf16)
            ev.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: &utf16)
            ev.post(tap: .cghidEventTap)
            if let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) {
                up.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: &utf16)
                up.post(tap: .cghidEventTap)
            }
        }
    }

    private func keyTap(keyCode: CGKeyCode, flags: CGEventFlags) {
        let down = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true)
        down?.flags = flags; down?.post(tap: .cghidEventTap)
        let up = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: false)
        up?.flags = flags; up?.post(tap: .cghidEventTap)
    }

    /// Maps tokens like ["cmd","a"] → a flagged key tap. Extend `keyMap` as needed.
    private func keyCombo(_ keys: [String]) -> Result<Void, ActionError> {
        var flags: CGEventFlags = []
        var code: CGKeyCode? = nil
        let keyMap: [String: CGKeyCode] = ["a":0,"c":8,"v":9,"x":7,"z":6,"s":1,"t":17,"w":13,"l":37,
            "r":15,"f":3,"n":45,"g":5,"[":33,"]":30,
            "return":36,"enter":36,"tab":48,"space":49,"delete":51,"escape":53,"esc":53,
            "left":123,"right":124,"down":125,"up":126]
        for k in keys {
            switch k.lowercased() {
            case "cmd","command": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "opt","option","alt": flags.insert(.maskAlternate)
            case "ctrl","control": flags.insert(.maskControl)
            default: code = keyMap[k.lowercased()]
            }
        }
        guard let code else { return .failure(.failed("unknown key in \(keys)")) }
        keyTap(keyCode: code, flags: flags)
        return .success(())
    }

    // MARK: - App / shell helpers
    private func appURL(named name: String) -> URL? {
        // Try by display name in /Applications and system apps.
        let candidates = ["/Applications/\(name).app", "/System/Applications/\(name).app"]
        for p in candidates where FileManager.default.fileExists(atPath: p) { return URL(fileURLWithPath: p) }
        return nil
    }

    private func runShell(_ command: String) -> Result<Void, ActionError> {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
        proc.arguments = ["-c", command]
        do { try proc.run() } catch { return .failure(.failed("run_shell: \(error.localizedDescription)")) }
        return .success(())   // fire-and-forget; audit happens in the Service (Plan 2)
    }
}
