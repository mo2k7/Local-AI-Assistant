//
//  SiriToolResultCard.swift
//  AIAgentUI
//
//  Compact tool execution status indicator for the Siri snippet.
//  Design-system pass: Agent Y (2026-04-17) — adopts BlueTheme tokens
//  and a `StatusPill`-shaped trailing chip so the active/complete state
//  reads as the same visual vocabulary as the header pill.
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
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(iconColor)
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 2) {
                Text(displayName)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.textPrimary)
                Text(status)
                    .font(.system(size: 12))
                    .foregroundColor(.textSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if isActive {
                StatusPill(kind: .tool, label: "Running")
            } else {
                StatusPill(kind: .complete, label: "Done")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusMedium, style: .continuous)
                .fill(Color.primaryBlue.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusMedium, style: .continuous)
                .stroke(Color.glassStroke.opacity(0.6), lineWidth: 0.5)
        )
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

    /// Icon tint — mapped through `BlueTheme` semantic colors rather
    /// than raw `Color.red/.green/...` so the tool card stays on the
    /// tokenised palette.
    private var iconColor: Color {
        switch toolName {
        case "ai_agent":           return Color.primaryBlue
        case "search_files":       return Color.primaryBlue
        case "read_document":      return Color.warning
        case "browse_web":         return Color.secondaryBlue
        case "manage_notes":       return Color.info
        case "generate_image":     return Color.statusToolCall
        case "open_item":          return Color.success
        case "read_screen":        return Color.info
        case "create_directory":   return Color.success
        case "grant_folder_access": return Color.primaryBlue
        default:                   return Color.textSecondary
        }
    }
}

#endif
