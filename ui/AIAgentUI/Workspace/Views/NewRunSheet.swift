//
//  NewRunSheet.swift
//  AIAgentUI
//
//  Session 4. ⌘N or Options…: start a run with its skills, budget caps, mode, Best-of-N,
//  background and Deep Think. Cancel and Start Run are equal; Esc cancels. No Return
//  shortcut on a button (shared rule: Return never presses a button).
//

import SwiftUI

struct NewRunSheet: View {
    @Binding var draft: NewRunDraft
    let workspaceName: String
    let availableSkills: [String]
    /// Best-of-N needs Session 3's `bestof.*` on the backend.
    let bestOfAvailable: Bool
    /// Session 2's `run.background`; until the backend offers it the switch can't be turned on.
    var backgroundAvailable = false
    var isStarting = false
    var startError: String? = nil
    let onCancel: () -> Void
    let onStart: (NewRunDraft) -> Void
    /// Session 3: what a Best-of-N group may cost (`bestof.estimate`), shown before it starts.
    var estimate: ((Int) async -> BestOfEstimate?)? = nil
    @State private var estimated: BestOfEstimate?

    static func estimateLine(_ estimate: BestOfEstimate) -> String {
        String(format: "About $%.2f (from $%.2f to $%.2f), ", estimate.typicalUSD, estimate.lowUSD, estimate.highUSD)
            + (estimate.basis == "recent" ? "from your recent runs" : "for a typical run")
    }

    @Environment(\.staticSnapshotRendering) private var staticRendering

    static let width: CGFloat = 480

    var body: some View {
        let problem = draft.validate()
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: "New Run in \(workspaceName)")
                .font(Theme.Fonts.sheetTitle)
                .foregroundStyle(Theme.fg1)
                .padding(.bottom, 4)
            label("Task")
            taskField
            label("Skills")
            skillsRow
            label("Skills For")
            SegmentedPill(selection: $draft.skillMode, segments: [
                .init("code", title: "Code"), .init("research", title: "Research"), .init("assistant", title: "Assistant"),
            ])
            label("Budget")
            HStack(spacing: 6) {
                capField("Tokens", value: $draft.maxTokens)
                capField("Minutes", value: $draft.maxMinutes)
                costField
            }
            label("Mode")
            HStack(spacing: 10) {
                SegmentedPill(selection: $draft.mode, segments: AgentMode.allCases.map { .init($0, title: $0.title) })
                Spacer(minLength: 0)
                Stepper(value: $draft.bestOf, in: 1...4) {
                    Text(verbatim: "Best of \(draft.bestOf)").font(Theme.Fonts.secondaryBody)
                }
                .disabled(!bestOfAvailable)
                .help(bestOfAvailable ? "Run the task up to 4 ways and keep the best"
                                      : "Best-of-N needs mission control on the backend")
            }
            if draft.bestOf > 1 {   // Session 3, landing 2
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Make real changes, each version in its own copy", isOn: $draft.bestOfEdits)
                        .toggleStyle(.checkbox)
                        .help("Each version edits its own copy of the folder; you review the one you pick and land it with Touch ID. Off: versions only propose changes.")
                    if let estimated {
                        Text(verbatim: Self.estimateLine(estimated))
                            .font(Theme.Fonts.caption)
                            .foregroundStyle(Theme.fg2)
                    }
                }
                .font(Theme.Fonts.secondaryBody)
                .padding(.top, 8)
                .task(id: draft.bestOf) { estimated = await estimate?(draft.bestOf) }
            }
            HStack(spacing: 16) {
                Toggle("Deep Think", isOn: $draft.deepThink)
                Toggle("Run in Background", isOn: $draft.background)
                    .onChange(of: draft.background) { _, on in
                        draft.maxCostUSD = NewRunDraft.costCap(background: on, current: draft.maxCostUSD,
                                                               newTaskCap: BackgroundCapStore.shared.cap)
                    }
                    .disabled(!backgroundAvailable || draft.bestOf > 1)
                    .help(!backgroundAvailable ? "Background runs need the background engine on the backend"
                          : draft.bestOf > 1 ? "Best of N runs while you compare; one run at a time works in the background"
                          : "Keeps running when you close the window; results land in the Inbox")
            }
            .toggleStyle(.checkbox)
            .font(Theme.Fonts.secondaryBody)
            .padding(.top, 12)
            if let problem, !draft.task.isEmpty {
                Text(verbatim: problem)
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.danger)
                    .padding(.top, 8)
            }
            if let startError {
                Text(verbatim: startError)
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
            }
            HStack(spacing: 8) {
                Button("Cancel", action: onCancel)
                    .buttonStyle(WorkspaceButtonStyle(small: false))
                    .keyboardShortcut(.cancelAction)
                Button(isStarting ? "Starting…" : "Start Run") { onStart(draft) }
                    .buttonStyle(WorkspaceButtonStyle(kind: .accent, small: false))
                    .disabled(problem != nil)
            }
            .padding(.top, 16)
        }
        .disabled(isStarting)
        .interactiveDismissDisabled(isStarting)
        .padding(Theme.Spacing.l)
        .frame(width: Self.width)
        .background(Theme.inputBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.sheet))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("New Run")
    }

    private func label(_ text: String) -> some View {
        Text(verbatim: text)
            .font(Theme.Fonts.buttonSmall)
            .foregroundStyle(Theme.fg2)
            .padding(.top, 12)
            .padding(.bottom, 6)
    }

    @ViewBuilder private var taskField: some View {
        Group {
            if staticRendering {
                Text(verbatim: draft.task.isEmpty ? "What should the agent do?" : draft.task)
                    .foregroundStyle(draft.task.isEmpty ? Theme.fg3 : Theme.fg1)
                    .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
            } else {
                TextEditor(text: $draft.task)
                    .scrollContentBackground(.hidden)
                    .frame(height: 72)
                    .accessibilityLabel("Task")
            }
        }
        .font(Theme.Fonts.body)
        .padding(6)
        .background(Theme.insetFill, in: RoundedRectangle(cornerRadius: Theme.Radius.field))
    }

    @ViewBuilder private var skillsRow: some View {
        if availableSkills.isEmpty {
            Text("No skills yet. Add them in Skills.")
                .font(Theme.Fonts.secondaryBody)
                .foregroundStyle(Theme.fg3)
        } else {
            ChipFlow(spacing: 6) {
                ForEach(availableSkills, id: \.self) { skill in
                    let on = draft.skills.contains(skill)
                    Button {
                        if on { draft.skills.removeAll { $0 == skill } } else { draft.skills.append(skill) }
                    } label: {
                        WorkspaceChip(skill, color: on ? Theme.accent : Theme.fg2, symbol: on ? "checkmark" : "sparkles")
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
    }

    private func capField(_ title: String, value: Binding<Int?>) -> some View {
        HStack(spacing: 4) {
            Text(verbatim: title).foregroundStyle(Theme.fg2)
            if staticRendering {
                Text(verbatim: value.wrappedValue.map(String.init) ?? "No cap").foregroundStyle(Theme.fg3)
            } else {
                TextField("No cap", value: value, format: .number)
                    .textFieldStyle(.plain)
                    .frame(width: 70)
            }
        }
        .font(Theme.Fonts.secondaryBody)
        .padding(.horizontal, 8)
        .frame(height: Theme.Size.button)
        .background(Theme.neutralFill, in: RoundedRectangle(cornerRadius: Theme.Radius.button))
    }

    private var costField: some View {
        HStack(spacing: 4) {
            Text("Cost $").foregroundStyle(Theme.fg2)
            if staticRendering {
                Text(verbatim: draft.maxCostUSD.map { String(format: "%.2f", $0) } ?? "No cap").foregroundStyle(Theme.fg3)
            } else {
                TextField("No cap", value: $draft.maxCostUSD, format: .number.precision(.fractionLength(0...2)))
                    .textFieldStyle(.plain)
                    .frame(width: 60)
            }
        }
        .font(Theme.Fonts.secondaryBody)
        .padding(.horizontal, 8)
        .frame(height: Theme.Size.button)
        .background(Theme.neutralFill, in: RoundedRectangle(cornerRadius: Theme.Radius.button))
    }
}
