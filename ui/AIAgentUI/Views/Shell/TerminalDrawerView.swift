//
//  TerminalDrawerView.swift
//  AIAgentUI
//
//  The bottom drawer for the shell tool: what is running, its streaming output,
//  how each run ended, and the background jobs. Thin on purpose: every decision
//  lives in `ShellState`.
//
//  - Opens when a run starts, and the owner can collapse it.
//  - The command and the output are drawn with visible escapes for control,
//    invisible and bidi characters (see `ShellRun.displayCommand`).
//  - History is collapsed by default.
//  - Respects Reduce Motion: no slide, no animated disclosure, no spinner.
//
//  It observes only `ShellState`, so MainContentAreaView does not re-render
//  while a command streams.
//

import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct TerminalDrawerView: View {
    @ObservedObject var state: ShellState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Set by the window that hosts the Terminal tab (T13); the drawer then offers to open it.
    @Environment(\.openTerminalPanel) private var openTerminalPanel

    /// Tallest the open drawer's scrolling body gets.
    static let maxBodyHeight: CGFloat = 220
    /// Shortest it is squeezed to.
    static let minBodyHeight: CGFloat = 120
    /// Share of the available height the body may take.
    static let maxBodyShare: CGFloat = 0.4
    /// Tallest a single run's output box grows before it scrolls.
    static let outputMaxHeight: CGFloat = 100

    /// At most 40% of the height the chat area has (and never above `maxBodyHeight`), but
    /// never below `minBodyHeight`, so it stays usable in a small panel.
    static func bodyHeight(forAvailable available: CGFloat) -> CGFloat {
        min(maxBodyHeight, max(minBodyHeight, available * maxBodyShare))
    }

    /// The height of the area the drawer shares with the chat (set by MainContentAreaView).
    var availableHeight: CGFloat = 600

    var body: some View {
        if state.hasActivity {
            VStack(spacing: 0) {
                Divider()
                header
                if state.isDrawerOpen {
                    drawerBody
                        .transition(reduceMotion ? .identity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .background(Color.primary.opacity(0.03))
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: state.isDrawerOpen)
            .transaction { transaction in
                if reduceMotion { transaction.animation = nil }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Terminal")
            .accessibilityIdentifier("terminal.drawer")
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 0) {
            headerToggle
            if let openTerminalPanel {
                // The full Terminal tab (T06 `TerminalPanelView`), placed by T13's window.
                Button { openTerminalPanel() } label: {
                    Icon(.open, size: 11, weight: .semibold)
                        .foregroundStyle(Theme.fg2)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open Terminal Panel")
                .accessibilityLabel("Open Terminal Panel")
                .accessibilityIdentifier("terminal.openPanel")
                .padding(.trailing, ThemeConstants.spacingS)
            }
        }
    }

    private var headerToggle: some View {
        Button {
            state.isDrawerOpen.toggle()
        } label: {
            HStack(spacing: ThemeConstants.spacingS) {
                Image(systemName: "terminal")
                    .foregroundColor(.textSecondary)
                Text("Terminal")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.textPrimary)
                Text(verbatim: headerSummary)
                    .font(.caption)
                    .foregroundColor(.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: state.isDrawerOpen ? "chevron.down" : "chevron.up")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(.textTertiary)
            }
            .padding(.horizontal, ThemeConstants.spacingM)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(state.isDrawerOpen ? "Collapse terminal" : "Expand terminal")
        .accessibilityValue(headerSummary)
        .accessibilityIdentifier("terminal.toggle")
    }

    private var headerSummary: String {
        let running = state.runs.filter(\.isRunning).count
        var parts: [String] = []
        if running > 0 {
            parts.append(running == 1 ? "1 running" : "\(running) running")
        } else if let last = state.runs.last {
            parts.append(last.statusSummary)
        }
        if !state.jobs.isEmpty {
            parts.append(state.jobs.count == 1 ? "1 background job" : "\(state.jobs.count) background jobs")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Body

    private var drawerBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ThemeConstants.spacingS) {
                ForEach(state.currentRuns) { run in
                    TerminalRunView(
                        run: run,
                        isStopping: state.isStopping(run.id),
                        isStalled: state.isStopStalled(run.id),
                        canStop: state.canStop,
                        compact: false,
                        reduceMotion: reduceMotion,
                        onStop: { state.requestStop(runId: run.id) })
                }
                if !state.jobs.isEmpty { jobsSection }
                if !state.historyRuns.isEmpty { historySection }
            }
            .padding(ThemeConstants.spacingS)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.visible)
        .frame(height: Self.bodyHeight(forAvailable: availableHeight))
    }

    private var jobsSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Background jobs")
                .font(.caption.weight(.semibold))
                .foregroundColor(.textSecondary)
            ForEach(state.jobs) { job in
                HStack(spacing: ThemeConstants.spacingS) {
                    Text(verbatim: job.displayCommand)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    TerminalStopButton(
                        isStopping: state.isStopping(job.runId),
                        isStalled: state.isStopStalled(job.runId),
                        canStop: state.canStop,
                        identifier: "terminal.jobStop.\(job.runId)",
                        onStop: { state.requestStop(runId: job.runId) })
                }
                .environment(\.layoutDirection, .leftToRight)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(ThemeConstants.spacingS)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)))
        .accessibilityIdentifier("terminal.jobs")
    }

    private var historySection: some View {
        DisclosureGroup(isExpanded: $state.isHistoryExpanded) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(state.historyRuns) { run in
                    TerminalHistoryRow(run: run, reduceMotion: reduceMotion)
                }
            }
            .padding(.top, 4)
        } label: {
            Text("History (\(state.historyRuns.count))")
                .font(.caption.weight(.semibold))
                .foregroundColor(.textSecondary)
        }
        .accessibilityIdentifier("terminal.history")
    }
}

// MARK: - Opening the Terminal tab

private struct OpenTerminalPanelKey: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable () -> Void)? = nil
}

extension EnvironmentValues {
    /// Opens the full window's Terminal tab. Nil (the default) hides the drawer's button.
    var openTerminalPanel: (@MainActor @Sendable () -> Void)? {
        get { self[OpenTerminalPanelKey.self] }
        set { self[OpenTerminalPanelKey.self] = newValue }
    }
}

// MARK: - One run

/// A run: the command, its output, how it ended, and Stop while it runs.
struct TerminalRunView: View {
    let run: ShellRun
    let isStopping: Bool
    let isStalled: Bool
    let canStop: Bool
    let compact: Bool
    let reduceMotion: Bool
    let onStop: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: ThemeConstants.spacingS) {
                Text(verbatim: "$")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundColor(.textTertiary)
                Text(verbatim: run.displayCommand)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(.textPrimary)
                    .lineLimit(compact ? 1 : 6)
                    .truncationMode(.tail)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if run.isRunning {
                    TerminalStopButton(
                        isStopping: isStopping,
                        isStalled: isStalled,
                        canStop: canStop,
                        identifier: "terminal.stop.\(run.id)",
                        onStop: onStop)
                }
            }
            // Layout direction only fixes the box's own flow; the visible escapes in
            // `displayCommand` are what neutralise bidi controls inside the text.
            .environment(\.layoutDirection, .leftToRight)

            if !run.output.isEmpty || run.notShownBytes > 0 {
                TerminalOutputView(run: run, reduceMotion: reduceMotion)
            }

            HStack(spacing: 6) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 6, height: 6)
                Text(verbatim: isStopping && run.isRunning ? "Stopping…" : run.statusSummary)
                    .font(.caption)
                    .foregroundColor(.textSecondary)
                if run.background {
                    Text("background")
                        .font(.caption2)
                        .foregroundColor(.textTertiary)
                }
                Spacer(minLength: 0)
                if !run.output.isEmpty {
                    Button("Copy output") {
                        // Sanitised off the main actor (a huge output must not stall the UI), then
                        // put on the pasteboard back here. Only the sanitised text is ever copied.
                        let output = run.output
                        Task {
                            let text = await ShellCopyText.sanitizedOffMain(output)
                            Self.copy(text)
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.caption2)
                    .foregroundColor(.textTertiary)
                    .help("Copies the captured output as plain text: terminal escape sequences and control characters are removed, and invisible or direction-changing characters are shown as ⟨U+XXXX⟩")
                    .accessibilityHint("Copies the output as plain text, without terminal escape sequences")
                    .accessibilityIdentifier("terminal.copy.\(run.id)")
                }
            }
        }
        .padding(ThemeConstants.spacingS)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Command \(run.displayCommand), \(run.statusSummary)")
        .accessibilityIdentifier("terminal.run.\(run.id)")
    }

    private var statusColor: Color {
        guard case .finished(let outcome) = run.phase else { return .info }
        if outcome.refused != nil || outcome.timedOut { return .warning }
        if outcome.stopped { return .textTertiary }
        return outcome.exitCode == 0 ? .success : .danger
    }

    private static func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}

/// The streaming output box. Follows new output while the run is going.
private struct TerminalOutputView: View {
    let run: ShellRun
    let reduceMotion: Bool

    private static let endAnchor = "terminal.output.end"

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    // The text was prepared as it arrived (ShellDisplayBuffer): drawing it
                    // costs a layout, not a scan.
                    if let notice = run.earlierHiddenNotice { line(notice, color: .textTertiary) }
                    line(run.displayTail, color: .textPrimary)
                    if let notice = run.droppedNotice { line(notice, color: .textTertiary) }
                    Color.clear.frame(height: 0).id(Self.endAnchor)
                }
                .padding(6)
            }
            .scrollIndicators(.visible)
            .frame(maxHeight: TerminalDrawerView.outputMaxHeight)
            .fixedSize(horizontal: false, vertical: true)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.06)))
            .environment(\.layoutDirection, .leftToRight)
            .onAppear { proxy.scrollTo(Self.endAnchor, anchor: .bottom) }
            .onChange(of: run.outputBytes) { _, _ in
                guard run.isRunning else { return }
                if reduceMotion {
                    proxy.scrollTo(Self.endAnchor, anchor: .bottom)
                } else {
                    withAnimation(.linear(duration: 0.1)) {
                        proxy.scrollTo(Self.endAnchor, anchor: .bottom)
                    }
                }
            }
        }
        .accessibilityIdentifier("terminal.output.\(run.id)")
    }

    @ViewBuilder
    private func line(_ text: String, color: Color) -> some View {
        if !text.isEmpty {
            Text(verbatim: text)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(color)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A finished run in History: one line, open it to see its output.
private struct TerminalHistoryRow: View {
    let run: ShellRun
    let reduceMotion: Bool
    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                isExpanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(.textTertiary)
                        .frame(width: 10)
                    Text(verbatim: run.displayCommand)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(verbatim: run.statusSummary)
                        .font(.caption2)
                        .foregroundColor(.textSecondary)
                        .lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .environment(\.layoutDirection, .leftToRight)
            .accessibilityLabel("Command \(run.displayCommand), \(run.statusSummary)")
            .accessibilityHint(isExpanded ? "Hide output" : "Show output")
            .accessibilityIdentifier("terminal.history.row.\(run.id)")

            if isExpanded {
                TerminalRunView(run: run, isStopping: false, isStalled: false, canStop: false,
                                compact: false, reduceMotion: reduceMotion, onStop: {})
            }
        }
    }
}

/// Stop. A disabled "Stopping…" once the stop has been sent, "Stop again" if it went unanswered.
private struct TerminalStopButton: View {
    let isStopping: Bool
    let isStalled: Bool
    let canStop: Bool
    let identifier: String
    let onStop: () -> Void

    private var title: String {
        if isStopping { return "Stopping…" }
        return isStalled ? "Stop again" : "Stop"
    }

    var body: some View {
        Button(action: onStop) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.textPrimary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.08)))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.18)))
                .contentShape(RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .disabled(isStopping || !canStop)
        .opacity(isStopping || !canStop ? 0.55 : 1)
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier)
    }
}
