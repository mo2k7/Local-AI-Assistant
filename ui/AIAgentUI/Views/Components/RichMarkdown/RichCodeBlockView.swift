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
    @State private var confirmingRun = false
    @ReducedMotion private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            HStack(spacing: Theme.Spacing.s) {
                Text(verbatim: language.isEmpty ? "code" : language)
                    .font(Theme.Fonts.capsLabel).foregroundStyle(Theme.fg3)
                Spacer(minLength: 0)
                if closed {
                    if CodeBlockActions.canRun(language: language) {
                        Button { confirmingRun = true } label: {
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
        .confirmationDialog("Start an agent run with this command?", isPresented: $confirmingRun) {
            Button("Start Run") { run() }
            Button("Cancel", role: .cancel) {}
        } message: {
            // Shown exactly, invisible characters made visible (the model wrote this text).
            Text(verbatim: ApprovalDisplayText.visible(CodeBlockActions.command(language: language, code: code)))
        }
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

/// A Mermaid diagram drawn natively, with Copy as Image and Copy Source; anything else
/// Mermaid can draw shows as its source.
struct RichDiagramView: View {
    let source: String
    @Environment(\.colorScheme) private var colorScheme
    @State private var copied: String?
    @ReducedMotion private var reduceMotion

    var body: some View {
        if let diagram = MermaidDiagram.parse(source) {
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                #if os(macOS)
                HStack(spacing: Theme.Spacing.s) {
                    Text(verbatim: "mermaid").font(Theme.Fonts.capsLabel).foregroundStyle(Theme.fg3)
                    Spacer(minLength: 0)
                    copyButton(DiagramImage.copyImageTitle,
                               help: "Copy the diagram as a picture, in this appearance") {
                        DiagramImage.copy(diagram, colorScheme: colorScheme)
                    }
                    copyButton(DiagramImage.copySourceTitle, help: "Copy the diagram's Mermaid text") {
                        NSPasteboard.general.clearContents()
                        return NSPasteboard.general.setString(source, forType: .string)
                    }
                }
                #endif
                MermaidDiagramDrawing(diagram: diagram)
            }
            .animation(reduceMotion ? nil : Motion.hover, value: copied)
        } else {
            RichCodeBlockView(language: "mermaid", code: source, closed: true)
        }
    }

    #if os(macOS)
    private func copyButton(_ title: String, help: String, action: @escaping () -> Bool) -> some View {
        Button {
            guard action() else { return }
            copied = title
            Task { try? await Task.sleep(for: .seconds(1.5)); if copied == title { copied = nil } }
        } label: {
            Label(copied == title ? DiagramImage.copiedTitle : title, systemImage: IconKey.copy.systemName)
        }
        .buttonStyle(SmallNeutralButtonStyle())
        .help(help)
    }
    #endif
}
