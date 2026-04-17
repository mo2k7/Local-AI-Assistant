//
//  SiriToolResultCard.swift
//  AIAgentUI
//
//  Compact tool execution status indicator for the Siri snippet.
//

#if os(iOS)

import SwiftUI

struct SiriToolResultCard: View {

    let toolName: String
    let status: String
    let isActive: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: iconName)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(iconColor)
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 2) {
                Text(displayName)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(status)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if isActive {
                ProgressView()
                    .controlSize(.mini)
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(.green)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var displayName: String {
        switch toolName {
        case "ai_agent":           return "AI Agent"
        case "search_files":       return "File Search"
        case "read_document":      return "Document Reader"
        case "browse_web":         return "Web Browser"
        case "manage_notes":       return "Notes"
        case "generate_image":     return "Image Generator"
        case "open_item":          return "Open Item"
        case "read_screen":        return "Screen Reader"
        case "create_directory":   return "Create Folder"
        case "grant_folder_access": return "Folder Access"
        default:                   return toolName
        }
    }

    private var iconName: String {
        switch toolName {
        case "ai_agent":           return "brain.head.profile"
        case "search_files":       return "doc.text.magnifyingglass"
        case "read_document":      return "doc.richtext"
        case "browse_web":         return "globe"
        case "manage_notes":       return "note.text"
        case "generate_image":     return "photo.artframe"
        case "open_item":          return "arrow.up.forward.app"
        case "read_screen":        return "camera.viewfinder"
        case "create_directory":   return "folder.badge.plus"
        case "grant_folder_access": return "folder"
        default:                   return "gearshape"
        }
    }

    private var iconColor: Color {
        switch toolName {
        case "ai_agent":           return .blue
        case "search_files":       return .blue
        case "read_document":      return .orange
        case "browse_web":         return .cyan
        case "manage_notes":       return .yellow
        case "generate_image":     return .purple
        case "open_item":          return .green
        case "read_screen":        return .pink
        case "create_directory":   return .mint
        case "grant_folder_access": return .teal
        default:                   return .gray
        }
    }
}

#endif
