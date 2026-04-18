//
//  SiriDocumentPreview.swift
//  AIAgentUI
//
//  Compact document preview card for the Siri snippet.  Taps open the
//  document in the main app via `OpenDocumentInAppIntent`.
//
//  Design-system pass: Agent Y (2026-04-17).  This view is now the
//  canonical document row for the Siri snippet — the inline
//  `documentRow` that lived in `SiriAgentView` has been removed in
//  favor of this component so the same button-intent-wired label style
//  appears everywhere a document surfaces in a snippet.
//

#if os(iOS)

import SwiftUI
import AIAgentCore

/// Document preview card.  Wraps a `Button(intent:)` so taps inside
/// Siri's snippet host route through the app's `OpenDocumentInAppIntent`
/// (following the same pattern the follow-up buttons use in
/// `SiriAgentView`).
struct SiriDocumentPreview: View {

    let document: DocumentInfo

    var body: some View {
        Button(intent: OpenDocumentInAppIntent(filePath: document.path)) {
            label
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("siriDocumentPreview")
    }

    // MARK: - Label

    private var label: some View {
        HStack(spacing: 10) {
            Image(systemName: fileIcon)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(iconColor)
                .frame(width: 26)

            VStack(alignment: .leading, spacing: 2) {
                Text(document.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.textPrimary)
                    .lineLimit(1)

                Text(fileTypeLabel)
                    .font(.system(size: 12))
                    .foregroundColor(.textSecondary)
            }

            Spacer(minLength: 0)

            HStack(spacing: 4) {
                Text("Open")
                    .font(.system(size: 13, weight: .semibold))
                Image(systemName: "arrow.up.forward")
                    .font(.system(size: 10, weight: .bold))
            }
            .foregroundColor(Color.primaryBlue)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusMedium, style: .continuous)
                .fill(Color.primaryBlue.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusMedium, style: .continuous)
                .stroke(Color.primaryBlue.opacity(0.15), lineWidth: 0.5)
        )
    }

    // MARK: - File metadata

    private var fileExtension: String {
        URL(fileURLWithPath: document.path).pathExtension.lowercased()
    }

    private var fileIcon: String {
        switch fileExtension {
        case "pdf": return "doc.richtext.fill"
        case "doc", "docx": return "doc.fill"
        case "xls", "xlsx": return "tablecells.fill"
        case "txt", "md", "rtf": return "doc.plaintext.fill"
        case "jpg", "jpeg", "png", "heic": return "photo.fill"
        case "mp4", "mov": return "film.fill"
        case "swift", "py", "js": return "chevron.left.forwardslash.chevron.right"
        default: return "doc.fill"
        }
    }

    private var iconColor: Color {
        switch fileExtension {
        case "pdf": return Color.danger
        case "doc", "docx": return Color.primaryBlue
        case "xls", "xlsx": return Color.success
        case "jpg", "jpeg", "png", "heic": return Color.info
        case "swift": return Color.warning
        default: return Color.textSecondary
        }
    }

    private var fileTypeLabel: String {
        switch fileExtension {
        case "pdf": return "PDF"
        case "doc", "docx": return "Word"
        case "xls", "xlsx": return "Spreadsheet"
        case "txt": return "Text"
        case "md": return "Markdown"
        case "jpg", "jpeg": return "Image"
        case "png": return "Image"
        case "swift": return "Swift"
        case "py": return "Python"
        default: return fileExtension.isEmpty ? "File" : fileExtension.uppercased()
        }
    }
}

#endif
