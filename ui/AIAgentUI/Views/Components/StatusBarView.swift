//
//  StatusBarView.swift
//  AIAgentUI
//
//  Pixel-close port of `ui_kits/macos-panel/StatusBar.jsx`.
//
//  Spec:
//    - Hairline top border 0.5pt rgba(60,60,67,0.08).
//    - 6pt vertical × 14pt horizontal padding.
//    - Fill rgba(246,246,248,0.6) — light frosted.
//    - 6pt connection dot (green when connected, gray when offline).
//    - Memory icon + label · "·" · verbosity (text, fg-2) · model (mono,
//      fg-3, right-aligned).
//    - Caption-2 font throughout.
//

import SwiftUI

/// Bottom status-bar strip shown inside the floating panel. Surfaces the
/// developer-facing memory / verbosity / model readout.
struct StatusBarView: View {

    let isConnected: Bool
    let memoryLabel: String
    let verbosityLabel: String
    let modelLabel: String
    var onTapMemory: (() -> Void)? = nil
    var onTapVerbosity: (() -> Void)? = nil
    var onTapModel: (() -> Void)? = nil

    init(
        isConnected: Bool,
        memoryLabel: String,
        verbosityLabel: String,
        modelLabel: String,
        onTapMemory: (() -> Void)? = nil,
        onTapVerbosity: (() -> Void)? = nil,
        onTapModel: (() -> Void)? = nil
    ) {
        self.isConnected = isConnected
        self.memoryLabel = memoryLabel
        self.verbosityLabel = verbosityLabel
        self.modelLabel = modelLabel
        self.onTapMemory = onTapMemory
        self.onTapVerbosity = onTapVerbosity
        self.onTapModel = onTapModel
    }

    var body: some View {
        HStack(spacing: 10) {
            // Connection dot
            Circle()
                .fill(isConnected ? Color.statusStreaming : Color.statusIdle)
                .frame(width: 6, height: 6)
                .accessibilityLabel(Text(isConnected ? "Connected" : "Offline"))

            // Memory
            tapRow(action: onTapMemory) {
                HStack(spacing: 4) {
                    Image(systemName: "memorychip")
                        .font(.system(size: 10))
                        .foregroundColor(.textSecondary)
                    Text(memoryLabel)
                        .font(.caption2)
                        .foregroundColor(.textSecondary)
                }
            }

            Text("·")
                .font(.caption2)
                .foregroundColor(.textTertiary)

            // Verbosity
            tapRow(action: onTapVerbosity) {
                Text(verbosityLabel)
                    .font(.caption2)
                    .foregroundColor(.textSecondary)
            }

            Spacer(minLength: 4)

            // Model (right-aligned, monospaced, fg-3)
            tapRow(action: onTapModel) {
                Text(modelLabel)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundColor(.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color.black.opacity(0.02)
                .background(Color(white: 0.964).opacity(0.6))
        )
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.glassStroke.opacity(0.5))
                .frame(height: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Status bar. \(memoryLabel), \(verbosityLabel), model \(modelLabel)."))
    }

    @ViewBuilder
    private func tapRow<Content: View>(
        action: (() -> Void)?,
        @ViewBuilder content: () -> Content
    ) -> some View {
        if let action = action {
            Button(action: action) {
                content()
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            content()
        }
    }
}

// MARK: - Preview

#if DEBUG
struct StatusBarView_Previews: PreviewProvider {
    static var previews: some View {
        VStack(spacing: 0) {
            Spacer()
            StatusBarView(
                isConnected: true,
                memoryLabel: "Ephemeral",
                verbosityLabel: "Concise",
                modelLabel: "gemini-2.5-flash"
            )
            StatusBarView(
                isConnected: false,
                memoryLabel: "Persistent",
                verbosityLabel: "Detailed",
                modelLabel: "gemini-2.5-pro"
            )
        }
        .frame(width: 400, height: 200)
        .background(Color.panelBackground)
    }
}
#endif
