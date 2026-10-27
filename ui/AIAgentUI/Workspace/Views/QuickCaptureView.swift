//
//  QuickCaptureView.swift
//  AIAgentUI
//
//  Session 4 (owner decision: ⌥Space = quick capture + steer). The floating panel starts a
//  run in the current workspace, or steers the selected agent, from anywhere. It shares the
//  workspace window's steering controller, so the draft and the target are the same in both.
//

import SwiftUI

struct QuickCaptureView: View {
    @Bindable var env: WorkspaceEnvironment
    let onOpenWorkspace: () -> Void

    static let maxRows = 5

    /// The steer target first, then live runs Needs You first, at most five.
    @MainActor
    static func rows(_ env: WorkspaceEnvironment) -> [RunID] {
        var ids = env.index.missionOrder.filter { id in
            env.store.entry(id).map { !$0.snapshot.state.isTerminal } ?? false
        }
        if let target = env.steering.target?.id {
            ids.removeAll { $0 == target }
            ids.insert(target, at: 0)
        }
        return Array(ids.prefix(maxRows))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            HStack(spacing: 8) {
                Image(systemName: "folder").foregroundStyle(Theme.accent)
                Text(verbatim: env.workspaceName(env.currentWorkspaceID))
                    .font(Theme.Fonts.paneTitle)
                    .foregroundStyle(Theme.fg1)
                Spacer(minLength: 8)
                Button(action: onOpenWorkspace) { Label("Open Workspace", systemImage: "macwindow") }
                    .buttonStyle(WorkspaceButtonStyle(fill: false))
                    .help("Show the full workspace window")
            }
            let ids = Self.rows(env)
            if ids.isEmpty {
                Text("No agents running. Describe a task below to start one.")
                    .font(Theme.Fonts.secondaryBody)
                    .foregroundStyle(Theme.fg2)
            } else {
                VStack(spacing: 6) {
                    ForEach(ids, id: \.self) { id in
                        if let entry = env.store.entry(id) {
                            AgentRunCard(entry: entry, number: env.navigation.numbering.number(for: id),
                                         isTarget: env.steering.target?.id == id, isSelected: false,
                                         onSelect: { env.select(id) }, onSteer: { env.select(id) },
                                         onStop: { Task { await env.stop(id) } })
                        }
                    }
                }
            }
            Spacer(minLength: 0)
            SteeringComposerView(controller: env.steering, onOptions: {
                onOpenWorkspace()
                env.isNewRunSheetPresented = true
            })
        }
        .padding(Theme.Spacing.m)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Quick Capture")
    }
}
