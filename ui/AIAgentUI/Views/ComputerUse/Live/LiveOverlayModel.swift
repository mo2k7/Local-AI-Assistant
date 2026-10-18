#if os(macOS)
import CoreFoundation
import CoreGraphics
import Foundation
import SwiftUI

// Live control overlay state (Task 12).
//
// `LiveOverlayModel` reduces the backend's `ui` events (protocol §2 / C8 / C9,
// docs/computer-use-live-protocol.md) into published state for the overlay
// views, and turns the owner's clicks into callbacks (`onControl`, `onSteer`,
// `onGuard`) that the glue layer (Task 13) maps to `computer.control`,
// `computer.steer` and `tool.confirm`. It is isolated from AppState / ChatState
// so a fast `ui` stream never re-renders the main panel.
//
// Everything the backend sends is treated as display data from an untrusted
// principal: malformed fields are ignored, agent-supplied text is length-capped
// and has bidi/control characters neutralised, and nothing the backend sends
// can resolve a guard as "allowed" on the app side. Only a click on a button
// the guard payload listed can produce `onGuard(approved: true)`.

// MARK: - Value types

struct LiveStep: Identifiable, Equatable {
    let index: Int
    var text: String
    var status: String
    var id: Int { index }

    /// Statuses that mean the step is not finished yet.
    static let openStatuses: Set<String> = ["planning", "proposed", "acting"]
    var isOpen: Bool { Self.openStatuses.contains(status) }
}

struct LiveHeard: Equatable {
    let text: String
    let effect: String
}

struct LiveArrow: Equatable {
    let point: CGPoint
    let label: String
}

struct LiveOutline: Equatable {
    let frame: CGRect
    /// The wire value (`purple` / `red`, or an unknown value kept verbatim).
    let colorName: String

    var color: Color { colorName == "red" ? LiveOverlayPalette.red : LiveOverlayPalette.purple }
}

struct GuardCard: Equatable {
    let guardId: String
    let category: String
    let what: String
    let why: String
    /// Known button ids from the payload, in its display order.
    let buttons: [String]
    let timeoutSeconds: Int
    let frame: CGRect?
    /// When the card appeared; Allow is armed only after `allowDwell` (Ruling 32).
    let shownAt: Date
    let deadline: Date
    /// Real (hardware) pointer movement has entered the card (Ruling 32).
    var pointerEntered = false
    /// The owner clicked deny / once / task; further clicks send nothing.
    var answered = false
    /// The countdown ran out. The backend denies; the card only waits for
    /// `guard_resolved`.
    var expired = false
    /// "Show me first" was clicked: emphasise the target, nothing is sent.
    var showingTarget = false

    var isLive: Bool { !answered && !expired }

    var title: String { GuardCard.title(forCategory: category) }
    var buttonTitles: [String] { buttons.map(GuardCard.buttonTitle(for:)) }

    static let knownButtons: Set<String> = ["deny", "show_first", "once", "task"]
    /// The approving buttons; they need arming, Deny / Show me first never do.
    static let allowButtons: Set<String> = ["once", "task"]
    /// How long a card must be on screen before Allow can be clicked.
    static let allowDwell: TimeInterval = 0.6

    static func buttonTitle(for id: String) -> String {
        switch id {
        case "deny": return "Deny"
        case "show_first": return "Show me first"
        case "once": return "Allow once"
        case "task": return "Allow for this task"
        default: return id
        }
    }

    static func title(forCategory category: String) -> String {
        switch category {
        case "delete": return "Delete this?"
        case "send_submit": return "Send or submit?"
        case "purchase": return "Make a purchase?"
        case "shell": return "Run a shell command?"
        case "settings": return "Change a system setting?"
        case "discard_unsaved": return "Discard unsaved work?"
        case "permission": return "Grant a permission?"
        case "credential": return "Enter a password or secret?"
        default: return category.isEmpty ? "Needs your OK" : category
        }
    }
}

struct LiveControlButton: Equatable, Identifiable {
    let action: String
    let title: String
    var id: String { action }
    /// Rendered with the white "Stop" style from the mockup.
    var isStop: Bool { action == "stop" }
}

struct LiveModeChip: Equatable, Identifiable {
    let id: String
    let title: String
    let isOn: Bool
    /// The Guard chip is display-only (one guard level, spec §8a).
    let isSelectable: Bool
}

enum LiveOverlayPalette {
    /// `#8b5cf6`
    static let purple = Color(red: 0x8B / 255.0, green: 0x5C / 255.0, blue: 0xF6 / 255.0)
    /// `#f43f5e`
    static let red = Color(red: 0xF4 / 255.0, green: 0x3F / 255.0, blue: 0x5E / 255.0)
    /// `#e11d48` — control bar while a guard is up.
    static let barRed = Color(red: 0xE1 / 255.0, green: 0x1D / 255.0, blue: 0x48 / 255.0)
    /// `#be123c`
    static let deepRed = Color(red: 0xBE / 255.0, green: 0x12 / 255.0, blue: 0x3C / 255.0)
    /// `#6d28d9`
    static let deepPurple = Color(red: 0x6D / 255.0, green: 0x28 / 255.0, blue: 0xD9 / 255.0)
    /// `#22c55e`
    static let green = Color(red: 0x22 / 255.0, green: 0xC5 / 255.0, blue: 0x5E / 255.0)
    /// `#c4b5fd`
    static let lavender = Color(red: 0xC4 / 255.0, green: 0xB5 / 255.0, blue: 0xFD / 255.0)
    /// `rgba(22,24,34,.92)`
    static let panel = Color(red: 22 / 255.0, green: 24 / 255.0, blue: 34 / 255.0).opacity(0.92)
}

// MARK: - Model

@MainActor
final class LiveOverlayModel: ObservableObject {
    // Published state named by the Task 12 interface.
    @Published private(set) var state: String = "running"
    @Published private(set) var mode: String = "auto"
    @Published private(set) var steps: [LiveStep] = []
    @Published private(set) var heard: LiveHeard?
    @Published private(set) var arrow: LiveArrow?
    @Published private(set) var outline: LiveOutline?
    @Published private(set) var guardCard: GuardCard?
    /// Whole seconds left on the guard card; 0 when there is none.
    @Published private(set) var countdown: Int = 0
    /// Display copy of `isAllowArmed`, refreshed on every tick / pointer entry.
    @Published private(set) var allowArmedShown = false

    // Extra display state.
    /// The task text (set by the glue layer when the session starts).
    @Published var taskText: String = ""
    @Published private(set) var summary: String?
    @Published private(set) var errorText: String?
    @Published private(set) var isFinished = false
    /// Point-to-steer mode: the next click anywhere on screen is a `point` steer.
    @Published private(set) var pointing = false
    @Published var panelCollapsed = false
    /// Push-to-talk is capturing (set by Task 13).
    @Published var listening = false
    /// Mic strip text (Task 13 sets "Voice unavailable — type instead" etc.).
    @Published var voiceStatus: String = "Hold fn to talk"

    // Callbacks to the glue layer.
    /// `computer.control {action, mode?}`.
    var onControl: (@MainActor (_ action: String, _ mode: String?) -> Void)?
    /// `computer.steer {kind, text?, point?}` (`element_id` is resolved by the glue layer).
    var onSteer: (@MainActor (_ kind: String, _ text: String?, _ point: CGPoint?) -> Void)?
    /// `tool.confirm {request_id: guardId, approved, scope}`.
    var onGuard: (@MainActor (_ guardId: String, _ approved: Bool, _ scope: String) -> Void)?

    private let now: @MainActor () -> Date

    static let maxSteps = 200

    init(now: @escaping @MainActor () -> Date = { Date() }) {
        self.now = now
    }

    // MARK: Derived

    /// Red frame and bar while a guard is waiting for the owner.
    var isFrameRed: Bool { guardCard != nil || state == "awaiting_guard" }

    var currentStep: LiveStep? { steps.last(where: \.isOpen) }

    /// "Allow once" / "Allow for this task" can be clicked only once the card
    /// has been visible for `GuardCard.allowDwell` AND real pointer movement
    /// has entered it (Ruling 32). This also defeats an accessibility "press"
    /// on the Allow button, which bypasses the event filter: arming needs a
    /// real hardware pointer move onto the card.
    var isAllowArmed: Bool {
        guard let card = guardCard, card.isLive, card.pointerEntered else { return false }
        return now().timeIntervalSince(card.shownAt) >= GuardCard.allowDwell
    }

    var barTitle: String {
        if isFinished { return "Done" }
        let base: String
        if guardCard != nil {
            base = "Paused — needs your OK"
        } else {
            switch state {
            case "running": base = "Agent working"
            case "paused": base = "Paused"
            case "awaiting_step": base = "Next step ready — Go or Skip"
            case "awaiting_guard": base = "Paused — needs your OK"
            case "taken_over": base = "You're driving — agent is watching"
            case "stopped": base = "Stopped"
            default: base = state
            }
        }
        return listening ? base + " · listening" : base
    }

    var controlButtons: [LiveControlButton] {
        if isFinished { return [] }
        let undo = LiveControlButton(action: "undo", title: "↶ Undo")
        let takeOver = LiveControlButton(action: "take_over", title: "✋ Take over")
        let stop = LiveControlButton(action: "stop", title: "■ Stop")
        if guardCard != nil { return [undo, takeOver, stop] }
        switch state {
        case "running":
            return [LiveControlButton(action: "pause", title: "⏸ Pause"), undo, takeOver, stop]
        case "paused":
            return [LiveControlButton(action: "resume", title: "▶ Resume"), undo, takeOver, stop]
        case "awaiting_step":
            return [LiveControlButton(action: "step_go", title: "▶ Go"),
                    LiveControlButton(action: "step_skip", title: "⏭ Skip"), undo, takeOver, stop]
        case "awaiting_guard":
            return [undo, takeOver, stop]
        case "taken_over":
            return [LiveControlButton(action: "hand_back", title: "↩ Hand back"), stop]
        case "stopped":
            return []
        default:
            return [undo, takeOver, stop]
        }
    }

    var modeChips: [LiveModeChip] {
        var chips = [
            LiveModeChip(id: "auto", title: "Auto", isOn: mode == "auto", isSelectable: true),
            LiveModeChip(id: "step", title: "Step-by-step", isOn: mode == "step", isSelectable: true),
        ]
        if mode != "auto" && mode != "step" {
            chips.append(LiveModeChip(id: mode, title: mode, isOn: true, isSelectable: false))
        }
        chips.append(LiveModeChip(id: "guard", title: "Guard: strict", isOn: false, isSelectable: false))
        return chips
    }

    var countdownText: String {
        if guardCard?.expired == true { return "denying…" }
        return String(format: "auto-deny in %d:%02d", countdown / 60, countdown % 60)
    }

    // MARK: Reducer

    /// Apply one `ui` event. Unknown kinds and malformed payloads are ignored.
    func apply(kind: String, payload: [String: Any]) {
        switch kind {
        case "arrow_to": applyArrow(payload)
        case "outline": applyOutline(payload)
        case "step": applyStep(payload)
        case "heard": applyHeard(payload)
        case "state": applyState(payload)
        case "guard": applyGuard(payload)
        case "guard_resolved": applyGuardResolved(payload)
        case "done": applyDone(payload)
        case "error":
            if let text = LivePayload.text(payload["text"], max: 1_000) { errorText = text }
        default: break
        }
    }

    /// Reset for a new session.
    func reset() {
        state = "running"; mode = "auto"; steps = []; heard = nil; arrow = nil; outline = nil
        guardCard = nil; countdown = 0; allowArmedShown = false
        taskText = ""; summary = nil; errorText = nil
        isFinished = false; pointing = false; listening = false
    }

    private func applyArrow(_ p: [String: Any]) {
        guard let x = LivePayload.number(p["x"]), let y = LivePayload.number(p["y"]) else { return }
        let label = LivePayload.text(p["label"], max: 80) ?? ""
        arrow = LiveArrow(point: CGPoint(x: x, y: y), label: label)
    }

    private func applyOutline(_ p: [String: Any]) {
        if p["frame"] is NSNull { outline = nil; return }
        guard let frame = LivePayload.frame(p["frame"]) else { return }
        let color = LivePayload.text(p["color"], max: 32) ?? "purple"
        outline = LiveOutline(frame: frame, colorName: color)
    }

    private func applyStep(_ p: [String: Any]) {
        guard let index = LivePayload.integer(p["index"]) else { return }
        let text = LivePayload.text(p["text"], max: 500)
        let status = LivePayload.text(p["status"], max: 32)
        if let i = steps.firstIndex(where: { $0.index == index }) {
            if let text { steps[i].text = text }
            if let status { steps[i].status = status }
            return
        }
        let step = LiveStep(index: index, text: text ?? "", status: status ?? "planning")
        let insertAt = steps.firstIndex(where: { $0.index > index }) ?? steps.endIndex
        steps.insert(step, at: insertAt)
        if steps.count > Self.maxSteps { steps.removeFirst(steps.count - Self.maxSteps) }
    }

    private func applyHeard(_ p: [String: Any]) {
        guard let text = LivePayload.text(p["text"], max: 500) else { return }
        heard = LiveHeard(text: text, effect: LivePayload.text(p["effect"], max: 120) ?? "")
    }

    private func applyState(_ p: [String: Any]) {
        if let s = LivePayload.text(p["state"], max: 32), !s.isEmpty { state = s }
        if let m = LivePayload.text(p["mode"], max: 32), !m.isEmpty { mode = m }
        if state == "stopped" { pointing = false }
    }

    private func applyGuard(_ p: [String: Any]) {
        guard let id = LivePayload.text(p["guard_id"], max: 128), !id.isEmpty else { return }
        var buttons: [String] = []
        if let raw = p["buttons"] as? [Any] {
            for case let b as String in raw where GuardCard.knownButtons.contains(b) && !buttons.contains(b) {
                buttons.append(b)
            }
        }
        if !buttons.contains(where: { $0 != "show_first" }) {
            // Nothing decisive was listed: the only safe answer is Deny.
            buttons = ["deny"]
        }
        let timeout = min(max(LivePayload.integer(p["timeout_s"]) ?? 60, 1), 600)
        let card = GuardCard(
            guardId: id,
            category: LivePayload.text(p["category"], max: 64) ?? "",
            what: LivePayload.text(p["what"], max: 20_000) ?? "",
            why: LivePayload.text(p["why"], max: 2_000) ?? "",
            buttons: buttons,
            timeoutSeconds: timeout,
            frame: LivePayload.frame(p["frame"]),
            shownAt: now(),
            deadline: now().addingTimeInterval(TimeInterval(timeout))
        )
        guardCard = card
        allowArmedShown = false
        countdown = timeout
        state = "awaiting_guard"
        pointing = false
        if let frame = card.frame {
            outline = LiveOutline(frame: frame, colorName: "red")
        }
    }

    private func applyGuardResolved(_ p: [String: Any]) {
        guard let id = LivePayload.text(p["guard_id"], max: 128), let card = guardCard, card.guardId == id
        else { return }
        clearGuard()
    }

    private func clearGuard() {
        guardCard = nil
        countdown = 0
        allowArmedShown = false
        if outline?.colorName == "red" { outline = nil }
        // Provisional until the backend's next `state` event.
        if state == "awaiting_guard" { state = "running" }
    }

    private func applyDone(_ p: [String: Any]) {
        summary = LivePayload.text(p["summary"], max: 2_000) ?? ""
        isFinished = true
        arrow = nil
        outline = nil
        guardCard = nil
        countdown = 0
        allowArmedShown = false
        pointing = false
    }

    // MARK: Countdown

    /// Advance the guard countdown from the clock. Reaching zero sends nothing:
    /// the backend owns default-deny and answers with `guard_resolved{timeout}`.
    func tick() {
        guard var card = guardCard else { countdown = 0; return }
        let remaining = card.deadline.timeIntervalSince(now())
        let seconds = max(0, Int(remaining.rounded(.up)))
        if seconds != countdown { countdown = seconds }
        if seconds == 0 && !card.expired {
            card.expired = true
            guardCard = card
        }
        refreshArming()
    }

    /// Real pointer movement entered the guard card (the controller calls this
    /// only for provably real hardware events).
    func guardPointerEntered() {
        guard var card = guardCard, card.isLive, !card.pointerEntered else { return }
        card.pointerEntered = true
        guardCard = card
        refreshArming()
    }

    private func refreshArming() {
        let armed = isAllowArmed
        if armed != allowArmedShown { allowArmedShown = armed }
    }

    // MARK: Owner intents

    /// A control-bar click. The overlay reacts locally at once (< 100 ms
    /// budget); the backend's next `state` event is the source of truth.
    func control(_ action: String) {
        switch action {
        case "pause": state = "paused"
        case "resume", "hand_back", "step_go", "step_skip": state = "running"
        case "take_over": state = "taken_over"
        case "stop":
            state = "stopped"
            pointing = false
            // Clearing a card never approves anything; the backend denies
            // whatever is pending when a session stops.
            if guardCard != nil { clearGuard() }
        default: break
        }
        onControl?(action, nil)
    }

    func selectMode(_ newMode: String) {
        guard newMode == "auto" || newMode == "step", newMode != mode else { return }
        mode = newMode
        onControl?("set_mode", newMode)
    }

    /// A click on a guard-card button. Only buttons the payload listed work;
    /// `show_first` is local; deny / once / task answer exactly once.
    func guardChoice(_ buttonId: String) {
        guard var card = guardCard, card.buttons.contains(buttonId) else { return }
        if buttonId == "show_first" {
            guard card.isLive else { return }
            card.showingTarget = true
            guardCard = card
            if let frame = card.frame {
                arrow = LiveArrow(point: CGPoint(x: frame.midX, y: frame.midY), label: arrow?.label ?? "")
            }
            return
        }
        guard card.isLive else { return }
        if GuardCard.allowButtons.contains(buttonId) && !isAllowArmed { return }
        let approved: Bool
        let scope: String
        switch buttonId {
        case "deny": approved = false; scope = "once"
        case "once": approved = true; scope = "once"
        case "task": approved = true; scope = "task"
        default: return
        }
        card.answered = true
        guardCard = card
        onGuard?(card.guardId, approved, scope)
    }

    /// A key pressed while the guard card has focus. Return / Enter / Space and
    /// every other key do nothing (no default button); Escape means Deny. No
    /// key ever allows, armed or not.
    func guardKey(_ key: String) {
        if key == "escape" { guardChoice("deny") }
    }

    func steerTyped(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        onSteer?("type", String(text.prefix(2_000)), nil)
    }

    func beginPointing() {
        guard !isFinished, state != "stopped" else { return }
        pointing = true
    }

    func cancelPointing() { pointing = false }

    /// A click while pointing, in protocol coordinates (top-left of the primary display).
    func pick(point: CGPoint) {
        guard pointing else { return }
        pointing = false
        onSteer?("point", nil, point)
    }
}

// MARK: - Payload parsing

/// Defensive readers for JSON-decoded `[String: Any]` payloads.
enum LivePayload {
    static func isBool(_ value: Any) -> Bool {
        if value is Bool { return true }
        if let n = value as? NSNumber { return CFGetTypeID(n) == CFBooleanGetTypeID() }
        return false
    }

    static func number(_ value: Any?) -> Double? {
        guard let value, !isBool(value) else { return nil }
        let d: Double?
        switch value {
        case let v as Double: d = v
        case let v as Int: d = Double(v)
        case let v as NSNumber: d = v.doubleValue
        default: d = nil
        }
        guard let d, d.isFinite, abs(d) < 1_000_000 else { return nil }
        return d
    }

    static func integer(_ value: Any?) -> Int? {
        guard let d = number(value), d == d.rounded() else { return nil }
        return Int(d)
    }

    static func frame(_ value: Any?) -> CGRect? {
        guard let arr = value as? [Any], arr.count == 4 else { return nil }
        let nums = arr.compactMap { number($0) }
        guard nums.count == 4, nums[2] >= 0, nums[3] >= 0 else { return nil }
        return CGRect(x: nums[0], y: nums[1], width: nums[2], height: nums[3])
    }

    /// A display string: capped, with bidi overrides and control characters
    /// (other than newline and tab) replaced by U+FFFD so agent-supplied text
    /// cannot visually reorder or hide part of what the owner approves.
    static func text(_ value: Any?, max: Int) -> String? {
        guard let s = value as? String else { return nil }
        return sanitize(s, max: max)
    }

    static func sanitize(_ s: String, max: Int) -> String {
        let normalised = s.replacingOccurrences(of: "\r\n", with: "\n")
        var out = String.UnicodeScalarView()
        for scalar in normalised.unicodeScalars {
            if scalar == "\n" || scalar == "\t" {
                out.append(scalar)
            } else if isHazard(scalar) {
                out.append("\u{FFFD}")
            } else {
                out.append(scalar)
            }
        }
        let clean = String(out)
        guard clean.count > max else { return clean }
        return String(clean.prefix(max)) + "\n… [display truncated]"
    }

    private static func isHazard(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x00...0x1F, 0x7F...0x9F: return true  // C0 / C1 controls
        case 0x061C, 0x200E, 0x200F: return true     // bidi marks
        case 0x202A...0x202E: return true            // bidi embeddings / overrides
        case 0x2066...0x2069: return true            // bidi isolates
        default: return false
        }
    }
}

// MARK: - Geometry (pure, tested)

enum LiveOverlayGeometry {
    /// The agent arrow is drawn at this size; the path is the macOS pointer.
    static let arrowSize = CGSize(width: 20, height: 26)
    /// Where the arrow's tip sits inside its `arrowSize` box.
    static let arrowTip = CGPoint(x: 1.4, y: 1.4)

    /// Cocoa screen point (bottom-left origin) → protocol point (top-left of the primary display).
    static func protocolPoint(fromCocoa p: CGPoint, primaryHeight: CGFloat) -> CGPoint {
        CGPoint(x: p.x, y: primaryHeight - p.y)
    }

    /// The `.position` (centre) that puts the arrow's tip exactly on `tip`.
    static func arrowCenter(forTip tip: CGPoint) -> CGPoint {
        CGPoint(x: tip.x - arrowTip.x + arrowSize.width / 2,
                y: tip.y - arrowTip.y + arrowSize.height / 2)
    }

    /// Top-left origin for the guard card: just below the target when it fits,
    /// otherwise just above, otherwise centred; always on screen.
    static func guardCardOrigin(target: CGRect?, card: CGSize, screen: CGSize) -> CGPoint {
        let margin: CGFloat = 16
        let gap: CGFloat = 12
        let maxX = max(margin, screen.width - card.width - margin)
        let maxY = max(margin, screen.height - card.height - margin)
        guard let target else {
            return CGPoint(x: (screen.width - card.width) / 2, y: (screen.height - card.height) / 2)
        }
        let x = min(max(target.midX - card.width / 2, margin), maxX)
        let below = target.maxY + gap
        if below + card.height <= screen.height - margin {
            return CGPoint(x: x, y: below)
        }
        let above = target.minY - gap - card.height
        if above >= margin {
            return CGPoint(x: x, y: above)
        }
        return CGPoint(x: x, y: min(max((screen.height - card.height) / 2, margin), maxY))
    }
}

/// The overlay's clickable regions (control bar, task panel, guard card) in
/// protocol coordinates. Everywhere else the overlay is click-through.
struct OverlayHitRegions: Equatable {
    var rects: [CGRect]
    /// Grow each region a little so the pass-through toggle is not racing the cursor at the edge.
    var inflation: CGFloat = 4

    func contains(_ point: CGPoint) -> Bool {
        rects.contains { $0.insetBy(dx: -inflation, dy: -inflation).contains(point) }
    }
}
#endif
