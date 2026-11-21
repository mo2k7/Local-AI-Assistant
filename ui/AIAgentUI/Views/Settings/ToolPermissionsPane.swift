//
//  ToolPermissionsPane.swift
//  AIAgentUI
//
//  Redesign (T11) Settings › Tool Permissions: every tool on one page, an Allow / Ask First /
//  Never control per action, Reset per tool when changed. Rules live in
//  `ToolPermissionsModel`. Live, the backend has no levels IPC (BACKEND.md R2), so the
//  catalogue shows without controls under an honest unavailable notice.
//

import SwiftUI

struct ToolPermissionsPane: View {
    static let intro = "Choose what AI Agent does on its own, what it asks about first, and what it never does. High-risk actions can’t be set to Allow; they ask with Touch ID."

    let model: ToolPermissionsModel
    let actions: SettingsActions

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsIntro(text: Self.intro)

            if let message = model.unavailableMessage {
                // STUB(T11): per-action levels aren't adjustable live — BACKEND.md R2.
                SettingsCard {
                    SettingsNoticeRow(text: message, icon: .info)
                }
                .accessibilityIdentifier("settings.toolPermissions.unavailable")
            }

            ForEach(model.tools, id: \.self) { tool in
                toolSection(tool)
                    .id(SettingsAnchor.tool(tool))
            }
        }
    }

    private func toolSection(_ tool: Tool) -> some View {
        let toolActions = model.actions(for: tool)
        return SettingsGroup(
            title: SettingsToolStyle.name(tool),
            note: SettingsToolStyle.detail(tool),
            icon: SettingsToolStyle.icon(tool),
            tile: SettingsToolStyle.tile(tool),
            action: model.isChanged(tool)
                ? .init(title: "Reset", icon: .reset) { reset(tool) }
                : nil
        ) {
            ForEach(Array(toolActions.enumerated()), id: \.element.id) { index, action in
                if index > 0 { SettingsRowDivider() }
                actionRow(action)
            }
            #if os(macOS)
            if tool == .shell {
                SettingsRowDivider()
                SettingsFormRow(
                    label: "Touch ID for sudo",
                    sub: "Set it up once so commands with sudo can ask with Touch ID. AI Agent never edits /etc for you."
                ) {
                    Button("Set Up…") { actions.openSudoSetup() }
                        .buttonStyle(SettingsRowButtonStyle())
                        .accessibilityIdentifier("settings.sudoTouchIDSetup")
                }
            }
            #endif
        }
    }

    private func actionRow(_ action: ToolAction) -> some View {
        SettingsFormRow(
            label: action.label,
            badge: model.badge(for: action),
            sub: action.detail.isEmpty ? nil : action.detail
        ) {
            if model.isAvailable, let level = model.level(for: action) {
                SegmentedPill(
                    selection: Binding(
                        get: { level },
                        set: { choose($0, for: action) }
                    ),
                    segments: PermissionLevel.allCases.reversedLooseness.map { option in
                        SegmentedPill<PermissionLevel>.Segment(
                            option,
                            title: ToolPermissionsModel.title(option),
                            isDisabled: !model.isOffered(option, for: action),
                            help: model.disabledReason(option, for: action)
                        )
                    }
                )
                .fixedSize()
                .accessibilityLabel("\(action.label): \(ToolPermissionsModel.title(level))")
            }
        }
        .id(SettingsAnchor.action(action.id))
        .accessibilityIdentifier("settings.action.\(action.id)")
    }

    // MARK: Changes

    private func choose(_ level: PermissionLevel, for action: ToolAction) {
        Task { @MainActor in
            let outcome = await model.choose(level, for: action)
            handle(outcome)
        }
    }

    private func reset(_ tool: Tool) {
        Task { @MainActor in
            let outcome = await model.requestReset(tool)
            if outcome == .applied {
                actions.toast("\(SettingsToolStyle.name(tool)) reset to defaults.")
            } else {
                handle(outcome, resetTool: tool)
            }
        }
    }

    private func handle(_ outcome: ToolPermissionsModel.Outcome, resetTool: Tool? = nil) {
        switch outcome {
        case .needsTouchID:
            guard let pending = model.pendingAuth else { return }
            actions.confirm(.touchID(
                message: model.sheetBody(for: pending),
                onConfirm: {
                    Task { @MainActor in
                        let result = await model.confirmPendingAuth()
                        if result == .applied, case .reset(let tool) = pending {
                            actions.toast("\(SettingsToolStyle.name(tool)) reset to defaults.")
                        } else {
                            handle(result)
                        }
                    }
                },
                onCancel: { model.cancelPendingAuth() }
            ))
        case .failed(let message):
            actions.toast(message)
        case .notAuthenticated:
            actions.toast("Nothing changed. Touch ID didn’t go through.")
        case .unchanged, .blocked, .applied:
            break
        }
    }
}

extension Array where Element == PermissionLevel {
    /// Allow, Ask First, Never: the prototype's segment order.
    var reversedLooseness: [PermissionLevel] { sorted { $0.looseness > $1.looseness } }
}

#if DEBUG
@MainActor
private final class PreviewApprovingAuthenticator: ApprovalOwnerAuthenticating {
    func authenticate(reason: String, completion: @escaping @MainActor (Bool) -> Void) { completion(true) }
    func cancel() {}
}

@MainActor
enum ToolPermissionsPreviewData {
    static func model(levels: [ToolAction.ID: PermissionLevel]? = nil, unavailable: Bool = false) -> ToolPermissionsModel {
        let backend = RedesignFixtures.permissionBackend()
        if let levels { backend.levels = levels }
        if unavailable { backend.failure = .unavailable(ToolPermissionsModel.unavailableText) }
        let store = PermissionStore(backend: backend, homeDirectory: URL(fileURLWithPath: "/Users/mo"))
        return ToolPermissionsModel(store: store, gate: TouchIDGateModel(authenticator: PreviewApprovingAuthenticator()))
    }
}

private struct ToolPermissionsPanePreview: View {
    @State var model: ToolPermissionsModel

    var body: some View {
        ScrollView {
            ToolPermissionsPane(model: model, actions: .preview)
                .frame(maxWidth: 620)
                .padding(EdgeInsets(top: 18, leading: 26, bottom: 30, trailing: 26))
        }
        .frame(width: 760, height: 660)
        .task { await model.store.reloadLevels() }
        .redesignPreviewCanvas()
    }
}

#Preview("Tool Permissions · Light") {
    ToolPermissionsPanePreview(model: ToolPermissionsPreviewData.model()).preferredColorScheme(.light)
}
#Preview("Tool Permissions · Dark") {
    ToolPermissionsPanePreview(model: ToolPermissionsPreviewData.model()).preferredColorScheme(.dark)
}
#Preview("Tool Permissions · Reduce Motion") {
    ToolPermissionsPanePreview(model: ToolPermissionsPreviewData.model()).forceReducedMotion()
}
#Preview("Tool Permissions · Changed (Reset)") {
    var levels = RedesignFixtures.defaultLevels
    levels["shell.sudo"] = .never
    return ToolPermissionsPanePreview(model: ToolPermissionsPreviewData.model(levels: levels)).preferredColorScheme(.light)
}
#Preview("Tool Permissions · Unavailable (live)") {
    ToolPermissionsPanePreview(model: ToolPermissionsPreviewData.model(unavailable: true)).preferredColorScheme(.light)
}
#endif
