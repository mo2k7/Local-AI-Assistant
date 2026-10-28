//
//  ApprovalCard.swift
//  AIAgentUI
//
//  Redesign T05: approval card 1b "Header band and table" (reference/ApprovalCard.*,
//  variant b). Tinted risk band (icon, CAPS label, tool, countdown), the exact action
//  verbatim with a line count, a ruled table (Target, What happens, Undo / Can’t undo,
//  Permission, Why, Asked by), then Deny · Allow Once · Always Allow at equal weight.
//
//  Public API
//  - `ApprovalCard(request:style:onDecide:)`: a self-contained card for any
//    `ApprovalRequest`. Decision rules live in `ApprovalCardModel` (answer once, owner
//    auth, stale replies), the same model the live chat card uses.
//  - `ApprovalCard(request:style:decisions:)`: the card with an INJECTED decision area
//    and no decision path of its own. This is how computer use (T07) uses `.floating`:
//    its real-click Allow handlers stay in T07's code (see `ApprovalCardStyle.floating`).
//  - `ApprovalCardView(model:)` / `ApprovalCardHost`: the live chat card (unchanged names).
//
//  Security (CLAUDE.md; CONFLICTS C1–C3, C16, C17, C19)
//  - Owner auth runs when `requiresOwnerAuth || risk == .high`, through `TouchIDGateModel`.
//  - The countdown is display only, from the host's `deadline`. The card never decides a
//    timeout; the timed-out state comes only from the host (`resolution` / `hostResolved`).
//  - Always Allow appears only when `offersAlways`.
//  - `EqualButtonRow`: no default button, Return does nothing, Esc = Deny, no decision
//    button can take keyboard focus.
//  - Every agent-sourced string is drawn through `ApprovalDisplayText.visible`.
//

import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

// MARK: - Style

enum ApprovalCardStyle: Equatable, Sendable {
    /// In the timeline: node on the thread, "Waiting for your approval" headline, and the
    /// one-line result once it is answered. 396 pt in the prototype; fills its column here.
    case inline
    /// Card only, full width of its container (Terminal re-run T06, Document edits T09).
    /// Nothing is drawn once the card is answered: the host surface shows the result.
    case bare
    /// Computer use (T07), beside the target: the bare card at 396 pt on floating depth.
    ///
    /// VISUAL ONLY. With `init(request:style:onDecide:)` the card's own row has Deny only
    /// (Esc = Deny is always safe); it never draws Allow Once or Always Allow, so this
    /// style adds no click or keyboard path that approves. T07 passes its guard-card
    /// buttons through `init(request:style:resolution:decisions:)`:
    ///
    ///     ApprovalCard(request: guardRequest, style: .floating) {
    ///         GuardCardDecisionButtons(model: overlayModel)   // T07's real-click handlers
    ///     }
    ///
    /// The injected view is placed where the button row goes and is the only decision
    /// UI on the card; the card wires no action, shortcut or focus to it.
    case floating

    /// Whether the card's OWN row may offer Allow Once / Always Allow.
    var allowsBuiltInAllow: Bool { self != .floating }
}

// MARK: - Copy (reference/ApprovalCard.copy.md, verbatim unless noted in handoff/status/T05.md)

enum ApprovalCardCopy {
    static let waiting = "Waiting for your approval"
    static let exactAction = "Exact action"
    static let deny = "Deny"
    static let allowOnce = "Allow Once"
    static let alwaysAllow = "Always Allow"
    static let denyHelp = "Deny · Esc"
    static let allowOnceAuthHelp = "Needs Touch ID"
    static let allowOnceHelp = "Allow this one time"
    static let alwaysHelp = "Allows exactly this action from now on. Edit in Settings."
    static let footAuth = "Allow needs Touch ID · nothing runs until you choose"
    static let foot = "Nothing runs until you choose"
    static let footKeys = "Esc = Deny · ⏎ does nothing"
    static let footAuthenticating = "Cancel or Esc returns to the choices"
    static let footSending = "Sending your answer…"
    static let authDetail = "Use Touch ID or enter your password."
    static let approvedOnce = "Approved once"
    static let alwaysAllowed = "Always allowed"
    static let deniedByYou = "Denied by you"
    static let denied = "Denied"
    // Deviation: the prototype says "no answer in 2 min"; the host's limit is not 2:00 (C16).
    static let deniedTimeout = "Denied · no answer in time"
    static let onceNote = "Ran once. The next time it asks again."
    static let onceAuthPrefix = "Confirmed with Touch ID. "
    static let denyNote = "Nothing ran. The agent was told you said no and will look for another way or stop."
    static let authFailedNote = "Denied: owner confirmation did not succeed. Nothing ran."
    static let timeoutNote = "You didn’t answer in time, so it was denied. Nothing ran."
    // Decision: Always Allow rules live in Settings › Without Asking (CLAUDE.md Redesign rule 4).
    static let editInSettings = "Edit in Settings › Without Asking"
    // Older backends keep the honest fallback; capable hosts supply their deadline.
    static let noDeadline = "Denies itself if you don’t answer"

    static func alwaysNote(viaOwnerAuth: Bool) -> String {
        "Saved as a rule for exactly this action\(viaOwnerAuth ? ", confirmed with Touch ID" : ""). "
            + "A different command, folder or amount still asks."
    }

    static func deniesIn(_ remaining: TimeInterval) -> String { "Denies in \(ApprovalCountdown.mmss(remaining))" }
    static func after(_ waited: TimeInterval) -> String { "after \(ApprovalCountdown.mmss(waited))" }
    static func urgent(_ remaining: TimeInterval) -> String {
        "No answer in \(Int(remaining.rounded(.up)))s denies it. Nothing will run."
    }
    static func lineCount(_ n: Int) -> String { n == 1 ? "1 line" : "\(n) lines" }
    static func scrollAll(_ n: Int) -> String { "Scroll to read all \(n) lines. Every line runs." }
    static func authTitle(always: Bool, title: String) -> String {
        "Touch ID to \(always ? "always allow" : "allow"): \(title)"
    }
}

// MARK: - Countdown (display only)

/// Reads the host's deadline. Nothing here decides anything: at 0:00 the card stays
/// pending until the host reports how the approval ended (C3).
enum ApprovalCountdown {
    /// In the last 20 s the countdown takes the risk colour.
    static let urgentThreshold: TimeInterval = 20

    /// The countdown's tick schedule: a fixed date two days before the deadline, so every
    /// rebuild asks for the same schedule (one from `.now` restarts) and each tick lands on a
    /// whole second before the deadline.
    static func tickAnchor(_ deadline: Date) -> Date {
        deadline.addingTimeInterval(-2 * 86_400)
    }

    static func remaining(until deadline: Date, now: Date) -> TimeInterval {
        max(0, deadline.timeIntervalSince(now))
    }

    static func isUrgent(_ remaining: TimeInterval) -> Bool { remaining <= urgentThreshold }

    static func mmss(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let secs = total % 60
        guard total >= 3600 else { return "\(total / 60):\(secs < 10 ? "0" : "")\(secs)" }
        // A background task's card waits up to 24 h (Session 2): h:mm:ss, not 1440:00.
        let mins = (total / 60) % 60
        return "\(total / 3600):\(mins < 10 ? "0" : "")\(mins):\(secs < 10 ? "0" : "")\(secs)"
    }
}

// MARK: - Presentation (pure, tested)

/// Everything the card draws, derived from a request and a state. Agent text is escaped here.
struct ApprovalCardPresentation: Equatable {
    enum State: Equatable {
        case pending
        case authenticating(always: Bool)
        case sending
        case resolved(ApprovalDecision)
    }

    struct Row: Equatable {
        let key: String
        let value: String
        /// The Can’t undo row: risk ink, semibold, faint tint.
        let isWarning: Bool
    }

    struct ButtonSpec: Equatable {
        let id: String
        let title: String
        let icon: IconKey?
        let isDeny: Bool
        let help: String
    }

    struct Footer: Equatable {
        enum Tone: Equatable { case secondary, primary, danger }
        let text: String
        let keys: String
        let tone: Tone
    }

    let request: ApprovalRequest
    var state: State = .pending
    /// `requiresOwnerAuth || risk == .high` (C1).
    var needsOwnerAuth: Bool
    var deniedByHost = false
    var deniedByAuthFailure = false
    var viaOwnerAuth = false
    var waited: TimeInterval?
    var errorMessage: String?

    init(request: ApprovalRequest, state: State = .pending, needsOwnerAuth: Bool? = nil) {
        self.request = request
        self.state = state
        // A caller can add owner auth but never drop what the host or the risk requires (C1).
        self.needsOwnerAuth = (needsOwnerAuth ?? false) || request.requiresOwnerAuth || request.risk == .high
    }

    // MARK: State

    var isOpen: Bool {
        if case .resolved = state { return false }
        return true
    }

    /// Shared rule 3 / C15: a pending card can't be collapsed or hidden. Only an answered
    /// card shrinks to its one-line result.
    var canCollapse: Bool { !isOpen }

    var decision: ApprovalDecision? {
        if case .resolved(let decision) = state { return decision }
        return nil
    }

    // MARK: Risk

    var level: RiskStyle.Level { RiskStyle.Level(rawValue: request.risk.rawValue) ?? .high }
    var isHigh: Bool { level == .high }
    var riskLabel: String { RiskStyle(level).label }
    /// ApprovalCard.logic.md `RK`: info / alert / octagon.
    var riskIcon: IconKey {
        switch level {
        case .low: return .info
        case .medium: return .alert
        case .high: return .octagon
        }
    }

    // MARK: Text (escaped)

    var title: String { ApprovalDisplayText.visible(request.title) }
    var tool: String { ApprovalDisplayText.visible(request.tool) }
    var verbatim: String { ApprovalDisplayText.visible(request.verbatim) }
    var hasVerbatim: Bool { !request.verbatim.isEmpty }
    var blockText: String { hasVerbatim ? verbatim : "(no details given)" }
    var lineTotal: Int { request.verbatim.split(separator: "\n", omittingEmptySubsequences: false).count }
    var lineCountText: String? { hasVerbatim ? ApprovalCardCopy.lineCount(lineTotal) : nil }
    var hasMoreLines: Bool { hasVerbatim && lineTotal > 7 }

    /// The ruled table. Rows the host didn't send are left out (no invented facts).
    var rows: [Row] {
        var rows: [Row] = []
        func add(_ key: String, _ raw: String, warning: Bool = false, transform: (String) -> String = { $0 }) {
            guard !raw.isEmpty else { return }
            rows.append(Row(key: key, value: transform(ApprovalDisplayText.visible(raw)), isWarning: warning))
        }
        add("Target", request.target)
        add("What happens", request.whatHappens)
        switch request.undo {
        case .canUndo(let text): add("Undo", text)
        case .cantUndo(let text): add("Can’t undo", text, warning: true)
        }
        add("Permission", request.permission) { $0.prefix(1).uppercased() + $0.dropFirst() }
        add("Why", request.why) { "“\($0)”" }
        add("Asked by", request.askedBy)
        return rows
    }

    // MARK: Buttons

    func buttons(style: ApprovalCardStyle) -> [ButtonSpec] {
        var specs = [ButtonSpec(id: "approval.deny", title: ApprovalCardCopy.deny, icon: .x, isDeny: true,
                                help: ApprovalCardCopy.denyHelp)]
        guard style.allowsBuiltInAllow else { return specs }
        specs.append(ButtonSpec(
            id: "approval.allowOnce", title: ApprovalCardCopy.allowOnce,
            icon: needsOwnerAuth ? .finger : .check, isDeny: false,
            help: needsOwnerAuth ? ApprovalCardCopy.allowOnceAuthHelp : ApprovalCardCopy.allowOnceHelp))
        if request.offersAlways {
            specs.append(ButtonSpec(id: "approval.alwaysAllow", title: ApprovalCardCopy.alwaysAllow, icon: nil,
                                    isDeny: false, help: ApprovalCardCopy.alwaysHelp))
        }
        return specs
    }

    // MARK: Header, footer, closed state

    /// The headline's right side and the band's compact timer.
    struct Timer: Equatable {
        let text: String
        let short: String
        let urgent: Bool
    }

    func timer(remaining: TimeInterval?) -> Timer {
        if isOpen {
            guard let remaining else {
                return Timer(text: ApprovalCardCopy.noDeadline, short: "", urgent: false)
            }
            return Timer(text: ApprovalCardCopy.deniesIn(remaining), short: ApprovalCountdown.mmss(remaining),
                         urgent: ApprovalCountdown.isUrgent(remaining))
        }
        return Timer(text: waited.map(ApprovalCardCopy.after) ?? "", short: "", urgent: false)
    }

    /// The footer line. `allowShown`: whether the card draws an Allow at all (built in or
    /// injected). "Allow needs Touch ID" is said only next to an Allow (Q-05-4).
    func footer(remaining: TimeInterval?, showsKeys: Bool, allowShown: Bool = true) -> Footer {
        switch state {
        case .authenticating:
            return Footer(text: ApprovalCardCopy.footAuthenticating, keys: "", tone: .secondary)
        case .sending:
            return Footer(text: ApprovalCardCopy.footSending, keys: "", tone: .secondary)
        case .pending, .resolved:
            break
        }
        if let errorMessage {
            return Footer(text: errorMessage, keys: "", tone: .danger)
        }
        let keys = showsKeys ? ApprovalCardCopy.footKeys : ""
        if let remaining, ApprovalCountdown.isUrgent(remaining) {
            return Footer(text: ApprovalCardCopy.urgent(remaining), keys: keys, tone: .secondary)
        }
        return Footer(text: needsOwnerAuth && allowShown ? ApprovalCardCopy.footAuth : ApprovalCardCopy.foot,
                      keys: keys, tone: .secondary)
    }

    /// No host deadline: the open card's timer slot holds the "Denies itself…" line
    /// instead of a countdown (C16).
    func showsStandIn(_ timer: Timer) -> Bool {
        isOpen && timer.short.isEmpty && !timer.text.isEmpty
    }

    var headline: String {
        switch decision {
        case nil: return ApprovalCardCopy.waiting
        case .allowOnce?: return ApprovalCardCopy.approvedOnce
        case .alwaysAllow?: return ApprovalCardCopy.alwaysAllowed
        case .deny?: return deniedByHost ? "Denied by host" : (deniedByAuthFailure ? ApprovalCardCopy.denied : ApprovalCardCopy.deniedByYou)
        case .timedOut?: return ApprovalCardCopy.deniedTimeout
        }
    }

    var closedNote: String {
        switch decision {
        case nil: return ""
        case .allowOnce?: return (viaOwnerAuth ? ApprovalCardCopy.onceAuthPrefix : "") + ApprovalCardCopy.onceNote
        case .alwaysAllow?: return ApprovalCardCopy.alwaysNote(viaOwnerAuth: viaOwnerAuth)
        case .deny?: return deniedByHost ? "The host denied this action. Nothing ran." : (deniedByAuthFailure ? ApprovalCardCopy.authFailedNote : ApprovalCardCopy.denyNote)
        case .timedOut?: return ApprovalCardCopy.timeoutNote
        }
    }

    var authTitle: String {
        if case .authenticating(let always) = state { return ApprovalCardCopy.authTitle(always: always, title: title) }
        return ApprovalCardCopy.authTitle(always: false, title: title)
    }

    /// The rule Settings › Without Asking lists for this approval, when one exists. The
    /// allow store holds exact shell commands only (BACKEND.md R3), so only an Always
    /// Allowed shell command has one.
    @MainActor var settingsRuleID: String? {
        guard decision == .alwaysAllow, hasVerbatim,
              request.tool.lowercased().hasPrefix("shell") else { return nil }
        return LivePermissionBackend.rule(forShellCommand: request.verbatim).id.uuidString
    }

    /// VoiceOver: the whole card in one label (the buttons stay separate elements).
    var accessibilityLabel: String {
        var parts = [isOpen ? "Approval needed" : headline, riskLabel]
        if !tool.isEmpty { parts.append(tool) }
        parts.append(title)
        if hasVerbatim { parts.append("\(ApprovalCardCopy.exactAction): \(verbatim)") }
        parts.append(contentsOf: rows.map { "\($0.key): \($0.value)" })
        if !isOpen { parts.append(closedNote) }
        return parts.joined(separator: ". ")
    }
}

// MARK: - Metrics and colours (ApprovalCard.anatomy.md)

enum ApprovalCardMetrics {
    static let prototypeWidth: CGFloat = 396
    static let nodeColumn: CGFloat = 22
    static let columnGap: CGFloat = 8
    static let blockMaxHeight: CGFloat = 132
    static let factKeyWidth: CGFloat = 84
    static let buttonHeight: CGFloat = 32
    static let buttonRadius: CGFloat = 8
    static let buttonGap: CGFloat = 6
    /// The smallest width the card is laid out for: the 300 pt minimum panel less margins.
    static let minimumWidth: CGFloat = 268
    /// The footer's text keeps at least this much beside the key hint, else the hint
    /// goes on its own line below (CSS `space-between` with a wrapping span).
    static let footTextMinWidth: CGFloat = 120
    /// On a narrow card the button titles may shrink this far before they would truncate.
    static let compactButtonScale: CGFloat = 0.8
    /// Icon (12) + gap (5) beside a button title, and the title's breathing room.
    private static let buttonIconWidth: CGFloat = 17
    private static let buttonPadding: CGFloat = 8

    /// Whether a row of `buttons` at `width` must drop its icons (and let titles shrink)
    /// so every title stays whole. Equal widths and one style either way (shared rule 1).
    static func buttonsNeedCompact(_ buttons: [ApprovalCardPresentation.ButtonSpec], width: CGFloat) -> Bool {
        guard !buttons.isEmpty, width > 0 else { return false }
        let n = CGFloat(buttons.count)
        let each = (width - buttonGap * (n - 1)) / n
        let needed = buttons.map { titleWidth($0.title) + ($0.icon == nil ? 0 : buttonIconWidth) }.max() ?? 0
        return each < needed + buttonPadding
    }

    /// Width of a button title in the row's font (600 12.5).
    static func titleWidth(_ title: String) -> CGFloat {
        #if canImport(AppKit)
        let font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        return ceil((title as NSString).size(withAttributes: [.font: font]).width)
        #else
        return CGFloat(title.count) * 7
        #endif
    }

    /// Sizes the anatomy uses that `Theme.Fonts` has no role for.
    enum Fonts {
        static let headline = Font.system(size: 13, weight: .semibold)
        static let headTimer = Font.system(size: 11, weight: .regular).monospacedDigit().monospaced()
        /// The no-deadline stand-in sits in the timer slot but is a sentence, not digits:
        /// proportional, so it doesn't crowd out the headline (Q-05-1).
        static let headStandIn = Font.system(size: 11, weight: .regular)
        static let bandTimer = Font.system(size: 11, weight: .medium).monospacedDigit().monospaced()
        static let title = Font.system(size: 15.5, weight: .semibold)
        static let blockLabel = Font.system(size: 10.5, weight: .medium)
        static let block = Font.system(size: 11.5, weight: .regular).monospaced()
        static let fact = Font.system(size: 12, weight: .regular)
        static let foot = Font.system(size: 10.5, weight: .medium)
        static let closedTitle = Font.system(size: 13, weight: .regular)
        static let closedNote = Font.system(size: 11.5, weight: .regular)
        static let link = Font.system(size: 11.5, weight: .medium)
    }
}

/// The risk colours of ApprovalCard.logic.md `renderVals`.
struct ApprovalRiskColors {
    let level: RiskStyle.Level

    var base: Color { RiskStyle(level).color }
    /// Medium mixes 62% toward fg-1, low and high 75%.
    var ink: Color {
        switch level {
        case .low: return Theme.ink(\.primaryBlue, share: 0.75)
        case .medium: return Theme.ink(\.warning, share: 0.62)
        case .high: return Theme.ink(\.danger, share: 0.75)
        }
    }
    var edge: Color { base.tint(level == .high ? 60 : 50) }
    var wash: Color { base.tint(level == .high ? 6 : 5) }
    var band: Color { base.tint(level == .high ? 13 : 11) }
    var chip: Color { base.tint(15) }
    var rowTint: Color { base.tint(6) }
    static let link = Theme.ink(\.primaryBlue, share: 0.8)
}

// MARK: - Chrome (layout)

/// Draws a card from a presentation. The decision area is passed in, so the same layout
/// serves the live card (model row + Touch ID), `ApprovalCard`, and T07's injected buttons.
struct ApprovalCardChrome<Decisions: View>: View {
    let presentation: ApprovalCardPresentation
    var style: ApprovalCardStyle = .inline
    /// The footer names the keys only when the card's own row binds Esc.
    var showsKeys: Bool = true
    var onEditInSettings: ((String) -> Void)?
    /// Replaces the exact-action block (T07: the measured guard what-box). Display only.
    var customBlock: AnyView? = nil
    /// Replaces the footer line (T07: the guard's fixed-height arming / refusal note).
    var customFooter: AnyView? = nil
    /// Whether the decision area draws an Allow. nil = the style's own row decides
    /// (`.floating` draws Deny only); an injected decision area passes true.
    var allowShown: Bool? = nil
    @ViewBuilder var decisions: () -> Decisions

    @ReducedMotion private var reduceMotion

    private var colors: ApprovalRiskColors { ApprovalRiskColors(level: presentation.level) }
    private var drawsAllow: Bool { allowShown ?? style.allowsBuiltInAllow }

    var body: some View {
        // Laid out once: only the countdown views tick (`ticking`), never the whole card.
        layout()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(presentation.accessibilityLabel)
        .accessibilityIdentifier("approval.card")
    }

    @ViewBuilder
    private func layout() -> some View {
        switch style {
        case .inline:
            inline()
        case .bare:
            if presentation.isOpen { card() }
        case .floating:
            if presentation.isOpen {
                card()
                    .frame(width: ApprovalCardMetrics.prototypeWidth)
            }
        }
    }

    /// The one place the card reads the clock: display only, the host deadline re-read once
    /// a second for the countdown views alone (C3). Nothing inside repeats on its own.
    @ViewBuilder
    private func ticking<Content: View>(@ViewBuilder _ content: @escaping (TimeInterval?) -> Content) -> some View {
        if let deadline = presentation.request.deadline, presentation.isOpen {
            TimelineView(.periodic(from: ApprovalCountdown.tickAnchor(deadline), by: 1)) { context in
                content(ApprovalCountdown.remaining(until: deadline, now: context.date))
            }
        } else {
            content(nil)
        }
    }

    /// Whether the timer slot shows anything (an open card always has its countdown or its
    /// "Denies itself…" line; a closed one only how long it waited).
    private var showsTimer: Bool {
        presentation.isOpen || !presentation.timer(remaining: nil).text.isEmpty
    }

    // MARK: Inline (node + headline)

    private func inline() -> some View {
        VStack(alignment: .leading, spacing: 6) {
            headlineRow()
                .padding(.vertical, 3)
            if presentation.isOpen {
                card()
                    .transition(.riseIn())
            } else {
                closedSummary
                    .transition(.riseIn())
            }
        }
        .padding(.top, 5)
        .padding(.bottom, 14)
        .padding(.leading, ApprovalCardMetrics.nodeColumn + ApprovalCardMetrics.columnGap)
        .background(alignment: .topLeading) {
            ApprovalNode(presentation: presentation, colors: colors)
                .frame(width: ApprovalCardMetrics.nodeColumn)
                .frame(maxHeight: .infinity, alignment: .top)
        }
        .animation(Motion.resolved(Motion.rise, reduceMotion: reduceMotion), value: presentation.isOpen)
    }

    /// "Waiting for your approval" with the timer to its right (one line, anatomy 27-33).
    /// The headline never gives way to the timer: when both don't fit on one line (the
    /// 300 pt minimum panel), the timer moves under the headline (Q-QA-1, Q-05-1).
    private func headlineRow() -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                headlineText
                    .frame(maxWidth: .infinity, alignment: .leading)
                if showsTimer {
                    ticking { remaining in headTimer(presentation.timer(remaining: remaining)) }
                        .fixedSize()
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                headlineText
                if showsTimer {
                    ticking { remaining in headTimer(presentation.timer(remaining: remaining)) }
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var headlineText: some View {
        Text(presentation.headline)
            .font(ApprovalCardMetrics.Fonts.headline)
            .foregroundStyle(Theme.fg1)
            .lineLimit(1)
            .truncationMode(.tail)
            .layoutPriority(1)
    }

    private func headTimer(_ timer: ApprovalCardPresentation.Timer) -> some View {
        Text(timer.text)
            .font(presentation.showsStandIn(timer) ? ApprovalCardMetrics.Fonts.headStandIn
                                                   : ApprovalCardMetrics.Fonts.headTimer)
            .foregroundStyle(timer.urgent ? colors.ink : Theme.fg2)
            .contentTransition(reduceMotion ? .identity : .numericText(countsDown: true))
    }

    private var closedSummary: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: presentation.title)
                .font(ApprovalCardMetrics.Fonts.closedTitle)
                .foregroundStyle(Theme.fg2)
                .lineLimit(1)
                .truncationMode(.tail)
            Text(presentation.closedNote)
                .font(ApprovalCardMetrics.Fonts.closedNote)
                .foregroundStyle(Theme.fg2)
                .fixedSize(horizontal: false, vertical: true)
            if let ruleID = presentation.settingsRuleID, let onEditInSettings {
                Button(ApprovalCardCopy.editInSettings) { onEditInSettings(ruleID) }
                    .buttonStyle(.plain)
                    .font(ApprovalCardMetrics.Fonts.link)
                    .foregroundStyle(ApprovalRiskColors.link)
                    .padding(.top, 2)
            }
        }
    }

    // MARK: Card

    private func card() -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            band()
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: presentation.title)
                    .font(ApprovalCardMetrics.Fonts.title)
                    .tracking(-0.15)
                    .lineSpacing(1.7)
                    .foregroundStyle(Theme.fg1)
                    .fixedSize(horizontal: false, vertical: true)
                if let customBlock { customBlock } else { block }
                if !presentation.rows.isEmpty { table }
                decisions()
                if let customFooter { customFooter } else { ticking { remaining in footer(remaining: remaining) } }
            }
            .padding(12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                shape.fill(Theme.cardBackground)
                shape.fill(colors.wash)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(colors.edge, lineWidth: 1))
        .themeShadow(.floating)
    }

    private func band() -> some View {
        // C16: a card with no headline (bare, floating) still says it denies itself when
        // the host sent no deadline (Q-05-3). The inline card says it in its headline. Without
        // a deadline nothing counts down, so this reads no clock.
        let still = presentation.timer(remaining: nil)
        let standIn = style != .inline && presentation.request.deadline == nil
            && presentation.showsStandIn(still) ? still.text : nil
        return Group {
            if let standIn {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        bandLead
                        Spacer(minLength: 0)
                        bandStandIn(standIn).fixedSize()
                    }
                    // Narrow card: the stand-in goes under the risk label instead of squeezing it.
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 8) {
                            bandLead
                            Spacer(minLength: 0)
                        }
                        bandStandIn(standIn).fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    bandLead
                    Spacer(minLength: 0)
                    ticking { remaining in bandTimer(presentation.timer(remaining: remaining)) }
                }
            }
        }
        .padding(.vertical, 9)
        .padding(.horizontal, 12)
        .background(colors.band)
        .overlay(alignment: .bottom) {
            Rectangle().fill(colors.edge).frame(height: Theme.Size.hairline)
        }
    }

    @ViewBuilder
    private func bandTimer(_ timer: ApprovalCardPresentation.Timer) -> some View {
        if !timer.short.isEmpty {
            Text(timer.short)
                .font(ApprovalCardMetrics.Fonts.bandTimer)
                .foregroundStyle(timer.urgent ? colors.ink : Theme.fg2)
                .lineLimit(1)
                .fixedSize()
                .contentTransition(reduceMotion ? .identity : .numericText(countsDown: true))
        }
    }

    /// Risk icon, CAPS label and `· tool`.
    private var bandLead: some View {
        HStack(spacing: 8) {
            Icon(presentation.riskIcon, size: 13, weight: .semibold)
                .foregroundStyle(colors.ink)
            Text(presentation.riskLabel.uppercased())
                .font(Theme.Fonts.bandLabel)
                .tracking(0.4)
                .foregroundStyle(colors.ink)
                .lineLimit(1)
                .fixedSize()
            if !presentation.tool.isEmpty {
                Text(verbatim: "· \(presentation.tool)")
                    .font(Theme.Fonts.bandDetail)
                    .foregroundStyle(Theme.fg2)
                    .lineLimit(1)
            }
        }
    }

    private func bandStandIn(_ text: String) -> some View {
        Text(text)
            .font(Theme.Fonts.bandDetail)
            .foregroundStyle(Theme.fg2)
            .accessibilityIdentifier("approval.noDeadline")
    }

    /// The exact action, never shortened: scrolls past 132 pt.
    private var block: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(ApprovalCardCopy.exactAction)
                Spacer(minLength: 8)
                if let count = presentation.lineCountText {
                    Text(count).monospaced()
                }
            }
            .font(ApprovalCardMetrics.Fonts.blockLabel)
            .foregroundStyle(Theme.fg2)
            ScrollView {
                Text(verbatim: presentation.blockText)
                    .font(ApprovalCardMetrics.Fonts.block)
                    .lineSpacing(4.7)
                    .foregroundStyle(Theme.fg1)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 7)
                    .padding(.horizontal, 10)
            }
            .scrollIndicators(.visible)
            .frame(maxHeight: ApprovalCardMetrics.blockMaxHeight)
            .fixedSize(horizontal: false, vertical: true)
            // Layout direction only fixes the box's own flow. Bidi controls inside the text are
            // drawn as visible ⟨U+XXXX⟩ escapes by `ApprovalDisplayText`.
            .environment(\.layoutDirection, .leftToRight)
            .background(shape.fill(Theme.fg1.opacity(0.06)))
            .overlay(shape.strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
            .accessibilityIdentifier("approval.detail")
            if presentation.hasMoreLines {
                Text(ApprovalCardCopy.scrollAll(presentation.lineTotal))
                    .font(ApprovalCardMetrics.Fonts.blockLabel)
                    .foregroundStyle(Theme.fg2)
            }
        }
    }

    private var table: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(presentation.rows.enumerated()), id: \.offset) { index, row in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(row.key)
                        .foregroundStyle(Theme.fg2)
                        .frame(width: ApprovalCardMetrics.factKeyWidth, alignment: .leading)
                    Text(verbatim: row.value)
                        .fontWeight(row.isWarning ? .semibold : .regular)
                        .foregroundStyle(row.isWarning ? colors.ink : Theme.fg1)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(ApprovalCardMetrics.Fonts.fact)
                .lineSpacing(2.8)
                .padding(.vertical, 7)
                .padding(.horizontal, 10)
                .background(row.isWarning ? colors.rowTint : Color.clear)
                .overlay(alignment: .top) {
                    if index > 0 {
                        Rectangle().fill(Theme.glassStroke).frame(height: Theme.Size.hairline)
                    }
                }
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
    }

    private func footer(remaining: TimeInterval?) -> some View {
        let foot = presentation.footer(remaining: remaining, showsKeys: showsKeys, allowShown: drawsAllow)
        let text = Text(foot.text)
            .foregroundStyle(foot.tone == .danger ? Theme.danger : foot.tone == .primary ? Theme.fg1 : Theme.fg2)
            .fixedSize(horizontal: false, vertical: true)
        return Group {
            if foot.keys.isEmpty {
                text.frame(maxWidth: .infinity, alignment: .leading)
            } else {
                // The key hint sits beside the text while the text keeps a readable column;
                // on a narrow card it moves to its own line (Q-QA-1).
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        text.frame(minWidth: ApprovalCardMetrics.footTextMinWidth,
                                   idealWidth: ApprovalCardMetrics.footTextMinWidth,
                                   maxWidth: .infinity, alignment: .leading)
                        footKeys(foot.keys).fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        text.frame(maxWidth: .infinity, alignment: .leading)
                        footKeys(foot.keys).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .font(ApprovalCardMetrics.Fonts.foot)
        .lineSpacing(2.5)
    }

    private func footKeys(_ keys: String) -> some View {
        Text(keys)
            .monospaced()
            .foregroundStyle(Theme.fg2)
    }
}

// MARK: - Decision row width

/// Lays out ONE decision row at the width it is given, measured in the same layout pass
/// (so renders match the app): on a narrow card the row drops its icons and lets titles
/// shrink to `compactButtonScale`, so no title is cut. The row is built once, so there is
/// still exactly one set of buttons and one Esc binding. Display only.
struct ApprovalButtonsFitting<Row: View>: View {
    let specs: [ApprovalCardPresentation.ButtonSpec]
    @ViewBuilder let row: (_ compact: Bool) -> Row

    var body: some View {
        GeometryReader { geo in
            let compact = ApprovalCardMetrics.buttonsNeedCompact(specs, width: geo.size.width)
            row(compact)
                .minimumScaleFactor(compact ? ApprovalCardMetrics.compactButtonScale : 1)
        }
        .frame(height: ApprovalCardMetrics.buttonHeight)
    }
}

// MARK: - Node on the thread

/// 22 pt node on the run's thread (1 pt line at x 10.5). Pending: risk tint, tool icon and
/// a 1.6 s halo (off under Reduce Motion). Answered: check / x / clock.
private struct ApprovalNode: View {
    let presentation: ApprovalCardPresentation
    let colors: ApprovalRiskColors
    @ReducedMotion private var reduceMotion
    @State private var haloOn = false

    var body: some View {
        ZStack(alignment: .top) {
            Rectangle()
                .fill(Theme.glassStroke)
                .frame(width: 1)
                .frame(maxHeight: .infinity)
            disc
                .padding(.top, 4)
        }
    }

    private var disc: some View {
        ZStack {
            if presentation.isOpen && !reduceMotion {
                Circle()
                    .stroke(colors.base, lineWidth: 1.5)
                    .scaleEffect(haloOn ? 1.9 : 1)
                    .opacity(haloOn ? 0 : 0.55)
                    .onAppear {
                        withAnimation(.easeOut(duration: Motion.scanPeriod).repeatForever(autoreverses: false)) {
                            haloOn = true
                        }
                    }
            }
            Circle().fill(Theme.inputBackground)
            if presentation.isOpen {
                Circle().fill(colors.base.tint(14))
                // ApprovalCard.logic.md:208: the open node ring is tint(R.c, 60) at every risk.
                Circle().strokeBorder(colors.base.tint(60), lineWidth: 1)
                Icon(named: presentation.request.icon, size: 11, weight: .medium)
                    .foregroundStyle(colors.ink)
            } else {
                Circle().strokeBorder(closedStroke, lineWidth: 1)
                Icon(closedIcon, size: 11, weight: .bold)
                    .foregroundStyle(closedTone)
            }
        }
        .frame(width: 22, height: 22)
        .accessibilityHidden(true)
    }

    private var isSuccess: Bool {
        presentation.decision == .allowOnce || presentation.decision == .alwaysAllow
    }
    private var closedIcon: IconKey {
        switch presentation.decision {
        case .allowOnce?, .alwaysAllow?: return .check
        case .timedOut?: return .clock
        default: return .x
        }
    }
    private var closedTone: Color { isSuccess ? Theme.success : Theme.fg2 }
    private var closedStroke: Color { isSuccess ? Theme.success.tint(50) : Theme.glassStroke }
}

// MARK: - Public card

/// `ApprovalCard(request:style:onDecide:)`: the approval card for any `ApprovalRequest`.
///
/// - `onDecide(decision, ownerAuthenticated)` is called at most once, with `.deny`,
///   `.allowOnce` or `.alwaysAllow` (never `.timedOut`). `ownerAuthenticated` is true only
///   after Touch ID / password succeeded for this answer.
/// - `resolution`: how the HOST says the approval ended (`RunEvent.approvalResolved`).
///   `.timedOut` shows the timed-out state; the card never times out on its own.
/// - `escapeTriggersDeny`: pass false on every card but the active one when several are
///   on screen (only one may bind Esc).
/// - `onEditInSettings(ruleID)`: shows "Edit in Settings › Without Asking" after Always
///   Allow; nil hides it. T13 wires it to T11's `SettingsDeepLink.rule(id)`.
/// - The closures are captured when the card first appears (one model per card identity;
///   key the card with `.id(request.id)`).
struct ApprovalCard: View {
    let request: ApprovalRequest
    var style: ApprovalCardStyle
    var resolution: ApprovalDecision?
    var escapeTriggersDeny: Bool
    var onEditInSettings: ((String) -> Void)?
    private let injectedDecisions: AnyView?
    private var injectedBlock: AnyView?
    private var injectedFooter: AnyView?
    @StateObject private var model: ApprovalCardModel

    init(
        request: ApprovalRequest,
        style: ApprovalCardStyle = .inline,
        resolution: ApprovalDecision? = nil,
        escapeTriggersDeny: Bool = true,
        authenticator: ApprovalOwnerAuthenticating? = nil,
        onEditInSettings: ((String) -> Void)? = nil,
        onDecide: @escaping @MainActor (ApprovalDecision, _ ownerAuthenticated: Bool) -> Void
    ) {
        self.request = request
        self.style = style
        self.resolution = resolution
        self.escapeTriggersDeny = escapeTriggersDeny
        self.onEditInSettings = onEditInSettings
        self.injectedDecisions = nil
        self.injectedBlock = nil
        self.injectedFooter = nil
        _model = StateObject(wrappedValue: ApprovalCardModel(
            request: .init(approval: request),
            authenticator: authenticator ?? ApprovalOwnerAuthenticators.live(),
            responder: ClosureApprovalResponder(onDecide)))
    }

    /// The card with an injected decision area (T07 computer use, `.floating`). The card
    /// adds no button, shortcut, focus or Touch ID of its own: every decision path is
    /// in `decisions`.
    init<Decisions: View>(
        request: ApprovalRequest,
        style: ApprovalCardStyle = .floating,
        resolution: ApprovalDecision? = nil,
        @ViewBuilder decisions: () -> Decisions
    ) {
        self.request = request
        self.style = style
        self.resolution = resolution
        self.escapeTriggersDeny = false
        self.onEditInSettings = nil
        self.injectedDecisions = AnyView(decisions())
        self.injectedBlock = nil
        self.injectedFooter = nil
        _model = StateObject(wrappedValue: ApprovalCardModel(
            request: .init(approval: request),
            authenticator: DenyingOwnerAuthenticator(),
            responder: ClosureApprovalResponder { _, _ in }))
    }

    /// T07: the card with an injected exact-action block, decision area and footer. The
    /// card adds no button, shortcut, focus or Touch ID of its own: the block is display
    /// only (the guard's measured what-box) and every decision path is in `decisions`.
    init<Block: View, Decisions: View, Footer: View>(
        request: ApprovalRequest,
        style: ApprovalCardStyle = .floating,
        resolution: ApprovalDecision? = nil,
        @ViewBuilder block: () -> Block,
        @ViewBuilder decisions: () -> Decisions,
        @ViewBuilder footer: () -> Footer
    ) {
        self.init(request: request, style: style, resolution: resolution, decisions: decisions)
        self.injectedBlock = AnyView(block())
        self.injectedFooter = AnyView(footer())
    }

    var body: some View {
        if let injectedDecisions {
            ApprovalCardChrome(
                presentation: ApprovalCardPresentation(
                    request: request, state: resolution.map { .resolved($0) } ?? .pending),
                style: style, showsKeys: false,
                customBlock: injectedBlock, customFooter: injectedFooter, allowShown: true
            ) { injectedDecisions }
        } else {
            ApprovalCardView(model: model, style: style, escapeTriggersDeny: escapeTriggersDeny,
                             onEditInSettings: onEditInSettings)
                .onAppear { if let resolution { model.hostResolved(resolution) } }
                .onChange(of: resolution) { _, newValue in
                    if let newValue { model.hostResolved(newValue) }
                }
                .onDisappear { model.cardClosed() }
        }
    }
}

// MARK: - Model → presentation

extension ApprovalCardPresentation {
    @MainActor
    init(model: ApprovalCardModel) {
        let state: State
        switch model.phase {
        case .awaitingDecision: state = .pending
        case .authenticating: state = .authenticating(always: model.pendingAuthChoice == .always)
        case .sending: state = .sending
        case .answered, .resolvedByHost: state = .resolved(model.resolvedDecision ?? .deny)
        }
        self.init(request: model.approvalRequest, state: state, needsOwnerAuth: model.needsOwnerAuth)
        if case .resolvedByHost(.deny) = model.phase { deniedByHost = true }
        deniedByAuthFailure = model.deniedByAuthFailure
        viaOwnerAuth = model.answeredWithOwnerAuth
        errorMessage = model.errorMessage
        if let answeredAt = model.answeredAt {
            waited = max(0, answeredAt.timeIntervalSince(model.presentedAt))
        }
    }
}
