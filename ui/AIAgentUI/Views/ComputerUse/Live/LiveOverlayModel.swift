#if os(macOS)
import CoreFoundation
import AppKit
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
    /// The display form of the payload's `what` (`GuardText.display`): blank
    /// runs and long whitespace runs collapsed into visible markers.
    let what: String
    /// Lines in `what` as displayed.
    let whatLineCount: Int
    /// The payload's `what` was empty or only whitespace: nothing to approve.
    let whatIsEmpty: Bool
    /// The backend marked `what` as truncated: shown prominently on the card.
    let whatTruncated: Bool
    let why: String
    /// Known button ids, always including `deny`, in canonical order
    /// deny · show_first · once · task (never payload order).
    let buttons: [String]
    let timeoutSeconds: Int
    let frame: CGRect?
    /// When the card appeared; Allow is armed only after `allowDwell` (Ruling 32).
    let shownAt: Date
    let deadline: Date
    /// A real pointer move was seen OUTSIDE the card after it was shown (fix C2).
    var pointerSeenOutside = false
    /// Real pointer movement then entered the card from outside (Ruling 32 / C2).
    var pointerEntered = false
    /// The owner has seen the end of `what` (it fits, or was scrolled to the end) (C3).
    var whatReadToEnd = false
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
    static let canonicalOrder = ["deny", "show_first", "once", "task"]
    /// No guard button is keyboard-focusable, so Tab + Space can never press one.
    static let buttonsFocusable = false

    enum KeyBinding: Equatable { case cancelAction }

    /// The only key binding on the card: Esc = Deny. No button has a default
    /// (Return) action and no key can ever allow.
    static func keyBinding(for id: String) -> KeyBinding? {
        id == "deny" ? .cancelAction : nil
    }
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
    /// Why the last approving click was refused (shown on the card / bar), so a
    /// wrong on-device assumption is visible instead of a dead button.
    @Published private(set) var rejectionNote: String?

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
    /// The control bar's hold-to-talk mic (Task 13b wires it to
    /// `PushToTalk.begin(source: .button)` / `end()` / `cancel()`).
    var onTalk: (@MainActor (_ event: TalkEvent) -> Void)?
    enum TalkEvent: Equatable { case press, release, cancel }

    /// The left-mouse-up the overlay panel is dispatching RIGHT NOW (Ruling 53):
    /// set by `LiveOverlayPanel.sendEvent` immediately before delivery and
    /// cleared right after. Outside a dispatch it is nil, so an Accessibility
    /// press (which arrives with no dispatch in flight) can never approve, and
    /// `NSApp.currentEvent` — which keeps the last, already-handled event — is
    /// never consulted.
    var dispatchingMouseUp: NSEvent?
    /// The left-mouse-down the panel is dispatching right now (Ruling 58: the
    /// mic button starts only on a real press being delivered).
    var dispatchingMouseDown: NSEvent?
    /// Event number of the last press already used to start the mic.
    private var consumedTalkPress: Int?
    /// The mic button is held (a press was accepted and not yet released).
    private(set) var talkHeld = false

    /// Where approvals read the triggering event from. Points at
    /// `dispatchingMouseUp`; a test seam only.
    var currentEventProvider: @MainActor () -> NSEvent? = { nil }

    /// A mouse-up older than this (by `systemUptime`) is stale (Ruling 53).
    static let maxClickAge: TimeInterval = 0.5

    private let now: @MainActor () -> Date
    private let uptime: @MainActor () -> TimeInterval
    /// The last real left-mouse-down the overlay received.
    private var lastDown: (number: Int, onGuardCard: Bool, armed: Bool)?
    /// Event number of the last click already used for an action (single use).
    private var consumedClick: Int?

    static let clickRejectedNote = "Click not accepted — click the button with your mouse or trackpad."

    static let maxSteps = 200

    init(
        now: @escaping @MainActor () -> Date = { Date() },
        uptime: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.now = now
        self.uptime = uptime
        currentEventProvider = { [weak self] in self?.dispatchingMouseUp }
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
        guard let card = guardCard, card.isLive, card.pointerEntered, card.whatReadToEnd,
              !card.whatIsEmpty
        else { return false }
        return now().timeIntervalSince(card.shownAt) >= GuardCard.allowDwell
    }

    /// Controls that hand autonomy back to the agent; they need a real click (C1).
    static let releasingControls: Set<String> = ["resume", "step_go", "hand_back"]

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
        guardCard = nil; countdown = 0; allowArmedShown = false; rejectionNote = nil
        lastDown = nil; consumedClick = nil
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
        // A re-send of the guard already on screen changes nothing (it must not
        // reset `answered`, arming or the countdown).
        if guardCard?.guardId == id { return }
        var listed: Set<String> = ["deny"]  // Deny is always offered (I3)
        if let raw = p["buttons"] as? [Any] {
            for case let b as String in raw where GuardCard.knownButtons.contains(b) { listed.insert(b) }
        }
        let buttons = GuardCard.canonicalOrder.filter(listed.contains)
        let timeout = min(max(LivePayload.integer(p["timeout_s"]) ?? 60, 1), 600)
        let rawWhat = LivePayload.text(p["what"], max: 20_000) ?? ""
        let display = GuardText.display(rawWhat)
        let card = GuardCard(
            guardId: id,
            category: LivePayload.text(p["category"], max: 64) ?? "",
            what: display.text,
            whatLineCount: display.lineCount,
            whatIsEmpty: rawWhat.allSatisfy { $0.isWhitespace || $0 == "\u{FFFD}" },
            whatTruncated: GuardText.looksTruncated(rawWhat),
            why: LivePayload.text(p["why"], max: 300) ?? "",
            buttons: buttons,
            timeoutSeconds: timeout,
            frame: LivePayload.frame(p["frame"]),
            shownAt: now(),
            deadline: now().addingTimeInterval(TimeInterval(timeout))
        )
        guardCard = card
        allowArmedShown = false
        rejectionNote = nil
        lastDown = nil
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
        rejectionNote = nil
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

    /// One real pointer observation against the card's final frame (the
    /// controller calls this only for provably real moves, and only once the
    /// card's frame is known). Allow arms only when the pointer ENTERS the card
    /// from outside after the card appeared — a cursor parked where the card
    /// shows up never arms it (fix C2).
    func guardPointerMoved(insideCard: Bool) {
        guard var card = guardCard, card.isLive else { return }
        if !insideCard {
            guard !card.pointerSeenOutside else { return }
            card.pointerSeenOutside = true
        } else {
            guard card.pointerSeenOutside, !card.pointerEntered else { return }
            card.pointerEntered = true
        }
        guardCard = card
        refreshArming()
    }

    /// The card moved under the pointer: start arming over (C2).
    func guardCardMoved() {
        guard var card = guardCard, card.isLive else { return }
        card.pointerSeenOutside = false
        card.pointerEntered = false
        guardCard = card
        lastDown = nil
        refreshArming()
    }

    /// The end of `what` became visible (it fits, or the owner scrolled) (C3).
    func guardWhatReachedEnd() {
        guard var card = guardCard, !card.whatReadToEnd else { return }
        card.whatReadToEnd = true
        guardCard = card
        refreshArming()
    }

    /// A real left-mouse-down delivered to the overlay (the panel calls this
    /// after its fail-closed filter). Remembers whether it landed on an armed card.
    func noteMouseDown(_ event: NSEvent, onGuardCard: Bool) {
        guard event.type == .leftMouseDown, LiveOverlayInputFilter.isApprovalEvent(event) else {
            lastDown = nil
            return
        }
        // A down off the card replaces any card down (Ruling 53), so only a
        // control on the bar / panel can use it, never Allow.
        lastDown = (event.eventNumber, onGuardCard, onGuardCard && isAllowArmed)
    }

    /// Called after EVERY delivered left-mouse-up, whether or not a button used
    /// it: the recorded mouse-down is spent (Ruling 53).
    func mouseUpDispatched() {
        lastDown = nil
    }

    /// True when the current event is a real left-mouse-up completing a real
    /// mouse-down the overlay saw (on an armed card when `armedCard`), not
    /// used before. Consumes it.
    private func takeRealClick(armedCard: Bool) -> Bool {
        guard let event = currentEventProvider(), event.type == .leftMouseUp,
              LiveOverlayInputFilter.isApprovalEvent(event),
              uptime() - event.timestamp <= Self.maxClickAge,
              let down = lastDown, down.number == event.eventNumber,
              consumedClick != event.eventNumber
        else {
            rejectionNote = Self.clickRejectedNote
            return false
        }
        if armedCard && !(down.onGuardCard && down.armed) {
            rejectionNote = Self.clickRejectedNote
            return false
        }
        consumedClick = event.eventNumber
        rejectionNote = nil
        return true
    }

    /// Any button use spends the current click, so it can't authorise a later action.
    private func consumeCurrentClick() {
        if let event = currentEventProvider(), event.type == .leftMouseUp {
            consumedClick = event.eventNumber
        }
    }

    private func refreshArming() {
        let armed = isAllowArmed
        if armed != allowArmedShown { allowArmedShown = armed }
    }

    // MARK: Owner intents

    /// A control-bar click. The overlay reacts locally at once (< 100 ms
    /// budget); the backend's next `state` event is the source of truth.
    func control(_ action: String) {
        if Self.releasingControls.contains(action) {
            guard takeRealClick(armedCard: false) else { return }
        } else {
            consumeCurrentClick()
        }
        switch action {
        case "pause": state = "paused"
        case "resume", "hand_back", "step_go", "step_skip": state = "running"
        case "take_over": state = "taken_over"
        case "stop":
            state = "stopped"
            pointing = false
            talkCancelled()
            // Clearing a card never approves anything; the backend denies
            // whatever is pending when a session stops.
            if guardCard != nil { clearGuard() }
        default: break
        }
        onControl?(action, nil)
    }

    func selectMode(_ newMode: String) {
        guard newMode == "auto" || newMode == "step", newMode != mode else { return }
        // Switching to Auto hands autonomy back: it needs a real click (C1).
        if newMode == "auto" {
            guard takeRealClick(armedCard: false) else { return }
        } else {
            consumeCurrentClick()
        }
        mode = newMode
        onControl?("set_mode", newMode)
    }

    /// A click on a guard-card button. Only buttons the payload listed work;
    /// `show_first` is local; deny / once / task answer exactly once.
    func guardChoice(_ buttonId: String) {
        guard var card = guardCard, card.buttons.contains(buttonId) else { return }
        if buttonId == "show_first" {
            consumeCurrentClick()
            guard card.isLive else { return }
            card.showingTarget = true
            guardCard = card
            if let frame = card.frame {
                arrow = LiveArrow(point: CGPoint(x: frame.midX, y: frame.midY), label: arrow?.label ?? "")
            }
            return
        }
        guard card.isLive else { return }
        if GuardCard.allowButtons.contains(buttonId) {
            // Allow needs an armed card AND a real click that started on it (C1/C2).
            guard isAllowArmed else { rejectionNote = Self.notArmedNote(card); return }
            guard takeRealClick(armedCard: true) else { return }
        } else {
            consumeCurrentClick()
        }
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

    // MARK: Hold-to-talk mic (Ruling 58)

    /// Mic button pressed. Starts listening only for the real (untagged, HID,
    /// pid 0), fresh mouse-down being dispatched right now, used once; an
    /// Accessibility press or a synthetic click never starts the mic.
    func talkPressed() {
        guard !talkHeld, let event = dispatchingMouseDown, event.type == .leftMouseDown,
              LiveOverlayInputFilter.isApprovalEvent(event),
              uptime() - event.timestamp <= Self.maxClickAge,
              consumedTalkPress != event.eventNumber
        else { return }
        consumedTalkPress = event.eventNumber
        talkHeld = true
        onTalk?(.press)
    }

    /// Mic button released: the utterance is sent.
    func talkReleased() {
        guard talkHeld else { return }
        talkHeld = false
        onTalk?(.release)
    }

    /// The hold ended abnormally (button gone, overlay hidden, agent injecting,
    /// stop): the utterance is dropped.
    func talkCancelled() {
        guard talkHeld else { return }
        talkHeld = false
        onTalk?(.cancel)
    }

    static func notArmedNote(_ card: GuardCard) -> String {
        if card.whatIsEmpty {
            return "Nothing to approve: the agent gave no details."
        }
        if !card.whatReadToEnd { return "Scroll to the end of the details to enable Allow." }
        return "Move the pointer onto this card to enable Allow."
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
        // NSNumber first: a bridged NSNumber(1) also answers `is Bool`.
        if let n = value as? NSNumber { return CFGetTypeID(n) == CFBooleanGetTypeID() }
        return value is Bool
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
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\u{2029}", with: "\n")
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
        case 0x200B...0x200D, 0x2060...0x2064, 0xFEFF, 0x00AD: return true  // zero-width / invisible
        case 0x180E, 0x034F: return true             // Mongolian vowel separator, grapheme joiner
        case 0xE0000...0xE007F: return true          // tag characters
        default: return false
        }
    }
}

// MARK: - Guard text (pure, tested)

/// Makes every part of a guard card's `what` visible (fix C3): runs of blank
/// lines (including lines of only Unicode spaces such as NBSP) and long runs
/// of horizontal whitespace become explicit markers, so a command can't hide
/// its tail below a screenful of nothing.
enum GuardText {
    /// Horizontal whitespace runs at least this long become `␣×N`.
    static let whitespaceRunLimit = 8

    static func display(_ s: String) -> (text: String, lineCount: Int) {
        var out: [String] = []
        var blankRun = 0
        func flushBlanks() {
            if blankRun == 1 {
                out.append("")
            } else if blankRun > 1 {
                out.append("⏎ ×\(blankRun) blank lines")
            }
            blankRun = 0
        }
        for line in s.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.allSatisfy(\.isWhitespace) {
                blankRun += 1
                continue
            }
            flushBlanks()
            out.append(collapseWhitespaceRuns(String(line)))
        }
        flushBlanks()
        return (out.joined(separator: "\n"), out.count)
    }

    static func collapseWhitespaceRuns(_ line: String) -> String {
        var result = ""
        var run = ""
        func flush() {
            result += run.count >= whitespaceRunLimit ? "␣×\(run.count)" : run
            run = ""
        }
        for ch in line {
            if ch.isWhitespace { run.append(ch) } else { flush(); result.append(ch) }
        }
        flush()
        return result
    }

    /// The backend (or our own cap) marked the text as cut short.
    static func looksTruncated(_ s: String) -> Bool {
        let lower = s.lowercased()
        return lower.contains("truncated]") || lower.contains("truncated)")
            || lower.contains("[truncated") || lower.contains("(truncated")
            || s.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("…")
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

    /// Top-left origin for the guard card: next to the target (below, then
    /// above, then beside it), always fully on screen, never over the
    /// `avoiding` rects (control bar, task panel) and, if at all possible,
    /// never over the target itself (fix I2).
    static func guardCardOrigin(
        target: CGRect?, card: CGSize, screen: CGSize, avoiding: [CGRect] = []
    ) -> CGPoint {
        let margin: CGFloat = 16
        let gap: CGFloat = 12
        let clearance: CGFloat = 8
        let maxX = max(margin, screen.width - card.width - margin)
        let maxY = max(margin, screen.height - card.height - margin)
        func clampX(_ x: CGFloat) -> CGFloat { min(max(x, margin), maxX) }
        func clampY(_ y: CGFloat) -> CGFloat { min(max(y, margin), maxY) }
        func fits(_ origin: CGPoint, avoid: [CGRect]) -> Bool {
            let r = CGRect(origin: origin, size: card)
            guard r.minX >= margin - 0.5, r.minY >= margin - 0.5,
                  r.maxX <= screen.width - margin + 0.5, r.maxY <= screen.height - margin + 0.5
            else { return false }
            return !avoid.contains { $0.insetBy(dx: -clearance, dy: -clearance).intersects(r) }
        }
        let centre = CGPoint(x: clampX((screen.width - card.width) / 2), y: clampY((screen.height - card.height) / 2))
        var candidates: [CGPoint] = []
        if let t = target {
            let xs = [clampX(t.midX - card.width / 2)]
                + avoiding.map { clampX($0.minX - clearance - gap - card.width) }
                + avoiding.map { clampX($0.maxX + clearance + gap) }
                + [margin, maxX]
            for y in [t.maxY + gap, t.minY - gap - card.height] {
                for x in xs { candidates.append(CGPoint(x: x, y: y)) }
            }
            candidates.append(CGPoint(x: t.maxX + gap, y: clampY(t.midY - card.height / 2)))
            candidates.append(CGPoint(x: t.minX - gap - card.width, y: clampY(t.midY - card.height / 2)))
        }
        candidates.append(centre)
        let avoidWithTarget = avoiding + (target.map { [$0] } ?? [])
        if let c = candidates.first(where: { fits($0, avoid: avoidWithTarget) }) { return c }
        // Scan the screen: first without covering the target, then allowing it.
        for avoid in [avoidWithTarget, avoiding] {
            var y = margin
            while y <= maxY {
                var x = margin
                while x <= maxX {
                    let o = CGPoint(x: x, y: y)
                    if fits(o, avoid: avoid) { return o }
                    x += 24
                }
                y += 24
            }
        }
        return centre
    }

    /// Whether a point (protocol coordinates) is on a clickable part of the
    /// overlay. Nothing is clickable while the overlay is hidden or the agent
    /// is injecting input (fix I1: the owner's click then goes through to the
    /// app and counts as taking over).
    static func isInteractive(
        point: CGPoint, visible: Bool, suspended: Bool, pointing: Bool, regions: OverlayHitRegions
    ) -> Bool {
        guard visible, !suspended else { return false }
        if pointing { return true }
        return regions.contains(point)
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
