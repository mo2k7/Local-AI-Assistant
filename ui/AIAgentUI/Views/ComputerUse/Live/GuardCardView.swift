#if os(macOS)
import SwiftUI

/// Guard stop card, shown beside the exact target (spec §2 / §8a, protocol C9).
/// Redesign T07: drawn as the approval card 1b, floating (reference/ComputerUse.*,
/// reference/ApprovalCard.*): tinted risk band with the host's countdown, title,
/// the exact action, a ruled table, then Deny · Allow once · Allow for this task at
/// equal width.
///
/// Safety rules (the model enforces them; this view only renders them):
/// - Decisions in canonical order deny · once · task; Deny always.
/// - No default button: Return does nothing. Esc is Deny (`GuardCard.keyBinding`,
///   applied through `EqualButtonRow`). No key ever allows. Buttons are not
///   focusable (`GuardCard.buttonsFocusable`).
/// - Every button only calls `model.guardChoice(_:)`. Allow is accepted there and
///   only from a provably real click on this live card (`takeRealClick`, Rulings
///   32 / 53 / 88b); high-risk requests also need owner auth (Ruling 100).
/// - `what` is shown in full, verbatim (never Markdown), with blank / whitespace
///   runs made visible, a line count, a visible scroller and a banner when the
///   backend truncated it. The what-box is measured: an elevated `run_shell` card
///   arms Allow only once its end (command, every right, the non-ASCII list) has
///   been seen (Ruling 75b).
/// - The countdown is display only; the backend owns default-deny.
///
/// The 1b chrome (band with the host's countdown, title, ruled table, card edge and wash)
/// comes from T05's `ApprovalCard(request:style:block:decisions:footer:)`. The exact-action
/// block, the decision row and the footer are injected: the block is this view's measured
/// what-box (the read-to-end gate needs its geometry, and the card's own block would show
/// the command twice), the row is the real-click `EqualButtonRow` below, and the footer is
/// the guard's fixed-height arming note. The card adds no button, key, focus or Touch ID.
struct GuardCardView: View {
    @ObservedObject var model: LiveOverlayModel
    let card: GuardCard
    /// The what-box height for this placement (may be shrunk to fit the screen).
    var whatMaxHeight: CGFloat = GuardCardView.whatMaxHeight

    /// The floating gate: the 396 pt card in a 4 pt glass frame (ComputerUse.anatomy.md).
    static let width: CGFloat = ApprovalCardMetrics.prototypeWidth + 2 * gatePadding
    static let gatePadding: CGFloat = 4
    /// ApprovalCard 1b: the exact-action block scrolls past 132 pt.
    static let whatMaxHeight: CGFloat = ApprovalCardMetrics.blockMaxHeight
    /// Keep the detail viewport stable while the owner reads it.
    static let whatBoxVerticalElasticity: NSScrollView.Elasticity = .none
    private static let scrollSpace = "guardWhat"

    private var presentation: ApprovalCardPresentation {
        ApprovalCardPresentation(request: card.approvalRequest, needsOwnerAuth: card.ownerAuthRequired)
    }
    private var colors: ApprovalRiskColors { ApprovalRiskColors(level: presentation.level) }

    var body: some View {
        ApprovalCard(request: card.approvalRequest, style: .floating) {
            VStack(alignment: .leading, spacing: 10) {
                if model.targetOffPrimary {
                    banner(LiveOverlayModel.offDisplayNote)
                }
                if card.whatTruncated {
                    banner(LiveOverlayModel.truncatedNote)
                }
                block
            }
        } decisions: {
            decisions
                .padding(.top, 2)
        } footer: {
            // Fixed height: the footer text changes as the card arms, and the
            // card must not resize (and move) under the pointer.
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: footerText)
                    .foregroundStyle(model.rejectionNote != nil ? Theme.danger : Theme.fg2)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                if let keys = footerKeys {
                    Text(verbatim: keys)
                        .monospaced()
                        .foregroundStyle(Theme.fg2)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .font(ApprovalCardMetrics.Fonts.foot)
            .frame(maxWidth: .infinity, minHeight: 26, maxHeight: 26, alignment: .topLeading)
        }
        // The gate around the card (ComputerUse.anatomy.md: 408 wide, radius 14, padding 4).
        .padding(Self.gatePadding)
        .background {
            let gate = RoundedRectangle(cornerRadius: 14, style: .continuous)
            ZStack {
                gate.fill(.regularMaterial)
                gate.fill(Theme.inputBackground)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .themeShadow(ThemeShadow(y: 20, blur: 44, color: ThemeRGBA(0, 0, 0, 0.24)))
        .frame(width: Self.width, alignment: .leading)
        // A new request needs fresh geometry even when its text has the same size.
        .id(card.guardId)
    }

    private func banner(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Icon(.warn, size: 11)
            Text(verbatim: text)
                .font(.system(size: 11, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Theme.ink(\.danger, share: 0.75))
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.danger.tint(12)))
    }

    // MARK: Exact action (the measured what-box)

    private var block: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(ApprovalCardCopy.exactAction)
                Spacer(minLength: 8)
                if let more = model.guardWhatMoreBelow {
                    Text(verbatim: more)
                        .foregroundStyle(colors.ink)
                        .lineLimit(1)
                        .truncationMode(.head)
                } else if !card.whatIsEmpty {
                    Text(verbatim: ApprovalCardCopy.lineCount(card.whatLineCount)).monospaced()
                }
            }
            .font(ApprovalCardMetrics.Fonts.blockLabel)
            .foregroundStyle(Theme.fg2)
            whatBox
            if model.guardWhatNeedsScrolling {
                Text(verbatim: LiveOverlayModel.scrollHint)
                    .font(ApprovalCardMetrics.Fonts.blockLabel)
                    .foregroundStyle(Theme.fg2)
            }
        }
    }

    private var whatBox: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // Each line isolated left-to-right, so RTL letters can't reorder a command.
                Text(verbatim: card.whatIsEmpty ? "(no details given)" : model.guardWhatDisplayText)
                    .font(ApprovalCardMetrics.Fonts.block)
                    .lineSpacing(4.7)
                    .foregroundStyle(Theme.fg1)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 7)
                    .padding(.horizontal, 10)
                // Rulings 75b/77 (M4): the rights this run gets, in their own section
                // after the command and inside the same scroll box (read to the end
                // before Allow arms), one path per line.
                if !card.shellRightsLines.isEmpty {
                    Rectangle().fill(Theme.glassStroke).frame(height: Theme.Size.hairline)
                        .padding(.horizontal, 10)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: GuardCard.rightsHeading)
                            .font(Theme.Fonts.capsLabel)
                            .foregroundStyle(colors.ink)
                        ForEach(Array(card.shellRightsLines.enumerated()), id: \.offset) { _, line in
                            // Ruling 77g (M6): isolated left-to-right like the command.
                            Text(verbatim: GuardText.ltrIsolated(line))
                                .font(.system(size: 11.5, weight: .semibold).monospaced())
                                .foregroundStyle(colors.ink)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 7)
                    .padding(.horizontal, 10)
                }
                // Ruling 78: non-ASCII characters are listed in the same scroll box.
                if !card.nonAsciiScalars.isEmpty {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: GuardCard.nonAsciiHeading)
                            .font(Theme.Fonts.capsLabel)
                            .foregroundStyle(colors.ink)
                        ForEach(Array(card.nonAsciiScalars.enumerated()), id: \.offset) { _, entry in
                            Text(verbatim: entry)
                                .font(.system(size: 10.5).monospaced())
                                .foregroundStyle(Theme.fg1)
                        }
                        if let more = card.nonAsciiMoreText {
                            Text(verbatim: more)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(Theme.fg1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 7)
                }
                // End sentinel for the overflow indicator and the read-to-end gate.
                Color.clear.frame(height: 1)
                    .background(ScrollElasticityFixer(elasticity: Self.whatBoxVerticalElasticity,
                                                      onScrollView: { [weak model] in model?.guardWhatScrollView = $0 }))
            }
            .background(GeometryReader { g in
                let frame = g.frame(in: .named(Self.scrollSpace))
                Color.clear.preference(key: GuardWhatMeasurementKey.self,
                                       value: .init(content: .init(height: frame.height, endMaxY: frame.maxY)))
            })
        }
        .environment(\.layoutDirection, model.guardWhatLayoutDirection)
        .scrollIndicators(.visible)
        .coordinateSpace(.named(Self.scrollSpace))
        .frame(maxHeight: whatMaxHeight)
        .fixedSize(horizontal: false, vertical: true)
        .background(GeometryReader { g in
            Color.clear.preference(key: GuardWhatMeasurementKey.self, value: .init(
                viewport: g.size.height,
                viewportFrame: g.frame(in: .named(LiveOverlayRootView.space))))
        })
        // Report one layout snapshot directly. Relaying separate preferences
        // through @State can read the previous render's zero values and never
        // receive another callback when the actual geometry stays unchanged.
        .onPreferenceChange(GuardWhatMeasurementKey.self) { measured in
            MainActor.assumeIsolated {
                guard model.guardCard?.guardId == card.guardId else { return }
                // Preserve the viewport for real-scroll tracking.
                model.guardWhatViewportFrame = measured.viewportFrame
                model.guardWhatGeometry(viewport: measured.viewport ?? 0,
                                        content: measured.content?.height ?? 0,
                                        endMaxY: measured.content?.endMaxY ?? 0)
            }
        }
        .background(shape.fill(Theme.fg1.opacity(0.06)))
        .overlay(shape.strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
    }

    // MARK: Decisions (real-click handlers stay in the model)

    /// Deny · Allow once · Allow for this task, equal width (shared rule 1). Every
    /// item calls `model.guardChoice`, which approves only a real click (C2).
    private var decisions: some View {
        EqualButtonRow(
            GuardCardView.decisionItems(for: card, armed: model.allowArmedShown) { id in model.guardChoice(id) },
            height: ApprovalCardMetrics.buttonHeight,
            cornerRadius: ApprovalCardMetrics.buttonRadius,
            font: Theme.Fonts.buttonLarge,
            spacing: 6,
            allowsKeyboardActivation: GuardCard.buttonsFocusable,
            // Esc = Deny, except while the owner is typing a correction (Ruling 63).
            escapeTriggersDeny: GuardCard.keyBinding(for: "deny", steerConsumesEscape: model.steerConsumesEscape)
                == .cancelAction
        )
    }

    /// The card's decision row (pure, tested). Allow items are enabled only while the
    /// card is live and armed; the model re-checks both and the click itself.
    static func decisionItems(
        for card: GuardCard, armed: Bool, choose: @escaping @MainActor (String) -> Void
    ) -> [EqualButtonRow.Item] {
        card.decisionButtons.map { id in
            let isAllow = GuardCard.allowButtons.contains(id)
            return EqualButtonRow.Item(
                id: "guard.\(id)",
                title: GuardCard.buttonTitle(for: id),
                icon: id == "deny" ? .x : id == "once" ? (card.ownerAuthRequired ? .finger : .check) : nil,
                role: id == "deny" ? .deny : .neutral,
                isEnabled: card.isLive && (!isAllow || armed),
                help: id == "deny" ? "Deny · Esc"
                    : card.ownerAuthRequired ? "Needs Touch ID or your password" : "",
                action: { choose(id) })
        }
    }

    /// The footer's text (ApprovalCard.copy.md: "Nothing runs until you choose"). Arming,
    /// refusal and progress notes take its place; they never offer a key that allows.
    static func footerText(card: GuardCard, armed: Bool, rejectionNote: String?) -> String {
        if card.answered { return "Sent · waiting for the agent…" }
        if card.authPending { return "Confirm with Touch ID or your password…" }
        if card.expired { return "Time ran out · the agent will not do this." }
        if let rejectionNote { return rejectionNote }
        if !armed && card.buttons.contains(where: GuardCard.allowButtons.contains) {
            return LiveOverlayModel.notArmedNote(card)
        }
        if card.showingTarget { return "The target is outlined. Nothing runs until you choose" }
        return ApprovalCardCopy.foot
    }

    /// The key hint (ApprovalCard.copy.md "Esc = Deny · ⏎ does nothing"), only while Esc
    /// really denies this live card (not while the owner types a correction, Ruling 63).
    /// A note (refusal, not armed) takes the whole footer so it is never cut.
    static func footerKeys(card: GuardCard, armed: Bool, rejectionNote: String?,
                           steerConsumesEscape: Bool) -> String? {
        guard card.isLive, !card.authPending, rejectionNote == nil,
              armed || !card.buttons.contains(where: GuardCard.allowButtons.contains),
              GuardCard.keyBinding(for: "deny", steerConsumesEscape: steerConsumesEscape) == .cancelAction
        else { return nil }
        return ApprovalCardCopy.footKeys
    }

    private var footerText: String {
        Self.footerText(card: card, armed: model.allowArmedShown, rejectionNote: model.rejectionNote)
    }

    private var footerKeys: String? {
        Self.footerKeys(card: card, armed: model.allowArmedShown, rejectionNote: model.rejectionNote,
                        steerConsumesEscape: model.steerConsumesEscape)
    }
}

extension GuardCard {
    /// What the 1b chrome reads (band, title, table, accessibility). Display only:
    /// nothing here can answer the card.
    var approvalRequest: ApprovalRequest {
        ApprovalRequest(
            id: guardId, risk: risk, tool: "Computer Use", icon: iconKey, title: title,
            sentence: "", verbatim: what, target: "", whatHappens: "", undo: .cantUndo(""),
            permission: permissionNote ?? "", why: why, askedBy: "", deadline: deadline,
            offersAlways: false, requiresOwnerAuth: ownerAuthRequired)
    }
}

/// Sets the enclosing NSScrollView's vertical elasticity (SwiftUI has no
/// direct "no bounce" for a scrollable ScrollView on macOS 14).
private struct ScrollElasticityFixer: NSViewRepresentable {
    let elasticity: NSScrollView.Elasticity
    /// Reports the enclosing scroll view (Ruling 77c: the keyboard-scroll focus check).
    var onScrollView: ((NSScrollView) -> Void)? = nil

    /// Applies the elasticity as soon as it is inside a window (F7).
    final class FixerView: NSView {
        var elasticity: NSScrollView.Elasticity = .none
        var onScrollView: ((NSScrollView) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }
        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            apply()
        }
        /// SwiftUI may build or swap the enclosing NSScrollView after this view joined the
        /// window; re-apply on every layout so a new scroll view never keeps its bounce.
        override func layout() {
            super.layout()
            apply()
        }
        func apply() {
            guard let scroll = enclosingScrollView else { return }
            onScrollView?(scroll)
            guard scroll.verticalScrollElasticity != elasticity else { return }
            scroll.verticalScrollElasticity = elasticity
        }
    }

    func makeNSView(context: Context) -> FixerView {
        let view = FixerView()
        view.elasticity = elasticity
        view.onScrollView = onScrollView
        return view
    }

    func updateNSView(_ view: FixerView, context: Context) {
        view.elasticity = elasticity
        view.onScrollView = onScrollView
        view.apply()
    }
}

struct GuardWhatContent: Equatable {
    let height: CGFloat
    let endMaxY: CGFloat
}

private struct GuardWhatMeasurement: Equatable {
    var viewport: CGFloat?
    var viewportFrame: CGRect?
    var content: GuardWhatContent?
}

private struct GuardWhatMeasurementKey: PreferenceKey {
    static let defaultValue = GuardWhatMeasurement()
    static func reduce(value: inout GuardWhatMeasurement, nextValue: () -> GuardWhatMeasurement) {
        let next = nextValue()
        if let viewport = next.viewport { value.viewport = viewport }
        if let frame = next.viewportFrame { value.viewportFrame = frame }
        if let content = next.content { value.content = content }
    }
}
#endif
