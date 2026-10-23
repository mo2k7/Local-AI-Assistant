//
//  ToolAllowlistSettingsView.swift
//  AIAgentUI
//
//  Settings UI for per-tool allowlist (Phase 2 P2.5).
//
//  See `docs/superpowers/specs/2026-04-16-siri-intents-design.md`
//  §A.2 P2.5.
//
//  Lets the user toggle individual tools on/off. The
//  ``ToolAllowlistStore`` owns persistence; this view is a thin
//  SwiftUI binding surface. Tools are grouped by their default tier
//  (spec §7.2) so users can see at a glance which tools are merely
//  read-only vs destructive.
//
//  ### Wave 5 integration
//
//  Today these toggles persist but have no runtime effect — Wave 5
//  wires the `DefaultToolAllowlistChecker` into `PermissionBroker`,
//  at which point a disabled tool short-circuits with the exact
//  user-facing reason returned by the checker.
//

#if os(iOS)

import SwiftUI
import AIAgentCore

@available(iOS 17.0, *)
struct ToolAllowlistSettingsView: View {

    /// Live store the toggles bind against. Injected so previews + E2E
    /// tests can point at a throwaway instance.
    @Bindable private var store: ToolAllowlistStore

    @State private var confirmReset: Bool = false

    /// When set, the list also shows the shell commands the owner chose
    /// "Always allow" for, each with a Revoke button.
    private let shellAllowList: (any ShellAllowListing)?

    init(store: ToolAllowlistStore = .shared, shellAllowList: (any ShellAllowListing)? = nil) {
        self.store = store
        self.shellAllowList = shellAllowList
    }

    var body: some View {
        List {
            ForEach(ToolAllowlistSection.allSections, id: \.tier) { section in
                Section {
                    ForEach(section.tools, id: \.tool) { entry in
                        ToolToggleRow(
                            tool: entry.tool,
                            displayName: entry.displayName,
                            subtitle: entry.subtitle,
                            isEnabled: Binding(
                                get: { store.allowlist.isEnabled(entry.tool) },
                                set: { newValue in
                                    if newValue {
                                        store.enable(entry.tool)
                                    } else {
                                        store.disable(entry.tool)
                                    }
                                }
                            )
                        )
                    }
                } header: {
                    HStack(spacing: ThemeConstants.spacingS) {
                        Circle()
                            .fill(section.tier.accentColor)
                            .frame(width: 8, height: 8)
                        Text(section.headerLabel)
                    }
                } footer: {
                    Text(section.footerLabel)
                        .font(.footnote)
                }
            }

            if let shellAllowList {
                Section {
                    ShellAllowListRows(service: shellAllowList)
                } header: {
                    Text("Always-allowed shell commands")
                } footer: {
                    Text("Each entry matches one exact command. Revoking asks again next time.")
                        .font(.footnote)
                }
            }

            Section {
                Button(role: .destructive) {
                    confirmReset = true
                } label: {
                    HStack {
                        Image(systemName: "arrow.counterclockwise")
                        Text("Reset to defaults")
                    }
                }
                .accessibilityIdentifier("toolAllowlist.reset")
            } footer: {
                Text("Re-enables every tool. You can still deny specific calls at the Siri prompt.")
                    .font(.footnote)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Tool Access")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            "Reset tool access?",
            isPresented: $confirmReset,
            titleVisibility: .visible
        ) {
            Button("Reset", role: .destructive) { store.reset() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every tool will be re-enabled. This does not affect folder grants.")
        }
    }
}

// MARK: - Row

@available(iOS 17.0, *)
private struct ToolToggleRow: View {
    let tool: String
    let displayName: String
    let subtitle: String
    @Binding var isEnabled: Bool

    var body: some View {
        Toggle(isOn: $isEnabled) {
            VStack(alignment: .leading, spacing: 2) {
                Text(displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.textPrimary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(Color.textSecondary)
                    .lineLimit(2)
            }
        }
        .tint(.primaryBlue)
        .accessibilityIdentifier("toolAllowlist.\(tool)")
    }
}

// MARK: - Sectioning

/// Groups tools by their default spec tier for display. Not exposed
/// outside the view — the sectioning is a UI-only concern.
@available(iOS 17.0, *)
private struct ToolAllowlistSection {
    let tier: SecurityTier
    let headerLabel: String
    let footerLabel: String
    let tools: [ToolAllowlistEntry]

    static let allSections: [ToolAllowlistSection] = [
        ToolAllowlistSection(
            tier: .t0,
            headerLabel: "Read-only (T0)",
            footerLabel: "These tools read but never modify. Safe to leave on.",
            tools: [
                .init(tool: "search_files", displayName: "Search files",
                      subtitle: "Lets AI Agent find files in folders you've granted."),
                .init(tool: "read_document", displayName: "Read document",
                      subtitle: "Opens documents inside granted folders for analysis."),
                .init(tool: "browse_web", displayName: "Browse web",
                      subtitle: "Fetches pages from allowlisted domains."),
                .init(tool: "metadata", displayName: "Check file details",
                      subtitle: "Reads file size, type, and modified date — no content."),
                .init(tool: "plan_ops", displayName: "Plan operations",
                      subtitle: "Dry-runs a change plan without touching anything."),
                .init(tool: "planner", displayName: "Planner",
                      subtitle: "Thinks through a multi-step task before acting.")
            ]
        ),
        ToolAllowlistSection(
            tier: .t1,
            headerLabel: "Notice (T1)",
            footerLabel: "Shown as a banner while running. Non-blocking.",
            tools: [
                .init(tool: "gen_image", displayName: "Generate image",
                      subtitle: "Creates images in your Photos library.")
            ]
        ),
        ToolAllowlistSection(
            tier: .t2,
            headerLabel: "Confirm (T2)",
            footerLabel: "Requires [Allow] before running.",
            tools: [
                .init(tool: "open_item", displayName: "Open item",
                      subtitle: "Opens URLs, files, and apps."),
                .init(tool: "create_dir", displayName: "Create folder",
                      subtitle: "Creates new folders inside granted locations.")
            ]
        ),
        ToolAllowlistSection(
            tier: .t3,
            headerLabel: "Destructive (T3+)",
            footerLabel: "Requires an action-verb confirmation (e.g. \"Delete 3 files\").",
            tools: [
                .init(tool: "apply_ops", displayName: "Apply operations",
                      subtitle: "Executes a plan — move, rename, trash, or copy files."),
                .init(tool: "read_screen", displayName: "Read screen",
                      subtitle: "One-shot screenshot reading for visual context."),
                .init(tool: "manage_notes", displayName: "Manage notes",
                      subtitle: "Creates, updates, or deletes notes in Apple Notes.")
            ]
        )
    ]
}

@available(iOS 17.0, *)
private struct ToolAllowlistEntry {
    let tool: String
    let displayName: String
    let subtitle: String
}

// MARK: - Tier → accent colour

@available(iOS 17.0, *)
private extension SecurityTier {
    /// Small coloured dot hint shown in each section header. Kept
    /// local to the view — the spec intentionally leaves the colour
    /// palette to each surface.
    var accentColor: Color {
        switch self {
        case .t0: return .success
        case .t1: return .primaryBlue
        case .t2: return .warning
        case .t3: return .danger
        case .t4: return .danger
        }
    }
}

#endif
