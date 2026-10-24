//
//  TerminalCommandBlock.swift
//  AIAgentUI
//
//  Redesign T06: one command in full (TerminalPanel.anatomy `it.isBlock`): status icon,
//  `$ command`, folder and time, result pill, duration, Stop while it runs, Copy /
//  Re-run… / Open in Terminal once it has ended, the inline approval card while it
//  waits, and the output.
//
//  The output is `ShellRun.displayOutput` (the drawer's display path). It streams with
//  no animation. The command and the output are laid out left-to-right whatever the
//  locale; the visible escapes in the text are what neutralise bidi controls.
//

import SwiftUI

enum TerminalPanelMetrics {
    static let headerHeight: CGFloat = 52
    static let filterBarHeight: CGFloat = 38
    static let footerHeight: CGFloat = 28
    static let sidebarWidth: CGFloat = 296
    static let searchWidth: CGFloat = 220
    static let approvalMaxWidth: CGFloat = 540
    static let blockRadius: CGFloat = 10
    /// Search highlight: `--warning` at 40%.
    static let highlightPercent: Double = 40

    enum Fonts {
        static let title = Font.system(size: 14, weight: .semibold)
        static let subtitle = Font.system(size: 11.5, weight: .medium)
        static let search = Font.system(size: 12.5, weight: .regular)
        static let chip = Font.system(size: 12, weight: .semibold)
        static let chipCount = Font.system(size: 11, weight: .medium, design: .monospaced)
        static let hint = Font.system(size: 11.5, weight: .regular)
        static let sideSection = Font.system(size: 10, weight: .semibold)
        static let sideSectionNote = Font.system(size: 11, weight: .medium)
        static let sideToggle = Font.system(size: 12, weight: .semibold)
        static let sideToggleNote = Font.system(size: 11, weight: .regular)
        static let sideCommand = Font.system(size: 12, weight: .medium, design: .monospaced)
        static let sideLine2 = Font.system(size: 11, weight: .regular)
        static let followButton = Font.system(size: 12, weight: .semibold)
        static let blockCommand = Font.system(size: 13, weight: .medium, design: .monospaced)
        static let blockMeta = Font.system(size: 11.5, weight: .regular)
        static let pill = Font.system(size: 10.5, weight: .semibold)
        static let duration = Font.system(size: 11, weight: .regular, design: .monospaced).monospacedDigit()
        static let stop = Font.system(size: 11.5, weight: .semibold)
        static let action = Font.system(size: 11.5, weight: .medium)
        static let note = Font.system(size: 11.5, weight: .medium)
        static let output = Font.system(size: 12, weight: .regular, design: .monospaced)
        static let noOutput = Font.system(size: 11.5, weight: .regular)
        static let empty = Font.system(size: 12.5, weight: .regular)
        static let footer = Font.system(size: 11, weight: .regular)
        static let footerShell = Font.system(size: 11, weight: .regular, design: .monospaced)
        static let toast = Font.system(size: 12.5, weight: .medium)
        static let jump = Font.system(size: 12, weight: .semibold)
    }
}

// MARK: - Status styling (logic `ST`)

struct TerminalStatusStyle {
    let tone: Color
    let edge: Color
    let pillBackground: Color
    let pillForeground: Color

    init(_ status: TerminalCommandStatus) {
        switch status {
        case .running:
            tone = Theme.statusToolCall
            edge = Theme.statusToolCall.tint(45)
            pillBackground = Theme.statusToolCall.tint(13)
            pillForeground = Theme.ink(\.statusToolCall)
        case .waiting:
            tone = Theme.ink(\.warning, share: 0.62)
            edge = Theme.warning.tint(55)
            pillBackground = Theme.warning.tint(15)
            pillForeground = Theme.ink(\.warning, share: 0.62)
        case .succeeded:
            tone = Theme.success
            edge = Theme.depthSurfaceStroke
            pillBackground = Theme.success.tint(14)
            pillForeground = Theme.ink(\.success)
        case .failed:
            tone = Theme.danger
            edge = Theme.danger.tint(35)
            pillBackground = Theme.danger.tint(13)
            pillForeground = Theme.ink(\.danger)
        case .denied, .stopped, .ended:
            tone = Theme.fg2
            edge = Theme.depthSurfaceStroke
            pillBackground = Theme.fg1.tint(7)
            pillForeground = Theme.fg2
        }
    }
}

/// The status glyph: spinner while running, else the result icon.
struct TerminalStatusIcon: View {
    let status: TerminalCommandStatus
    var frame: CGFloat = 16

    var body: some View {
        Group {
            switch status {
            case .running: TerminalSpinner()
            case .waiting: Icon(.hand, size: 13, weight: .semibold)
            case .succeeded: Icon(.check, size: 12, weight: .semibold)
            case .failed: Icon(.x, size: 12, weight: .semibold)
            case .stopped: Icon(.stop, size: 11, weight: .semibold)
            case .denied: Icon(.ban, size: 12, weight: .semibold)
            case .ended: Icon(.dot, size: 6, weight: .semibold)
            }
        }
        .foregroundStyle(TerminalStatusStyle(status).tone)
        .frame(width: frame, height: frame)
    }
}

/// The running row's ring: 12 pt, 1.6 pt stroke, turns every 0.8 s; still under Reduce Motion.
struct TerminalSpinner: View {
    @ReducedMotion private var reduceMotion
    @State private var turning = false

    var body: some View {
        ZStack {
            Circle().stroke(Theme.statusToolCall.tint(25), lineWidth: 1.6)
            Circle().trim(from: 0, to: 0.25)
                .stroke(Theme.statusToolCall, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
        }
        .frame(width: 12, height: 12)
        .rotationEffect(.degrees(turning && !reduceMotion ? 360 : 0))
        .animation(Motion.loop(.linear(duration: Motion.spinnerPeriod).repeatForever(autoreverses: false),
                               reduceMotion: reduceMotion), value: turning)
        .onAppear { turning = true }
        .accessibilityHidden(true)
    }
}

/// The blinking block cursor after live output (static under Reduce Motion).
private struct TerminalCursor: View {
    @ReducedMotion private var reduceMotion

    var body: some View {
        let block = Rectangle().fill(Theme.fg2).frame(width: 7, height: 14)
        if reduceMotion {
            block
        } else {
            PhaseAnimator([1.0, 0.0]) { phase in
                block.opacity(phase)
            } animation: { _ in .linear(duration: 0).delay(0.5) }
        }
    }
}

// MARK: - Highlighted text

enum TerminalHighlight {
    /// `text` with every search match on a `--warning` 40% background.
    static func attributed(_ text: String, query: String, color: Color? = nil) -> AttributedString {
        var result = AttributedString()
        for segment in TerminalSearch.segments(text, query: query) {
            var piece = AttributedString(segment.text)
            if let color { piece.foregroundColor = color }
            if segment.highlighted { piece.backgroundColor = Theme.warning.tint(TerminalPanelMetrics.highlightPercent) }
            result.append(piece)
        }
        return result
    }

    /// The output, coloured per line (`TerminalLineTone`) with search matches highlighted.
    /// Consecutive lines of one tone share a run, so a long log stays cheap to build.
    static func output(_ text: String, query: String) -> AttributedString {
        var result = AttributedString()
        var chunk = ""
        var chunkTone: TerminalLineTone?
        func flush() {
            guard let tone = chunkTone, !chunk.isEmpty else { return }
            result.append(attributed(chunk, query: query, color: color(for: tone)))
            chunk = ""
        }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.last == "" { lines.removeLast() }
        for (index, line) in lines.enumerated() {
            let tone = TerminalLineTone.classify(line)
            if tone != chunkTone {
                flush()
                chunkTone = tone
            }
            chunk += line
            if index < lines.count - 1 { chunk += "\n" }
        }
        flush()
        return result
    }

    static func color(for tone: TerminalLineTone) -> Color {
        switch tone {
        case .plain: return Theme.fg1
        case .error: return Theme.ink(\.danger)
        case .success: return Theme.ink(\.success)
        case .notice: return Theme.fg2
        }
    }
}

// MARK: - The block

struct TerminalCommandBlock: View {
    let item: TerminalCommandItem
    let now: Date
    let query: String
    /// A Stop applies (running, or a background job the engine still holds).
    let stoppable: Bool
    let isStopping: Bool
    let isStalled: Bool
    /// A stop handler is wired (`ShellState.canStop`).
    let canStop: Bool
    /// The pending T0 card this waiting row answers, and where its answer goes.
    let approval: ApprovalCardModel.Request?
    let approvalResponder: (any ApprovalResponding)?
    var onStop: () -> Void = {}
    var onCopy: () -> Void = {}
    var onCopyOutput: (() -> Void)?
    var onOpen: () -> Void = {}

    @ReducedMotion private var reduceMotion

    private var style: TerminalStatusStyle { TerminalStatusStyle(item.status) }
    private var text: TerminalStatusText { TerminalStatusText(item, now: now) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: TerminalPanelMetrics.blockRadius, style: .continuous)
        let content = VStack(alignment: .leading, spacing: 0) {
            head
            if item.status == .waiting { approvalSlot }
            if let note = item.refusal { noteRow(note) }
            if !item.output.isEmpty {
                output
            } else if item.status != .waiting {
                noOutput
            }
        }
        .background(shape.fill(Theme.cardBackground))
        .clipShape(shape)
        .overlay(shape.strokeBorder(style.edge, lineWidth: 1))
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Command \(item.displayCommand), \(text.pill)")
        .accessibilityIdentifier("terminal.panel.block.\(item.id)")

        if item.isLive {
            content.themeShadow(.surface)
        } else {
            content
        }
    }

    // MARK: Head

    private var head: some View {
        HStack(alignment: .top, spacing: 10) {
            TerminalStatusIcon(status: item.status, frame: 18)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(commandLine)
                    .font(TerminalPanelMetrics.Fonts.blockCommand)
                    .lineSpacing(2.7)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: meta)
                    .font(TerminalPanelMetrics.Fonts.blockMeta)
                    .foregroundStyle(Theme.fg2)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: text.pill)
                .font(TerminalPanelMetrics.Fonts.pill)
                .foregroundStyle(style.pillForeground)
                .padding(.vertical, 4)
                .padding(.horizontal, 7)
                .background(Capsule().fill(style.pillBackground))
                .fixedSize()
                .padding(.top, 1)
            Text(verbatim: text.duration)
                .font(TerminalPanelMetrics.Fonts.duration)
                .foregroundStyle(Theme.fg2)
                .frame(minWidth: 38, alignment: .trailing)
                .fixedSize()
                .padding(.top, 4)
            if stoppable {
                TerminalPanelStopButton(
                    isStopping: isStopping, isStalled: isStalled, canStop: canStop,
                    identifier: "terminal.panel.stop.\(item.id)", action: onStop)
            }
            if !item.isLive { actions }
        }
        .padding(EdgeInsets(top: 9, leading: 12, bottom: 9, trailing: 10))
    }

    private var commandLine: AttributedString {
        var dollar = AttributedString("$ ")
        dollar.foregroundColor = Theme.fg2
        return dollar + TerminalHighlight.attributed(item.displayCommand, query: query, color: Theme.fg1)
    }

    /// "~/Code/ledger · 09:58:17". STUB(T06): the plan step label ("Step 3 · Clear stale
    /// build artifacts") needs step events — BACKEND.md R7.
    private var meta: String {
        var parts: [String] = []
        let folder = TerminalFormat.folder(item.cwd)
        if !folder.isEmpty { parts.append(folder) }
        if item.background { parts.append("background") }
        parts.append(TerminalFormat.clock(item.startedAt))
        return parts.joined(separator: " · ")
    }

    private var actions: some View {
        HStack(spacing: 2) {
            TerminalActionButton(icon: .copy, iconSize: 11, title: TerminalPanelCopy.copy,
                                 help: TerminalPanelCopy.copyHelp, identifier: "terminal.panel.copy.\(item.id)",
                                 action: onCopy)
            // STUB(T06): no re-run IPC — BACKEND.md R8 (`shell.rerun`). Disabled; it never runs anything.
            TerminalActionButton(icon: .rerun, iconSize: 11, title: TerminalPanelCopy.rerun,
                                 help: TerminalPanelCopy.rerunUnavailableHelp,
                                 identifier: "terminal.panel.rerun.\(item.id)", isEnabled: false, action: {})
            // C23: opens Terminal.app itself and copies `cd -- '<folder>'`; never passes the path on.
            // Pure string check only: nothing touches the file system to draw this button.
            let offered = TerminalCdLine.make(cwd: item.cwd) != nil
            TerminalActionButton(icon: .open, iconSize: 12, title: nil,
                                 help: offered || item.cwd.isEmpty ? TerminalPanelCopy.openHelp
                                     : TerminalPanelCopy.openRefusedHelp,
                                 identifier: "terminal.panel.open.\(item.id)",
                                 isEnabled: offered, action: onOpen)
        }
        .fixedSize()
    }

    // MARK: Approval

    @ViewBuilder
    private var approvalSlot: some View {
        if let approval, let approvalResponder {
            // The existing T0 card, as MessageListView hosts it: the one shared model for this
            // approval_id (`ApprovalCardRegistry`), so the timeline and this tab answer once
            // through the same `tool.confirm`. Only the newest pending card binds Esc (C19).
            HStack(spacing: 0) {
                ApprovalCardHost(
                    model: ApprovalCardRegistry.shared.model(for: approval, responder: approvalResponder),
                    style: .bare,
                    escapeTriggersDeny: ApprovalCardRegistry.shared.escapeTriggersDeny(for: approval.approvalId))
                    .id(approval.approvalId)
                    .frame(maxWidth: TerminalPanelMetrics.approvalMaxWidth, alignment: .leading)
                Spacer(minLength: 0)
            }
            .padding(EdgeInsets(top: 0, leading: 40, bottom: 12, trailing: 12))
        } else {
            noOutputRow(TerminalPanelCopy.waitingForApproval, cursor: false)
        }
    }

    // MARK: Note and output

    private func noteRow(_ note: String) -> some View {
        HStack(spacing: 6) {
            Icon(.ban, size: 11, weight: .semibold)
            Text(verbatim: note)
                .lineLimit(2)
        }
        .font(TerminalPanelMetrics.Fonts.note)
        .foregroundStyle(Theme.fg2)
        .padding(EdgeInsets(top: 0, leading: 40, bottom: 8, trailing: 12))
    }

    private var output: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(TerminalHighlight.output(item.output, query: query))
                .font(TerminalPanelMetrics.Fonts.output)
                .lineSpacing(4.9)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if item.status == .running { TerminalCursor() }
        }
        .padding(EdgeInsets(top: 8, leading: 40, bottom: 10, trailing: 12))
        .background(Theme.fg1.tint(3))
        .overlay(alignment: .top) { TerminalHairline() }
        .contextMenu {
            if let onCopyOutput {
                Button(TerminalPanelCopy.copyOutput, action: onCopyOutput)
            }
        }
        .accessibilityIdentifier("terminal.panel.output.\(item.id)")
    }

    private var noOutput: some View {
        noOutputRow(
            item.status == .denied ? TerminalPanelCopy.notRun
                : item.status == .running ? TerminalPanelCopy.waitingForOutput : TerminalPanelCopy.noOutput,
            cursor: item.status == .running)
    }

    private func noOutputRow(_ text: String, cursor: Bool) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: text)
            if cursor { TerminalCursor() }
        }
        .font(TerminalPanelMetrics.Fonts.noOutput)
        .foregroundStyle(Theme.fg2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(EdgeInsets(top: 7, leading: 40, bottom: 8, trailing: 12))
        .overlay(alignment: .top) { TerminalHairline() }
    }
}

// MARK: - Small pieces

struct TerminalHairline: View {
    var vertical = false

    var body: some View {
        Rectangle()
            .fill(Theme.glassStroke)
            .frame(width: vertical ? Theme.Size.hairline : nil, height: vertical ? nil : Theme.Size.hairline)
    }
}

/// Stop: "Stopping…" once sent (disabled), "Stop again" if it went unanswered (ShellState).
struct TerminalPanelStopButton: View {
    let isStopping: Bool
    let isStalled: Bool
    let canStop: Bool
    let identifier: String
    let action: () -> Void
    @State private var hovering = false

    private var title: String {
        if isStopping { return TerminalPanelCopy.stopping }
        return isStalled ? TerminalPanelCopy.stopAgain : TerminalPanelCopy.stop
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        let enabled = canStop && !isStopping
        Button(action: action) {
            HStack(spacing: 5) {
                Icon(.stop, size: 9, weight: .semibold)
                Text(verbatim: title)
            }
            .font(TerminalPanelMetrics.Fonts.stop)
            .foregroundStyle(Theme.fg1)
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(shape.fill(hovering && enabled ? Theme.fg1.tint(12) : Theme.fg1.tint(7)))
            .overlay(shape.strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.55)
        .keyboardShortcut("c", modifiers: .control)
        .onHover { hovering = $0 }
        .help(TerminalPanelCopy.stopHelp)
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier)
    }
}

/// Copy / Re-run… / Open: 24 pt, transparent, `fg-2` (hover fills 8% and turns `fg-1`).
struct TerminalActionButton: View {
    let icon: IconKey
    let iconSize: CGFloat
    let title: String?
    let help: String
    let identifier: String
    var isEnabled = true
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        Button(action: action) {
            HStack(spacing: 4) {
                Icon(icon, size: iconSize, weight: .semibold)
                if let title { Text(verbatim: title) }
            }
            .font(TerminalPanelMetrics.Fonts.action)
            .foregroundStyle(hovering && isEnabled ? Theme.fg1 : Theme.fg2)
            .padding(.horizontal, title == nil ? 0 : 7)
            .frame(width: title == nil ? 24 : nil, height: 24)
            .background(shape.fill(hovering && isEnabled ? Theme.fg1.tint(8) : Theme.clear))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.45)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(title ?? help)
        .accessibilityHint(help)
        .accessibilityIdentifier(identifier)
    }
}
