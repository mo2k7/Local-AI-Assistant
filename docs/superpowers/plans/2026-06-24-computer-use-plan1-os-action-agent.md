# Computer-Use — Plan 1: OS-Action Agent Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add the Swift "eyes + hands" the Computer-Use Service will drive — the app captures the screen and executes pointer/keyboard/app/shell actions on the real Mac, exposed over the existing IPC as `computer.capture` / `computer.execute`.

**Architecture:** The Python backend (later the Computer-Use Service) sends the app `SystemMessage.lifecycle_event(domain:"computer", action:"capture"|"execute")` requests; the app's new `ComputerUseAgent` handles them — `capture` via the existing `ScreenCaptureService`, `execute` via a new `MacActionExecutor` (CGEvent / NSWorkspace / Process) — and replies via `sendRPC("computer.capture_response"|"computer.execute_response", …)` with the matching `request_id`. This is the same request/response pattern already used for `screen.capture` (orchestrator.py:1493 → IPCClient.sendScreenCapture).

**Tech Stack:** Swift 6 (StrictConcurrency=complete), AppKit/CoreGraphics (`CGEvent`), ScreenCaptureKit (existing `ScreenCaptureService`), the project's IPC (`IPCClient`, `MessageProtocol`, `AnyCodable`).

## Global Constraints (copied from spec + repo)

- **Platform:** macOS only. Real deployment target is **iOS/macOS 26** (Package.swift's `.iOS(.v17)` is stale — do not target 17).
- **Concurrency:** `StrictConcurrency=complete` is on — Sendable/data-race errors are real; fix with real synchronization, never `@unchecked` without a lock.
- **Permissions required before any action:** Accessibility (CGEvent) + Screen Recording (capture). The agent refuses to execute until both are `.authorized` (`PermissionsManager`).
- **Autonomy:** fully autonomous (no per-action confirmation); `run_shell` has **no blocklist** (recorded user decision); kill switch + audit are the only backstops. (Kill switch + audit live in Plan 2/4, not here.)
- **Verify loop (this repo is finicky):**
  - macOS/shared compile: `swift build --package-path ui`
  - iOS-only code: cross-compile (xcodebuild HANGS here):
    `SDK=$(xcrun --sdk iphonesimulator --show-sdk-path); swift build --package-path ui -Xswiftc -sdk -Xswiftc "$SDK" -Xswiftc -target -Xswiftc arm64-apple-ios26.0-simulator -Xcc -isysroot -Xcc "$SDK"`
  - Unit tests: `swift test --package-path ui` (swift-testing; first run compiles swift-syntax, slow).
  - **iCloud dupe ritual — run before every build:** `find ui/AIAgentUI ui/Tests -name "* [0-9].swift"` and delete any hit.
  - On `module cache path … but the path is currently` errors: `rm -rf ui/.build` and rebuild.
- **Verification boundary:** Tasks 1 (model decode) are fully unit-testable here via `swift test`. Tasks 2–6 (CGEvent, capture, IPC wiring, permissions) **compile** here but their runtime behavior — real clicks, real capture, the coordinate calibration — can only be verified in an **interactive macOS session** (marked `⟦ON-DEVICE⟧`).

---

## File Structure

- Create: `ui/AIAgentUI/Services/ComputerUse/ComputerAction.swift` — the action model + JSON decoding (pure, Sendable).
- Create: `ui/AIAgentUI/Services/ComputerUse/MacActionExecutor.swift` — executes a `ComputerAction` (CGEvent / NSWorkspace / Process).
- Create: `ui/AIAgentUI/Services/ComputerUse/ComputerUseAgent.swift` — bridges IPC `computer.*` requests ↔ capture/executor, sends responses.
- Modify: `ui/AIAgentUI/IPC/IPCClient.swift` — add `sendComputerCaptureResponse(...)` and `sendComputerExecuteResponse(...)` (mirror `sendScreenCapture`, ~line 860).
- Modify: `ui/AIAgentUI/App/AppDelegate.swift` — instantiate `ComputerUseAgent`, route `onSystemEvent` `domain:"computer"` events to it.
- Test: `ui/Tests/AIAgentUITests/ComputerUseTests/ComputerActionTests.swift`

Coordinates: the **Service** (Plan 2) denormalizes Gemini-CU's 0–1000 values into **main-display global points (top-left origin)** before sending; this Agent receives final integer point coordinates and executes them directly. The `capture` response therefore reports both the JPEG and the **logical display size in points** (`width_pt`,`height_pt`) so the Service can denormalize. (Exact CGEvent coordinate space — Retina scale, origin — is an `⟦ON-DEVICE⟧` calibration step in Task 2.)

---

### Task 1: ComputerAction model + JSON decoding

**Files:**
- Create: `ui/AIAgentUI/Services/ComputerUse/ComputerAction.swift`
- Test: `ui/Tests/AIAgentUITests/ComputerUseTests/ComputerActionTests.swift`

**Interfaces:**
- Produces: `enum ComputerAction: Sendable, Equatable` with `static func decode(_ dict: [String: Any]) -> ComputerAction?`. Cases: `.click(x:Int,y:Int,button:MouseButton,count:Int)`, `.move(x:Int,y:Int)`, `.typeText(x:Int?,y:Int?,text:String,pressEnter:Bool)`, `.key(keys:[String])`, `.scroll(x:Int,y:Int,dx:Int,dy:Int)`, `.drag(fromX:Int,fromY:Int,toX:Int,toY:Int)`, `.openApp(name:String)`, `.runShell(command:String)`, `.wait(ms:Int)`. `enum MouseButton: String, Sendable { case left, right, middle }`.

- [ ] **Step 1: Write the failing test**

```swift
// ui/Tests/AIAgentUITests/ComputerUseTests/ComputerActionTests.swift
import Foundation
import Testing
@testable import AIAgentApp

@Test func decodesClickWithDefaults() {
    let a = ComputerAction.decode(["type": "click", "x": 100, "y": 220])
    #expect(a == .click(x: 100, y: 220, button: .left, count: 1))
}

@Test func decodesDoubleRightClick() {
    let a = ComputerAction.decode(["type": "click", "x": 5, "y": 6, "button": "right", "count": 2])
    #expect(a == .click(x: 5, y: 6, button: .right, count: 2))
}

@Test func decodesTypeTextWithEnter() {
    let a = ComputerAction.decode(["type": "type_text", "x": 10, "y": 20, "text": "hi", "press_enter": true])
    #expect(a == .typeText(x: 10, y: 20, text: "hi", pressEnter: true))
}

@Test func decodesRunShellAndOpenApp() {
    #expect(ComputerAction.decode(["type": "run_shell", "command": "ls"]) == .runShell(command: "ls"))
    #expect(ComputerAction.decode(["type": "open_app", "name": "Safari"]) == .openApp(name: "Safari"))
}

@Test func returnsNilForUnknownOrMissingFields() {
    #expect(ComputerAction.decode(["type": "frobnicate"]) == nil)
    #expect(ComputerAction.decode(["type": "click", "x": 1]) == nil)   // missing y
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --package-path ui --filter ComputerAction`
Expected: FAIL — `Cannot find 'ComputerAction' in scope`.

- [ ] **Step 3: Write minimal implementation**

```swift
// ui/AIAgentUI/Services/ComputerUse/ComputerAction.swift
import Foundation

enum MouseButton: String, Sendable, Equatable { case left, right, middle }

/// One executable action, already denormalised to main-display global points
/// by the Computer-Use Service. Decoded from the IPC `execute` payload.
enum ComputerAction: Sendable, Equatable {
    case click(x: Int, y: Int, button: MouseButton, count: Int)
    case move(x: Int, y: Int)
    case typeText(x: Int?, y: Int?, text: String, pressEnter: Bool)
    case key(keys: [String])
    case scroll(x: Int, y: Int, dx: Int, dy: Int)
    case drag(fromX: Int, fromY: Int, toX: Int, toY: Int)
    case openApp(name: String)
    case runShell(command: String)
    case wait(ms: Int)

    static func decode(_ d: [String: Any]) -> ComputerAction? {
        guard let type = d["type"] as? String else { return nil }
        func int(_ k: String) -> Int? { (d[k] as? Int) ?? (d[k] as? Double).map(Int.init) }
        switch type {
        case "click":
            guard let x = int("x"), let y = int("y") else { return nil }
            let button = MouseButton(rawValue: (d["button"] as? String) ?? "left") ?? .left
            return .click(x: x, y: y, button: button, count: int("count") ?? 1)
        case "move":
            guard let x = int("x"), let y = int("y") else { return nil }
            return .move(x: x, y: y)
        case "type_text":
            guard let text = d["text"] as? String else { return nil }
            return .typeText(x: int("x"), y: int("y"), text: text, pressEnter: (d["press_enter"] as? Bool) ?? false)
        case "key":
            guard let keys = d["keys"] as? [String], !keys.isEmpty else { return nil }
            return .key(keys: keys)
        case "scroll":
            guard let x = int("x"), let y = int("y") else { return nil }
            return .scroll(x: x, y: y, dx: int("dx") ?? 0, dy: int("dy") ?? 0)
        case "drag":
            guard let fx = int("from_x"), let fy = int("from_y"), let tx = int("to_x"), let ty = int("to_y") else { return nil }
            return .drag(fromX: fx, fromY: fy, toX: tx, toY: ty)
        case "open_app":
            guard let name = d["name"] as? String, !name.isEmpty else { return nil }
            return .openApp(name: name)
        case "run_shell":
            guard let cmd = d["command"] as? String, !cmd.isEmpty else { return nil }
            return .runShell(command: cmd)
        case "wait":
            return .wait(ms: int("ms") ?? 500)
        default:
            return nil
        }
    }
}
```

- [ ] **Step 4: Run test to verify it passes** — `swift test --package-path ui --filter ComputerAction` → PASS.
- [ ] **Step 5: Commit** — `git add ui/AIAgentUI/Services/ComputerUse/ComputerAction.swift ui/Tests/AIAgentUITests/ComputerUseTests/ComputerActionTests.swift && git commit -m "feat(computer-use): ComputerAction model + decoding"`

---

### Task 2: MacActionExecutor — CGEvent pointer/keyboard

**Files:**
- Create: `ui/AIAgentUI/Services/ComputerUse/MacActionExecutor.swift`

**Interfaces:**
- Consumes: `ComputerAction` (Task 1).
- Produces: `struct MacActionExecutor: Sendable { func execute(_ action: ComputerAction) async -> Result<Void, ActionError> }` and `enum ActionError: Error, Sendable { case notPermitted, failed(String) }`. (`openApp`/`runShell` land in Task 3; this task does the CGEvent cases + a `default` that returns `.failure(.failed("unimplemented"))` for them so the file compiles.)

- [ ] **Step 1: Write the implementation** (CGEvent is not unit-testable; verify by compile + `⟦ON-DEVICE⟧`)

```swift
// ui/AIAgentUI/Services/ComputerUse/MacActionExecutor.swift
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
        default:
            return .failure(.failed("unimplemented in MacActionExecutor")) // open_app/run_shell → Task 3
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
}
```

- [ ] **Step 2: Compile** — dupe-check, then `swift build --package-path ui`. Expected: `Build complete!`. (CGEvent symbols resolve on macOS.)
- [ ] **Step 3: ⟦ON-DEVICE⟧ Calibration check** (real Mac, app running with Accessibility granted): from a scratch harness, `await MacActionExecutor().execute(.move(x: 200, y: 200))` and confirm the cursor lands at ~200,200 from the **top-left** of the main display. If it's off by the Retina scale or flipped vertically, adjust the coordinate space here and document it. **Do not proceed to wiring until move/click land where expected.**
- [ ] **Step 4: Commit** — `git add ui/AIAgentUI/Services/ComputerUse/MacActionExecutor.swift && git commit -m "feat(computer-use): MacActionExecutor CGEvent pointer/keyboard"`

---

### Task 3: open_app + run_shell

**Files:** Modify `ui/AIAgentUI/Services/ComputerUse/MacActionExecutor.swift`

**Interfaces:** Replaces the `default` arm of `execute(_:)` with real `openApp`/`runShell` handling.

- [ ] **Step 1: Implement** (replace the `default:` case)

```swift
        case let .openApp(name):
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: name)
                ?? appURL(named: name) {
                let cfg = NSWorkspace.OpenConfiguration()
                do { _ = try await NSWorkspace.shared.openApplication(at: url, configuration: cfg); return .success(()) }
                catch { return .failure(.failed("open_app: \(error.localizedDescription)")) }
            }
            return .failure(.failed("open_app: app not found '\(name)'"))
        case let .runShell(command):
            return runShell(command)            // NO blocklist (recorded decision)
        case let .wait(ms):
            try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
            return .success(())
```

Add the helpers:

```swift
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
```

(Remove the old `default:` arm; keep a `default:` that returns `.failure(.failed("unhandled"))` only if any case is left unmatched.)

- [ ] **Step 2: Compile** — dupe-check + `swift build --package-path ui` → `Build complete!`.
- [ ] **Step 3: ⟦ON-DEVICE⟧** — `execute(.openApp(name:"Safari"))` opens Safari; `execute(.runShell(command:"open -a Calculator"))` opens Calculator.
- [ ] **Step 4: Commit** — `git commit -am "feat(computer-use): open_app + run_shell"`

---

### Task 4: IPCClient response senders

**Files:** Modify `ui/AIAgentUI/IPC/IPCClient.swift` (near `sendScreenCapture`, ~860)

**Interfaces:**
- Produces: `func sendComputerCaptureResponse(requestId:String, imageBase64:String, widthPt:Int, heightPt:Int, error:String) async throws` and `func sendComputerExecuteResponse(requestId:String, ok:Bool, error:String) async throws`.

- [ ] **Step 1: Implement** (mirror `sendScreenCapture`)

```swift
    func sendComputerCaptureResponse(requestId: String, imageBase64: String, widthPt: Int, heightPt: Int, error: String = "") async throws {
        _ = try await sendRPC(method: "computer.capture_response", params: [
            "request_id": AnyCodable(requestId),
            "image_data": AnyCodable(imageBase64),
            "width_pt": AnyCodable(widthPt),
            "height_pt": AnyCodable(heightPt),
            "error": AnyCodable(error),
        ])
    }

    func sendComputerExecuteResponse(requestId: String, ok: Bool, error: String = "") async throws {
        _ = try await sendRPC(method: "computer.execute_response", params: [
            "request_id": AnyCodable(requestId),
            "ok": AnyCodable(ok),
            "error": AnyCodable(error),
        ])
    }
```

- [ ] **Step 2: Compile** — `swift build --package-path ui` → `Build complete!`.
- [ ] **Step 3: Commit** — `git commit -am "feat(computer-use): IPC capture/execute response senders"`

---

### Task 5: ComputerUseAgent — bridge IPC ↔ capture/executor (with permission gate)

**Files:** Create `ui/AIAgentUI/Services/ComputerUse/ComputerUseAgent.swift`

**Interfaces:**
- Consumes: `ComputerAction`, `MacActionExecutor`, `ScreenCaptureService.shared.captureScreen()`, `IPCClient.sendComputer*Response`, `PermissionsManager.shared`.
- Produces: `@MainActor final class ComputerUseAgent { init(ipc: IPCClient); func handle(_ event: IPCSystemEvent) }` — routes `domain == "computer"` events (`action`: `capture` | `execute`).

- [ ] **Step 1: Implement**

```swift
// ui/AIAgentUI/Services/ComputerUse/ComputerUseAgent.swift
import Foundation

@MainActor
final class ComputerUseAgent {
    private let ipc: IPCClient
    private let executor = MacActionExecutor()
    init(ipc: IPCClient) { self.ipc = ipc }

    /// Routes "computer" domain system events. Wire from AppDelegate's onSystemEvent.
    func handle(_ event: IPCSystemEvent) {
        guard event.domain == "computer" else { return }
        guard let requestId = event.payload["request_id"] as? String else { return }
        switch event.action {
        case "capture": Task { await self.doCapture(requestId) }
        case "execute": Task { await self.doExecute(requestId, payload: event.payload) }
        default: break
        }
    }

    private func permissionsOK() -> Bool {
        let pm = PermissionsManager.shared
        return pm.checkPermission(.accessibility) == .authorized
            && pm.checkPermission(.screenRecording) == .authorized
    }

    private func doCapture(_ requestId: String) async {
        guard permissionsOK() else {
            try? await ipc.sendComputerCaptureResponse(requestId: requestId, imageBase64: "", widthPt: 0, heightPt: 0, error: "permissions_missing")
            return
        }
        do {
            let shot = try await ScreenCaptureService.shared.captureScreen()
            let sizePt = NSScreen.main?.frame.size ?? .zero
            try await ipc.sendComputerCaptureResponse(
                requestId: requestId,
                imageBase64: shot.imageData.base64EncodedString(),
                widthPt: Int(sizePt.width), heightPt: Int(sizePt.height))
        } catch {
            try? await ipc.sendComputerCaptureResponse(requestId: requestId, imageBase64: "", widthPt: 0, heightPt: 0, error: "\(error)")
        }
    }

    private func doExecute(_ requestId: String, payload: [String: Any]) async {
        guard permissionsOK() else {
            try? await ipc.sendComputerExecuteResponse(requestId: requestId, ok: false, error: "permissions_missing"); return
        }
        guard let actionDict = payload["action"] as? [String: Any],
              let action = ComputerAction.decode(actionDict) else {
            try? await ipc.sendComputerExecuteResponse(requestId: requestId, ok: false, error: "bad_action"); return
        }
        let result = await executor.execute(action)
        switch result {
        case .success: try? await ipc.sendComputerExecuteResponse(requestId: requestId, ok: true)
        case .failure(let e): try? await ipc.sendComputerExecuteResponse(requestId: requestId, ok: false, error: "\(e)")
        }
    }
}
```

- [ ] **Step 2: Compile** — dupe-check + `swift build --package-path ui` → `Build complete!`. (Confirm `IPCSystemEvent.payload` is `[String: Any]` — per research it is `payload: [String: Any]`.)
- [ ] **Step 3: Commit** — `git commit -am "feat(computer-use): ComputerUseAgent IPC bridge + permission gate"`

---

### Task 6: Wire into AppDelegate

**Files:** Modify `ui/AIAgentUI/App/AppDelegate.swift`

**Interfaces:** Consumes `ComputerUseAgent`; routes the existing `IPCClient.onSystemEvent` to it for `domain == "computer"`.

- [ ] **Step 1: Implement** — where the app sets up IPC callbacks, add:

```swift
    // Stored property on AppDelegate:
    private var computerUseAgent: ComputerUseAgent?

    // After the IPCClient is created (reuse the existing instance):
    let cuAgent = ComputerUseAgent(ipc: ipcClient)
    self.computerUseAgent = cuAgent
    let priorSystemHandler = ipcClient.onSystemEvent
    ipcClient.onSystemEvent = { [weak cuAgent] event in
        priorSystemHandler?(event)          // preserve existing routing
        Task { @MainActor in cuAgent?.handle(event) }
    }
```

(If `onSystemEvent` already has a single owner, instead add `cuAgent?.handle(event)` inside that owner's closure — do not drop existing handling.)

- [ ] **Step 2: Compile** — `swift build --package-path ui` → `Build complete!`.
- [ ] **Step 3: ⟦ON-DEVICE⟧ end-to-end smoke** — with the backend sending a `computer`/`capture` then `computer`/`execute(move)` lifecycle event, confirm the app returns a `computer.capture_response` with a non-empty image + correct `width_pt/height_pt`, and the cursor moves. (The sender side is Plan 2; until then, drive it from a test harness.)
- [ ] **Step 4: Commit** — `git commit -am "feat(computer-use): route computer.* IPC events to ComputerUseAgent"`

---

## Self-Review

- **Spec coverage (§5.2 OS-Action Agent + §6 interface):** capture (Task 5) ✓, execute pointer/keyboard (Task 2) ✓, open_app/run_shell (Task 3) ✓, permissions gate (Task 5) ✓, `computer.capture_response`/`computer.execute_response` (Task 4) ✓, IPC routing (Task 6) ✓. Presence overlay + kill switch = Plan 4 (not here). Coordinate denormalization = Plan 2 (Service) — this Agent receives final points; capture reports `width_pt/height_pt` so the Service can denormalize ✓.
- **Type consistency:** `ComputerAction` cases/decoder used identically in Tasks 1/2/3/5; `sendComputer*Response` signatures match their calls in Task 5; `IPCSystemEvent{domain,action,payload:[String:Any]}` matches research item 6.
- **Placeholders:** none — every code step is complete; `⟦ON-DEVICE⟧` steps are explicit runtime-verification gates, not missing code.
- **Known risk to calibrate on-device (Task 2 Step 3):** CGEvent global-coordinate origin/Retina scaling — must be confirmed against a real display before the loop is trusted.
