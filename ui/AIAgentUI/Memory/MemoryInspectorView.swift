//
//  MemoryInspectorView.swift
//  AIAgentUI
//
//  Session 7 (M10): the memory inspector sheet, opened from Settings › Privacy. Theme tokens and
//  the redesign's shared controls only; light and dark; no motion beyond the system's own.
//

import SwiftUI

struct MemoryInspectorView: View {
    @State var model: MemoryInspectorModel
    var onClose: () -> Void = {}

    @State private var draft = ""
    @State private var editing: String?
    @State private var correction = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            header
            addRow
            HStack(spacing: Theme.Spacing.s) {
                SegmentedPill(selection: $model.filter, segments: MemoryInspectorModel.Filter.allCases.map {
                    .init($0, title: $0.title)
                })
                Picker("Project", selection: $model.projectFilter) {
                    Text(MemoryInspectorCopy.allProjects).tag(String?.none)
                    Text(MemoryInspectorCopy.general).tag(String?.some(""))
                    ForEach(model.projects, id: \.id) { project in
                        Text(MemoryInspectorCopy.project(project)).tag(String?.some(project.id))
                    }
                }
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("memory.inspector.project")
            }
            TextField(MemoryInspectorCopy.searchPlaceholder, text: $model.query)
                .textFieldStyle(.roundedBorder)
                .font(Theme.Fonts.body)
                .accessibilityIdentifier("memory.inspector.search")
            content
            if let message = model.message {
                messageBar(message)
            }
        }
        .padding(Theme.Spacing.l)
        .frame(minWidth: 520, idealWidth: 560, minHeight: 480, idealHeight: 600)
        .background(Theme.panelBackground)
        .task { await model.load() }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Text(MemoryInspectorCopy.title).font(Theme.Fonts.paneTitle).foregroundStyle(Theme.fg1)
                Text(MemoryInspectorCopy.subtitle).font(Theme.Fonts.secondaryBody).foregroundStyle(Theme.fg2)
            }
            Spacer()
            Button(MemoryInspectorCopy.done, action: onClose)
                .buttonStyle(SettingsRowButtonStyle())
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("memory.inspector.done")
        }
    }

    private var addRow: some View {
        HStack(spacing: Theme.Spacing.s) {
            TextField(MemoryInspectorCopy.addPlaceholder, text: $draft)
                .textFieldStyle(.roundedBorder)
                .font(Theme.Fonts.body)
                .accessibilityIdentifier("memory.inspector.addField")
            Button {
                let text = draft
                Task { if await model.addPreference(text) { draft = "" } }
            } label: {
                Label(MemoryInspectorCopy.addPreference, systemImage: IconKey.plus.systemName)
            }
            .buttonStyle(SettingsRowButtonStyle())
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityIdentifier("memory.inspector.add")
        }
    }

    @ViewBuilder private var content: some View {
        switch model.state {
        case .unavailable:
            caption(MemoryInspectorCopy.unavailable)
        case .failed:
            caption(MemoryInspectorCopy.failed)
        case .idle where model.records.isEmpty, .loading where model.records.isEmpty:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        default:
            if model.visible.isEmpty {
                caption(model.filter == .history ? MemoryInspectorCopy.emptyHistory : MemoryInspectorCopy.empty)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Theme.Spacing.s) {
                        ForEach(model.visible) { record in row(record) }
                    }
                }
            }
        }
    }

    private func row(_ record: KnowledgeRecord) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack(spacing: Theme.Spacing.xs) {
                CapsuleBadge(MemoryInspectorCopy.kind(record.kind),
                             color: record.isPreference ? Theme.accent : Theme.fg2,
                             icon: record.isPreference ? .check : .note, size: .small)
                CapsuleBadge(MemoryInspectorCopy.trust(record.trust),
                             color: record.ownerStated ? Theme.success : Theme.warning, size: .small)
                if !record.isCurrent {
                    CapsuleBadge(MemoryInspectorCopy.state(record.state), color: Theme.fg3, size: .small)
                }
                CapsuleBadge(MemoryInspectorCopy.project(record.project),
                             color: record.project.id.isEmpty ? Theme.fg3 : Theme.info, size: .small)
                Spacer()
            }
            if editing == record.id {
                TextEditor(text: $correction)
                    .font(Theme.Fonts.body)
                    .frame(minHeight: 60)
                    .accessibilityIdentifier("memory.inspector.correction")
                HStack {
                    Button(MemoryInspectorCopy.cancel) { editing = nil }
                        .buttonStyle(SettingsRowButtonStyle())
                    Button(MemoryInspectorCopy.save) {
                        let text = correction
                        editing = nil
                        Task { await model.correct(record, to: text) }
                    }
                    .buttonStyle(SettingsRowButtonStyle())
                }
            } else {
                Text(record.textAvailable ? record.text : MemoryInspectorCopy.textHidden)
                    .font(Theme.Fonts.body)
                    .foregroundStyle(record.isCurrent ? Theme.fg1 : Theme.fg3)
                    .lineLimit(6)
                    .textSelection(.enabled)
            }
            HStack(spacing: Theme.Spacing.s) {
                Text(MemoryInspectorCopy.from(record.source))
                    .font(Theme.Fonts.footnote).foregroundStyle(Theme.fg3)
                Spacer()
                if record.isCurrent {
                    if record.canBecomePreference {
                        Button(MemoryInspectorCopy.makePreference) { Task { await model.makePreference(record) } }
                            .buttonStyle(SettingsRowButtonStyle())
                    }
                    if record.textAvailable && editing != record.id {
                        Button(MemoryInspectorCopy.correct) {
                            correction = record.text
                            editing = record.id
                        }
                        .buttonStyle(SettingsRowButtonStyle())
                    }
                    Button(MemoryInspectorCopy.forget) { Task { await model.forget(record) } }
                        .buttonStyle(SettingsRowButtonStyle())
                        .accessibilityLabel("\(MemoryInspectorCopy.forget): \(record.text.prefix(60))")
                }
            }
        }
        .padding(Theme.Spacing.m)
        .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(Theme.Fonts.secondaryBody).foregroundStyle(Theme.fg2)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func messageBar(_ text: String) -> some View {
        HStack(spacing: Theme.Spacing.s) {
            Icon(.info, size: 12).foregroundStyle(Theme.fg2)
            Text(text).font(Theme.Fonts.caption).foregroundStyle(Theme.fg1)
            Spacer()
            if model.canUndo {
                Button(MemoryInspectorCopy.undo) { Task { await model.undoForget() } }
                    .buttonStyle(SettingsRowButtonStyle())
                    .accessibilityIdentifier("memory.inspector.undo")
            }
            Button { model.dismissMessage() } label: { Icon(.x, size: 11) }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
        }
        .padding(Theme.Spacing.s)
        .background(Theme.inputBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.toast, style: .continuous))
    }
}

#if DEBUG
@MainActor
private final class PreviewKnowledgeClient: KnowledgeClient {
    func knowledgeRPC(_ method: String, _ params: [String: AnyCodable]) async throws -> String {
        #"{"scope":"general","records":[{"id":"k-1","kind":"owner_preference","scope":"general","trust":"owner_stated","owner_stated":true,"state":"active","text":"Answer in British English.","text_available":true,"source":{"origin":"owner","session_id":"","session_title":"","message_id":""},"created_ms":1,"updated_ms":1,"superseded_by":""},{"id":"mem:2","kind":"inferred_note","scope":"general","trust":"assistant_inferred","owner_stated":false,"state":"active","text":"User request: plan the Lisbon trip. Assistant reported: booked flights for May.","text_available":true,"source":{"origin":"migration","session_id":"s1","session_title":"Trips","message_id":"m1"},"created_ms":1,"updated_ms":1,"superseded_by":""}]}"#
    }
}

#Preview("Memory inspector · light") {
    MemoryInspectorView(model: MemoryInspectorModel(client: PreviewKnowledgeClient()))
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("Memory inspector · dark") {
    MemoryInspectorView(model: MemoryInspectorModel(client: PreviewKnowledgeClient()))
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("Memory inspector · Reduce Motion") {
    MemoryInspectorView(model: MemoryInspectorModel(client: PreviewKnowledgeClient()))
        .redesignPreviewCanvas()
        .forceReducedMotion()
}
#endif
