#if os(macOS)
import CoreFoundation
import AppKit
import CoreGraphics
import Foundation
import Security
import SwiftUI

// MARK: - Shell approval token (Ruling 94, moved here in 13b-2)

/// Proof that a shell approval comes from the owner's real click on a SHELL
/// guard card, after device-owner authentication (Ruling 100). Its init is
/// `fileprivate`: only this file can create one, and the compiler enforces it.
/// The per-launch nonce makes a bit-cast or zeroed value worthless, and the
/// source scan (`tokenScanViolations`) stays as a backstop.
struct OverlayApprovalToken: Sendable {
    private let nonce: UInt64
    /// A private stored property of a type only this file can name: no
    /// initializer can be added in an extension elsewhere (Z4).
    private let witness: OverlayTokenWitness

    fileprivate init() {
        nonce = overlayTokenNonce
        witness = OverlayTokenWitness()
    }

    /// Minted by this file in this launch (the latch checks it).
    var isGenuine: Bool { nonce == overlayTokenNonce }

}

fileprivate struct OverlayTokenWitness: Sendable {}

/// The nonce never shows up in logs, `print`, `dump` or reflection.
extension OverlayApprovalToken: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "OverlayApprovalToken(<redacted>)" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

/// Minted once per launch from the system CSPRNG; never 0.
fileprivate let overlayTokenNonce: UInt64 = {
    var n: UInt64 = 0
    while n == 0 {
        let status = withUnsafeMutableBytes(of: &n) { SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!) }
        if status != errSecSuccess { n = UInt64.random(in: 1...UInt64.max) }    // also a CSPRNG on Darwin
    }
    return n
}()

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
    static let openStatuses: Set<String> = ["planning", "checking", "proposed", "acting"]
    var isOpen: Bool { Self.openStatuses.contains(status) }
}

struct LiveHeard: Equatable {
    let text: String
    let effect: String
}

struct LiveAsk: Equatable {
    let id: String
    let question: String
}

struct LiveArrow: Equatable {
    let point: CGPoint
    let label: String
}

struct AgentPointerHighlight: Equatable, Identifiable {
    let id = UUID()
    let point: CGPoint
    let expiresAt: Date
    /// A click landed here (tagged mouse event). Otherwise it is a target the agent
    /// pointed at (`arrow_to`), drawn only once the cursor has moved on (Q-07-8).
    var isClick = false
}

struct LiveOutline: Equatable {
    let frame: CGRect
    /// The wire value (`purple` / `red`, or an unknown value kept verbatim).
    let colorName: String

    /// 1b (T07): the agent's own work is the blue accent; a target waiting for the
    /// owner's answer (`red` on the wire) is orange.
    var color: Color { colorName == "red" ? Theme.warning : Theme.accent }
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
    /// `what` is incomplete — the backend's `what_truncated` flag (Ruling 64) or
    /// a truncation marker in the text. Allow is disabled; shown prominently.
    let whatTruncated: Bool
    let why: String
    /// Ruling 78: for a shell card, each distinct non-ASCII scalar of `what`
    /// (first-appearance order) as "U+XXXX NAME" (bare "U+XXXX" without a name),
    /// at most `nonAsciiCap`; `nonAsciiMore` counts the rest.
    var nonAsciiScalars: [String] = []
    var nonAsciiMore = 0
    /// Known button ids, always including `deny`, in canonical order
    /// deny · show_first · once · task (never payload order).
    let buttons: [String]
    /// The owner makes a direct decision; the old preview step is not shown.
    var decisionButtons: [String] { buttons.filter { $0 == "deny" || Self.allowButtons.contains($0) } }
    /// run_shell cards (Ruling 109): the payload's `command`, exactly — what the
    /// latch approves after owner authentication. nil when it is missing / not
    /// a usable string (Allow is then disabled).
    var rawShellCommand: String?
    /// run_shell cards (Ruling 75): the payload's `shell_rights`, exactly — the
    /// latch approves the command together with these. Shown as `shellRightsLines`.
    var shellRights: ShellRunRights = .none
    /// What the run may do beyond the default sandbox, one line each (sanitized).
    var shellRightsLines: [String] = []
    /// This SHELL card is for `run_shell` (`action == "run_shell"`; without an
    /// `action`, it carries `command` or its text says so). Only these ever touch the latch; other SHELL cards (typing into a
    /// terminal, launchers) are answered without latching.
    var isRunShell = false
    let timeoutSeconds: Int
    let frame: CGRect?
    /// When the card appeared, for its expiry countdown.
    let shownAt: Date
    let deadline: Date
    /// A real pointer move was seen OUTSIDE the card after it was shown (fix C2).
    var pointerSeenOutside = false
    /// Real pointer movement then entered the card from outside (Ruling 32 / C2).
    var pointerEntered = false
    /// Real pointer entry time, retained as pointer-tracking metadata.
    var pointerEnteredAt: Date?
    /// Where the last real move ended (inside the card?), to spot warps (Ruling 80).
    var lastRealInside: Bool?
    /// Whether the owner scrolled the end of the details into view (or they all
    /// fit). SECURITY-RELEVANT since Ruling 75b: an elevated `run_shell` card
    /// (extra rights) arms Allow only while this is true, so the owner has seen
    /// every right. For other cards it only drives the overflow indicator.
    var whatEndInView = false
    /// Last measured what-box geometry (nil until measured).
    var whatGeometry: WhatGeometry?
    /// The owner clicked deny / once / task; further clicks send nothing.
    var answered = false
    /// The countdown ran out. The backend denies; the card only waits for
    /// `guard_resolved`.
    var expired = false
    /// "Show me first" was clicked: emphasise the target, nothing is sent.
    var showingTarget = false
    /// Ruling 100: Allow needs device-owner authentication (high-risk category
    /// or the backend's `owner_auth: true` — the union, fail closed).
    var ownerAuthRequired = false
    /// An authentication attempt for this card is in progress.
    var authPending = false

    var isLive: Bool { !answered && !expired }

    /// The heading of a run_shell card's rights section (M4).
    static let rightsHeading = "Rights for this run"

    /// Ruling 99: SHELL cards say the command runs without our permissions.
    var permissionNote: String? { category == "shell" ? ShellRunner.permissionNote : nil }

    var title: String { GuardCard.title(forCategory: category) }
    var buttonTitles: [String] { buttons.map(GuardCard.buttonTitle(for:)) }

    static let knownButtons: Set<String> = ["deny", "show_first", "once", "task"]
    /// Categories whose Allow always needs device-owner authentication (Ruling 100).
    /// The backend's display text for a run_shell card (Ruling 109 fallback
    /// detection when `command` is absent).
    static let runShellWhatPrefix = "Run shell command:"

    static let highRiskCategories: Set<String> = ["shell", "credential", "purchase", "delete", "permission", "settings", "unknown"]
    /// T12 review: fail closed — every category except these needs owner auth.
    static let lowRiskCategories: Set<String> = ["send_submit", "discard_unsaved"]

    static func normalizedCategory(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func requiresOwnerAuth(category: String) -> Bool {
        !lowRiskCategories.contains(normalizedCategory(category))
    }

    /// 1b (T07): the card's risk tier. Every category that needs owner auth is
    /// high (fail closed, like `requiresOwnerAuth`); send/submit and discard are
    /// medium. No guard category is low: each one stops a consequential act.
    static func risk(forCategory category: String) -> Risk {
        requiresOwnerAuth(category: category) ? .high : .medium
    }

    /// The tier drawn on the card: the backend's `owner_auth` flag can only raise it.
    var risk: Risk { ownerAuthRequired ? .high : GuardCard.risk(forCategory: category) }

    /// The 1b card's band icon key (foundations/icons.md), by category.
    var iconKey: String {
        switch category {
        case "shell": return "term"
        case "delete": return "trash"
        case "purchase": return "cart"
        case "credential": return "key"
        case "permission": return "shield"
        case "settings": return "gear"
        case "send_submit": return "send"
        case "discard_unsaved": return "x"
        default: return "pointer"
        }
    }

    /// The short reason shown by Touch ID / the password prompt: category verb
    /// only, never agent text.
    static func authReason(forCategory category: String) -> String {
        let verb: String
        switch category {
        case "shell": verb = "run shell command"
        case "credential": verb = "enter credentials"
        case "purchase": return "Approve this proposed action that may spend money. It has not run yet."
        case "unknown": return "Approve a proposed action whose effect could not be determined."
        case "delete": verb = "delete"
        case "permission": verb = "grant a permission"
        case "settings": verb = "change a system setting"
        case "send_submit": verb = "send or submit"
        case "discard_unsaved": verb = "discard unsaved work"
        default: verb = "this action"
        }
        return "approve: " + verb
    }
    static let nonAsciiHeading = "Contains non-ASCII characters:"
    static let nonAsciiCap = 20

    var nonAsciiMoreText: String? { nonAsciiMore > 0 ? "+\(nonAsciiMore) more" : nil }

    /// Distinct non-ASCII scalars of the WHOLE `text` (no scan cap — padding
    /// can't push a homoglyph out of view), named, the suspicious ones FIRST
    /// (format / bidi / invisible, then non-Latin letters such as Cyrillic or
    /// fullwidth homoglyphs, then the rest), capped at `nonAsciiCap` entries.
    static func nonAsciiSummary(_ text: String) -> (entries: [String], more: Int) {
        var seen = Set<UInt32>()
        var distinct: [Unicode.Scalar] = []
        for scalar in text.unicodeScalars where scalar.value > 0x7F {
            if seen.insert(scalar.value).inserted { distinct.append(scalar) }
        }
        let ordered = distinct.enumerated()
            .sorted { lhs, rhs in
                let (lp, rp) = (suspicion(lhs.element), suspicion(rhs.element))
                return lp != rp ? lp < rp : lhs.offset < rhs.offset
            }
            .map(\.element)
        let entries = ordered.prefix(nonAsciiCap).map { scalar -> String in
            let code = "U+" + String(format: "%04X", scalar.value)
            if let name = scalar.properties.name, !name.isEmpty { return code + " " + name }
            return code
        }
        return (Array(entries), max(0, ordered.count - nonAsciiCap))
    }

    /// 0 = invisible / format / bidi; 1 = letters outside the Latin script
    /// (homoglyph risk); 2 = everything else (accented Latin, symbols).
    static func suspicion(_ scalar: Unicode.Scalar) -> Int {
        if GuardText.isInvisibleOrReordering(scalar) { return 0 }
        let v = scalar.value
        let latin = (0x00C0...0x024F).contains(v) || (0x1E00...0x1EFF).contains(v)
            || (0x2C60...0x2C7F).contains(v) || (0xA720...0xA7FF).contains(v) || (0xAB30...0xAB6F).contains(v)
        if scalar.properties.isAlphabetic && !latin { return 1 }
        return 2
    }
    static let canonicalOrder = ["deny", "show_first", "once", "task"]
    /// No guard button is keyboard-focusable, so Tab + Space can never press one.
    static let buttonsFocusable = false

    enum KeyBinding: Equatable { case cancelAction }

    /// The only key binding on the card: Esc = Deny — except while the owner is
    /// typing a steer, where Esc just clears the field (Ruling 63). No button
    /// has a default (Return) action and no key can ever allow.
    static func keyBinding(for id: String, steerConsumesEscape: Bool = false) -> KeyBinding? {
        id == "deny" && !steerConsumesEscape ? .cancelAction : nil
    }

    /// The approving buttons; they require a valid request and a real click.
    static let allowButtons: Set<String> = ["once", "task"]

    static func buttonTitle(for id: String) -> String {
        switch id {
        case "deny": return "Deny"
        case "show_first": return "Show me first"
        case "once": return "Allow once"
        case "task": return "Allow for this task"
        default: return id
        }
    }

    /// The denied state's object: "you didn’t allow sending" (ComputerUse.copy.md). Category
    /// words only, never agent text.
    static func deniedPhrase(forCategory category: String) -> String {
        switch category {
        case "delete": return "deleting"
        case "send_submit": return "sending"
        case "purchase": return "the purchase"
        case "unknown": return "the uncertain action"
        case "shell": return "the shell command"
        case "settings": return "the setting change"
        case "discard_unsaved": return "discarding unsaved work"
        case "permission": return "the permission"
        case "credential": return "entering the secret"
        default: return "this action"
        }
    }

    static func title(forCategory category: String) -> String {
        switch category {
        case "delete": return "Delete this?"
        case "send_submit": return "Send or submit?"
        case "purchase": return "Allow an action that may spend money?"
        case "unknown": return "Allow this uncertain action?"
        case "shell": return "Run a shell command?"
        case "settings": return "Change a system setting?"
        case "discard_unsaved": return "Discard unsaved work?"
        case "permission": return "Grant a permission?"
        case "credential": return "Enter a password or secret?"
        default: return category.isEmpty ? "Needs your OK" : category
        }
    }
}

/// The guard card's what-box geometry (points, in the box's scroll space).
struct WhatGeometry: Equatable {
    /// Visible height of the scroll viewport; 0 = not measured yet.
    let viewport: CGFloat
    /// Full height of the content.
    let content: CGFloat
    /// Bottom of the content's end sentinel, relative to the viewport top.
    let endMaxY: CGFloat

    var isMeasured: Bool { viewport > 0 && content > 0 }
    var fits: Bool { isMeasured && content <= viewport + 1 }
    var endVisible: Bool { isMeasured && endMaxY <= viewport + 1 }

    /// "+N more lines below" from the rendered overflow (not newline counts).
    func moreBelow(lineHeight: CGFloat = 14) -> String? {
        guard isMeasured, !endVisible else { return nil }
        let hidden = max(1, Int(((endMaxY - viewport) / lineHeight).rounded(.up)))
        return "+\(hidden) more line\(hidden == 1 ? "" : "s") below · scroll to read it all"
    }
}

struct LiveControlButton: Equatable, Identifiable {
    let action: String
    let title: String
    var id: String { action }
    var isStop: Bool { action == "stop" }

    /// 1b (T07) icon, from reference/ComputerUse.logic.md `btn(...)`.
    var icon: IconKey? {
        switch action {
        case "pause": return .pause
        case "resume", "hand_back", "step_go": return .play
        case "step_skip": return .chevRight
        case "take_over": return .hand
        case "stop": return .stop
        case "undo": return .undo
        default: return nil
        }
    }

    /// Tooltip (ComputerUse.copy.md where the prototype has one).
    var help: String {
        switch action {
        case "pause": return "Pause after this action"
        case "resume": return "The agent continues from where it stopped"
        case "hand_back": return "The agent continues from where it stopped"
        case "take_over": return "You drive; the agent watches"
        case "stop": return "Stop the task · ⌘⌥Esc"
        case "undo": return "Undo the last step, if it can be undone"
        case "step_go": return "Do the proposed step"
        case "step_skip": return "Skip the proposed step"
        default: return ""
        }
    }
}

// MARK: - 1b presentation (T07)

/// The overlay's one state colour: blue while the agent works, orange while it
/// waits for the owner, grey while paused or stopped, green when done.
enum LiveTone: Equatable, Sendable {
    case running, waiting, paused, done, ended

    var color: Color {
        switch self {
        case .running: return Theme.accent
        case .waiting: return Theme.warning
        case .paused, .ended: return Theme.statusIdle
        case .done: return Theme.success
        }
    }
}

/// The bar's two text lines. `title` and `subtitle` are the overlay's own copy only;
/// `agentText` is the agent's words (step text, summary), drawn marked as such (C33).
struct LiveBarHeadline: Equatable {
    let title: String
    let subtitle: String
    var agentText: LiveAgentText? = nil
}

/// Text the agent (or the host on its behalf) wrote, cleaned for the bar (C33).
/// - Control, format, bidi and other invisible characters are removed; line breaks and
///   tabs become spaces; whitespace runs collapse; capped at `maxLength` with "…".
/// - Always drawn after an agent glyph, in quotes, in the secondary style; never as a
///   title. Text that reads like the overlay's own status ("Paused", "You’re in
///   control"…) is also prefixed "Agent says", so it can't pass for status.
struct LiveAgentText: Equatable, Sendable {
    let text: String
    /// Matches or starts with one of the overlay's own status lines.
    let imitatesStatus: Bool

    static let maxLength = 120

    /// Folded (lower-case, ’ → '), so "YOU'RE IN CONTROL" matches "You’re in control".
    static let overlayStatusPrefixes: [String] = [
        "paused", "you're in control", "you're driving", "stopped", "done",
        "waiting for your approval", "waiting for you", "working", "planning next step",
        "checking the next step", "waiting for the model", "agent working", "performing the next step",
        "next step ready", "applying your correction", "closing correction", "editing correction",
        "correction", "cancellation not confirmed", "denied", "you didn't allow", "time ran out",
        "nothing runs", "nothing ran", "hand back", "take over", "ai agent", "move off the controls",
        "sent · waiting", "starting", "step ",
    ]

    init?(_ raw: String) {
        let cleaned = Self.clean(raw)
        guard !cleaned.isEmpty else { return nil }
        text = cleaned
        let folded = Self.fold(cleaned).trimmingCharacters(in: CharacterSet(charactersIn: "\"“”'‘’«»`* "))
        imitatesStatus = Self.overlayStatusPrefixes.contains { folded.hasPrefix($0) }
    }

    /// As drawn after the agent glyph.
    var display: String { imitatesStatus ? "Agent says “\(text)”" : "“\(text)”" }

    static func fold(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "‘", with: "'")
    }

    static func clean(_ raw: String) -> String {
        var out = String.UnicodeScalarView()
        var lastWasSpace = true
        for scalar in GuardText.removingInvisible(raw).unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                if !lastWasSpace { out.append(" ") }
                lastWasSpace = true
            } else if scalar.value == 0xFFFD || GuardText.isInvisibleOrReordering(scalar) {
                continue
            } else {
                out.append(scalar)
                lastWasSpace = false
            }
        }
        let trimmed = String(out).trimmingCharacters(in: .whitespaces)
        guard trimmed.count > maxLength else { return trimmed }
        return String(trimmed.prefix(maxLength - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }
}

/// One segment of the bar's progress strip / one checklist row's marker.
enum LiveStepMark: Equatable {
    case done, failed, skipped, pending
    case current(LiveTone)
}

/// A guard the backend reports as denied (`guard_resolved` `deny` / `timeout`), shown as
/// the denied state (C7). Display only: it offers nothing to click, and the backend never
/// asks for the same target again this session (sticky denials).
struct LiveDenial: Equatable, Identifiable {
    let id: Int
    let guardId: String
    let category: String
    /// No answer before the host's deadline (the host denied it).
    let timedOut: Bool
    /// The step it was asked during (`LiveStep.index`); nil before any step.
    let stepIndex: Int?

    /// "you didn’t allow sending" (ComputerUse.copy.md: "Stopped · you didn’t allow sending").
    var reason: String {
        timedOut ? "no answer in time" : "you didn’t allow \(GuardCard.deniedPhrase(forCategory: category))"
    }
    /// The checklist / notice line.
    var title: String {
        timedOut ? "Denied · no answer in time" : "You didn’t allow \(GuardCard.deniedPhrase(forCategory: category))"
    }
    static let detail = "Nothing ran. The agent won’t ask for this again."
}

/// One correction the owner sent, shown as a "You:" line under its step.
struct LiveOwnerNote: Equatable, Identifiable {
    let id: Int
    /// The step it was sent during (`LiveStep.index`); nil before any step.
    let stepIndex: Int?
    let text: String
}

struct LiveModeChip: Equatable, Identifiable {
    let id: String
    let title: String
    let isOn: Bool
    /// The Guard chip is display-only (one guard level, spec §8a).
    let isSelectable: Bool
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
    /// Latest target or tagged movement, retained between fast actions.
    @Published private(set) var agentCursor: LiveArrow?
    @Published private(set) var agentPointerHighlights: [AgentPointerHighlight] = []
    var agentPointer: CGPoint? { agentCursor?.point }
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
    /// Owner-input detection is limited for this session (T11 `onDegraded`).
    @Published var ownerInputNote: String?
    /// A temporary limitation, e.g. a password field holds secure input (T11 `onLimited`).
    @Published var ownerInputLimitation: String?
    /// Work stays paused until the owner has left the controls and stopped moving.
    @Published var handoffPending = false
    /// The open question from the agent (`ui.ask`, R44/R59), answered in the steer field.
    @Published private(set) var ask: LiveAsk?
    /// Bumped to ask the steer field to take keyboard focus (an `ask` arrived).
    @Published private(set) var steerFocusRequests = 0
    /// 1b (T07): the owner's sent corrections, shown as "You:" lines in the checklist.
    /// Display only; the text is the provenance-checked shadow buffer that was sent.
    @Published private(set) var ownerNotes: [LiveOwnerNote] = []
    /// Guards the backend reported denied this session (C7), oldest first. Display only.
    @Published private(set) var denials: [LiveDenial] = []
    /// The latest denial, until the agent moves on (a new guard or a new step). It
    /// drives the denied state of the bar; there is no control to retry it (C7).
    @Published private(set) var recentDenial: LiveDenial?
    /// Bumped when a correction is sent ("Correction sent" toast, 2 s, display only).
    @Published private(set) var correctionSentRevision = 0
    static let maxOwnerNotes = 50
    static let ownerNoteMaxCharacters = 300

    // Callbacks to the glue layer.
    /// `computer.control {action, mode?}`.
    var onControl: (@MainActor (_ action: String, _ mode: String?) -> Void)?
    /// `computer.steer {kind, text?, point?}` (`element_id` is resolved by the glue layer).
    var onSteer: (@MainActor (_ kind: String, _ text: String?, _ point: CGPoint?) -> Void)?
    var onFeedback: (@MainActor (_ phase: String, _ id: String, _ text: String?, _ askId: String?) -> Void)?
    @Published private(set) var phaseElapsed = 0
    private var phaseStarted: Date?
    private var currentPhase = ""
    @Published private(set) var feedbackID: String?
    @Published private(set) var feedbackStatus: String?
    @Published private(set) var steerClearRevision = 0
    private var submittedFeedback: String?
    private var submittedAskID: String?
    private var pendingFeedbackPhase: String?
    var feedbackSending: Bool { feedbackStatus == "sending" || feedbackStatus == "cancelling" }
    // A failed acknowledgement may still mean the backend accepted the text. Retry
    // that exact transaction; never substitute a new draft under an existing ID.
    var feedbackDraftLocked: Bool {
        feedbackSending || (feedbackStatus == "error" && pendingFeedbackPhase != nil)
    }
    var feedbackRetryingCancel: Bool { feedbackStatus == "error" && pendingFeedbackPhase == "cancel" }
    var feedbackCanCancel: Bool {
        (feedbackStatus == "error" && pendingFeedbackPhase == "cancel")
            || (!feedbackDraftLocked && ["editing", "error"].contains(feedbackStatus ?? ""))
    }

    /// `tool.confirm {request_id: guardId, approved, scope}`.
    var onGuard: (@MainActor (_ guardId: String, _ approved: Bool, _ scope: String) -> Void)?
    /// The control bar's hold-to-talk mic (Task 13b wires it to
    /// `PushToTalk.begin(source: .button)` / `end()` / `cancel()`).
    var onTalk: (@MainActor (_ event: TalkEvent) -> Void)?
    /// `.cancel` drops the current utterance (transient: suspension, button
    /// gone); `.disarm` ends voice for this session (Stop, overlay hidden).
    enum TalkEvent: Equatable { case press, release, cancel, disarm }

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
    /// The keyDown the panel is dispatching right now (Ruling 63: a steer is
    /// sent only by the owner's real Return in the steer field).
    var dispatchingKeyDown: NSEvent?
    /// The last real scroll delivered to the overlay (C3′ / V1): when, where
    /// (protocol coordinates) and which way.
    private var lastRealScroll: TimeInterval = -1_000
    private var lastScrollLocation: CGPoint?
    private var lastScrollDeltaY: CGFloat = 0
    /// The last real scroll came from a scrolling key (no pointer location).
    private var lastScrollFromKeyboard = false
    /// Real scrolling key presses not yet spent on an offset change (77c).
    private var keyScrollPresses = 0
    /// The guard card's what-box viewport, in protocol coordinates (reported by the view).
    var guardWhatViewportFrame: CGRect?
    /// The steer field's text changed without the owner typing (Ruling 79).
    @Published private(set) var steerTainted = false
    /// The steer field currently has text (Esc then clears it rather than Deny).
    @Published private(set) var steerFieldHasText = false
    /// The steer field's text as last accepted by `steerFieldSet` (Ruling 91).
    private var steerAcceptedText = ""
    /// "Invisible characters removed" while the last edit removed some.
    @Published private(set) var steerNotice: String?
    /// Timestamp of the last Return already used to send a steer.
    private var consumedSubmit: TimeInterval?
    /// The steer field has keyboard focus (Esc then clears it, not Deny).
    @Published var steerFieldFocused = false
    /// The primary display's size, so a target elsewhere can't be approved.
    var screenSize: CGSize?
    private var rejectionNoteAt: Date?
    /// How long a refusal note stays up.
    static let noticeSeconds: TimeInterval = 4
    static let realScrollWindow: TimeInterval = 0.5
    /// Event number of the last press already used to start the mic.
    private var consumedTalkPress: Int?
    /// The mic button is held (a press was accepted and not yet released).
    private(set) var talkHeld = false

    /// Device-owner authentication for high-risk approvals (Ruling 100).
    var ownerAuth: OwnerAuthenticating = LAOwnerAuthenticator()
    /// Where an authenticated SHELL approval is recorded (13b-2; a test seam).
    var shellLatch: ShellApprovalLatch = .shared

    /// Optional init-injected override of the approval event (tests only);
    /// production always reads `dispatchingMouseUp`.
    private let eventOverride: (@MainActor () -> NSEvent?)?

    /// The event an approval is judged on: the mouse-up being dispatched.
    var approvalEvent: NSEvent? { eventOverride?() ?? dispatchingMouseUp }

    /// A mouse-up older than this (by `systemUptime`) is stale (Ruling 53).
    static let maxClickAge: TimeInterval = 0.5

    private let now: @MainActor () -> Date
    private let uptime: @MainActor () -> TimeInterval
    /// The last real left-mouse-down the overlay received.
    private var lastDown: (number: Int, onGuardCard: Bool, armed: Bool, warped: Bool)?
    /// Where the last real pointer move ended (Ruling 88b: positional warp check).
    private var lastRealEnd: CGPoint?
    static let warpTolerance: CGFloat = 3
    /// The last real move was a warp (for tests / diagnostics).
    private(set) var lastMoveWasWarp = false
    /// After a warp, approvals and release controls stay refused until a fresh
    /// real entry onto the card or a control region (round 5 minor).
    private var warpLockout = false
    /// The control bar and task panel, in protocol coordinates (set by the controller).
    var controlRegions: [CGRect] = []
    /// Bounds (global, top-left origin) of the display containing a point (F2).
    var displayBounds: @MainActor (CGPoint) -> CGRect? = LiveOverlayModel.screenBounds(containing:)

    /// The real displays, flipped to the protocol's top-left global coordinates.
    static func screenBounds(containing point: CGPoint) -> CGRect? {
        guard let primaryHeight = NSScreen.screens.first?.frame.height else { return nil }
        for screen in NSScreen.screens {
            let f = screen.frame
            let flipped = CGRect(x: f.minX, y: primaryHeight - f.maxY, width: f.width, height: f.height)
            if flipped.contains(point) { return flipped }
        }
        return nil
    }
    /// Event number of the last click already used for an action (single use).
    private var consumedClick: Int?

    static let clickRejectedNote = "Click not accepted · click the button with your mouse or trackpad."
    static let clickBeforeArmedNote = "The request changed during the click. Click Allow again."
    static let pointerMovedNote = "Pointer moved unexpectedly · move onto the card and click again"
    static let pointerMovedControlNote = "Pointer moved unexpectedly · move onto the control and click again"
    static let invisibleRemovedNote = "Invisible characters removed"
    static let steerRejectedNote = "Not sent · press Return in the box, or click Send, yourself."
    static let steerTaintedNote = "The text changed without your typing · please type it again"
    static let scrollHint = "Scroll with the trackpad or mouse wheel to read to the end"
    static let steerFieldMaxLines = 4
    static let steerMaxCharacters = 2_000
    static let steerShortenedNote = "Message shortened to 2000 characters"
    enum SteerResult: Equatable { case sent, refused, taintedCleared }
    static let truncatedNote = "Command shortened by the agent backend · Allow is disabled."
    static let offDisplayNote = "Target is on another display · Allow is disabled."

    static let maxSteps = 200

    init(
        now: @escaping @MainActor () -> Date = { Date() },
        uptime: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        approvalEvent: (@MainActor () -> NSEvent?)? = nil
    ) {
        self.now = now
        self.uptime = uptime
        self.eventOverride = approvalEvent
    }

    // MARK: Derived

    /// Red frame and bar while a guard is waiting for the owner.
    var isFrameRed: Bool { guardCard != nil || state == "awaiting_guard" }

    var currentStep: LiveStep? { steps.last(where: \.isOpen) }

    /// Complete, live requests are immediately available for an owner decision.
    /// Pointer choreography and scrolling are not approval prerequisites.
    /// `takeRealClick` still refuses synthetic, AX, stale and unmatched clicks.
    var isAllowArmed: Bool {
        guard let card = guardCard, card.isLive,
              !card.whatIsEmpty, !card.whatTruncated, !targetOffPrimary,
              !(card.isRunShell && card.rawShellCommand == nil),     // Ruling 109
              // Ruling 75b: extra rights arm Allow only once the whole what-box
              // (command + every right) has been seen to its end.
              !(card.isRunShell && card.shellRights.elevated && !card.whatEndInView)
        else { return false }
        return true
    }

    /// The guard's target is not on the primary display (only it is covered).
    var targetOffPrimary: Bool {
        guard let frame = guardCard?.frame, let screenSize, screenSize.width > 0 else { return false }
        return !CGRect(origin: .zero, size: screenSize).contains(CGPoint(x: frame.midX, y: frame.midY))
    }

    /// A refusal shown in the control bar when no guard card is up (B1).
    var barNotice: String? { guardCard == nil ? rejectionNote : nil }

    /// Controls that hand autonomy back to the agent, or make it act; they need
    /// a real click (C1, Ruling 62: undo makes the executor act).
    static let releasingControls: Set<String> = ["resume", "step_go", "hand_back", "undo"]

    var barTitle: String {
        if isFinished { return "Done" }
        if state == "paused" { return "Paused" }
        if state == "taken_over" { return "You’re driving · agent is watching" }
        if feedbackStatus == "sending" { return "Applying your correction…" }
        if feedbackStatus == "cancelling" { return "Closing correction…" }
        if feedbackRetryingCancel { return "Cancellation not confirmed · Cancel to retry, or Stop" }
        if feedbackStatus == "error" { return "Correction not delivered · Send to retry, or Stop" }
        if feedbackStatus == "editing" { return "Editing correction · agent is paused" }
        if handoffPending { return "Move off the controls, then hold still to continue" }
        let base: String
        if guardCard != nil {
            base = "Paused · needs your OK"
        } else {
            switch state {
            case "running":
                switch currentPhase {
                case "planning": base = phaseElapsed >= 15 ? "Waiting for the model · \(phaseElapsed)s" : "Planning next step"
                case "checking": base = "Checking the next step"
                // C33: the title is always the overlay's own status. The agent's words for
                // the action go in the subtitle, marked as agent text (`barHeadline`).
                default: base = "Working"
                }
            case "paused": base = "Paused"
            case "awaiting_step": base = "Next step ready · Go or Skip"
            case "awaiting_guard": base = "Paused · needs your OK"
            case "taken_over": base = "You’re driving · agent is watching"
            case "stopped": base = "Stopped"
            default: base = state
            }
        }
        return listening ? base + " · listening" : base
    }

    /// The current step's text: the agent's own words for what it is doing. Cleaned and
    /// capped (`LiveAgentText`); shown only in the bar's subtitle, marked as agent text,
    /// never as the title (C33). nil when the host sent none.
    var stepAgentText: LiveAgentText? {
        guard let step = currentStep ?? steps.last else { return nil }
        return LiveAgentText(step.text)
    }

    var controlButtons: [LiveControlButton] {
        if isFinished { return [] }
        let undo = LiveControlButton(action: "undo", title: "Undo")
        let takeOver = LiveControlButton(action: "take_over", title: "Take Over")
        let stop = LiveControlButton(action: "stop", title: "Stop")
        if handoffPending { return [takeOver, stop] }
        if guardCard != nil { return [undo, takeOver, stop] }
        switch state {
        case "running":
            return [LiveControlButton(action: "pause", title: "Pause"), undo, takeOver, stop]
        case "paused":
            // 1b: the owner hands control back ("Hand Back"); the backend action is `resume`.
            return [LiveControlButton(action: "resume", title: "Hand Back"), undo, takeOver, stop]
        case "awaiting_step":
            return [LiveControlButton(action: "step_go", title: "Go"),
                    LiveControlButton(action: "step_skip", title: "Skip"), undo, takeOver, stop]
        case "awaiting_guard":
            return [undo, takeOver, stop]
        case "taken_over":
            return [LiveControlButton(action: "hand_back", title: "Hand Back"), stop]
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

    var canRepositionControlBar: Bool {
        state == "running" && guardCard == nil && !handoffPending && !isFinished
            && !pointing && !listening && !steerFieldFocused
            && dispatchingMouseDown == nil && dispatchingMouseUp == nil
            && !controlRegions.contains { $0.insetBy(dx: -8, dy: -8).contains(lastRealEnd ?? .init(x: -1_000, y: -1_000)) }
    }

    var ownerPointerLocation: CGPoint? { lastRealEnd }

    var showsAgentCursor: Bool {
        !isFinished && ["running", "awaiting_step", "awaiting_guard"].contains(state)
    }

    // MARK: 1b presentation (T07) — display only, derived from the `ui` events

    /// Waiting on the owner: a guard card, or a proposed step (Go / Skip).
    var isWaitingForOwner: Bool {
        guardCard != nil || state == "awaiting_guard" || state == "awaiting_step"
    }

    /// The overlay's state colour (bar ring and edge, cursor, current step).
    var tone: LiveTone {
        if isFinished { return .done }
        if state == "stopped" { return .ended }
        if isWaitingForOwner { return .waiting }
        if state == "paused" || state == "taken_over" || handoffPending { return .paused }
        if ["editing", "sending", "cancelling", "error"].contains(feedbackStatus ?? "") { return .paused }
        return .running
    }

    /// The bar's ring pulses only while the agent is working.
    var isActivelyRunning: Bool { tone == .running }

    /// The owner holds the controls: the "You’re in control" banner with Hand Back.
    var showsInControlBanner: Bool { !isFinished && (state == "taken_over" || state == "paused") }

    /// The banner's Hand Back: `hand_back` after a take-over, `resume` after Pause.
    var handBackControlButton: LiveControlButton? {
        controlButtons.first { $0.action == "hand_back" || $0.action == "resume" }
    }

    /// 1-based position of the current step (or of the last step once nothing is open).
    var currentStepNumber: Int? {
        if let current = currentStep, let at = steps.firstIndex(of: current) { return at + 1 }
        return steps.isEmpty ? nil : steps.count
    }

    var doneStepCount: Int { steps.filter { $0.status == "done" }.count }

    /// "Step N": the overlay's own position line. The agent plans as it goes, so there is
    /// no honest total ("of M") to show. The step's text is agent text (`stepAgentText`).
    var stepLine: String {
        currentStepNumber.map { "Step \($0)" } ?? "Starting"
    }

    /// The bar's two lines. C33: `title` and `subtitle` are only ever the overlay's own
    /// copy; anything the agent or host wrote (step text, summary) is `agentText`, drawn
    /// after an agent glyph, in quotes, in the secondary style.
    var barHeadline: LiveBarHeadline {
        let number = currentStepNumber
        if isFinished {
            let title = steps.isEmpty ? "Done" : "Done · \(steps.count) step\(steps.count == 1 ? "" : "s")"
            return LiveBarHeadline(title: title, subtitle: "", agentText: summary.flatMap(LiveAgentText.init))
        }
        if state == "stopped" {
            // Denied state (C7, ComputerUse.copy.md "Stopped · you didn’t allow sending").
            if let denial = recentDenial {
                return LiveBarHeadline(title: "Stopped · \(denial.reason)",
                                       subtitle: "It didn’t run, and nothing after this point ran.")
            }
            return LiveBarHeadline(title: number.map { "Stopped at step \($0)" } ?? "Stopped",
                                   subtitle: "Nothing after this point ran.")
        }
        // Pause and Take Over both hand the owner the controls (ComputerUse.logic.md:211).
        if state == "taken_over" || (state == "paused" && feedbackStatus == nil && !handoffPending) {
            return LiveBarHeadline(title: "Paused · you’re in control", subtitle: inControlText)
        }
        if guardCard != nil || state == "awaiting_guard" {
            return LiveBarHeadline(title: "Waiting for your approval", subtitle: stepLine, agentText: stepAgentText)
        }
        return LiveBarHeadline(title: barTitle, subtitle: stepLine, agentText: stepAgentText)
    }

    /// The banner's (and the paused bar's) explanation.
    var inControlText: String {
        currentStepNumber.map {
            "The agent stopped at step \($0) and won’t touch anything until you hand back."
        } ?? "The agent stopped and won’t touch anything until you hand back."
    }

    /// The bar's equal-width row: every control except Undo, which lives in the checklist.
    var barControlButtons: [LiveControlButton] { controlButtons.filter { $0.action != "undo" } }

    /// Undo (when the current state offers it), shown in the checklist card.
    var undoControlButton: LiveControlButton? { controlButtons.first { $0.action == "undo" } }

    /// Checklist / progress marker for one step.
    func stepMark(_ step: LiveStep) -> LiveStepMark {
        switch step.status {
        case "done": return .done
        case "failed": return .failed
        case "skipped": return .skipped
        default:
            if state == "stopped" {
                // The step that was running stays open (unstruck); only the steps after
                // it are struck. After a denial the denied step is struck too
                // (ComputerUse.logic.md:218, 233-235).
                guard let stoppedAt = steps.first(where: \.isOpen)?.index else { return .skipped }
                if step.index < stoppedAt { return .pending }
                if step.index == stoppedAt { return recentDenial == nil ? .pending : .skipped }
                return .skipped
            }
            if step.index == currentStep?.index {
                return .current(step.status == "proposed" ? .waiting : tone)
            }
            return .pending
        }
    }

    /// The bar's progress strip: one segment per step (the latest 24).
    var progressSegments: [LiveStepMark] {
        if steps.isEmpty { return [isFinished ? .done : .current(tone)] }
        return steps.suffix(24).map(stepMark)
    }

    /// The checklist's 3 pt progress bar, 0…1.
    var checklistProgress: Double {
        if isFinished { return 1 }
        guard !steps.isEmpty else { return 0 }
        return Double(doneStepCount) / Double(steps.count)
    }

    var checklistTitle: String { taskText.isEmpty ? "Computer use" : taskText }

    var checklistSubtitle: String {
        let number = currentStepNumber
        if isFinished { return "Done · \(doneStepCount) of \(steps.count)" }
        if state == "stopped" { return "Stopped · \(doneStepCount) of \(steps.count) done" }
        if state == "taken_over" || state == "paused" {
            return number.map { "Paused · step \($0)" } ?? "Paused"
        }
        if isWaitingForOwner { return number.map { "Waiting for you · step \($0)" } ?? "Waiting for you" }
        return number.map { "Step \($0)" } ?? "Starting"
    }

    /// The agent cursor's label after "AI Agent · ".
    var agentCursorLabel: String {
        switch tone {
        case .paused: return "Paused · you’re in control"
        case .waiting: return "Waiting for you"
        default: return agentCursor?.label ?? ""
        }
    }

    /// The correction field's placeholder (ComputerUse.copy.md).
    var correctionPlaceholder: String {
        if state == "taken_over" || state == "paused" { return "Tell it what to do differently when you hand back…" }
        if guardCard?.category == "send_submit" { return "Tell it what to change before sending…" }
        return "Tell the agent what to change…"
    }

    /// The field's push-to-talk hint (voice status when voice is unavailable).
    var voiceHint: String {
        if listening { return "listening…" }
        return voiceStatus == "Hold fn to talk" ? "hold fn to talk" : voiceStatus
    }

    /// The correction field and its controls show until the session ends.
    var showsCorrectionField: Bool { !isFinished && state != "stopped" }

    static let correctionSentNote = "Correction sent · applies from the next action"

    /// A correction left the field: show it under its step (display only).
    private func recordOwnerNote(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let shown = trimmed.count > Self.ownerNoteMaxCharacters
            ? String(trimmed.prefix(Self.ownerNoteMaxCharacters)) + "…" : trimmed
        let note = LiveOwnerNote(id: (ownerNotes.last?.id ?? 0) + 1,
                                 stepIndex: (currentStep ?? steps.last)?.index, text: shown)
        ownerNotes = Array((ownerNotes + [note]).suffix(Self.maxOwnerNotes))
        correctionSentRevision += 1
    }

    /// Notes sent during `stepIndex` (nil = before the first step).
    func ownerNotes(forStep stepIndex: Int?) -> [LiveOwnerNote] {
        ownerNotes.filter { $0.stepIndex == stepIndex }
    }

    #if DEBUG
    /// Previews only: show a "You:" note without sending anything. Notes are display
    /// state; the send path (`submitSteer`) keeps its real-input provenance.
    func debugPreviewAddOwnerNote(_ text: String) { recordOwnerNote(text) }
    #endif

    func agentPointerMoved(to point: CGPoint) {
        guard point.x.isFinite, point.y.isFinite else { return }
        if let last = agentPointer, hypot(last.x - point.x, last.y - point.y) < 4 { return }
        agentCursor = LiveArrow(point: point, label: "")
    }

    func agentPointerClicked(at point: CGPoint) {
        guard point.x.isFinite, point.y.isFinite else { return }
        agentCursor = LiveArrow(point: point, label: "")
        highlightAgentPoint(point, isClick: true)
    }

    private func highlightAgentPoint(_ point: CGPoint, isClick: Bool = false) {
        let instant = now()
        var recent = agentPointerHighlights.filter {
            $0.expiresAt > instant && hypot($0.point.x - point.x, $0.point.y - point.y) >= 4
        }
        recent.append(AgentPointerHighlight(point: point, expiresAt: instant.addingTimeInterval(1.4), isClick: isClick))
        agentPointerHighlights = Array(recent.suffix(4))
    }

    /// The target rings to draw (display only): every click marker, and a pointed-at
    /// target only once the cursor has left it. The 1b cursor already rings the point it
    /// is on, so a second 48 pt ring there would double it (Q-07-8).
    var visibleAgentPointerHighlights: [AgentPointerHighlight] {
        let at = agentCursor?.point
        return agentPointerHighlights.filter { highlight in
            highlight.isClick || at.map { hypot($0.x - highlight.point.x, $0.y - highlight.point.y) >= 4 } ?? true
        }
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
        case "feedback": applyFeedback(payload)
        case "state": applyState(payload)
        case "guard": applyGuard(payload)
        case "guard_resolved": applyGuardResolved(payload)
        case "done": applyDone(payload)
        case "ask": applyAsk(payload)
        case "ask_resolved":
            if let id = LivePayload.text(payload["ask_id"], max: 128), ask?.id == id { ask = nil }
        case "error":
            if let text = LivePayload.text(payload["text"], max: 1_000) { errorText = text }
        default: break
        }
    }

    /// Reset for a new session.
    func reset() {
        cancelOwnerAuth()
        state = "running"; mode = "auto"; steps = []; heard = nil; arrow = nil; outline = nil
        agentCursor = nil; agentPointerHighlights = []
        currentPhase = ""; phaseStarted = nil; phaseElapsed = 0
        guardCard = nil; countdown = 0; allowArmedShown = false; rejectionNote = nil; rejectionNoteAt = nil
        lastDown = nil; consumedClick = nil
        taskText = ""; summary = nil; errorText = nil
        isFinished = false; pointing = false; listening = false
        handoffPending = false
        feedbackID = nil; feedbackStatus = nil; submittedFeedback = nil
        submittedAskID = nil; pendingFeedbackPhase = nil
        steerClearRequested()
        ask = nil; ownerInputNote = nil; ownerInputLimitation = nil
        ownerNotes = []
        denials = []; recentDenial = nil
    }

    private func applyAsk(_ p: [String: Any]) {
        guard let id = LivePayload.text(p["ask_id"], max: 128), !id.isEmpty,
              let question = LivePayload.text(p["question"], max: 1_000) else { return }
        ask = LiveAsk(id: id, question: GuardText.sanitizeStrict(question, maxScalars: 1_000))
        steerFocusRequests += 1
    }

    /// The session ended locally (Stop, error, disconnect, kill switch): no
    /// card or question stays up (the glue hides the overlay next).
    func endSession() {
        feedbackID = nil; feedbackStatus = nil; submittedFeedback = nil
        submittedAskID = nil; pendingFeedbackPhase = nil
        if guardCard != nil { clearGuard() }
        ask = nil
        pointing = false
        agentCursor = nil
        agentPointerHighlights = []
    }

    /// What push-to-talk has heard so far (the heard line, before the backend's own `heard`).
    func voicePartial(_ text: String) {
        heard = LiveHeard(text: GuardText.sanitizeStrict(text, maxScalars: 500), effect: "")
    }

    private func applyArrow(_ p: [String: Any]) {
        guard let x = LivePayload.number(p["x"]), let y = LivePayload.number(p["y"]) else { return }
        let label = LivePayload.text(p["label"], max: 80) ?? ""
        arrow = LiveArrow(point: CGPoint(x: x, y: y), label: label)
        agentCursor = arrow
        highlightAgentPoint(CGPoint(x: x, y: y))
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
        if let status {
            currentPhase = status
            phaseStarted = now()
            phaseElapsed = 0
        }
        if let i = steps.firstIndex(where: { $0.index == index }) {
            if let text { steps[i].text = text }
            if let status { steps[i].status = status }
            return
        }
        let step = LiveStep(index: index, text: text ?? "", status: status ?? "planning")
        // A new step: the agent has moved on from the denied action.
        if state != "stopped" { recentDenial = nil }
        let insertAt = steps.firstIndex(where: { $0.index > index }) ?? steps.endIndex
        steps.insert(step, at: insertAt)
        if steps.count > Self.maxSteps { steps.removeFirst(steps.count - Self.maxSteps) }
    }

    func beginFeedbackEditing() {
        guard onFeedback != nil, !isFinished, state != "stopped", !feedbackSending else { return }
        if feedbackID != nil && ["editing", "error"].contains(feedbackStatus ?? "") { return }
        let id = UUID().uuidString
        feedbackID = id
        feedbackStatus = "editing"
        submittedFeedback = nil
        submittedAskID = nil; pendingFeedbackPhase = nil
        onFeedback?("begin", id, nil, ask?.id)
    }

    private func applyFeedback(_ p: [String: Any]) {
        guard let id = p["feedback_id"] as? String, id == feedbackID,
              let status = p["status"] as? String else { return }
        switch status {
        case "editing":
            if feedbackStatus == "editing" { feedbackStatus = status }
        case "accepted":
            // Local acknowledgement also confirms the native input gate was released.
            guard p["local_ack"] as? Bool == true else { return }
            if let sent = submittedFeedback, Self.sameUnits(sent, steerAcceptedText) { steerClearRequested() }
            pendingFeedbackPhase = nil; submittedAskID = nil; submittedFeedback = nil
            if feedbackStatus != "applied" { feedbackStatus = status }
            heard = LiveHeard(text: "Correction accepted", effect: "Checking the screen and replanning")
        case "applied":
            feedbackStatus = status
            heard = LiveHeard(text: "Correction applied", effect: "New plan uses your feedback")
        case "cancelled":
            guard p["local_ack"] as? Bool == true else { return }
            feedbackID = nil; feedbackStatus = nil; submittedFeedback = nil
            submittedAskID = nil; pendingFeedbackPhase = nil
        case "rejected":
            // A definitive backend rejection cannot have applied this transaction.
            pendingFeedbackPhase = nil; submittedAskID = nil; submittedFeedback = nil
            feedbackStatus = "error"
        case "error": feedbackStatus = status
        default: break
        }
    }

    private func applyHeard(_ p: [String: Any]) {
        guard let text = LivePayload.text(p["text"], max: 500) else { return }
        heard = LiveHeard(text: text, effect: LivePayload.text(p["effect"], max: 120) ?? "")
    }

    private func applyState(_ p: [String: Any]) {
        if let s = LivePayload.text(p["state"], max: 32), !s.isEmpty,
           !(handoffPending && s == "running") { state = s }
        if let m = LivePayload.text(p["mode"], max: 32), !m.isEmpty { mode = m }
        if state == "stopped" { pointing = false }
    }

    private func applyGuard(_ p: [String: Any]) {
        guard let id = LivePayload.text(p["guard_id"], max: 128), !id.isEmpty else { return }
        // A re-send of the guard already on screen changes nothing (it must not
        // reset `answered`, arming or the countdown).
        if guardCard?.guardId == id { return }
        cancelOwnerAuth()      // a replaced card's prompt is void
        recentDenial = nil     // the agent moved on to a new question
        var listed: Set<String> = ["deny"]  // Deny is always offered (I3)
        if let raw = p["buttons"] as? [Any] {
            for case let b as String in raw where GuardCard.knownButtons.contains(b) { listed.insert(b) }
        }
        let buttons = GuardCard.canonicalOrder.filter(listed.contains)
        let timeout = min(max(LivePayload.integer(p["timeout_s"]) ?? 60, 1), 600)
        let category = GuardCard.normalizedCategory(
            GuardText.sanitizeStrict(p["category"] as? String ?? "", maxScalars: 64))
        // Ruling 109: a run_shell card latches ONLY `command`, and shows it.
        let commandValue = p["command"]
        let shellCommand = (commandValue as? String).flatMap { $0.isEmpty ? nil : $0 }
        // The backend's `action` decides (run_shell or not); the text prefix is a
        // fallback only when `action` is absent. Any other action never latches.
        let isRunShell: Bool
        if let action = p["action"] {
            isRunShell = category == "shell" && (action as? String) == "run_shell"
        } else {
            isRunShell = category == "shell"
                && (commandValue != nil || (p["what"] as? String ?? "").hasPrefix(GuardCard.runShellWhatPrefix))
        }
        // R75/R75b: a run_shell card's rights travel with the command and are
        // shown IN FULL inside the what-box (one path per line), so the owner
        // reads them in the same scrolled region as the command.
        let rights = isRunShell ? ShellRunRights.parse(p["shell_rights"]) : ShellRunRights.none
        let rightsLines = (rights ?? .none).cardLines
        // M4: the rights are their own section ("Rights for this run", below a
        // divider, after the command), never part of the model's command text.
        let rawWhat = isRunShell ? (shellCommand ?? (p["what"] as? String ?? "")) : (p["what"] as? String ?? "")
        let safeWhat = GuardText.sanitizeStrict(rawWhat, maxScalars: 20_000)
        // Every rights line must survive sanitizing unchanged: a shortened or
        // altered line would show less than the latch authorises.
        let safeLines = rightsLines.map { GuardText.sanitizeStrict($0, maxScalars: 2_000) }
        let rightsShownExactly = safeLines == rightsLines
        let display = GuardText.display(safeWhat)
        let flagged = (p["what_truncated"] as? Bool) == true
            || (p["what_truncated"] as? NSNumber).map { LivePayload.isBool($0) && $0.boolValue } == true
        var card = GuardCard(
            guardId: id,
            category: category,
            what: display.text,
            whatLineCount: display.lineCount,
            whatIsEmpty: safeWhat.allSatisfy(\.isWhitespace),
            whatTruncated: flagged || GuardText.looksTruncated(safeWhat) || !rightsShownExactly,
            why: GuardText.sanitizeStrict(p["why"] as? String ?? "", maxScalars: 300),
            // M5: a run_shell approval covers one run: never "Allow for this task".
            buttons: isRunShell ? buttons.filter { $0 != "task" } : buttons,
            timeoutSeconds: timeout,
            frame: LivePayload.frame(p["frame"]),
            shownAt: now(),
            deadline: now().addingTimeInterval(TimeInterval(timeout))
        )
        let flaggedAuth = (p["owner_auth"] as? Bool) == true
            || (p["owner_auth"] as? NSNumber).map { LivePayload.isBool($0) && $0.boolValue } == true
        card.ownerAuthRequired = flaggedAuth || GuardCard.requiresOwnerAuth(category: card.category)
        card.isRunShell = isRunShell
        // R75: malformed (or too large, R75b) rights leave the card without an
        // approvable command (Allow disabled), never .none.
        card.rawShellCommand = isRunShell && rights != nil ? shellCommand : nil
        card.shellRights = rights ?? .none
        card.shellRightsLines = safeLines
        if card.category == "shell" {
            let summary = GuardCard.nonAsciiSummary(([rawWhat] + rightsLines).joined(separator: "\n"))
            card.nonAsciiScalars = summary.entries
            card.nonAsciiMore = summary.more
        }
        guardCard = card
        refreshArming()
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
        // C7: a denial (the owner's Deny, or the host's default-deny at the deadline) gets a
        // denied state. Display only: nothing here can re-ask; the backend refuses a
        // re-proposal of the same target for the session (sticky denials). `cancelled`
        // (stop, take-over, pause, undo) and approvals show nothing.
        let decision = LivePayload.text(p["decision"], max: 32)
        if decision == "deny" || decision == "timeout" {
            let denial = LiveDenial(id: (denials.last?.id ?? 0) + 1, guardId: id, category: card.category,
                                    timedOut: decision == "timeout",
                                    stepIndex: (currentStep ?? steps.last)?.index)
            denials = Array((denials + [denial]).suffix(Self.maxDenials))
            recentDenial = denial
        }
        clearGuard()
    }

    static let maxDenials = 20

    /// The bar's denied note while the session goes on (when it stops, the bar's
    /// headline carries it). nil while a new card is up or once the agent moved on.
    var deniedNotice: String? {
        guard let denial = recentDenial, guardCard == nil, !isFinished, state != "stopped" else { return nil }
        return "\(denial.title) · \(LiveDenial.detail)"
    }

    /// Denials asked during `stepIndex` (nil = before the first step).
    func denials(forStep stepIndex: Int?) -> [LiveDenial] {
        denials.filter { $0.stepIndex == stepIndex }
    }

    private func clearGuard() {
        cancelOwnerAuth()
        guardCard = nil
        countdown = 0
        allowArmedShown = false
        rejectionNote = nil
        if outline?.colorName == "red" { outline = nil }
        // Provisional until the backend's next `state` event.
        if state == "awaiting_guard" { state = "running" }
    }

    private func applyDone(_ p: [String: Any]) {
        cancelOwnerAuth()
        summary = LivePayload.text(p["summary"], max: 2_000) ?? ""
        isFinished = true
        arrow = nil
        agentCursor = nil
        agentPointerHighlights = []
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
        let instant = now()
        if state == "running", currentPhase == "planning", let started = phaseStarted {
            let elapsed = max(0, Int(instant.timeIntervalSince(started)))
            if phaseElapsed != elapsed { phaseElapsed = elapsed }
        }
        if agentPointerHighlights.contains(where: { $0.expiresAt <= instant }) {
            agentPointerHighlights.removeAll { $0.expiresAt <= instant }
        }
        guard var card = guardCard else { countdown = 0; return }
        let remaining = card.deadline.timeIntervalSince(now())
        let seconds = max(0, Int(remaining.rounded(.up)))
        if seconds != countdown { countdown = seconds }
        if seconds == 0 && !card.expired {
            card.expired = true
            guardCard = card
        }
        refreshArming()
        expireNotices()
    }

    /// One real pointer observation against the card's final frame (the
    /// controller calls this only for provably real moves, and only once the
    /// card's frame is known). Tracks owner motion without gating Allow.
    ///
    /// Ruling 80: `from` is where this move started by its OWN delta
    /// (`location − delta`), `to` where it ended. Only a move that starts outside
    /// and ends inside is an entry. A move that starts inside while the last
    /// real position was outside means the cursor was warped (no event): arming
    /// starts over.
    func guardPointerMoved(from startInside: Bool, to endInside: Bool) {
        guard var card = guardCard, card.isLive else { return }
        let lastInside = card.lastRealInside
        card.lastRealInside = endInside
        if startInside, lastInside == false {
            guardCard = card
            guardSyntheticPointerMove()
            return
        }
        if !endInside {
            card.pointerSeenOutside = true
        } else if !startInside, card.pointerSeenOutside, !card.pointerEntered {
            card.pointerEntered = true
            card.pointerEnteredAt = now()
        }
        guardCard = card
        refreshArming()
    }

    /// One real pointer move (Ruling 88b): `start` is where it began by its own
    /// delta, `end` where it ended (protocol coordinates). A start more than
    /// 3 pt from where the last real move ended means the cursor moved without
    /// an event (a warp): arming starts over. Screen-edge clamping is allowed
    /// for: an axis pinned at a display edge isn't compared, and a start beyond
    /// the display is clamped first.
    func realPointerMoved(start: CGPoint, end: CGPoint, card: CGRect?) {
        let warped = isWarp(start: start, end: end)
        lastMoveWasWarp = warped
        lastRealEnd = end
        if warped {
            warpLockout = true
        } else if warpLockout {
            let regions = controlRegions + (card.map { [$0] } ?? [])
            if regions.contains(where: { !$0.contains(start) && $0.contains(end) }) { warpLockout = false }
        }
        guard let card, guardCard != nil else { return }
        let endInside = card.contains(end)
        if warped {
            guardSyntheticPointerMove()
            guardPointerMoved(from: endInside, to: endInside)  // records where it is now; never an entry
            return
        }
        guardPointerMoved(from: card.contains(start), to: endInside)
    }

    /// F2: compared on the display the pointer is ON. An axis is skipped only
    /// when this move's own delta pushes INTO that edge, the end lies on it, and
    /// the last real end lies between the edge and the computed start (± 3 pt)
    /// — i.e. the edge ate the delta. Start and last end are clamped alike.
    /// Ruling 98: `lastRealEnd` is never clamped; `start` is clamped only when
    /// it lies outside EVERY display; the edge allowance applies only when the
    /// last end and this end are on the SAME display — across displays the raw
    /// global coordinates are compared.
    private func isWarp(start: CGPoint, end: CGPoint) -> Bool {
        guard let last = lastRealEnd else { return false }
        let endDisplay = displayBounds(end)
        var from = start
        if displayBounds(start) == nil, let b = endDisplay ?? displayBounds(last) {
            from = Self.clamp(from, to: b)
        }
        var dx = abs(from.x - last.x)
        var dy = abs(from.y - last.y)
        if let b = endDisplay, displayBounds(last) == b {
            let t = Self.warpTolerance
            let deltaX = end.x - start.x
            let deltaY = end.y - start.y
            let intoX = (deltaX < 0 && end.x <= b.minX + 0.5) || (deltaX > 0 && end.x >= b.maxX - 1)
            let intoY = (deltaY < 0 && end.y <= b.minY + 0.5) || (deltaY > 0 && end.y >= b.maxY - 1)
            if intoX && Self.between(last.x, end.x, from.x, tolerance: t) { dx = 0 }
            if intoY && Self.between(last.y, end.y, from.y, tolerance: t) { dy = 0 }
        }
        return hypot(dx, dy) > Self.warpTolerance
    }

    private static func clamp(_ p: CGPoint, to b: CGRect) -> CGPoint {
        CGPoint(x: min(max(p.x, b.minX), b.maxX), y: min(max(p.y, b.minY), b.maxY))
    }

    private static func between(_ v: CGFloat, _ a: CGFloat, _ b: CGFloat, tolerance: CGFloat) -> Bool {
        v >= min(a, b) - tolerance && v <= max(a, b) + tolerance
    }

    /// A synthetic / tagged pointer move while a card is up: whatever the real
    /// pointer did before no longer counts. Invalidate any in-flight click.
    func guardSyntheticPointerMove() {
        lastDown = nil
        guard var card = guardCard, card.isLive,
              card.pointerSeenOutside || card.pointerEntered || card.lastRealInside != nil else { return }
        card.lastRealInside = nil
        card.pointerSeenOutside = false
        card.pointerEntered = false
        card.pointerEnteredAt = nil
        guardCard = card
        lastDown = nil
        refreshArming()
    }

    /// The card moved under the pointer: invalidate any in-flight click.
    func guardCardMoved() {
        guard var card = guardCard, card.isLive else { return }
        card.pointerSeenOutside = false
        card.pointerEntered = false
        card.pointerEnteredAt = nil
        guardCard = card
        lastDown = nil
        refreshArming()
    }

    /// A real (filtered, delivered) scroll reached the overlay (C3′).
    func noteRealScroll(timestamp: TimeInterval, location: CGPoint, deltaY: CGFloat) {
        // A trackpad's zero-delta end / momentum-end event moves nothing: it
        // must not wipe the direction of the real scroll before it (M1).
        guard deltaY != 0 else { return }
        lastRealScroll = timestamp
        lastScrollLocation = location
        lastScrollDeltaY = deltaY
        lastScrollFromKeyboard = false
    }

    /// Keys that scroll the focused details: Page Down, space, down arrow, End
    /// reveal content below; Page Up, up arrow, Home content above (M1).
    static let scrollDownKeys: Set<UInt16> = [121, 49, 125, 119]
    static let scrollUpKeys: Set<UInt16> = [116, 126, 115]

    /// Ruling 77c: the test that a key event is provably real and owner-originated
    /// (the approval-click bar). A seam for tests; production is the input filter.
    var isApprovalEvent: (NSEvent) -> Bool = { LiveOverlayInputFilter.isApprovalEvent($0) }

    /// A keyDown reached the overlay (Ruling 77c). A scrolling key counts toward
    /// read-to-end ONLY when (a) it is provably real and owner-originated
    /// (`isApprovalEvent`: never agent-tagged, synthetic or posted), (b) the
    /// what-box scroll view (or a descendant) is first responder, and (c) each
    /// press explains at most one viewport page of movement (`scrollExplains`).
    func noteRealScrollKey(_ event: NSEvent, whatBoxFocused: Bool) {
        guard event.type == .keyDown, whatBoxFocused, isApprovalEvent(event) else { return }
        let delta: CGFloat
        if Self.scrollDownKeys.contains(event.keyCode) { delta = -1 }
        else if Self.scrollUpKeys.contains(event.keyCode) { delta = 1 }
        else { return }
        if !lastScrollFromKeyboard || (delta > 0) != (lastScrollDeltaY > 0) { keyScrollPresses = 0 }
        lastRealScroll = event.timestamp
        lastScrollLocation = nil
        lastScrollDeltaY = delta
        lastScrollFromKeyboard = true
        keyScrollPresses += 1
    }

    /// The what-box's scroll view, reported by its view (77c: focus check).
    weak var guardWhatScrollView: NSScrollView?


    /// V1: an offset change is the owner's only when the last real scroll was
    /// inside the what-box, recent, and the offset moved its way (a positive
    /// `scrollingDeltaY` reveals content above, so the end moves down).
    private func scrollExplains(movedBy delta: CGFloat, viewport: CGFloat) -> Bool {
        guard uptime() - lastRealScroll <= Self.realScrollWindow, lastScrollDeltaY != 0 else { return false }
        if lastScrollFromKeyboard {
            // 77c (c): at most one viewport page per key press not yet spent.
            guard keyScrollPresses > 0, abs(delta) <= viewport * CGFloat(keyScrollPresses) + 0.5 else { return false }
        } else {
            guard let location = lastScrollLocation, let box = guardWhatViewportFrame, box.contains(location)
            else { return false }
        }
        return (delta > 0) == (lastScrollDeltaY > 0)
    }

    /// Track detail geometry and owner scrolling. For most cards this only drives
    /// the overflow indicator; for an elevated `run_shell` card it GATES Allow
    /// (Rulings 75b, 77): only a fit, or a real scroll to the end, sets
    /// `whatEndInView`, and a relayout that changes the content needs reading again.
    func guardWhatGeometry(viewport: CGFloat, content: CGFloat, endMaxY: CGFloat) {
        guard var card = guardCard else { return }
        let geometry = WhatGeometry(viewport: viewport, content: content, endMaxY: endMaxY)
        let previous = card.whatGeometry
        card.whatGeometry = geometry
        if !geometry.isMeasured {
            card.whatEndInView = false
        } else if geometry.fits {
            card.whatEndInView = true
        } else if let previous, previous.isMeasured, abs(previous.content - content) > 0.5 {
            card.whatEndInView = false        // relaid out (new content height): read again
        } else if let previous, previous.isMeasured, abs(previous.endMaxY - endMaxY) > 0.5 {
            let trusted = scrollExplains(movedBy: endMaxY - previous.endMaxY, viewport: viewport)
            card.whatEndInView = trusted && geometry.endVisible
            keyScrollPresses = 0              // each press explains one move, once
        } else {
            card.whatEndInView = card.whatEndInView && geometry.endVisible
        }
        guardCard = card
        refreshArming()
    }

    /// "+N more lines below" for the card, from the rendered geometry.
    var guardWhatMoreBelow: String? { guardCard?.whatGeometry?.moreBelow() }

    /// What the card's what-box renders: each line isolated left-to-right.
    var guardWhatDisplayText: String { GuardText.ltrIsolated(guardCard?.what ?? "") }
    /// The what-box's layout direction (always LTR).
    var guardWhatLayoutDirection: LayoutDirection { .leftToRight }
    /// Show the scroll hint while the details don't fit.
    var guardWhatNeedsScrolling: Bool { guardCard?.whatGeometry.map { $0.isMeasured && !$0.fits } ?? false }

    /// A real left-mouse-down delivered to the overlay (the panel calls this
    /// after its fail-closed filter). Remembers whether it landed on an armed card.
    func noteMouseDown(_ event: NSEvent, onGuardCard: Bool, at location: CGPoint? = nil) {
        guard event.type == .leftMouseDown, LiveOverlayInputFilter.isApprovalEvent(event) else {
            lastDown = nil
            return
        }
        // Ruling 88b: a down away from where the last real move ended means the
        // cursor was moved without an event — refuse this click, reset arming.
        // This applies on the guard card too: a pointer teleported onto Allow must not approve.
        if let location, let last = lastRealEnd,
           hypot(location.x - last.x, location.y - last.y) > Self.warpTolerance {
            guardSyntheticPointerMove()
            warpLockout = true
            lastDown = (event.eventNumber, onGuardCard, false, true)
            return
        }
        // A complete real click must start on this live card. No preceding
        // hover, outside-to-inside motion or scroll gesture is required.
        lastDown = (event.eventNumber, onGuardCard, onGuardCard && isAllowArmed, false)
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
        guard let event = approvalEvent, event.type == .leftMouseUp,
              LiveOverlayInputFilter.isApprovalEvent(event),
              uptime() - event.timestamp <= Self.maxClickAge,
              let down = lastDown, down.number == event.eventNumber,
              consumedClick != event.eventNumber
        else {
            setRejection(Self.clickRejectedNote)
            return false
        }
        if down.warped || warpLockout {
            // R5: name the region the click was on.
            setRejection(armedCard || down.onGuardCard ? Self.pointerMovedNote : Self.pointerMovedControlNote)
            return false
        }
        if armedCard && !(down.onGuardCard && down.armed) {
            setRejection(down.onGuardCard ? Self.clickBeforeArmedNote : Self.clickRejectedNote)
            return false
        }
        consumedClick = event.eventNumber
        setRejection(nil)
        return true
    }

    /// Any button use spends the current click, so it can't authorise a later action.
    private func consumeCurrentClick() {
        if let event = approvalEvent, event.type == .leftMouseUp {
            consumedClick = event.eventNumber
        }
    }

    private func setRejection(_ note: String?) {
        rejectionNote = note
        rejectionNoteAt = note == nil ? nil : now()
    }

    /// Clear a refusal note after `noticeSeconds` (B1). Called by `tick()` and
    /// the controller's timer.
    func expireNotices() {
        guard let at = rejectionNoteAt, now().timeIntervalSince(at) >= Self.noticeSeconds else { return }
        setRejection(nil)
    }

    /// A real Return keyDown being dispatched into the steer field (Ruling 63).
    private func takeRealSubmit() -> Bool {
        guard let event = dispatchingKeyDown, event.type == .keyDown,
              event.keyCode == 36 || event.keyCode == 76,
              LiveOverlayInputFilter.isApprovalEvent(event),
              uptime() - event.timestamp <= Self.maxClickAge,
              consumedSubmit != event.timestamp
        else { return false }
        consumedSubmit = event.timestamp
        return true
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
        case "step_go", "step_skip": state = "running"
        // Resume / hand-back remain visibly paused until the backend confirms.
        case "resume", "hand_back": break
        case "take_over": state = "taken_over"
        case "stop":
            state = "stopped"
            pointing = false
            talkDisarmed()
            cancelOwnerAuth()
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
            guard isAllowArmed else {
                if lastDown?.warped == true {
                    setRejection(Self.pointerMovedNote)
                } else {
                    setRejection(targetOffPrimary ? Self.offDisplayNote : Self.notArmedNote(card))
                }
                return
            }
            guard takeRealClick(armedCard: true) else { return }
            if card.ownerAuthRequired {
                // Ruling 100: every gate passed — now the device owner must
                // authenticate; only then (same card, still armed) is it sent.
                guard !card.authPending else { return }
                card.authPending = true
                guardCard = card
                let id = card.guardId
                let attempt = UUID()
                authAttempt = attempt
                ownerAuth.authenticate(reason: GuardCard.authReason(forCategory: card.category)) { [weak self] ok in
                    self?.ownerAuthFinished(guardId: id, button: buttonId, ok: ok, attempt: attempt)
                }
                return
            }
        } else {
            consumeCurrentClick()
        }
        if buttonId == "deny" { cancelOwnerAuth() }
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
        // Always emitted (P1): an fn-key hold has no button hold recorded here,
        // and must be dropped by Stop / hide / suspension too.
        talkHeld = false
        onTalk?(.cancel)
    }

    /// The mic button left the screen mid-hold (or at all): cancel.
    func talkButtonDisappeared() { talkCancelled() }

    /// Stop / overlay hidden: voice is over for this session (Ruling 93).
    func talkDisarmed() {
        talkHeld = false
        onTalk?(.disarm)
    }

    /// The device-owner authentication for `guardId` finished. Approved only if
    /// it succeeded AND the same card is still open, live and armed; otherwise
    /// nothing is sent (a late result for a closed / replaced card is dropped).
    private func ownerAuthFinished(guardId: String, button: String, ok: Bool, attempt: UUID) {
        guard authAttempt == attempt else { return }    // a cancelled / older attempt
        authAttempt = nil
        guard var card = guardCard, card.guardId == guardId, card.authPending else { return }
        card.authPending = false
        guardCard = card
        guard ok else {
            setRejection(Self.ownerAuthFailedNote)
            return
        }
        guard card.isLive, isAllowArmed, card.buttons.contains(button) else {
            if card.isLive { setRejection(Self.authNotAppliedNote) }
            return
        }
        let scope = button == "task" ? "task" : "once"
        if card.isRunShell {
            // 13b-2 chain: real click → owner auth → latch → answer. Only this
            // success branch ever creates a token or approves a command; if the
            // latch refuses (unacceptable characters), nothing is sent.
            guard let command = card.rawShellCommand,
                  shellLatch.approve(command, rights: card.shellRights, scope: .once,   // M5: one run
                                     token: OverlayApprovalToken())
            else {
                setRejection(Self.shellNotApprovedNote)
                return
            }
        }
        card.answered = true
        guardCard = card
        onGuard?(card.guardId, true, scope)
    }

    static let commandMissingNote = "Command missing · can't approve"
    static let rightsUnreadNote = "Scroll to the end of the details to read every right this command gets"

    static let shellNotApprovedNote = "Not approved · this command can't be allowed. Deny it, or ask for a different one."

    static let authNotAppliedNote = "Approval not applied: this request is no longer valid."

    /// T12 review: the in-flight owner authentication, by attempt nonce.
    private var authAttempt: UUID?

    /// Abandon any owner authentication in flight (card closed / replaced /
    /// denied, stop, done, hide, kill switch). A late reply is dropped.
    func cancelOwnerAuth() {
        guard authAttempt != nil else { return }
        authAttempt = nil
        ownerAuth.cancel()
        if var card = guardCard, card.authPending {
            card.authPending = false
            guardCard = card
        }
    }

    static let ownerAuthFailedNote = "Not approved · Touch ID or password didn't succeed. Allow again or Deny."

    static func notArmedNote(_ card: GuardCard) -> String {
        if card.isRunShell, card.rawShellCommand == nil { return commandMissingNote }
        if card.whatIsEmpty {
            return "Nothing to approve: the agent gave no details."
        }
        if card.whatTruncated { return truncatedNote }
        if card.isRunShell, card.shellRights.elevated, !card.whatEndInView { return rightsUnreadNote }
        return "This request cannot be approved."
    }

    /// Send a typed steer. Ruling 63: only from the owner's real Return in the
    /// steer field or a real click on Send — an AX value-set + confirm sends
    /// nothing. Returns whether it was sent (the field keeps refused text).
    @discardableResult
    func steerTyped(_ raw: String) -> Bool { submitSteer(raw) == .sent }

    /// Ruling 79: a tainted field (text changed without the owner typing) sends
    /// nothing and is cleared; otherwise the Ruling 63 provenance applies.
    func submitSteer(_ raw: String) -> SteerResult {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !feedbackSending, pendingFeedbackPhase != "cancel" else { return .refused }
        if steerTainted {
            steerTainted = false
            steerClearRequested()
            setRejection(Self.steerTaintedNote)
            return .taintedCleared
        }
        guard takeRealSubmit() || takeRealClick(armedCard: false) else {
            setRejection(Self.steerRejectedNote)
            return .refused
        }
        // B3: only the provenance-checked shadow buffer is sent.
        if onFeedback != nil {
            beginFeedbackEditing()
            guard let id = feedbackID else { return .refused }
            // Retain the exact draft on failure; do not silently truncate a correction.
            guard raw.count <= Self.steerMaxCharacters, raw.unicodeScalars.count <= 4_000 else {
                steerNotice = "Shorten the correction to \(Self.steerMaxCharacters) characters."
                return .refused
            }
            let firstSubmit = submittedFeedback == nil
            if firstSubmit {
                submittedFeedback = raw
                submittedAskID = ask?.id
            }
            guard let sent = submittedFeedback, Self.sameUnits(sent, raw) else { return .refused }
            pendingFeedbackPhase = "submit"
            feedbackStatus = "sending"
            onFeedback?("submit", id, sent, submittedAskID)
            // A retry of the same transaction is not a second correction.
            if firstSubmit { recordOwnerNote(sent) }
        } else {
            steerClearRequested()
            if raw.count > Self.steerMaxCharacters { steerNotice = Self.steerShortenedNote }
            let sent = String(raw.prefix(Self.steerMaxCharacters))
            onSteer?("type", sent, nil)
            recordOwnerNote(sent)
        }
        return .sent
    }

    /// A real (untagged, HID, pid 0) keyDown is being dispatched right now.
    private var isRealKeyDispatch: Bool {
        // R3: the keystroke must also be what the app is handling right now —
        // an AX write serviced in a nested run loop during a keystroke is not.
        guard let key = dispatchingKeyDown, LiveOverlayInputFilter.isApprovalEvent(key) else { return false }
        return currentAppEvent() === key
    }

    /// The event the app is currently handling (`NSApp.currentEvent`); a test seam.
    var currentAppEvent: @MainActor () -> NSEvent? = { NSApp.currentEvent }

    /// The steer field's Binding `set` (Ruling 91): runs synchronously inside
    /// the panel's keyDown dispatch for real typing. A change made with no real
    /// keyDown being dispatched (AX value set, dictation, emoji picker…) taints
    /// the field — fail closed. Only the owner emptying it clears the taint.
    /// B3: invisible / format / bidi scalars are REMOVED (with a note), never
    /// replaced by markers; the returned text is what the field holds and sends.
    func steerFieldSet(_ raw: String) -> String {
        let cleaned = GuardText.removingInvisible(raw)
        // F4: SwiftUI re-writes the same value (e.g. on end editing): not a change.
        if cleaned == steerAcceptedText { return cleaned }
        steerNotice = cleaned == raw ? nil : Self.invisibleRemovedNote
        if isRealKeyDispatch {
            if cleaned.isEmpty { steerTainted = false }
        } else {
            steerTainted = true
        }
        steerAcceptedText = cleaned
        steerFieldHasText = !cleaned.isEmpty
        return cleaned
    }

    /// Start of a real keyDown dispatch with the steer field focused: if the
    /// field editor's text differs from what was last accepted, something
    /// changed it between keystrokes (Ruling 91).
    func steerKeyDispatchBegins(fieldText: String?) {
        guard let fieldText, fieldText != steerAcceptedText else { return }
        steerTainted = true
    }

    /// F1: the ONE entry for a real key dispatch, used by both the panel's
    /// keyDown path and its key-equivalent (cmd+v / cmd+x) path: first the
    /// snapshot check (field editor text vs last accepted), then the marker.
    /// Returns the previous marker for `endRealKeyDispatch`.
    @discardableResult
    func beginRealKeyDispatch(_ event: NSEvent, fieldText: String?) -> NSEvent? {
        steerKeyDispatchBegins(fieldText: fieldText)
        let previous = dispatchingKeyDown
        dispatchingKeyDown = event
        return previous
    }

    func endRealKeyDispatch(restoring previous: NSEvent?) {
        dispatchingKeyDown = previous
    }

    /// `beginRealKeyDispatch` + `body` + `endRealKeyDispatch`.
    func withRealKeyDispatch(_ event: NSEvent, fieldText: String?, _ body: () -> Void) {
        let previous = beginRealKeyDispatch(event, fieldText: fieldText)
        body()
        endRealKeyDispatch(restoring: previous)
    }

    /// Ruling 102: the AppKit steer field accepts an edit only while a real
    /// keystroke (or real cmd+v / cmd+x) is being dispatched.
    func steerEditAllowed() -> Bool { isRealKeyDispatch && !feedbackDraftLocked }

    /// The shadow buffer: the steer text as last accepted from real typing.
    var steerShadowBuffer: String { steerAcceptedText }

    /// Ruling 106: one real keystroke's edit, applied to the shadow buffer as a
    /// DELTA. `viewText` is what the view holds before the edit: if it differs
    /// from the buffer, the view drifted (an AX set, a programmatic change) —
    /// the field is tainted and the edit refused, so a keystroke can never
    /// launder drifted text. Returns the new buffer, or nil when refused.
    func steerApplyKeystroke(viewText: String, range: NSRange, replacement: String) -> String? {
        guard isRealKeyDispatch, !feedbackDraftLocked else { return nil }
        guard Self.sameUnits(viewText, steerAcceptedText) else {
            steerTainted = true
            setRejection(Self.steerTaintedNote)
            return nil
        }
        let buffer = steerAcceptedText as NSString
        guard range.location != NSNotFound, NSMaxRange(range) <= buffer.length else {
            steerTainted = true
            return nil
        }
        let cleaned = GuardText.removingInvisible(replacement)
        steerNotice = cleaned == replacement ? nil : Self.invisibleRemovedNote
        let next = buffer.replacingCharacters(in: range, with: cleaned)
        if next.isEmpty { steerTainted = false }
        steerAcceptedText = next
        steerFieldHasText = !next.isEmpty
        return next
    }

    /// Ruling 106: the view must hold exactly the buffer (after a change, and
    /// whenever the field takes focus); if not, it drifted: tainted.
    func steerVerifyView(_ viewText: String) {
        if !Self.sameUnits(viewText, steerAcceptedText) { steerTainted = true }
    }

    /// Ruling 106: the same UTF-16 code units (Swift `==` treats canonically
    /// equivalent strings as equal; a drift to a decomposed form must taint).
    static func sameUnits(_ a: String, _ b: String) -> Bool { a.utf16.elementsEqual(b.utf16) }

    /// Send from the AppKit field: the shadow buffer is what is sent. If the
    /// view's text has drifted from it (changed without the owner typing),
    /// nothing is sent and the field is cleared with the taint note.
    func submitSteerView(_ viewText: String) -> SteerResult {
        if !Self.sameUnits(viewText, steerAcceptedText) {
            steerTainted = false
            steerClearRequested()
            setRejection(Self.steerTaintedNote)
            return .taintedCleared
        }
        return submitSteer(steerAcceptedText)
    }

    /// The model / view clears the field itself (after a send, or Esc).
    func steerClearRequested() {
        steerClearRevision += 1
        steerAcceptedText = ""
        steerFieldHasText = false
        steerNotice = nil
    }

    /// Esc in the steer field: a real Esc empties it, which also clears a taint.
    func steerEscapePressed() {
        guard isRealKeyDispatch else { return }
        guard !feedbackDraftLocked || feedbackRetryingCancel else { return }
        steerTainted = false
        steerClearRequested()
        if let id = feedbackID, ["editing", "error"].contains(feedbackStatus ?? "") {
            pendingFeedbackPhase = "cancel"
            feedbackStatus = "cancelling"
            onFeedback?("cancel", id, nil, nil)
        }
    }

    /// Esc is the field's (clear) only while it is focused, has text and is
    /// not tainted; otherwise Esc is Deny.
    var steerConsumesEscape: Bool {
        steerFieldFocused && ((steerFieldHasText && !steerTainted) || feedbackID != nil)
    }

    func cancelFeedbackEditing() {
        guard feedbackCanCancel, let id = feedbackID,
              takeRealClick(armedCard: false) else { return }
        steerClearRequested()
        pendingFeedbackPhase = "cancel"
        feedbackStatus = "cancelling"
        onFeedback?("cancel", id, nil, nil)
    }

    /// The point button (real click only, Ruling 63).
    func beginPointing() {
        guard !isFinished, state != "stopped" else { return }
        guard takeRealClick(armedCard: false) else { return }
        pointing = true
    }

    func cancelPointing() { pointing = false }

    /// A click while pointing, in protocol coordinates (top-left of the
    /// primary display). Real click only (Ruling 63).
    func pick(point: CGPoint) {
        guard pointing else { return }
        guard takeRealClick(armedCard: false) else { return }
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
        // All agent text is shown with invisible / reordering characters visible.
        return GuardText.sanitizeStrict(s, maxScalars: max)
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
    /// Combining marks kept per grapheme; the rest collapse into `⟨+N marks⟩`.
    static let maxCombiningMarks = 2
    /// Characters that render blank without being whitespace (C3″).
    static let blankFillers: Set<UInt32> = [0x3164, 0x115F, 0x1160, 0xFFA0, 0x2800]
    /// Kept in owner-typed steer text: ZWNJ, ZWJ, VS16.
    static let steerKeptJoiners: Set<UInt32> = [0x200C, 0x200D, 0xFE0F]
    /// ⟨ ⟩ ␣ ⏎ — the glyphs our own markers use.
    static let markerGlyphs: Set<UInt32> = [0x27E8, 0x27E9, 0x2423, 0x23CE]

    /// Guard-card text (C3″): every scalar that renders invisibly or reorders
    /// text — controls, bidi controls, default-ignorable and format characters
    /// (zero-width, variation selectors, tags, U+206A–206F, U+FFF9–FFFB,
    /// U+1D173–1D17A…), blank fillers — becomes a visible `⟨U+XXXX⟩`; combining
    /// floods are capped; length is capped in unicode scalars, not Characters.
    static func sanitizeStrict(_ input: String, maxScalars: Int) -> String {
        var s = input.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\u{2029}", with: "\n")
        var truncated = false
        if s.unicodeScalars.count > maxScalars {
            s = String(String.UnicodeScalarView(s.unicodeScalars.prefix(maxScalars)))
            truncated = true
        }
        var out = ""
        for ch in s {
            if ch == "\n" || ch == "\t" { out.append(ch); continue }
            var marks = 0
            var dropped = 0
            for scalar in ch.unicodeScalars {
                if isInvisibleOrReordering(scalar) {
                    out += marker(scalar)
                } else if isCombiningMark(scalar) {
                    marks += 1
                    if marks <= maxCombiningMarks {
                        out.unicodeScalars.append(scalar)
                    } else {
                        dropped += 1
                    }
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
            if dropped > 0 { out += "⟨+\(dropped) marks⟩" }
        }
        return truncated ? out + "\n… [display truncated]" : out
    }

    /// For text the OWNER types (the steer field): drop every scalar
    /// `sanitizeStrict` would mark, except our marker glyphs, which are ordinary
    /// characters when typed. Never inserts markers.
    static func removingInvisible(_ input: String) -> String {
        let s = input.replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\u{2029}", with: "\n")
        var out = String.UnicodeScalarView()
        for scalar in s.unicodeScalars {
            // ZWNJ, ZWJ and VS16 are benign and needed (Persian / Indic text, emoji).
            if markerGlyphs.contains(scalar.value) || steerKeptJoiners.contains(scalar.value)
                || !isInvisibleOrReordering(scalar) {
                out.append(scalar)
            }
        }
        return String(out)
    }

    static func marker(_ scalar: Unicode.Scalar) -> String {
        "⟨U+" + String(format: "%04X", scalar.value) + "⟩"
    }

    static func isInvisibleOrReordering(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        if v == 0x0A || v == 0x09 { return false }
        if v <= 0x1F || (0x7F...0x9F).contains(v) { return true }
        if blankFillers.contains(v) { return true }
        if markerGlyphs.contains(v) { return true }  // so a real marker can't be faked
        let props = scalar.properties
        if props.isDefaultIgnorableCodePoint || props.generalCategory == .format { return true }
        switch v {
        case 0x061C, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069: return true
        case 0x180E, 0x034F, 0xFFF9...0xFFFB, 0x1D173...0x1D17A, 0x206A...0x206F: return true
        default: return false
        }
    }

    static func isCombiningMark(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: return true
        default: return false
        }
    }

    /// Each line isolated left-to-right (LRI … PDI) so strong RTL letters
    /// can't visually reorder `/`, spaces or arguments of a command (C3″).
    static func ltrIsolated(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { "\u{2066}" + $0 + "\u{2069}" }
            .joined(separator: "\n")
    }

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
    static let arrowSize = CGSize(width: 28, height: 36)
    /// Where the arrow's tip sits inside its `arrowSize` box.
    static let arrowTip = CGPoint(x: 1.5 * arrowSize.width / 22, y: 1.5 * arrowSize.height / 28)

    /// Cocoa screen point (bottom-left origin) → protocol point (top-left of the primary display).
    static func protocolPoint(fromCocoa p: CGPoint, primaryHeight: CGFloat) -> CGPoint {
        CGPoint(x: p.x, y: primaryHeight - p.y)
    }

    /// The `.position` (centre) that puts the arrow's tip exactly on `tip`.
    static func arrowCenter(forTip tip: CGPoint) -> CGPoint {
        CGPoint(x: tip.x - arrowTip.x + arrowSize.width / 2,
                y: tip.y - arrowTip.y + arrowSize.height / 2)
    }

    /// Stay put until the agent would be obscured. Prefer a clear screen edge,
    /// avoiding other controls and the owner's parked pointer; never hide Stop.
    static func controlBarOrigin(
        current: CGRect, screen: CGSize, topInset: CGFloat, agentPoints: [CGPoint],
        target: CGRect?, avoiding: [CGRect], ownerPointer: CGPoint?
    ) -> CGPoint {
        let pointZones = agentPoints.map { CGRect(x: $0.x - 40, y: $0.y - 40, width: 80, height: 80) }
        let work = pointZones + (target.map { [$0.insetBy(dx: -12, dy: -12)] } ?? [])
        guard work.contains(where: { $0.intersects(current) }) else { return current.origin }
        let bounds = CGRect(x: 16, y: topInset + 6, width: screen.width - 32,
                            height: screen.height - topInset - 22)
        guard bounds.width >= current.width, bounds.height >= current.height else { return current.origin }
        let ownerZone = ownerPointer.map { CGRect(x: $0.x - 24, y: $0.y - 24, width: 48, height: 48) }
        let blocked = avoiding.map { $0.insetBy(dx: -8, dy: -8) }
            + pointZones + (ownerZone.map { [$0] } ?? [])
        // 1b: the bar lives at the bottom centre; it first tries the bottom corners,
        // then the top of the screen.
        let candidates = [
            CGPoint(x: bounds.minX, y: bounds.maxY - current.height),
            CGPoint(x: bounds.maxX - current.width, y: bounds.maxY - current.height),
            CGPoint(x: bounds.midX - current.width / 2, y: bounds.minY),
            CGPoint(x: bounds.minX, y: bounds.minY),
            CGPoint(x: bounds.maxX - current.width, y: bounds.minY),
        ]
        func overlap(_ frame: CGRect) -> CGFloat {
            work.reduce(0) { sum, area in
                let hit = frame.intersection(area)
                return sum + (hit.isNull ? 0 : hit.width * hit.height)
            }
        }
        var best = current.origin
        var score = overlap(current)
        for origin in candidates {
            let frame = CGRect(origin: origin, size: current.size)
            guard !blocked.contains(where: { $0.intersects(frame) }) else { continue }
            let next = overlap(frame)
            if next < score { best = origin; score = next }
        }
        return best
    }

    /// Top-left origin for the guard card: next to the target (below, then
    /// above, then beside it), always fully on screen, never over the
    /// `avoiding` rects (control bar, task panel) and, if at all possible,
    /// never over the target itself (fix I2).
    /// Where `AgentCursorView` draws its label for a cursor centred on `point`: the 34 pt
    /// ring's top-left plus (30, 30), 20 high, as wide as the text (capped at 260). The
    /// width is a generous estimate (600 11 pt, plus icon and padding), never too small.
    static func agentCursorLabelRect(at point: CGPoint, label: String) -> CGRect {
        let text = label.isEmpty ? "AI Agent" : "AI Agent · \(label)"
        let width = min(AgentCursorView.labelMaxWidth, CGFloat(text.count) * 7 + 11 + 5 + 14)
        let origin = CGPoint(x: point.x - AgentCursorView.size / 2 + AgentCursorView.labelOffset,
                             y: point.y - AgentCursorView.size / 2 + AgentCursorView.labelOffset)
        return CGRect(origin: origin, size: CGSize(width: width, height: AgentCursorView.labelHeight))
    }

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

    /// Placement that may shrink the card's what-box (by up to
    /// `whatHeight - minWhatHeight`) so the card fits clear of the bar and
    /// panel; it never covers `bar` (Stop) — if nothing else fits it sits just
    /// below the bar. Returns the origin and the card height to use.
    static func guardCardPlacement(
        target: CGRect?, card: CGSize, screen: CGSize, bar: CGRect?, avoiding: [CGRect],
        whatHeight: CGFloat, minWhatHeight: CGFloat = 48
    ) -> (origin: CGPoint, height: CGFloat) {
        let margin: CGFloat = 16
        let maxShrink = max(0, whatHeight - minWhatHeight)
        let all = avoiding + (bar.map { [$0] } ?? [])
        func clear(_ r: CGRect) -> Bool {
            r.minX >= margin - 0.5 && r.minY >= margin - 0.5
                && r.maxX <= screen.width - margin + 0.5 && r.maxY <= screen.height - margin + 0.5
                && !all.contains { $0.insetBy(dx: -8, dy: -8).intersects(r) }
        }
        var shrunk: CGFloat = 0
        while true {
            let size = CGSize(width: card.width, height: card.height - shrunk)
            let origin = guardCardOrigin(target: target, card: size, screen: screen, avoiding: all)
            if clear(CGRect(origin: origin, size: size)) { return (origin, size.height) }
            if shrunk >= maxShrink {
                // Last resort: never over Stop — just below the bar, on screen.
                var o = origin
                if let bar, CGRect(origin: o, size: size).intersects(bar.insetBy(dx: -8, dy: -8)) {
                    o.y = bar.maxY + 8
                }
                o.y = min(o.y, max(margin, screen.height - size.height - margin))
                return (o, size.height)
            }
            shrunk = min(maxShrink, shrunk + 20)
        }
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
