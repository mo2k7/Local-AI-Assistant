//
//  ReceiptSections.swift
//  AIAgentUI
//
//  T10 · Task receipt 1b. The pieces of the receipt card (reference/Receipt.anatomy.md,
//  variant b): outcome band, problems, the tab contents (Changes, Commands, Approvals,
//  Created, Usage), the action bar with Undo All confirm and Share and Export, and the
//  confirmation line. Colors through `Theme`, icons through `Icon`, motion through `Motion`.
//

import SwiftUI

// MARK: - Static rendering

private struct ReceiptStaticRenderKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Lays scroll views out flat and draws text fields as text, so `ImageRenderer` (the
    /// visual self-check) can draw them. Never set in the app.
    var receiptRendersStatically: Bool {
        get { self[ReceiptStaticRenderKey.self] }
        set { self[ReceiptStaticRenderKey.self] = newValue }
    }
}

/// A vertical scroll view, or the plain content when rendering statically.
struct ReceiptScroll<Content: View>: View {
    var axis: Axis.Set = .vertical
    @ViewBuilder let content: () -> Content
    @Environment(\.receiptRendersStatically) private var renderStatically

    var body: some View {
        if renderStatically && axis == .horizontal {
            // Render-only: the tab pill's height (22 segment + 2 × 2 track), cut at the edge.
            Color.clear.frame(height: Theme.Size.segment + 4)
                .overlay(alignment: .leading) { content() }
                .clipped()
        } else if renderStatically {
            // Takes the space offered and hangs the content from the top (no scroll).
            Color.clear.overlay(alignment: .top) { content() }.clipped()
        } else {
            ScrollView(axis, showsIndicators: axis == .vertical, content: content)
        }
    }
}

// MARK: - Metrics

/// Band and body metrics that differ between the panel card and the window
/// (Receipt.logic.md `rc`).
struct ReceiptMetrics: Equatable, Sendable {
    let bandPadding: EdgeInsets
    let iconBox: CGFloat
    let iconSize: CGFloat
    let titleSize: CGFloat
    let sentenceSize: CGFloat
    let roundsAllBandCorners: Bool

    static let card = ReceiptMetrics(bandPadding: EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 10),
                                     iconBox: 30, iconSize: 15, titleSize: 14, sentenceSize: 13,
                                     roundsAllBandCorners: false)
    static let window = ReceiptMetrics(bandPadding: EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16),
                                       iconBox: 38, iconSize: 18, titleSize: 20, sentenceSize: 15,
                                       roundsAllBandCorners: true)
}

/// Line spacing that turns SwiftUI's default line height into a CSS `line-height`.
private func cssLineSpacing(size: CGFloat, lineHeight: CGFloat) -> CGFloat {
    max(0, size * lineHeight - size * 1.19)
}

// MARK: - Band

struct ReceiptBand: View {
    let model: ReceiptModel
    let metrics: ReceiptMetrics
    var openWindow: (@MainActor () -> Void)?
    @ReducedMotion private var reduceMotion

    var body: some View {
        let style = model.style
        HStack(spacing: 10) {
            ZStack {
                Circle().fill(style.tone.tint(16))
                Icon(style.icon, size: metrics.iconSize, weight: .semibold)
                    .foregroundStyle(style.tone)
            }
            .frame(width: metrics.iconBox, height: metrics.iconBox)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    titleBlock.frame(minWidth: 120, maxWidth: .infinity, alignment: .leading)
                    timestamp
                }
                VStack(alignment: .leading, spacing: 4) {
                    titleBlock
                    timestamp
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let openWindow {
                Button(action: openWindow) {
                    Icon(.win, size: 13)
                        .foregroundStyle(Theme.fg1)
                        .frame(width: 26, height: 26)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.neutralFillSmall))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open in Window")
                .accessibilityLabel("Open in Window")
            }
        }
        .padding(metrics.bandPadding)
        .background(bandShape.fill(style.tone.tint(9)))
        .animation(Motion.resolved(Motion.crossFade, reduceMotion: reduceMotion), value: model.receipt.outcome)
        .accessibilityElement(children: .contain)
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(model.style.caps)
                .font(.system(size: 10.5, weight: .bold))
                .tracking(0.5)
                .foregroundStyle(model.style.ink)
                .contentTransition(.opacity)
            Text(verbatim: model.receipt.title)
                .font(.system(size: metrics.titleSize, weight: .semibold))
                .tracking(-0.2)
                .foregroundStyle(Theme.fg1)
                .lineLimit(2)
                .help(model.receipt.title)
                .accessibilityAddTraits(.isHeader)
        }
    }

    @ViewBuilder private var timestamp: some View {
        if !model.whenLine.isEmpty {
            Text(model.whenLine)
                .font(.system(size: 11.5, weight: .medium).monospaced())
                .foregroundStyle(Theme.fg2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var bandShape: UnevenRoundedRectangle {
        let r = Theme.Radius.card
        return UnevenRoundedRectangle(topLeadingRadius: r,
                                      bottomLeadingRadius: metrics.roundsAllBandCorners ? r : 0,
                                      bottomTrailingRadius: metrics.roundsAllBandCorners ? r : 0,
                                      topTrailingRadius: r, style: .continuous)
    }
}

// MARK: - Sentence and problems

struct ReceiptSentence: View {
    let model: ReceiptModel
    let size: CGFloat
    /// Card / window: `fg-1` at 1.45. Notification: `fg-2` at 1.4 (anatomy:47).
    var color: Color = Theme.fg1
    var lineHeight: CGFloat = 1.45
    @ReducedMotion private var reduceMotion

    var body: some View {
        Text(model.receipt.sentence)
            .font(.system(size: size, weight: .medium))
            .lineSpacing(cssLineSpacing(size: size, lineHeight: lineHeight))
            .foregroundStyle(color)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentTransition(.opacity)
            .animation(Motion.resolved(Motion.crossFade, reduceMotion: reduceMotion), value: model.receipt.sentence)
            .accessibilityAddTraits(.isSummaryElement)
    }
}

struct ReceiptProblemRow: View {
    let problem: Problem

    var body: some View {
        let style = ReceiptProblemStyle(kind: problem.kind)
        HStack(alignment: .top, spacing: 9) {
            Icon(style.icon, size: 14)
                .foregroundStyle(style.tone)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(problem.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.fg1)
                Text(problem.text)
                    .font(.system(size: 12, weight: .medium))
                    .lineSpacing(cssLineSpacing(size: 12, lineHeight: 1.4))
                    .foregroundStyle(Theme.fg2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(EdgeInsets(top: 9, leading: 11, bottom: 9, trailing: 11))
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(style.tone.tint(10)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Problem: \(problem.title). \(problem.text)")
    }
}

// MARK: - Tabs

struct ReceiptTabs: View {
    @Bindable var model: ReceiptModel

    var body: some View {
        let tabs = model.tabs
        // Receipt.anatomy.md 452–460: 26 pt tabs (radius 6 in an 8 pt track) that fill the
        // row (flex: 1 0 auto), each with a quieter count. overflow-x: auto — when the card is
        // too narrow for their natural width, the pill scrolls.
        ViewThatFits(in: .horizontal) {
            pill(tabs)
            ReceiptScroll(axis: .horizontal) { pill(tabs).fixedSize() }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func pill(_ tabs: [(section: ReceiptSection, title: String, count: String?)]) -> some View {
        SegmentedPill(selection: Binding(get: { model.visibleTab }, set: { model.tab = $0 }),
                      segments: tabs.map { .init($0.section, title: $0.title, badge: $0.count) },
                      metrics: .tall,
                      fillsWidth: true)
    }
}

struct ReceiptTabContent: View {
    @Bindable var model: ReceiptModel
    let actions: ReceiptActions
    @ReducedMotion private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            let receipt = model.receipt
            let section = model.visibleTab
            let limit = receipt.detailLimitText(for: section)
            if let limit {
                Text(limit)
                    .font(.caption)
                    .foregroundStyle(Theme.fg2)
            }
            switch section {
            case .changes:
                if limit == nil || !receipt.operations.isEmpty { ReceiptChangesList(model: model) }
            case .commands:
                if limit == nil || !receipt.commands.isEmpty {
                    ReceiptCommandsList(commands: receipt.commands, openInTerminal: actions.openInTerminal)
                }
            case .approvals:
                if limit == nil || !receipt.approvals.isEmpty {
                    ReceiptApprovalsList(approvals: receipt.approvals, clock: model.clock)
                }
            case .created: ReceiptCreatedList(items: model.receipt.created, detail: model.createdDetail, open: actions.openCreated)
            case .usage: ReceiptUsageGrid(rows: model.usageRows)
            }
        }
        .id(model.visibleTab)
        .transition(.opacity.animation(reduceMotion ? nil : .easeOut(duration: Motion.fastDuration)))
    }
}

// MARK: Grouped container

private struct ReceiptGroupBox<Content: View>: View {
    var radius: CGFloat = Theme.Radius.group
    @ViewBuilder let content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        VStack(alignment: .leading, spacing: 0, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(Theme.inputBackground))
            .clipShape(shape)
            .overlay(shape.strokeBorder(Theme.depthSurfaceStroke, lineWidth: Theme.Size.hairline))
    }
}

private struct RowDivider: View {
    var body: some View {
        Rectangle().fill(Theme.depthSurfaceStroke).frame(height: Theme.Size.hairline)
    }
}

// MARK: Changes

struct ReceiptChangesList: View {
    @Bindable var model: ReceiptModel

    var body: some View {
        let groups = model.groups
        VStack(alignment: .leading, spacing: 8) {
            if let reason = model.sharedCantUndoReason {
                HStack(spacing: 6) {
                    Icon(.noUndo, size: 11)
                    Text("Can't undo: \(reason)")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(Theme.fg2)
                .accessibilityElement(children: .combine)
            }
            if groups.isEmpty {
                Text("No files were changed.")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.fg2)
            }
            ForEach(groups) { group in
                ReceiptChangeGroupView(model: model, group: group)
            }
        }
    }
}

struct ReceiptChangeGroupView: View {
    @Bindable var model: ReceiptModel
    let group: ReceiptChangeGroup

    var body: some View {
        let expanded = model.expandedGroups.contains(group.id)
        ReceiptGroupBox {
            header
            ForEach(group.shownRows(expanded: expanded)) { row in
                RowDivider()
                ReceiptFileRow(row: row) { await model.undo([row.operation]) }
            }
            if group.hasMore {
                RowDivider()
                Button {
                    if expanded { model.expandedGroups.remove(group.id) } else { model.expandedGroups.insert(group.id) }
                } label: {
                    Text(group.moreLabel(expanded: expanded))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .padding(.leading, 34)
                        .padding(.trailing, 10)
                        .frame(maxWidth: .infinity, minHeight: 28, maxHeight: 28, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Icon(group.icon, size: 15)
                .foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 3) {
                Text(group.label)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.fg1)
                    .lineLimit(1)
                Text(verbatim: group.path)
                    .font(.system(size: 11, weight: .medium).monospaced())
                    .foregroundStyle(Theme.fg2)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(group.path)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(group.meta)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.fg2)
                .multilineTextAlignment(.trailing)
                .fixedSize()
                .layoutPriority(1)
            if group.showsGroupUndo {
                Button {
                    Task { await model.undo(group.undoable) }
                } label: {
                    HStack(spacing: 5) {
                        Icon(.undo, size: 11)
                        Text(group.groupUndoLabel)
                    }
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Theme.fg1)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.neutralFillSmall))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
                    .contentShape(Rectangle())
                    .fixedSize()
                }
                .buttonStyle(.plain)
                .disabled(model.isUndoing)
                .accessibilityLabel("Undo \(group.undoable.count) in \(group.label)")
            }
        }
        .padding(EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(group.label), \(group.path), \(group.meta)")
    }
}

struct ReceiptFileRow: View {
    let row: ReceiptChangeRow
    let undo: @MainActor () async -> Void

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: row.name)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(row.isUndone ? Theme.fg2 : Theme.fg1)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(row.operation.destination)
                if let note = row.note {
                    HStack(spacing: 5) {
                        switch row.noteTone {
                        case .warn: Icon(.warn, size: 11)
                        case .undo: Icon(.undo, size: 11)
                        case .muted: EmptyView()
                        }
                        Text(note).lineLimit(2).help(note)
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(noteColor)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(EdgeInsets(top: 6, leading: 34, bottom: 6, trailing: 10))
        .frame(minHeight: 34)
        .contextMenu {
            if !row.operation.source.isEmpty && row.operation.source != row.operation.destination {
                Button("Copy Source Path") { ReceiptPasteboard.copy(row.operation.source) }
            }
            if !row.operation.destination.isEmpty {
                Button("Copy Destination Path") { ReceiptPasteboard.copy(row.operation.destination) }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityActions {
            if case .undo(let title) = row.trailing {
                Button(title) { Task { await undo() } }
            }
        }
    }

    private var noteColor: Color {
        switch row.noteTone {
        case .warn: return Theme.ink(\.warning)
        case .muted: return Theme.fg2
        case .undo: return Theme.ink(\.primaryBlue)
        }
    }

    @ViewBuilder private var trailing: some View {
        switch row.trailing {
        case .none:
            EmptyView()
        case .undo(let title):
            Button {
                Task { await undo() }
            } label: {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.fg1)
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
                    .contentShape(Rectangle())
                    .fixedSize()
            }
            .buttonStyle(.plain)
        case .cantUndo(let reason):
            Text("Can't undo")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.fg2)
                .fixedSize()
                .help(reason)
        }
    }

    private var accessibilityText: String {
        var parts = [row.name]
        if let note = row.note { parts.append(note) }
        if case .cantUndo(let reason) = row.trailing { parts.append("Can't undo: \(reason)") }
        return parts.joined(separator: ", ")
    }
}

// MARK: Commands

struct ReceiptCommandsList: View {
    let commands: [CommandRecord]
    var openInTerminal: (@MainActor (String) -> Void)?
    @ObservedObject private var shell = ShellState.shared

    var body: some View {
        if commands.isEmpty {
            Text("No commands ran.")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.fg2)
        } else {
            ReceiptGroupBox {
                ForEach(Array(commands.enumerated()), id: \.element.id) { index, command in
                    if index > 0 { RowDivider() }
                    HStack {
                        ReceiptCommandRow(command: command)
                        if let openInTerminal, let id = command.runID {
                            let available = shell.runs.contains { $0.id == id }
                            Button {
                                openInTerminal(id)
                            } label: {
                                Icon(.ext, size: 13)
                                    .frame(width: 28, height: 28)
                            }
                            .buttonStyle(.borderless)
                            .disabled(!available)
                            .help(available ? "Open this command in Terminal" : "Output is no longer in Terminal.")
                            .accessibilityLabel("Open \(command.command) in Terminal")
                            .padding(.trailing, 6)
                        }
                    }
                }
            }
        }
    }
}

struct ReceiptCommandRow: View {
    let command: CommandRecord

    var body: some View {
        let line = ReceiptCommandLine(command)
        HStack(alignment: .top, spacing: 10) {
            Icon(.term, size: 13)
                .foregroundStyle(Theme.fg2)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 5) {
                Text(command.command)
                    .font(.system(size: 11.5, weight: .medium).monospaced())
                    .lineSpacing(cssLineSpacing(size: 11.5, lineHeight: 1.4))
                    .foregroundStyle(Theme.fg1)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                HStack(spacing: 6) {
                    Circle().fill(line.tone.color).frame(width: 6, height: 6)
                    Text(line.meta)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(line.usesInk ? line.tone.ink : Theme.fg2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Command \(command.command), \(line.meta)")
    }
}

// MARK: Approvals

struct ReceiptApprovalsList: View {
    let approvals: [ApprovalRecord]
    let clock: ReceiptClock

    var body: some View {
        if approvals.isEmpty {
            Text("Nothing needed your approval.")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.fg2)
        } else {
            ReceiptGroupBox {
                ForEach(Array(approvals.enumerated()), id: \.element.id) { index, approval in
                    if index > 0 { RowDivider() }
                    ReceiptApprovalRow(approval: approval, clock: clock)
                }
            }
        }
    }
}

struct ReceiptApprovalRow: View {
    let approval: ApprovalRecord
    let clock: ReceiptClock

    var body: some View {
        let line = ReceiptApprovalLine(approval)
        let risk = RiskStyle(approval.risk)
        let badge = HStack(spacing: 4) {
            Icon(.shield, size: 10, weight: .semibold)
            Text(line.riskLabel)
                .font(.system(size: 10, weight: .bold))
                .tracking(0.4)
        }
        .foregroundStyle(risk.ink)
        .padding(.horizontal, 7)
        .frame(height: 20)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(risk.color.tint(14)))
        .fixedSize()
        let what = Text(approval.what)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Theme.fg1)
            .fixedSize(horizontal: false, vertical: true)
        let result = HStack(spacing: 5) {
            Icon(line.icon, size: 12)
            Text("\(line.result) · \(clock.time(approval.at))")
        }
        .font(.system(size: 11.5, weight: .semibold))
        .foregroundStyle(line.allowed ? Theme.ink(\.success) : Theme.ink(\.warning))
        .fixedSize()

        // flex-wrap: one line when it fits, otherwise the result wraps under.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                badge
                what.frame(minWidth: 150, maxWidth: .infinity, alignment: .leading)
                result
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    badge
                    what.frame(maxWidth: .infinity, alignment: .leading)
                }
                result
            }
        }
        .padding(EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(risk.label): \(approval.what). \(line.result) at \(clock.time(approval.at))")
    }
}

// MARK: Created

struct ReceiptCreatedList: View {
    let items: [CreatedItem]
    let detail: (CreatedItem) -> String
    var open: (@MainActor (CreatedItem) -> Void)?

    var body: some View {
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
            let shape = RoundedRectangle(cornerRadius: Theme.Radius.group, style: .continuous)
            HStack(spacing: 10) {
                Icon(item.kind == .folder ? .folder : item.kind == .file ? .file : .note, size: 15)
                    .foregroundStyle(Theme.warning)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.fg1)
                    Text("\(item.location) · \(detail(item))")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.fg2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let open {
                    Button("Open") { open(item) }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .disabled(!item.hasOpenDestination)
                        .help(item.hasOpenDestination ? "Open \(item.name)" : "This receipt has no link to the note.")
                        .accessibilityLabel("Open \(item.name)")
                }
            }
            .padding(EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10))
            .background(shape.fill(Theme.inputBackground))
            .overlay(shape.strokeBorder(Theme.depthSurfaceStroke, lineWidth: Theme.Size.hairline))
            .accessibilityElement(children: .contain)
        }
    }
}

// MARK: Usage

struct ReceiptUsageGrid: View {
    let rows: [ReceiptUsageRow]

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.group, style: .continuous)
        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 7) {
            ForEach(rows) { row in
                GridRow {
                    Text(row.key)
                        .foregroundStyle(Theme.fg2)
                    Text(row.value)
                        .monospacedDigit()
                        .foregroundStyle(Theme.fg1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .font(.system(size: 12, weight: .medium))
        .padding(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(Theme.inputBackground))
        .overlay(shape.strokeBorder(Theme.depthSurfaceStroke, lineWidth: Theme.Size.hairline))
    }
}

// MARK: - Buttons

/// A 28 pt neutral action (equal width in its row; `flex: 1 1 0`). Never keyboard
/// focusable and never a default button.
struct ReceiptActionButton: View {
    let title: String
    var icon: IconKey?
    var isEnabled = true
    var help: String?
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon { Icon(icon, size: 13) }
                Text(title).lineLimit(1)
            }
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity)
            .frame(height: Theme.Size.button)
        }
        .buttonStyle(EqualRowButtonStyle())
        .focusable(false)
        .disabled(!isEnabled)
        .help(help ?? "")
    }
}

// MARK: - Action bar

struct ReceiptActionBar: View {
    @Bindable var model: ReceiptModel
    let actions: ReceiptActions
    @ReducedMotion private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.isConfirmingUndoAll {
                ReceiptUndoConfirm(model: model)
                    .transition(.riseIn())
            } else {
                // flex-wrap: one row when every label fits, otherwise Share and Export wraps.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        primaryButtons
                        shareButton
                    }
                    VStack(spacing: 8) {
                        HStack(spacing: 8) { primaryButtons }
                        shareButton
                    }
                }
                .zIndex(1)
            }
            if let flash = model.flash {
                ReceiptFlashLine(text: flash)
            }
        }
        .padding(.top, 12)
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.glassStroke).frame(height: Theme.Size.hairline)
        }
        .animation(Motion.resolved(Motion.rise, reduceMotion: reduceMotion), value: model.isConfirmingUndoAll)
        .zIndex(3)
    }

    @ViewBuilder private var primaryButtons: some View {
        if let way = model.wayForward, model.receipt.outcome != .succeeded, actions.wayForward != nil {
            ReceiptActionButton(title: way.label, icon: way.icon) {
                model.perform(way, with: actions.wayForward)
            }
        }
        if model.receipt.outcome != .undone {
            undoAllButton
        }
    }

    private var undoAllButton: some View {
        ReceiptActionButton(title: "Undo All", icon: .undo, isEnabled: !model.undoable.isEmpty && !model.isUndoing,
                            help: model.undoable.isEmpty ? model.sharedCantUndoReason : nil) {
            model.isShareMenuOpen = false
            model.isConfirmingUndoAll = true
        }
    }

    private var shareButton: some View {
        ReceiptActionButton(title: "Share and Export", icon: .share) {
            model.isShareMenuOpen.toggle()
        }
        .overlay(alignment: .topTrailing) {
            if model.isShareMenuOpen {
                ReceiptShareMenu(model: model, handler: actions.shareExport)
                    .alignmentGuide(.top) { d in d[.bottom] + 6 }
                    .transition(.riseIn())
            }
        }
    }
}

struct ReceiptShareMenu: View {
    let model: ReceiptModel
    let handler: (@MainActor (ReceiptShareKind, ReceiptExportText) async -> String?)?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.popover, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(ReceiptShareKind.allCases, id: \.self) { kind in
                ReceiptMenuItem(kind: kind, isEnabled: kind == .copySummary || handler != nil) {
                    Task { await model.share(kind, handler: handler) }
                }
            }
        }
        .padding(5)
        .frame(width: 210)
        .background {
            ZStack {
                shape.fill(.regularMaterial)
                shape.fill(Theme.inputBackground)
            }
        }
        .overlay(shape.strokeBorder(Theme.depthFloatingStroke, lineWidth: Theme.Size.hairline))
        .themeShadow(.floating)
        .onExitCommand { model.isShareMenuOpen = false }
    }
}

private struct ReceiptMenuItem: View {
    let kind: ReceiptShareKind
    let isEnabled: Bool
    let action: @MainActor () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Icon(kind.icon, size: 13).foregroundStyle(Theme.fg2)
                Text(kind.label)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Theme.fg1)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 28, maxHeight: 28, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(hovering && isEnabled ? Theme.hoverBackground : Theme.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.45)
        .onHover { hovering = $0 }
        .animation(Motion.hover, value: hovering)
    }
}

struct ReceiptUndoConfirm: View {
    let model: ReceiptModel
    var escapeCancels = true

    /// Cancel and Undo {n}: equal buttons, no default, Esc = Cancel, not keyboard focusable.
    static func items(count: Int,
                      cancel: @escaping @MainActor () -> Void,
                      confirm: @escaping @MainActor () -> Void) -> [EqualButtonRow.Item] {
        [
            .init(id: "cancel", title: "Cancel", role: .deny, action: cancel),
            .init(id: "undo", title: ReceiptUndoCopy.confirmButton(count), icon: .undo,
                  isEnabled: count > 0, action: confirm),
        ]
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.group, style: .continuous)
        VStack(alignment: .leading, spacing: 8) {
            if model.isUndoing {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).scaleEffect(0.8).frame(width: 13, height: 13)
                    Text(ReceiptUndoCopy.busy(model.undoingCount))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.fg1)
                }
                .accessibilityElement(children: .combine)
            } else {
                Text(model.confirmTitle)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.fg1)
                Text(model.confirmBody)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineSpacing(cssLineSpacing(size: 11.5, lineHeight: 1.4))
                    .foregroundStyle(Theme.fg2)
                    .fixedSize(horizontal: false, vertical: true)
                EqualButtonRow(Self.items(count: model.undoable.count,
                                          cancel: { model.isConfirmingUndoAll = false },
                                          confirm: { Task { await model.undoAll() } }),
                               spacing: 8, escapeTriggersDeny: escapeCancels)
            }
        }
        .padding(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(Theme.accent.tint(8)))
        .overlay(shape.strokeBorder(Theme.accent.tint(24), lineWidth: Theme.Size.hairline))
        .accessibilityElement(children: .contain)
    }
}

struct ReceiptFlashLine: View {
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            Icon(.ok, size: 13)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(Theme.fg2)
        .transition(.riseIn())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }
}
