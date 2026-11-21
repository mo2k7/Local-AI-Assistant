//
//  TimelineNodeViews.swift
//  AIAgentUI
//
//  Redesign T02 (reference/TimelinePanelv2.anatomy.md, the `notEmpty` branch).
//  A run is the owner's bubble followed by a thread: a 22 pt rail column with a
//  node disc per item and a 1 pt line joining them, then the item's content.
//

import SwiftUI

// MARK: - Tones

enum TimelineColors {
    static func color(_ tone: TimelineTone) -> Color {
        switch tone {
        case .idle: return Theme.statusIdle
        case .thinking: return Theme.statusThinking
        case .tool: return Theme.statusToolCall
        case .streaming: return Theme.statusStreaming
        case .waiting: return Theme.warning
        case .ok: return Theme.statusComplete
        case .error: return Theme.danger
        case .accent: return Theme.accent
        }
    }

    /// `color-mix(in srgb, C 80%, var(--fg-1))`: the anatomy's link / action ink.
    static var actionInk: Color { Theme.accent.ink(share: 0.8) }
}

// MARK: - Run

/// Everything a run needs from the live app, passed in so previews can build it.
struct TimelineEnvironment {
    var rowLookup: @MainActor (UUID) -> MessageRowModel? = { _ in nil }
    var approvalResponder: (any ApprovalResponding)?
    var reconnectAndRetry: @MainActor (_ prompt: String) -> Void = { _ in }
    var runAgain: @MainActor (_ prompt: String) -> Void = { _ in }
    var stopResponse: (@MainActor () -> Void)?
    var stopAndRetry: (@MainActor (String) -> Void)?
    var representedShellCallIDs: Set<UUID> = []
    var runPrompt = ""
    var partialAnswer = ""
    /// Previews only: tool items shown expanded.
    var expandedItemIDs: Set<String> = []
    /// The approval card's "Edit in Settings › Without Asking" (rule id). Nil hides it.
    var editInSettings: (@MainActor (String) -> Void)?
    /// "Show Log" on a failed run. Nil hides the button.
    var showLog: (@MainActor () -> Void)?
    /// "Review Plan" on a proposed plan (T04 window). Nil hides it.
    var reviewPlan: (@MainActor (ToolCall) -> Void)?
    /// The receipt that ends a run, keyed by its owner message row id.
    var receiptForRun: @MainActor (UUID?) -> TaskReceipt? = { _ in nil }
    /// Set per run by `TimelineRunView`: the run's owner message row id.
    var runRowID: UUID?
}

struct TimelineRunView: View {
    let run: TimelineRun
    let contentWidth: CGFloat
    let environment: TimelineEnvironment

    private var runEnvironment: TimelineEnvironment {
        var copy = environment
        copy.runRowID = run.user?.rowID
        copy.runPrompt = run.user?.text ?? ""
        copy.representedShellCallIDs = Set(run.items.compactMap {
            guard case .tool(let node) = $0.kind, node.isCommandActivity else { return nil }
            return node.call.id
        })
        if run.items.contains(where: { if case .endError = $0.kind { return true }; return false }) {
            for item in run.items {
                if case .text(let rowID, _) = item.kind {
                    copy.partialAnswer = environment.rowLookup(rowID)?.content ?? ""
                }
            }
        }
        return copy
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let user = run.user {
                TimelineUserBubble(message: user, maxWidth: max(120, contentWidth * 0.84))
                    .transition(.riseIn())
            }
            if !run.items.isEmpty {
                TimelineThread(items: run.items, environment: runEnvironment)
            }
        }
    }
}

// MARK: - User bubble

struct TimelineUserBubble: View {
    let message: TimelineUserMessage
    let maxWidth: CGFloat

    var body: some View {
        VStack(alignment: .trailing, spacing: 5) {
            Text(verbatim: message.text)
                .font(.system(size: 14))
                .lineSpacing(14 * 0.45 - 3)
                .foregroundStyle(Theme.fg1)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(EdgeInsets(top: 9, leading: 12, bottom: 9, trailing: 12))
                // color-mix(blue 13%, card-bg): the tint drawn over the card fill.
                .background(bubbleShape.fill(Theme.accent.tint(13)))
                .background(bubbleShape.fill(Theme.cardBackground))
                .overlay(bubbleShape.strokeBorder(Theme.accent.tint(18), lineWidth: Theme.Size.hairline))
                .frame(maxWidth: maxWidth, alignment: .trailing)

            HStack(spacing: 6) {
                if let mode = message.mode, mode != .direct {
                    let tone = ComposerPalette.color(ComposerModeStyle.tone(mode))
                    chip(icon: ComposerModeStyle.icon(mode), text: ComposerModeStyle.label(mode),
                         fill: tone.tint(12), ink: tone.ink)
                }
                if message.deepThink {
                    chip(icon: .brain, text: TimelineCopy.deepThink,
                         fill: Theme.info.tint(12), ink: Theme.info.ink)
                }
                if message.attachmentCount > 0 {
                    HStack(spacing: 4) {
                        Icon(.file, size: 9, weight: .semibold)
                        Text(verbatim: "\(message.attachmentCount)"
                             + (message.attachmentCount > 1 ? TimelineCopy.attachments : TimelineCopy.attachment))
                    }
                }
                Text(verbatim: message.edited ? TimelineCopy.editedJustNow
                     : TimelineFormat.messageTime(message.timestamp, now: Date()))
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Theme.fg2)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: "You: \(message.text)"))
    }

    private var bubbleShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 14,
                               bottomTrailingRadius: 4, topTrailingRadius: 14, style: .continuous)
    }

    private func chip(icon: IconKey, text: String, fill: Color, ink: Color) -> some View {
        HStack(spacing: 4) {
            Icon(icon, size: 9, weight: .semibold)
            Text(verbatim: text).fontWeight(.semibold)
        }
        .foregroundStyle(ink)
        .padding(.horizontal, 6)
        .frame(height: 18)
        .background(Capsule().fill(fill))
    }
}

// MARK: - Thread

struct TimelineThread: View {
    let items: [TimelineItem]
    let environment: TimelineEnvironment

    var body: some View {
        let entries = TimelineThreadEntry.grouping(items)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                let position = TimelineRailPosition(index: index, count: entries.count)
                switch entry {
                case .item(let item, let stepNumber):
                    TimelineItemRow(item: item, position: position, stepIndex: stepNumber,
                                    environment: environment)
                        .transition(.riseIn())
                case .commands(_, let steps):
                    TimelineRowLayout(look: TimelineNodeLook(glyph: .icon(.terminal, size: 11, weight: .medium),
                                                             tone: Theme.fg2),
                                      position: position, bottomPadding: 4) {
                        TimelineCommandDisclosure(title: TimelineCommandStep.groupTitle(steps),
                                                  status: TimelineCommandStep.groupStatus(steps),
                                                  startsExpanded: steps.contains { environment.expandedItemIDs.contains($0.id) }) {
                            ForEach(steps) { step in
                                TimelineCommandDetails(step: step)
                            }
                        }
                    }
                    .transition(.riseIn())
                }
            }
        }
        .motionAnimation(Motion.rise, value: entries.map(\.id))
    }
}

/// One compact, keyboard-accessible row shared by the chat and the run inspector.
/// Keeping the disclosure keyed to the first call preserves the owner's choice as
/// further calls arrive. No shell text is laid out until the owner opens the row.
struct TimelineCommandDisclosure<Content: View>: View {
    let title: String
    let status: String?
    let onToggle: (@MainActor () -> Void)?
    @ViewBuilder let content: () -> Content
    @State private var expanded: Bool

    init(title: String, status: String?, startsExpanded: Bool = false, onToggle: (@MainActor () -> Void)? = nil,
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.status = status
        self.onToggle = onToggle
        self.content = content
        _expanded = State(initialValue: startsExpanded)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            Button {
                expanded.toggle()
                onToggle?()
            } label: {
                HStack(spacing: Theme.Spacing.s) {
                    Icon(expanded ? .chevDown : .chevRight, size: 10, weight: .semibold)
                    Text(verbatim: title).font(Theme.Fonts.button)
                    if let status {
                        Text(verbatim: status).font(Theme.Fonts.caption)
                    }
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Theme.fg2)
                .padding(.vertical, Theme.Spacing.xs)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: [title, status].compactMap { $0 }.joined(separator: ", ")))
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .help(expanded ? "Hide command details" : "Show command details")
            if expanded { content() }
        }
    }
}

private struct TimelineCommandDetails: View {
    let step: TimelineCommandStep

    private var call: ToolCall { step.node.call }

    private var status: String {
        switch step.node.status {
        case .running: "Running"
        case .done: "Completed"
        case .failed: "Failed"
        case .stopped: "Stopped"
        case .waiting: "Waiting for approval"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack {
                Text(verbatim: "Step \(step.number) · \(status)")
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(step.node.status == .failed ? Theme.danger : Theme.fg2)
                Spacer(minLength: 0)
                if let duration = step.node.duration {
                    Text(verbatim: TimelineFormat.seconds(duration)).font(Theme.Fonts.monoTimer)
                        .foregroundStyle(Theme.fg2)
                }
            }
            let commands = step.commands
            ForEach(Array(commands.enumerated()), id: \.offset) { _, command in
                commandBlock(command)
                    .contextMenu {
                        Button("Copy Command") { TerminalPanelActions.copyCommand(command) }
                    }
            }
            ForEach(call.arguments.keys.sorted(), id: \.self) { key in
                if let argument = call.arguments[key], !key.hasPrefix("approval_"),
                   (commands.isEmpty || !["command", "commands"].contains(key)),
                   (commands.isEmpty || key != "action") {
                    let value = call.stringArgument(key) ?? argument.displayValue
                    Text(verbatim: ApprovalDisplayText.visible("\(key): \(value)"))
                        .font(Theme.Fonts.caption)
                        .foregroundStyle(Theme.fg2)
                        .textSelection(.enabled)
                }
            }
            if let result = call.result, !result.isEmpty { commandBlock(result) }
            if let error = call.error, !error.isEmpty { commandBlock(error) }
        }
        .padding(Theme.Spacing.s)
        .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.field))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.field)
            .strokeBorder(Theme.depthSurfaceStroke, lineWidth: Theme.Size.hairline))
    }

    private func commandBlock(_ text: String) -> some View {
        let block = Text(verbatim: ApprovalDisplayText.visible(text))
            .font(Theme.Fonts.mono)
            .foregroundStyle(Theme.fg1)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
        return ViewThatFits(in: .vertical) {
            block
            ScrollView { block }
                .scrollBounceBehavior(.basedOnSize)
        }
        .frame(maxHeight: 160, alignment: .topLeading)
        .environment(\.layoutDirection, .leftToRight)
    }
}

/// Where an item sits on the rail (`lt` / `lb` in the logic).
enum TimelineRailPosition: Equatable {
    case single, first, middle, last

    init(index: Int, count: Int) {
        if count <= 1 { self = .single }
        else if index == 0 { self = .first }
        else if index == count - 1 { self = .last }
        else { self = .middle }
    }
}

struct TimelineItemRow: View {
    let item: TimelineItem
    let position: TimelineRailPosition
    let stepIndex: Int
    let environment: TimelineEnvironment

    var body: some View {
        if case .approvalPending(let request, let since) = item.kind {
            // The approval row draws its own node: it follows the shared card model, so the
            // disc turns into the approval-done check / ✕ once the owner answers.
            TimelineApprovalContent(request: request, since: since, responder: environment.approvalResponder,
                                    editInSettings: environment.editInSettings,
                                    position: position, bottomPadding: bottomPadding)
        } else {
            TimelineRowLayout(look: TimelineNodeLook(item.kind), position: position, bottomPadding: bottomPadding) {
                content
            }
        }
    }

    /// "Review Plan" for a finished `files propose` step with enough changes (T04 / T13).
    static func reviewAction(for node: TimelineToolNode, environment: TimelineEnvironment) -> (@MainActor () -> Void)? {
        guard let reviewPlan = environment.reviewPlan, PlanReviewCoordinator.offersReview(node.call) else { return nil }
        let call = node.call
        return { reviewPlan(call) }
    }

    private var bottomPadding: CGFloat {
        if position == .last || position == .single { return 4 }
        if case .event = item.kind { return 8 }
        if case .correction = item.kind { return 8 }
        return 14
    }

    @ViewBuilder
    private var content: some View {
        switch item.kind {
        case .thinking(let node):
            TimelineThinkingContent(
                node: node, stop: environment.stopResponse,
                retry: environment.stopAndRetry.map { action in { action(environment.runPrompt) } })
        case .tool(let node):
            TimelineToolContent(node: node, stepIndex: stepIndex,
                                startsExpanded: environment.expandedItemIDs.contains(item.id),
                                reviewPlan: Self.reviewAction(for: node, environment: environment))
        case .text(let rowID, _):
            TimelineTextContent(row: environment.rowLookup(rowID), representedShellCallIDs: environment.representedShellCallIDs)
        case .event(let text, _, _):
            TimelineEventContent(text: text)
        case .correction(let text):
            TimelineEventContent(text: "You: “" + text + "” · "
                                 + (item.correctionStatus ?? ChatCorrections.Copy.sent))
        case .approvalPending:
            // Drawn by `body` (the row follows the card model).
            EmptyView()
        case .endDone(let duration):
            ending { TimelineEndDoneContent(duration: duration, usage: item.usage) }
        case .endStopped(let nothingChanged):
            ending {
                TimelineEndNoteContent(label: TimelineCopy.stoppedByYou,
                                       text: nothingChanged ? TimelineCopy.stoppedNothingChanged : nil)
            }
        case .endError(let message, let connectionLost, let prompt):
            ending {
                TimelineEndErrorContent(message: message, connectionLost: connectionLost, prompt: prompt,
                                        environment: environment)
            }
        }
    }

    private func ending<Label: View>(@ViewBuilder label: () -> Label) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            label()
            TimelineReceiptSlot(runRowID: environment.runRowID, lookup: environment.receiptForRun)
        }
    }
}

/// One thread row: the 22 pt node column (disc at top 4), 8 pt gap, content at top 5.
struct TimelineRowLayout<Content: View>: View {
    let look: TimelineNodeLook
    let position: TimelineRailPosition
    let bottomPadding: CGFloat
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            TimelineNodeDisc(look: look)
                .padding(.top, 4)
                .frame(width: 22, alignment: .top)
            content
                .padding(.top, 5)
                .padding(.bottom, bottomPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(alignment: .topLeading) { TimelineRailLine(position: position) }
    }
}

/// The 1 pt rail line at x = 10.5 (from the disc's centre on the first item,
/// to the disc's centre on the last).
struct TimelineRailLine: View {
    let position: TimelineRailPosition

    var body: some View {
        switch position {
        case .single:
            EmptyView()
        case .first:
            VStack(spacing: 0) {
                Color.clear.frame(width: 1, height: 15)
                Rectangle().fill(Theme.glassStroke).frame(width: 1)
            }
            .padding(.leading, 10.5)
        case .middle:
            Rectangle().fill(Theme.glassStroke).frame(width: 1)
                .frame(maxHeight: .infinity)
                .padding(.leading, 10.5)
        case .last:
            Rectangle().fill(Theme.glassStroke).frame(width: 1, height: 15)
                .padding(.leading, 10.5)
        }
    }
}

// MARK: - Node disc

/// The 22 pt disc: fill, stroke, the glyph and the halo, per item kind.
struct TimelineNodeLook: Equatable {
    enum Glyph: Equatable {
        case icon(IconKey, size: CGFloat, weight: Font.Weight)
        case spinner(TimelineTone)
        case dots(TimelineTone)
        case smallDot(streaming: Bool)
    }

    var glyph: Glyph
    var tone: Color
    var fill: Color = Theme.inputBackground
    var stroke: Color = Theme.glassStroke
    var halo: TimelineTone?
    var pops = true

    init(glyph: Glyph, tone: Color, fill: Color = Theme.inputBackground, stroke: Color = Theme.glassStroke,
         halo: TimelineTone? = nil, pops: Bool = true) {
        self.glyph = glyph
        self.tone = tone
        self.fill = fill
        self.stroke = stroke
        self.halo = halo
        self.pops = pops
    }

    init(_ kind: TimelineItemKind) {
        switch kind {
        case .thinking(let node):
            if node.isRunning {
                self.init(glyph: .icon(.spark, size: 12, weight: .medium), tone: Theme.statusThinking,
                          stroke: Theme.statusThinking.tint(50), pops: false)
            } else {
                self.init(glyph: .icon(.brain, size: 12, weight: .medium), tone: Theme.fg2)
            }
        case .tool(let node):
            switch node.status {
            case .running:
                self.init(glyph: .spinner(.tool), tone: Theme.statusToolCall,
                          stroke: Theme.statusToolCall.tint(55), halo: .tool, pops: false)
            case .waiting:
                self.init(glyph: .icon(node.presentation.icon, size: 11, weight: .medium),
                          tone: Theme.warning.ink, fill: Theme.inputBackground,
                          stroke: Theme.warning.tint(60), halo: .waiting)
            case .failed:
                self.init(glyph: .icon(.x, size: 11, weight: .semibold), tone: Theme.danger,
                          stroke: Theme.danger.tint(50))
            case .stopped:
                self.init(glyph: .icon(.x, size: 11, weight: .semibold), tone: Theme.fg2)
            case .done:
                self.init(glyph: .icon(node.presentation.icon, size: 11, weight: .medium), tone: Theme.fg2)
            }
        case .text(_, let streaming):
            self.init(glyph: .smallDot(streaming: streaming), tone: Theme.fg3, fill: Theme.clear,
                      stroke: Theme.clear, pops: false)
        case .event(_, let icon, let tone):
            self.init(glyph: .icon(icon == .alert ? .refresh : icon, size: 10, weight: .semibold),
                      tone: tone == .idle ? Theme.fg2 : TimelineColors.color(tone), pops: false)
        case .correction:
            self.init(glyph: .icon(.pencil, size: 10, weight: .semibold), tone: Theme.accent.ink(share: 0.75),
                      stroke: Theme.accent.tint(45), pops: false)
        case .approvalPending:
            self.init(glyph: .icon(.hand, size: 11, weight: .medium), tone: Theme.warning.ink,
                      fill: Theme.inputBackground, stroke: Theme.warning.tint(60), halo: .waiting, pops: false)
        case .endDone:
            self.init(glyph: .icon(.checkCircle, size: 13, weight: .medium), tone: Theme.success,
                      stroke: Theme.success.tint(50))
        case .endStopped:
            self.init(glyph: .icon(.x, size: 11, weight: .semibold), tone: Theme.fg2, pops: false)
        case .endError:
            self.init(glyph: .icon(.alert, size: 12, weight: .semibold), tone: Theme.danger,
                      stroke: Theme.danger.tint(50))
        }
    }

    /// The approval-done node (`isApprovalDone`): ✓ in success once allowed, ✕ in `fg-2` once
    /// denied or timed out. Pops in like a finished step.
    static func approvalDone(_ decision: ApprovalDecision) -> TimelineNodeLook {
        switch decision {
        case .allowOnce, .alwaysAllow:
            return TimelineNodeLook(glyph: .icon(.check, size: 11, weight: .semibold), tone: Theme.success)
        case .deny, .timedOut:
            return TimelineNodeLook(glyph: .icon(.x, size: 11, weight: .semibold), tone: Theme.fg2)
        }
    }

    /// The tinted disc fill drawn over the input fill (`color-mix(C P%, var(--input-bg))`).
    var overlayFill: Color? {
        switch glyph {
        case .icon(.checkCircle, _, _): return Theme.success.tint(12)
        case .icon(.alert, _, _): return Theme.danger.tint(10)
        default: return halo == .waiting ? Theme.warning.tint(14) : nil
        }
    }
}

struct TimelineNodeDisc: View {
    let look: TimelineNodeLook
    @ReducedMotion private var reduceMotion

    var body: some View {
        ZStack {
            if let halo = look.halo, !reduceMotion {
                TimelineHalo(color: TimelineColors.color(halo))
            }
            Circle().fill(look.fill)
            if let overlay = look.overlayFill { Circle().fill(overlay) }
            Circle().strokeBorder(look.stroke, lineWidth: 1)
            glyph
                .foregroundStyle(look.tone)
                .modifier(TimelinePopIn(isActive: look.pops))
                .id(look.glyph)
        }
        .frame(width: 22, height: 22)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var glyph: some View {
        switch look.glyph {
        case .icon(let key, let size, let weight):
            Icon(key, size: size, weight: weight)
        case .spinner(let tone):
            TimelineSpinner(color: TimelineColors.color(tone))
        case .dots(let tone):
            TimelineDots(color: TimelineColors.color(tone))
        case .smallDot(let streaming):
            Circle()
                .fill(streaming ? Theme.statusStreaming : Theme.fg3)
                .frame(width: 5, height: 5)
        }
    }
}

extension TimelineNodeLook.Glyph: Hashable {
    func hash(into hasher: inout Hasher) {
        switch self {
        case .icon(let key, let size, _): hasher.combine(0); hasher.combine(key); hasher.combine(size)
        case .spinner: hasher.combine(1)
        case .dots: hasher.combine(2)
        case .smallDot(let streaming): hasher.combine(3); hasher.combine(streaming)
        }
    }
}

/// A finished node swaps in its icon with a 0.6 → 1 pop (220 ms). None under Reduce Motion.
private struct TimelinePopIn: ViewModifier {
    let isActive: Bool
    @ReducedMotion private var reduceMotion
    @State private var shown = false

    func body(content: Content) -> some View {
        let animate = isActive && !reduceMotion
        content
            .scaleEffect(animate && !shown ? 0.6 : 1)
            .opacity(animate && !shown ? 0 : 1)
            .onAppear {
                guard animate else { return }
                withAnimation(Motion.snappyCurve(duration: 0.22)) { shown = true }
            }
    }
}

/// The slow halo around the live node: scale 1 → 1.9, opacity .55 → 0, 1.6 s.
struct TimelineHalo: View {
    let color: Color
    @ReducedMotion private var reduceMotion
    @Environment(\.staticSnapshotRendering) private var staticRendering

    var body: some View {
        Group {
            if reduceMotion || staticRendering {
                Circle().strokeBorder(color, lineWidth: 1.5).opacity(0.55)
            } else {
                TimelineLoopLayer(loop: .halo, color: color)    // Core Animation: no layout per frame
            }
        }
        .allowsHitTesting(false)
    }
}

/// 11 pt spinner, 0.8 s per turn; a static arc under Reduce Motion.
struct TimelineSpinner: View {
    let color: Color
    var size: CGFloat = 11
    @ReducedMotion private var reduceMotion
    @Environment(\.staticSnapshotRendering) private var staticRendering

    var body: some View {
        if reduceMotion || staticRendering {
            ZStack {
                Circle().stroke(color.tint(25), lineWidth: 1.6)
                Circle().trim(from: 0, to: 0.25).stroke(color, style: StrokeStyle(lineWidth: 1.6, lineCap: .butt))
                    .rotationEffect(.degrees(-45))
            }
            .frame(width: size - 1.6, height: size - 1.6)
            .frame(width: size, height: size)
        } else {
            // Core Animation turns it: no SwiftUI update or layout per frame.
            TimelineLoopLayer(loop: .spinner(track: color.tint(25)), color: color)
                .frame(width: size, height: size)
        }
    }
}

/// Three breathing dots (1.2 s, staggered .18 s); steady at .7 under Reduce Motion.
struct TimelineDots: View {
    let color: Color
    @ReducedMotion private var reduceMotion
    @Environment(\.staticSnapshotRendering) private var staticRendering

    var body: some View {
        if reduceMotion || staticRendering {
            HStack(spacing: 2) {
                ForEach(0..<3, id: \.self) { _ in
                    Circle().fill(color).frame(width: 3.5, height: 3.5).opacity(0.7)
                }
            }
        } else {
            // Core Animation breathes them: no SwiftUI update or layout per frame.
            TimelineLoopLayer(loop: .dots, color: color)
                .frame(width: 14.5, height: 3.5)
        }
    }
}

// MARK: - Timers

/// Seconds ("12.0s") or minutes ("0:06") counting from `start`, redrawn on its own
/// so a ticking timer doesn't re-render the thread. It ticks once a second: a tenth-of-a-
/// second periodic schedule laid an idle chat out ~25,000 times a second (Session 2's smoke;
/// every running step did it). A finished step still shows its exact duration ("12.3s").
struct TimelineLiveTimer: View {
    let start: Date
    var minutes = false

    static let interval: TimeInterval = 1

    var body: some View {
        SwiftUI.TimelineView(.periodic(from: start, by: Self.interval)) { context in
            let elapsed = context.date.timeIntervalSince(start)
            Text(verbatim: minutes ? TimelineFormat.minutes(elapsed) : TimelineFormat.seconds(elapsed))
        }
    }
}

// MARK: - Item content

/// Bounded, noninteractive presentation of provider-supplied summaries. These
/// values are view state only and never become answer or conversation content.
enum TimelineThoughtPresentation {
    static func formatted(_ summary: String) -> AttributedString {
        // Escape controls before Markdown parsing, then cap again: one invisible
        // scalar can expand into several visible characters during sanitization.
        let source = String(TimelineFormat.block(
            String(summary.prefix(16_000)), maxLines: 160, maxChars: 16_000
        ).prefix(16_000))
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        let parsed = (try? AttributedString(markdown: source, options: options)) ?? AttributedString(source)
        var rendered = AttributedString("")
        var remaining = 16_000
        for run in parsed.runs {
            guard remaining > 0 else { break }
            // Markdown can decode entities into controls after the first pass.
            // Rebuild with visible text and inline styles only: no link, image,
            // attachment or other provider-supplied interactive attributes.
            let visible = String(ApprovalDisplayText.visible(
                String(parsed[run.range].characters)
            ).prefix(remaining))
            var part = AttributedString(visible)
            part.inlinePresentationIntent = run.inlinePresentationIntent
            rendered += part
            remaining -= visible.count
        }
        return rendered
    }

    static func stablePreview(previous: String, incoming: String) -> String {
        let retained = String(previous.prefix(600))
        // Compare bytes: a combining scalar may extend the previous last
        // grapheme, including the final character of a full preview.
        guard incoming.utf8.starts(with: retained.utf8) else { return retained }
        return String(incoming.prefix(600))
    }

    static func expandedHeight(for contentHeight: CGFloat) -> CGFloat {
        guard contentHeight.isFinite else { return contentHeight > 0 ? 180 : 0 }
        return min(180, max(0, ceil(contentHeight)))
    }
}

/// Measures the actual formatted text, then gives the scroll view just that
/// height (up to 180pt). No GeometryReader/state feedback or fixed empty panel.
private struct TimelineThoughtSummaryLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let width = max(0, proposal.width ?? subviews[0].sizeThatFits(.unspecified).width)
        let content = subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil))
        return CGSize(width: width, height: TimelineThoughtPresentation.expandedHeight(for: content.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        subviews[0].place(at: bounds.origin, anchor: .topLeading,
                          proposal: ProposedViewSize(width: bounds.width, height: nil))
        subviews[1].place(at: bounds.origin, anchor: .topLeading,
                          proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

/// The selected 100pt underline moves independently from summary layout. Its
/// fixed canvas is the only looping thinking effect; Reduce Motion is still.
private struct TimelineThoughtWaveUnderline: View {
    let isActive: Bool
    @ReducedMotion private var reduceMotion

    @Environment(\.staticSnapshotRendering) private var staticRendering

    var body: some View {
        if isActive && !reduceMotion && !staticRendering {
            // Core Animation drifts the wave (its own edge fade): no SwiftUI update or layout per frame.
            TimelineLoopLayer(loop: .wave, color: Theme.statusThinking)
                .frame(width: 100, height: 9)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        } else {
            still
        }
    }

    /// Flat while not thinking (and under Reduce Motion).
    private var still: some View {
        Canvas { context, size in
            var path = Path()
            path.move(to: CGPoint(x: 0, y: size.height / 2))
            path.addLine(to: CGPoint(x: size.width, y: size.height / 2))
            context.stroke(path, with: .color(Theme.statusThinking), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
        }
        .frame(width: 100, height: 9)
        .mask(LinearGradient(stops: [
            .init(color: .clear, location: 0), .init(color: .white, location: 0.15),
            .init(color: .white, location: 0.85), .init(color: .clear, location: 1)
        ], startPoint: .leading, endPoint: .trailing))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct TimelineThinkingContent: View {
    let node: TimelineThinkingNode
    var stop: (@MainActor () -> Void)? = nil
    var retry: (@MainActor () -> Void)? = nil
    @State private var expanded = false
    @State private var previewSource = ""
    @State private var previewText = AttributedString("")
    @State private var expandedText = AttributedString("")

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if node.summary.isEmpty {
                    Text(verbatim: label).font(.system(size: 13))
                } else {
                    Button {
                        if !expanded { expandedText = TimelineThoughtPresentation.formatted(node.summary) }
                        expanded.toggle()
                    } label: {
                        HStack(spacing: 6) {
                            Text(verbatim: label).font(.system(size: 13))
                            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(expanded ? "Collapse reasoning summary" : "Expand reasoning summary")
                }
                if node.isRunning {
                    TimelineLiveTimer(start: node.startedAt)
                        .font(.system(size: 11).monospacedDigit().monospaced())
                        .frame(width: 56, alignment: .leading)
                }
            }
            .foregroundStyle(Theme.fg2)
            .padding(.vertical, 3)

            if node.isRunning {
                TimelineThoughtWaveUnderline(isActive: node.isRunning)
            }
            if node.isRunning, !node.liveDetail.isEmpty {
                Text(verbatim: node.liveDetail)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.fg2)
                    .lineLimit(2)
            }
            if !node.summary.isEmpty, node.isRunning || expanded {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Model reasoning summary")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Theme.fg3)
                    if expanded {
                        TimelineThoughtSummaryLayout {
                            expandedSummaryText.hidden().accessibilityHidden(true)
                            ScrollView {
                                expandedSummaryText.frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .scrollBounceBehavior(.basedOnSize)
                        }
                    } else {
                        Text(previewText)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.fg2)
                            .lineLimit(2)
                            .frame(height: 34, alignment: .topLeading)
                            .textSelection(.disabled)
                    }
                }
                .padding(.top, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .environment(\.openURL, OpenURLAction { _ in .discarded })
                .accessibilityIdentifier("timeline.thoughtSummary")
            }
            if node.isRunning, stop != nil || retry != nil {
                SwiftUI.TimelineView(.periodic(from: node.startedAt, by: 1)) { context in
                    if context.date.timeIntervalSince(node.startedAt) >= 12 {
                        HStack(spacing: 12) {
                            if let stop { Button("Stop", action: stop) }
                            if let retry {
                                Button("Stop & retry", action: retry)
                                    .help("Stop this request and prepare a retry in the composer. Send it when ready.")
                            }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.accent)
                    }
                }
            }
        }
        .textSelection(.disabled)
        .transaction { $0.animation = nil }
        .onChange(of: node.summary, initial: true) { _, summary in
            let nextPreview = TimelineThoughtPresentation.stablePreview(previous: previewSource, incoming: summary)
            if nextPreview != previewSource {
                previewSource = nextPreview
                previewText = TimelineThoughtPresentation.formatted(TimelineFormat.display(nextPreview, limit: 600))
            }
            if expanded { expandedText = TimelineThoughtPresentation.formatted(summary) }
        }
        .onChange(of: node.isRunning) { _, running in if !running { expanded = false } }
        .accessibilityElement(children: .contain)
    }

    private var expandedSummaryText: some View {
        Text(expandedText)
            .font(.system(size: 12))
            .foregroundStyle(Theme.fg2)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.disabled)
    }

    private var label: String {
        if node.isRunning { return node.deep ? TimelineCopy.thinkingDeeply : TimelineCopy.thinking }
        if node.interrupted { return TimelineCopy.thinkingInterrupted }
        return TimelineCopy.thoughtFor(node.duration ?? 0, deep: node.deep)
    }
}

struct TimelineToolContent: View {
    let node: TimelineToolNode
    let stepIndex: Int
    /// "Review Plan" (a proposed plan opens in the plan review window). Nil hides it.
    var reviewPlan: (@MainActor () -> Void)?
    @State private var expanded: Bool
    @State private var hovering = false

    init(node: TimelineToolNode, stepIndex: Int, startsExpanded: Bool = false,
         reviewPlan: (@MainActor () -> Void)? = nil) {
        self.node = node
        self.stepIndex = stepIndex
        self.reviewPlan = reviewPlan
        _expanded = State(initialValue: startsExpanded)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { if node.status != .running { expanded.toggle() } } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: verb)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.fg1)
                        .lineLimit(1)
                        .fixedSize()
                    Text(verbatim: node.presentation.target)
                        .font(node.presentation.isMonospacedTarget
                              ? .system(size: 11.5).monospaced() : .system(size: 13))
                        .foregroundStyle(Theme.fg2)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    durationView
                        .font(.system(size: 11).monospacedDigit().monospaced())
                        .foregroundStyle(Theme.fg2)
                        .fixedSize()
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? Theme.hoverBackground : Theme.clear))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, -6)
            .onHover { hovering = $0 }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: accessibilityText))
            .accessibilityHint(Text(verbatim: expanded ? "Hides details" : "Shows details"))

            if !meta.isEmpty {
                Text(verbatim: meta)
                    .font(.system(size: 11.5))
                    .foregroundStyle(node.status == .failed ? Theme.danger.ink(share: 0.75) : Theme.fg2)
                    .lineLimit(2)
            }

            // Session 4 (Projects): the past chats a search used open from here (same scope only).
            if node.status == .done { TimelinePastChatsLinks(call: node.call) }

            // Session 3's Lead + workers: each child agent's live state, linked to the Run Board.
            if let child = TimelineDelegation.childRunID(node.call) {
                DelegatedAgentRow(runID: child, budgetUSD: TimelineDelegation.budgetUSD(node.call),
                                  controls: true)
            }
            // Collect doesn't repeat the agents' cards (each delegate step shows its own): while
            // it waits, a count; once it returns, its result line says what it collected.
            let collected = TimelineDelegation.collectedRunIDs(node.call)
            if !collected.isEmpty, node.status == .running {
                DelegatedAgentsWaiting(runIDs: collected)
                DelegatedAgentsCollectActions(runIDs: collected)
            }
            // The messages the agents sent each other (the owner sees every one).
            if !collected.isEmpty {
                DelegatedAgentMessagesView(runIDs: collected)
            }

            if let reviewPlan {
                Button(action: reviewPlan) {
                    HStack(spacing: 6) {
                        Icon(.list, size: 12, weight: .medium)
                        Text(verbatim: TimelineCopy.reviewPlan)
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.fg1)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Theme.neutralFill))
                    .overlay(RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
                .help(TimelineCopy.reviewPlanHelp)
                .accessibilityIdentifier("timeline.reviewPlan")
            }

            if expanded {
                TimelineToolDetails(call: node.call)
                    .padding(.top, 2)
                    .transition(.riseIn())
            }
        }
        .motionAnimation(Motion.rise, value: expanded)
    }

    private var verb: String {
        node.status == .running ? node.presentation.runningVerb : node.presentation.verb
    }

    @ViewBuilder
    private var durationView: some View {
        switch node.status {
        case .running:
            if let start = node.startedAt { TimelineLiveTimer(start: start) }
        case .failed:
            Text(verbatim: TimelineCopy.failed)
        case .stopped:
            Text(verbatim: TimelineCopy.stopped)
        case .done, .waiting:
            if let duration = node.duration { Text(verbatim: TimelineFormat.seconds(duration)) }
        }
    }

    private var meta: String {
        switch node.status {
        case .running: return node.liveDetail
        case .waiting: return TimelineCopy.waitingForApproval
        case .stopped: return TimelineCopy.stoppedCancelled
        case .failed:
            return TimelineFormat.display(TimelineFormat.resultLine(node.call.error, failed: true), limit: 160)
        case .done:
            if let used = TimelinePastChats.usedLine(node.call) { return used }
            if !TimelineDelegation.showsResultLine(node.call) { return "" }
            return TimelineFormat.display(TimelineFormat.resultLine(node.call.result, failed: false), limit: 120)
        }
    }

    private var accessibilityText: String {
        let status: String = {
            switch node.status {
            case .running: return "running"
            case .done: return "done"
            case .failed: return "failed"
            case .stopped: return "stopped"
            case .waiting: return "waiting for you"
            }
        }()
        var parts = ["Step \(stepIndex)", "\(verb) \(node.presentation.target)", status]
        if let duration = node.duration { parts.append("\(Int(duration.rounded())) seconds") }
        return parts.joined(separator: ", ")
    }
}

/// The expanded card: the call's arguments, its output, and its error.
struct TimelineToolDetails: View {
    let call: ToolCall

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(rows, id: \.0) { key, value in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: key)
                        .foregroundStyle(Theme.fg2)
                        .frame(width: 64, alignment: .leading)
                    Text(verbatim: value)
                        .foregroundStyle(Theme.fg1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .font(.system(size: 12))
            }
            if let output = call.result, !output.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(verbatim: TimelineFormat.block(output))
                        .font(.system(size: 11.5).monospaced())
                        .foregroundStyle(Theme.fg1)
                        .textSelection(.enabled)
                        .fixedSize()
                        .padding(EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10))
                }
                .background(RoundedRectangle(cornerRadius: 7).fill(Theme.fg1.tint(6)))
            }
            if let error = call.error, !error.isEmpty {
                Text(verbatim: TimelineFormat.display(error, limit: 400))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.fg2)
            }
        }
        .padding(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.cardBackground))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(Theme.depthSurfaceStroke, lineWidth: Theme.Size.hairline))
        .themeShadow(.surface)
    }

    private var rows: [(String, String)] {
        call.arguments
            .filter { !$0.key.hasPrefix("approval_") }
            .sorted { $0.key < $1.key }
            .map { key, value in
                let text: String
                if case .string(let s) = value { text = s } else { text = value.displayValue }
                return (key.replacingOccurrences(of: "_", with: " ").capitalized,
                        TimelineFormat.display(text, limit: 200))
            }
    }
}

/// The reply: the existing `ResponseBubble` (markdown, styles, plan clarification,
/// document links) in its `.timeline` presentation: the text only (400 14 pt on a 1.5
/// line, padding-top 2), with no chat chrome. The rail and node are the timeline's.
struct TimelineTextContent: View {
    let row: MessageRowModel?
    var representedShellCallIDs: Set<UUID> = []

    var body: some View {
        if let row {
            ResponseBubble(row: row, animate: row.isStreaming, presentation: Self.presentation,
                           representedShellCallIDs: representedShellCallIDs)
            // Session 6: the live usage meter under the reply while it streams.
            if row.isStreaming, let requestID = UsageMeterStore.shared.foregroundRequestID {
                UsageMeterLine(entry: UsageMeterStore.shared.request(requestID))
            }
        }
    }

    static let presentation: ResponseBubblePresentation = .timeline
}

struct TimelineEventContent: View {
    let text: String

    var body: some View {
        Text(verbatim: TimelineFormat.display(text, limit: 300))
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Theme.fg2)
            .padding(.vertical, 3)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
    }
}

/// The approval row (TimelinePanelv2 anatomy `isApprovalPending` / `isApprovalDone`).
///
/// The timeline draws the node and the "Waiting for your approval" headline; T05's card sits
/// under it in its `.bare` style (card only), so the node and headline are drawn once
/// (Q-01-1). Once the owner answers, the row becomes the approval-done row ("Approved once ·
/// <title> · after 0:06") and the card draws nothing.
struct TimelineApprovalContent: View {
    let request: ApprovalCardModel.Request
    let since: Date?
    let responder: (any ApprovalResponding)?
    /// "Edit in Settings › Without Asking" after Always Allow (T05 → T11 deep link).
    var editInSettings: (@MainActor (String) -> Void)?
    var position: TimelineRailPosition = .single
    var bottomPadding: CGFloat = 4
    /// The app's one model per approval (shared with the full window and the plan window).
    var registry: ApprovalCardRegistry = .shared

    var body: some View {
        if let responder {
            TimelineApprovalLiveRow(
                model: registry.model(for: request, responder: responder),
                request: request, since: since, editInSettings: editInSettings,
                position: position, bottomPadding: bottomPadding, registry: registry)
        } else {
            TimelineRowLayout(look: TimelineNodeLook(.approvalPending(request: request, since: since)),
                              position: position, bottomPadding: bottomPadding) {
                TimelineApprovalWaitingHeadline(since: since)
            }
        }
    }
}

/// "Waiting for your approval" · how long it has waited (display only; the host owns the
/// timeout, C3). With no host deadline the row also says the card denies itself (C16): the
/// `.bare` card under it shows the host's countdown only when one is sent.
struct TimelineApprovalWaitingHeadline: View {
    let since: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: TimelineCopy.waitingForApproval)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.fg1)
                    .lineLimit(1)
                    .layoutPriority(1)
                Spacer(minLength: 0)
                if let since {
                    TimelineLiveTimer(start: since, minutes: true)
                        .font(.system(size: 11).monospacedDigit().monospaced())
                        .foregroundStyle(Theme.fg2)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .padding(.vertical, 3)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The live approval row over the shared `ApprovalCardModel`.
struct TimelineApprovalLiveRow: View {
    @ObservedObject var model: ApprovalCardModel
    let request: ApprovalCardModel.Request
    let since: Date?
    var editInSettings: (@MainActor (String) -> Void)?
    let position: TimelineRailPosition
    let bottomPadding: CGFloat
    let registry: ApprovalCardRegistry

    var body: some View {
        let presentation = ApprovalCardPresentation(model: model)
        TimelineRowLayout(look: look(presentation), position: position, bottomPadding: bottomPadding) {
            VStack(alignment: .leading, spacing: 4) {
                if presentation.isOpen {
                    TimelineApprovalWaitingHeadline(since: since)
                } else {
                    doneRow(presentation)
                }
                // Owner approval: answered here through the one model for this approval_id
                // (the same model the full window and the plan window show). `.bare`: the card
                // only, under the timeline's own node and headline. Only the newest pending
                // card binds Esc = Deny (C19).
                ApprovalCardHost(
                    model: model,
                    style: .bare,
                    escapeTriggersDeny: registry.escapeTriggersDeny(for: request.approvalId),
                    onEditInSettings: editInSettings.map { open in { ruleID in open(ruleID) } },
                    registry: registry
                )
                .id(request.approvalId)
                .padding(.top, presentation.isOpen ? 2 : 0)
            }
        }
    }

    private func look(_ presentation: ApprovalCardPresentation) -> TimelineNodeLook {
        if let decision = presentation.decision { return .approvalDone(decision) }
        return TimelineNodeLook(.approvalPending(request: request, since: since))
    }

    /// `isApprovalDone`: 600 label, the action in `fg-2` (one line), "after m:ss" in mono.
    /// The card's one-line result note and "Edit in Settings" follow it.
    private func doneRow(_ presentation: ApprovalCardPresentation) -> some View {
        let waited = presentation.timer(remaining: nil).text
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: presentation.headline)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.fg1)
                    .lineLimit(1)
                    .fixedSize()
                Text(verbatim: presentation.title)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.fg2)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !waited.isEmpty {
                    Text(verbatim: waited)
                        .font(.system(size: 11).monospacedDigit().monospaced())
                        .foregroundStyle(Theme.fg2)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .padding(.vertical, 3)
            .accessibilityElement(children: .combine)
            Text(verbatim: presentation.closedNote)
                .font(ApprovalCardMetrics.Fonts.closedNote)
                .foregroundStyle(Theme.fg2)
                .fixedSize(horizontal: false, vertical: true)
            if let ruleID = presentation.settingsRuleID, let editInSettings {
                Button(ApprovalCardCopy.editInSettings) { editInSettings(ruleID) }
                    .buttonStyle(.plain)
                    .font(ApprovalCardMetrics.Fonts.link)
                    .foregroundStyle(ApprovalRiskColors.link)
                    .padding(.top, 2)
            }
        }
    }
}

struct TimelineEndDoneContent: View {
    let duration: TimeInterval?
    var usage: ResultUsage? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let duration {
                Text(verbatim: TimelineCopy.finishedIn(duration))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.fg1)
                    .padding(.vertical, 3)
            }
            if let line = usage?.timelineLine {
                Text(verbatim: line).font(.system(size: 11)).foregroundStyle(Theme.fg2)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Observing here updates only the end of the run when its receipt arrives after completion.
struct TimelineReceiptSlot: View {
    let runRowID: UUID?
    let lookup: @MainActor (UUID?) -> TaskReceipt?
    @ObservedObject var center = ReceiptCenter.shared

    var body: some View {
        if let receipt = lookup(runRowID) {
            ReceiptView(receipt: receipt, placement: .timelineEnd, journal: center.journal,
                        actions: center.actions(for: receipt, placement: .timelineEnd))
                .padding(.top, 4)
        }
    }
}

struct TimelineEndNoteContent: View {
    let label: String
    let text: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: label)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.fg1)
                .padding(.vertical, 3)
            if let text {
                Text(verbatim: text)
                    .font(.system(size: 14))
                    .lineSpacing(4)
                    .foregroundStyle(Theme.fg1)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct TimelineEndErrorContent: View {
    let message: String
    let connectionLost: Bool
    let prompt: String
    let environment: TimelineEnvironment

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: connectionLost ? TimelineCopy.connectionLost : TimelineCopy.failedLabel)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.fg1)
                .padding(.vertical, 3)

            VStack(alignment: .leading, spacing: 9) {
                if !message.isEmpty {
                    Text(verbatim: TimelineFormat.display(message, limit: 400))
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.fg2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !environment.partialAnswer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("The response above is incomplete.")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.fg2)
                }
                HStack(spacing: 6) {
                    Button {
                        if connectionLost { environment.reconnectAndRetry(prompt) } else { environment.runAgain(prompt) }
                    } label: {
                        HStack(spacing: 6) {
                            Icon(.refresh, size: 12, weight: .medium)
                            Text(verbatim: connectionLost ? TimelineCopy.reconnectAndRetry : TimelineCopy.runAgain)
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.onFill)
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Theme.accent))
                    }
                    .buttonStyle(.plain)
                    .disabled(prompt.isEmpty && !connectionLost)

                    if ProviderStop.isSpendCap(message) {   // Session 7: our own fixed URL only
                        Link(destination: ProviderStop.spendURL) {
                            Text(verbatim: ProviderStop.spendLinkTitle)
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .accessibilityIdentifier("timeline.providerSpendLink")
                    }

                    if !environment.partialAnswer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button("Continue answer") {
                            let draft = TimelineContinuation.prompt(original: prompt, partial: environment.partialAnswer)
                            if connectionLost { environment.reconnectAndRetry(draft) }
                            else { environment.runAgain(draft) }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .accessibilityIdentifier("timeline.continueAnswer")
                        .help("Prepare a continuation in the composer. Send it when ready.")
                    }

                    // The app's backend log (read only, `BackendLogView`).
                    if let showLog = environment.showLog {
                        Button { showLog() } label: {
                            Text(verbatim: TimelineCopy.showLog)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Theme.fg1)
                                .padding(.horizontal, 12)
                                .frame(height: 28)
                                .background(RoundedRectangle(cornerRadius: 7).fill(Theme.neutralFill))
                                .overlay(RoundedRectangle(cornerRadius: 7)
                                    .strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("timeline.showLog")
                    }
                }
            }
            .padding(EdgeInsets(top: 11, leading: 12, bottom: 11, trailing: 12))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.danger.tint(6)))
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.cardBackground))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Theme.danger.tint(45), lineWidth: 1))
        }
    }
}
