//
//  BackendLogView.swift
//  AIAgentUI
//
//  Redesign T13 (integration): "Show Log" on a failed run (T02's end card). The app keeps a
//  short in-memory log of what it asked the backend (`AppState.backendLogs`, the last 100
//  lines). This shows it read only, with Copy. It is not the audit log (C11): that stays in
//  the backend, encrypted and append-only, and the app has no viewer for it (BACKEND.md R12).
//

import SwiftUI

struct BackendLogView: View {
    let appState: AppState
    /// A snapshot taken when the log opens (the list is not observable).
    @State private var lines: [String] = []

    static let title = "Log"
    static let subtitle = "What this app asked the backend in this session. The audit log stays in the backend."
    static let empty = "Nothing logged yet in this session."

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: Self.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.fg1)
                    Text(verbatim: Self.subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.fg2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button("Copy") { copy() }
                    .buttonStyle(SmallNeutralButtonStyle())
                    .disabled(lines.isEmpty)
            }
            ScrollView {
                Text(verbatim: lines.isEmpty ? Self.empty : lines.map(ApprovalDisplayText.visible).joined(separator: "\n"))
                    .font(.system(size: 11).monospaced())
                    .foregroundStyle(lines.isEmpty ? Theme.fg2 : Theme.fg1)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .frame(minHeight: 160, maxHeight: 360)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.insetFill))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
        }
        .padding(16)
        .frame(minWidth: 280, idealWidth: 360, maxWidth: 560)
        .onAppear { lines = appState.backendLogs }
    }

    private func copy() {
        #if os(macOS)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(ShellCopyText.sanitized(lines.joined(separator: "\n")), forType: .string)
        #endif
    }
}
