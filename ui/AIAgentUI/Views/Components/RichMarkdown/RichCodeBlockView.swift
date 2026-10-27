//
//  RichCodeBlockView.swift
//  AIAgentUI
//
//  A fenced code block in rich Markdown: highlighted, selectable, Copy, and for shell
//  languages Run (which starts an agent run, so the command meets the shell tool's rules).
//

import SwiftUI
#if os(macOS)
import AppKit
#endif

struct RichCodeBlockView: View {
    let language: String
    let code: String
    let closed: Bool
    @State private var copied = false
    @State private var started = false
    @ReducedMotion private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            HStack(spacing: Theme.Spacing.s) {
                Text(verbatim: language.isEmpty ? "code" : language)
                    .font(Theme.Fonts.capsLabel).foregroundStyle(Theme.fg3)
                Spacer(minLength: 0)
                if closed {
                    if CodeBlockActions.canRun(language: language) {
                        Button { run() } label: {
                            Label(started ? "Started" : "Run", systemImage: IconKey.play.systemName)
                        }
                        .buttonStyle(SmallNeutralButtonStyle())
                        .help("Start an agent run that runs this in the shell (it still asks before anything risky)")
                    }
                    Button { copy() } label: {
                        Label(copied ? "Copied" : "Copy", systemImage: IconKey.copy.systemName)
                    }
                    .buttonStyle(SmallNeutralButtonStyle())
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                Text(SyntaxHighlighter.highlighted(code, language: language))
                    .font(Theme.Fonts.mono).foregroundStyle(Theme.fg1)
                    .fixedSize(horizontal: true, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .padding(Theme.Spacing.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.insetFill, in: RoundedRectangle(cornerRadius: Theme.Radius.group, style: .continuous))
        .animation(reduceMotion ? nil : Motion.hover, value: copied)
    }

    private func copy() {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code, forType: .string)
        #endif
        copied = true
        Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
    }

    private func run() {
        let task = CodeBlockActions.runTask(language: language, code: code)
        started = true
        Task { @MainActor in
            #if os(macOS)
            RunBoardWindowController.shared.show()
            #endif
            try? await RunStore.shared.startRun(task: task)
        }
    }
}

/// A Mermaid diagram (drawn natively from Task 16 on); its source until then.
struct RichDiagramView: View {
    let source: String

    var body: some View {
        RichCodeBlockView(language: "mermaid", code: source, closed: true)
    }
}
