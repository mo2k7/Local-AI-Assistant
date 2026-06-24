# Computer-Use — Plan 4: Spotlight Presence + Kill Switch Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:subagent-driven-development or superpowers:executing-plans. `- [ ]` checkboxes.

**Goal:** The "agent is driving" visual — a full-screen, click-through overlay that dims everything except a spotlight tracking the agent's action point, with a warm agent cursor + status caption, escalating to amber on high-stakes steps with a `⌘⌥Esc` stop hint — plus the kill switch itself.

**Architecture:** A new transparent full-screen `NSPanel` (`PresenceOverlayController`, based on the existing `FloatingPanelController` pattern: `level = .floating`, `isOpaque = false`, clear background, `collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]`, plus `ignoresMouseEvents = true`). A pure `PresenceState` model maps each `domain:"computer"` step event → overlay state; the overlay's SwiftUI view animates to it. `GlobalHotkeyManager` registers `⌘⌥Esc` → sends `computer.stop` and tears the overlay down.

**Tech Stack:** Swift 6, AppKit (`NSPanel`), SwiftUI/CoreAnimation, the existing `GlobalHotkey`, `IPCClient`.

## Global Constraints
- Overlay must be **click-through** (`ignoresMouseEvents = true`) so it never blocks the agent's own clicks.
- Presence is **non-gating** — amber is a heads-up only (full-autonomy decision).
- Spotlight position = the action's `(x, y)` in display points (already denormalized by the Service).
- Verify: `swift test --package-path ui --filter Presence` for the model; overlay rendering + hotkey are `⟦ON-DEVICE⟧`. Run the iCloud dupe ritual before builds.

---

## File Structure
- Create `ui/AIAgentUI/Services/ComputerUse/PresenceState.swift` — pure state + `from(stepPayload:)`.
- Create `ui/AIAgentUI/Window/PresenceOverlayController.swift` — the overlay panel + SwiftUI host.
- Create `ui/AIAgentUI/Views/ComputerUse/PresenceOverlayView.swift` — the Spotlight SwiftUI view.
- Modify `ui/AIAgentUI/Services/ComputerUse/ComputerUseAgent.swift` — drive the overlay on step/done.
- Modify `ui/AIAgentUI/App/AppDelegate.swift` — register `⌘⌥Esc` kill switch.
- Modify `ui/AIAgentUI/IPC/IPCClient.swift` — `sendComputerStop()`.
- Test `ui/Tests/AIAgentUITests/ComputerUseTests/PresenceStateTests.swift`

---

### Task 1: PresenceState model

**Files:** Create `PresenceState.swift`; Test `PresenceStateTests.swift`
**Interfaces:** Produces `enum PresenceState: Sendable, Equatable { case idle; case acting(x:Int,y:Int,caption:String); case highStakes(x:Int,y:Int,caption:String,hint:String); case done }` and `static func from(action:String, payload:[String:Any]) -> PresenceState`.

- [ ] **Step 1: Failing test**
```swift
// ui/Tests/AIAgentUITests/ComputerUseTests/PresenceStateTests.swift
import Foundation
import Testing
@testable import AIAgentApp

@Test func stepWithActionBecomesActing() {
    let s = PresenceState.from(action: "step", payload: [
        "text": "Clicking Compose",
        "action": ["type": "click", "x": 120, "y": 240],
        "high_stakes": false,
    ])
    #expect(s == .acting(x: 120, y: 240, caption: "Clicking Compose"))
}

@Test func highStakesStepEscalates() {
    let s = PresenceState.from(action: "step", payload: [
        "text": "Sending email",
        "action": ["type": "run_shell", "command": "mail"],
        "high_stakes": true,
    ])
    if case let .highStakes(_, _, caption, hint) = s {
        #expect(caption == "Sending email"); #expect(hint.contains("Esc"))
    } else { Issue.record("expected highStakes") }
}

@Test func doneEventIsDone() {
    #expect(PresenceState.from(action: "done", payload: [:]) == .done)
}
```
- [ ] **Step 2: Run → FAIL** (`swift test --package-path ui --filter Presence`)
- [ ] **Step 3: Implement**
```swift
// ui/AIAgentUI/Services/ComputerUse/PresenceState.swift
import Foundation

enum PresenceState: Sendable, Equatable {
    case idle
    case acting(x: Int, y: Int, caption: String)
    case highStakes(x: Int, y: Int, caption: String, hint: String)
    case done

    static func from(action: String, payload: [String: Any]) -> PresenceState {
        switch action {
        case "done": return .done
        case "error": return .done
        case "step":
            let caption = (payload["text"] as? String) ?? "Working…"
            let act = payload["action"] as? [String: Any]
            let x = (act?["x"] as? Int) ?? 0
            let y = (act?["y"] as? Int) ?? 0
            if (payload["high_stakes"] as? Bool) == true {
                let what = (act?["type"] as? String) ?? "act"
                return .highStakes(x: x, y: y, caption: caption, hint: "⌘⌥Esc to stop · \(what)")
            }
            return .acting(x: x, y: y, caption: caption)
        default: return .idle
        }
    }
}
```
- [ ] **Step 4: Run → PASS** · **Step 5: Commit** — `git add ui/AIAgentUI/Services/ComputerUse/PresenceState.swift ui/Tests/AIAgentUITests/ComputerUseTests/PresenceStateTests.swift && git commit -m "feat(computer-use): PresenceState model"`

---

### Task 2: PresenceOverlayView (Spotlight SwiftUI)

**Files:** Create `PresenceOverlayView.swift`
**Interfaces:** Consumes `PresenceState`. Produces `struct PresenceOverlayView: View { @ObservedObject var model: PresenceModel }` and `final class PresenceModel: ObservableObject { @Published var state: PresenceState = .idle }`.

- [ ] **Step 1: Implement** (compile-verify; visuals `⟦ON-DEVICE⟧`)
```swift
// ui/AIAgentUI/Views/ComputerUse/PresenceOverlayView.swift
import SwiftUI

final class PresenceModel: ObservableObject { @Published var state: PresenceState = .idle }

struct PresenceOverlayView: View {
    @ObservedObject var model: PresenceModel
    var body: some View {
        GeometryReader { geo in
            ZStack {
                switch model.state {
                case .idle, .done:
                    Color.clear
                case let .acting(x, y, caption):
                    spotlight(at: pt(x, y, geo), color: .clear, dim: 0.55)
                    caption(caption, hint: nil, amber: false, geo: geo)
                case let .highStakes(x, y, caption, hint):
                    spotlight(at: pt(x, y, geo), color: Color.orange.opacity(0.5), dim: 0.62)
                    Rectangle().strokeBorder(Color.red.opacity(0.6), lineWidth: 3).ignoresSafeArea()
                    caption(caption, hint: hint, amber: true, geo: geo)
                }
            }
            .animation(.easeInOut(duration: 0.25), value: model.state)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
    private func pt(_ x: Int, _ y: Int, _ geo: GeometryProxy) -> CGPoint { CGPoint(x: CGFloat(x), y: CGFloat(y)) }
    private func spotlight(at p: CGPoint, color: Color, dim: Double) -> some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black.opacity(dim)))
            ctx.blendMode = .destinationOut
            ctx.fill(Path(ellipseIn: CGRect(x: p.x - 90, y: p.y - 90, width: 180, height: 180)),
                     with: .radialGradient(Gradient(colors: [.black, .clear]), center: p, startRadius: 10, endRadius: 90))
        }
        .overlay(Circle().fill(color).frame(width: 60, height: 60).position(p).blur(radius: 18))
    }
    @ViewBuilder private func caption(_ text: String, hint: String?, amber: Bool, geo: GeometryProxy) -> some View {
        VStack(spacing: 6) {
            if let hint { Text(hint).font(.caption.bold()).padding(6).background(.red.opacity(0.85), in: Capsule()).foregroundStyle(.white) }
            Text(text).font(.caption).padding(.horizontal, 12).padding(.vertical, 5)
                .background((amber ? Color.orange : Color.black).opacity(0.85), in: Capsule()).foregroundStyle(.white)
        }
        .position(x: geo.size.width / 2, y: geo.size.height - 40)
    }
}
```
- [ ] **Step 2: Compile** — dupe-check + `swift build --package-path ui` → `Build complete!`.
- [ ] **Step 3: Commit** — `git commit -am "feat(computer-use): Spotlight presence overlay view"`

---

### Task 3: PresenceOverlayController (full-screen click-through panel)

**Files:** Create `PresenceOverlayController.swift`
**Interfaces:** `@MainActor final class PresenceOverlayController { static let shared; func update(_ state: PresenceState); func hide() }`. Hosts `PresenceOverlayView` in a full-screen transparent `NSPanel`.

- [ ] **Step 1: Implement**
```swift
// ui/AIAgentUI/Window/PresenceOverlayController.swift
import AppKit
import SwiftUI

@MainActor
final class PresenceOverlayController {
    static let shared = PresenceOverlayController()
    private var panel: NSPanel?
    private let model = PresenceModel()

    func update(_ state: PresenceState) {
        if case .idle = state { hide(); return }
        if case .done = state { hide(); return }
        ensurePanel()
        model.state = state
    }
    func hide() { panel?.orderOut(nil) }

    private func ensurePanel() {
        if panel != nil { panel?.orderFrontRegardless(); return }
        guard let screen = NSScreen.main else { return }
        let p = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.level = .floating
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.contentView = NSHostingView(rootView: PresenceOverlayView(model: model))
        p.setFrame(screen.frame, display: true)
        p.orderFrontRegardless()
        self.panel = p
    }
}
```
- [ ] **Step 2: Compile** — `swift build --package-path ui` → `Build complete!`.
- [ ] **Step 3: ⟦ON-DEVICE⟧** — call `PresenceOverlayController.shared.update(.acting(x:300,y:300,caption:"Test"))`; confirm a click-through dimmed overlay with a spotlight at 300,300 appears over all apps and you can still click underneath it. `update(.done)` hides it.
- [ ] **Step 4: Commit** — `git commit -am "feat(computer-use): presence overlay controller"`

---

### Task 4: drive overlay from ComputerUseAgent

**Files:** Modify `ui/AIAgentUI/Services/ComputerUse/ComputerUseAgent.swift`
**Interfaces:** On `domain == "computer"` events with `action` ∈ {step, done, error}, call `PresenceOverlayController.shared.update(PresenceState.from(action:payload:))`.

- [ ] **Step 1: Implement** — extend `handle(_:)` (Plan 1 Task 5):
```swift
        case "step", "done", "error":
            PresenceOverlayController.shared.update(PresenceState.from(action: event.action, payload: event.payload))
```
- [ ] **Step 2: Compile** — `swift build --package-path ui` → `Build complete!`.
- [ ] **Step 3: Commit** — `git commit -am "feat(computer-use): drive presence overlay from agent events"`

---

### Task 5: kill switch (⌘⌥Esc → computer.stop + hide)

**Files:** Modify `ui/AIAgentUI/IPC/IPCClient.swift` (add `sendComputerStop`), `ui/AIAgentUI/App/AppDelegate.swift` (register hotkey).
**Interfaces:** `IPCClient.sendComputerStop() async throws`; AppDelegate registers `⌘⌥Esc` (keyCode 53, modifiers cmd|option) via `GlobalHotkeyManager`.

- [ ] **Step 1: Implement** — IPCClient:
```swift
    func sendComputerStop() async throws { _ = try await sendRPC(method: "computer.stop", params: [:]) }
```
AppDelegate (after IPC setup) — a dedicated hotkey manager instance for the kill switch:
```swift
    private let killSwitch = GlobalHotkeyManager()   // separate from the Cmd+K panel hotkey
    // ...
    killSwitch.registerHotkey(keyCode: 53, modifiers: UInt32(cmdKey | optionKey)) // Escape
    killSwitch.onHotkeyPressed = { [weak self] in
        PresenceOverlayController.shared.hide()
        Task { try? await self?.ipcClient.sendComputerStop() }
    }
```
- [ ] **Step 2: Compile** — `swift build --package-path ui` → `Build complete!`. (Confirm `GlobalHotkeyManager` exposes `registerHotkey(keyCode:modifiers:)` + `onHotkeyPressed` per research item 8.)
- [ ] **Step 3: ⟦ON-DEVICE⟧** — during a running session, press `⌘⌥Esc`: the overlay vanishes and the backend session stops (no further `execute` events).
- [ ] **Step 4: Commit** — `git commit -am "feat(computer-use): ⌘⌥Esc kill switch"`

---

## Self-Review
- **Spec coverage (§5.3 presence, §5.4 kill switch):** spotlight + caption + agent-action tracking (Tasks 2–3) ✓, amber high-stakes + stop hint (Tasks 1–2) ✓, click-through full-screen overlay (Task 3) ✓, driven by step stream (Task 4) ✓, `⌘⌥Esc` → stop + teardown (Task 5) ✓.
- **Type consistency:** `PresenceState` cases used identically in model/view/controller; `from(action:payload:)` payload keys (`text`,`action`,`x`,`y`,`high_stakes`) match the Plan-3 `emit` payload exactly; `update(_:)`/`hide()` signatures stable.
- **Placeholders:** none — overlay rendering + hotkey are `⟦ON-DEVICE⟧` runtime gates; the state-mapping logic is unit-tested.
- **Risk:** `NSPanel` spotlight `Canvas` performance during rapid steps — if it stutters on-device, throttle `update()` to ≤20 Hz (note in Plan 5 perf).
