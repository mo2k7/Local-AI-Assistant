//
//  SiriDocumentPreview.swift
//  AIAgentUI
//
//  Lightweight document preview card for the Siri snippet.
//  Display-only — tap opens the document in the main app via deep link.
//

#if os(iOS)

import SwiftUI

/// Compact document preview card for the Siri snippet.
/// Uses system colors and simple layout for a clean look.
struct SiriDocumentPreview: View {

    let document: DocumentInfo

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: fileIcon)
                .font(.system(size: 20))
                .foregroundStyle(iconColor)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 2) {
                Text(document.title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(fileTypeLabel)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Text("Open")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.blue)
        }
        .padding(12)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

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
        case "pdf": return .red
        case "doc", "docx": return .blue
        case "xls", "xlsx": return .green
        case "jpg", "jpeg", "png", "heic": return .purple
        case "swift": return .orange
        default: return .gray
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
