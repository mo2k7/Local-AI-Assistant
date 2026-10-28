//
//  RunBoardView.swift
//  AIAgentUI
//
//  The minimal Run board (power features Session 1; Session 4 builds the full UI): four
//  columns of agent runs, click a card to steer it, ⌘1–9 to pick by number, Esc to let
//  go. Every shortcut also has a visible button. Theme and SF Symbols only.
//

import SwiftUI

struct RunBoardView: View {
    let store: RunStore
    let client: RunsClient?
    var approvals: ApprovalResponding?
    /// `run.background` for the cards' Run in Background / Bring to Front (Session 2).
    var background: RunBackgroundSetting?

    @State private var target = SteerTargetModel()
    @State private var newTask = ""
    @State private var problem: String?

    var body: some View {
        let snapshots = store.entriesInOrder.map(\.snapshot)
        let columns = RunListModel.columns(snapshots)
        let live = RunListModel.liveOrder(snapshots)
        VStack(spacing: 0) {
            header
            Divider()
            HStack(alignment: .top, spacing: Theme.Spacing.m) {
                ForEach(RunBoardColumn.allCases, id: \.self) { column in
                    let runs = columns[column] ?? []
                    RunBoardColumnView(
                        column: column, count: runs.count, groups: RunListModel.groups(runs, all: snapshots),
                        store: store, client: client, approvals: approvals, background: background,
                        live: live, target: target)
                }
            }
            .padding(Theme.Spacing.m)
            Divider()
            RunSteerComposer(store: store, client: client, target: target, live: live,
                             problem: $problem)
        }
        .background(Theme.panelBackground)
        .onChange(of: live) { _, ids in target.reconcile(liveIDs: ids) }
        .task { await report { try await store.subscribeAll() } }
    }

    private var header: some View {
        HStack(spacing: Theme.Spacing.s) {
            Text("Agents").font(Theme.Fonts.paneTitle).foregroundStyle(Theme.fg1)
            if let problem {
                Text(verbatim: problem).font(Theme.Fonts.caption).foregroundStyle(Theme.danger)
                    .lineLimit(1)
            }
            Spacer(minLength: Theme.Spacing.s)
            TextField("Give an agent a task", text: $newTask)
                .textFieldStyle(.roundedBorder)
                .font(Theme.Fonts.body)
                .frame(maxWidth: 360)
                .onSubmit(start)
                .accessibilityLabel("New agent task")
            Button(action: start) { Label("Start", systemImage: IconKey.play.systemName) }
                .buttonStyle(NeutralButtonStyle())
                .disabled(newTask.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.horizontal, Theme.Spacing.m)
        .frame(height: Theme.Size.panelHeader)
    }

    private func start() {
        let task = newTask.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !task.isEmpty else { return }
        newTask = ""
        Task { await report { try await store.startRun(task: task) } }
    }

    private func report(_ work: () async throws -> Void) async {
        do { try await work(); problem = nil } catch { problem = "That didn't reach the agent host." }
    }
}

// MARK: - Column

private struct RunBoardColumnView: View {
    let column: RunBoardColumn
    let count: Int
    let groups: [RunBoardGroup]
    let store: RunStore
    let client: RunsClient?
    let approvals: ApprovalResponding?
    let background: RunBackgroundSetting?
    let live: [RunID]
    let target: SteerTargetModel

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack(spacing: Theme.Spacing.xs) {
                Text(column.title).font(Theme.Fonts.capsLabel).foregroundStyle(Theme.fg2)
                Text(verbatim: "\(count)").font(Theme.Fonts.badge).foregroundStyle(Theme.fg3)
            }
            .accessibilityElement(children: .combine)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    ForEach(groups) { group in
                        if let header = group.header {
                            Text(verbatim: header).font(Theme.Fonts.caption).foregroundStyle(Theme.fg2)
                                .padding(.top, Theme.Spacing.xs)
                        }
                        ForEach(group.cards) { card in
                            if let entry = store.entry(card.id) {
                                // A worker sits indented under its lead (Session 3's lead + workers).
                                RunCardView(entry: entry, number: live.firstIndex(of: card.id).map { $0 + 1 },
                                            from: card.from, store: store, client: client,
                                            approvals: approvals, background: background, target: target)
                                    .padding(.leading, card.isNested ? Theme.Spacing.l : 0)
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

// MARK: - Card

private struct RunCardView: View {
    let entry: RunEntry
    let number: Int?
    /// "From “<lead task>”" for a worker whose lead isn't right above it.
    var from: String?
    let store: RunStore
    let client: RunsClient?
    let approvals: ApprovalResponding?
    let background: RunBackgroundSetting?
    let target: SteerTargetModel
    @State private var rewindTo: CheckpointRef?
    @State private var confirmingStop = false
    @State private var problem: String?
    @ReducedMotion private var reduceMotion

    var body: some View {
        let run = entry.snapshot
        let chip = RunListModel.chip(for: run.state)
        let isTarget = target.target == run.id
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack(spacing: Theme.Spacing.xs) {
                Icon(chip.icon, size: 11)
                Text(chip.title).font(Theme.Fonts.badge)
                if run.background {
                    Text(verbatim: RunBackgroundToggle.badge).font(Theme.Fonts.badgeSmall)
                        .foregroundStyle(Theme.fg2)
                        .padding(.horizontal, Theme.Spacing.xs + 2).padding(.vertical, 1)
                        .background(Capsule().fill(Theme.inputBackground))
                }
                Spacer(minLength: 0)
                if let number, number <= 9 {
                    Text(verbatim: "\u{2318}\(number)").font(Theme.Fonts.badgeSmall).foregroundStyle(Theme.fg3)
                }
            }
            .foregroundStyle(TimelineColors.color(chip.tone))
            if let from {
                Text(verbatim: from).font(Theme.Fonts.caption).foregroundStyle(Theme.fg3).lineLimit(1)
            }
            Text(verbatim: run.spec.task).font(Theme.Fonts.rowTitle).foregroundStyle(Theme.fg1).lineLimit(2)
            Text(verbatim: run.reason.isEmpty ? run.step : run.reason)
                .font(Theme.Fonts.secondaryBody).foregroundStyle(Theme.fg2).lineLimit(2)
            meta(run)
            if let steer = entry.latestSteer { Text(steerLine(steer)).font(Theme.Fonts.caption).foregroundStyle(Theme.accent) }
            if let question = entry.openQuestion, run.state == .needsYou { questionRow(question, run: run) }
            ForEach(entry.approvalCards, id: \.approvalId) { request in
                if let approvals {
                    ApprovalCardHost(request: request, responder: approvals, escapeTriggersDeny: false)
                }
            }
            ForEach(entry.openApprovals.filter { note in
                !entry.approvalCards.contains { $0.approvalId == note.approvalID }
            }) { note in confirmRow(note, run: run) }
            if !run.pinnedRules.isEmpty { pinnedRules(run) }
            actions(run, isTarget: isTarget)
        }
        .padding(Theme.Spacing.m)
        .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .strokeBorder(isTarget ? Theme.accent : Theme.depthSurfaceStroke, lineWidth: isTarget ? 2 : 1)
        }
        .animation(reduceMotion ? nil : Motion.hover, value: isTarget)
        .contentShape(Rectangle())
        .onTapGesture { target.select(run.id) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: "\(chip.title): \(run.spec.task)"))
        .accessibilityAddTraits(isTarget ? .isSelected : [])
        .confirmationDialog("Rewind this agent?", isPresented: Binding(
            get: { rewindTo != nil }, set: { if !$0 { rewindTo = nil } }), presenting: rewindTo) { ref in
            Button("Rewind to \u{201C}\(ref.label)\u{201D}") {
                perform("Couldn't rewind") { try await store.rewind(run.id, checkpoint: ref.checkpoint) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its file changes after that point are undone (to the Trash). Commands and approved plans can't be undone this way.")
        }
    }

    private func meta(_ run: RunSnapshot) -> some View {
        // Counted from the run's start: a schedule from `.now` restarts, and fires, on every rebuild.
        TimelineView(.periodic(from: Date(timeIntervalSince1970: Double(run.startedMs) / 1000), by: 1)) { context in
            let end = run.endedMs.map { Date(timeIntervalSince1970: Double($0) / 1000) } ?? context.date
            let seconds = max(0, Int(end.timeIntervalSince(Date(timeIntervalSince1970: Double(run.startedMs) / 1000))))
            Text(verbatim: "\(seconds / 60)m \(seconds % 60)s \u{00B7} \(run.tokens.formatted()) tokens \u{00B7} \(run.costUSD.formatted(.currency(code: "USD").precision(.fractionLength(2...4))))")
                .font(Theme.Fonts.monoTimer).foregroundStyle(Theme.fg3)
        }
    }

    private func steerLine(_ steer: SteerStatusUpdate) -> String {
        switch steer.status {
        case .sent: "Note sent"
        case .queued: "Note queued for the end of this turn"
        case .interrupted: "Step interrupted, note next"
        case .applied: steer.step.map { "Note applied at step \($0)" } ?? "Note applied"
        case .dropped: "Note dropped: the run had ended"
        }
    }

    private func questionRow(_ question: RunQuestion, run: RunSnapshot) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            Text(verbatim: question.text).font(Theme.Fonts.secondaryBody).foregroundStyle(Theme.fg1)
            HStack(spacing: Theme.Spacing.s) {
                ForEach(question.choices, id: \.self) { choice in
                    Button(choice) { act { try await $0.answerRun(run.id, questionID: question.questionID, choice: choice) } }
                        .buttonStyle(SmallNeutralButtonStyle())
                        .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private func confirmRow(_ note: RunApprovalNote, run: RunSnapshot) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            Text(verbatim: note.title).font(Theme.Fonts.rowTitle).foregroundStyle(Theme.fg1)
            if !note.detail.isEmpty {
                Text(verbatim: note.detail).font(Theme.Fonts.mono).foregroundStyle(Theme.fg2)
                    .lineLimit(4).textSelection(.enabled)
            }
            if note.boardCanAnswer {
                HStack(spacing: Theme.Spacing.s) {  // Allow and Deny carry equal weight
                    Button("Deny") { act { try await $0.confirmRunApproval(note.approvalID, approved: false) } }
                        .buttonStyle(SmallNeutralButtonStyle()).frame(maxWidth: .infinity)
                    Button("Allow") { act { try await $0.confirmRunApproval(note.approvalID, approved: true) } }
                        .buttonStyle(SmallNeutralButtonStyle()).frame(maxWidth: .infinity)
                }
            } else {
                Text("Answer it on its approval card.")
                    .font(Theme.Fonts.caption).foregroundStyle(Theme.fg2)
            }
        }
        .padding(Theme.Spacing.s)
        .background(Theme.insetFill, in: RoundedRectangle(cornerRadius: Theme.Radius.group, style: .continuous))
    }

    private func pinnedRules(_ run: RunSnapshot) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            ForEach(run.pinnedRules) { rule in
                HStack(spacing: Theme.Spacing.xs) {
                    Icon(.pin, size: 10)
                    Text(verbatim: rule.text).font(Theme.Fonts.caption).lineLimit(2)
                    Spacer(minLength: 0)
                    Button { act { try await $0.unpinRule(run.id, ruleID: rule.ruleID) } } label: { Icon(.x, size: 10) }
                        .buttonStyle(.plain).accessibilityLabel("Remove rule")
                }
                .foregroundStyle(Theme.fg2)
            }
        }
    }

    private func actions(_ run: RunSnapshot, isTarget: Bool) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            HStack(spacing: Theme.Spacing.s) {
                ForEach(RunCardActions.leading(state: run.state, hasCheckpoints: !run.checkpoints.isEmpty),
                        id: \.self) { action in
                    switch action {
                    case .steer:
                        Button(isTarget ? "Steering" : "Steer") { target.select(run.id) }
                            .buttonStyle(SmallNeutralButtonStyle())
                    case .resume:
                        Button {
                            perform("Couldn't resume") { try await store.resume(run.id) }
                        } label: {
                            Label(RunCardActions.resume, systemImage: IconKey.play.systemName)
                        }
                        .buttonStyle(SmallNeutralButtonStyle())
                        .help("Go on from where it stopped, keeping everything it did")
                    case .rewind:
                        Menu("Rewind") {
                            ForEach(run.checkpoints.reversed()) { ref in Button(ref.label) { rewindTo = ref } }
                        }
                        .menuStyle(.borderlessButton).fixedSize().font(Theme.Fonts.buttonSmall)
                    }
                }
                if let control = RunCardActions.pauseControl(state: run.state, reason: run.reason) {
                    Button {
                        perform(control == .pause ? "Couldn't pause" : "Couldn't continue") {
                            try await store.togglePause(run.id)
                        }
                    } label: {
                        Label(RunCardActions.title(control), systemImage: RunCardActions.icon(control).systemName)
                    }
                    .buttonStyle(SmallNeutralButtonStyle())
                    .help(RunCardActions.help(control))
                }
                if let background, let title = RunBackgroundToggle.title(state: run.state,
                                                                         background: run.background) {
                    Button {
                        Task { @MainActor in
                            problem = await RunBackgroundAction.toggle(run, setter: background) {
                                await InboxModel.shared.reload()
                            }
                        }
                    } label: {
                        Label(title, systemImage: IconKey.clock.systemName)
                    }
                    .buttonStyle(SmallNeutralButtonStyle())
                    .help(run.background ? "Show it here again; its cards come back to this board"
                                         : "Keep it running out of the way; its cards wait in the Inbox")
                }
                // Stop sits apart from Steer, in the danger tone, and asks first.
                Spacer(minLength: Theme.Spacing.l)
                if RunCardActions.showsStop(state: run.state) {
                    Button { confirmingStop = true } label: {
                        Label("Stop", systemImage: IconKey.stop.systemName)
                    }
                    .buttonStyle(SmallDestructiveButtonStyle())
                    .help("Stop this agent")
                    .confirmationDialog(RunCardActions.stopTitle(task: run.spec.task),
                                        isPresented: $confirmingStop) {
                        Button(RunCardActions.stopAgent, role: .destructive) {
                            perform("Couldn't stop") { _ = try await store.client?.stopRun(run.id) }
                        }
                        Button(RunCardActions.keepRunning, role: .cancel) {}
                            .keyboardShortcut(.defaultAction)
                    } message: {
                        Text(RunCardActions.stopMessage)
                    }
                }
            }
            if let problem {
                Text(verbatim: problem).font(Theme.Fonts.caption).foregroundStyle(Theme.danger)
            }
        }
    }

    private func act(_ work: @escaping @MainActor (RunsClient) async throws -> Void) {
        guard let client else { return }
        Task { try? await work(client) }
    }

    /// A card action whose failure the card says (Resume, Rewind, Stop).
    private func perform(_ failure: String, _ work: @escaping @MainActor () async throws -> Void) {
        problem = nil
        Task {
            do { try await work() } catch { problem = "\(failure): \(error.localizedDescription)" }
        }
    }
}

/// Stop on a card: the small button's shape in the danger tone, so it never reads as Steer.
private struct SmallDestructiveButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.smallButton, style: .continuous)
        configuration.label
            .font(Theme.Fonts.buttonSmall)
            .foregroundStyle(Theme.danger)
            .padding(.horizontal, 10)
            .frame(height: Theme.Size.smallButton)
            .background(shape.fill(Theme.danger.opacity(configuration.isPressed ? 0.18 : 0.10)))
            .overlay(shape.strokeBorder(Theme.danger.opacity(0.35), lineWidth: Theme.Size.hairline))
            .contentShape(shape)
    }
}

// MARK: - Steering composer

private struct RunSteerComposer: View {
    let store: RunStore
    let client: RunsClient?
    let target: SteerTargetModel
    let live: [RunID]
    @Binding var problem: String?
    @State private var note = ""
    @StateObject private var voice = ComposerVoice()

    var body: some View {
        let targetTask = target.target.flatMap { store.entry($0)?.snapshot.spec.task }
        HStack(alignment: .bottom, spacing: Theme.Spacing.s) {
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                TextField(SteeringComposerModel.placeholder(targetTask: targetTask),
                          text: voice.showsLiveWords ? .constant(voice.partial) : $note, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .font(Theme.Fonts.body)
                    .lineLimit(1...4)
                    .disabled(target.target == nil)
                    .onKeyPress(.return, phases: .down) { press in
                        handle(SteeringComposerModel.action(for: .returnKey, modifiers: modifiers(press)))
                    }
                    .onKeyPress(.escape) { handle(.release) }
                    .accessibilityLabel(Text(verbatim: SteeringComposerModel.placeholder(targetTask: targetTask)))
                Text("Return: at the next step \u{00B7} \u{2325}Return: when this turn ends \u{00B7} \u{2318}.: now \u{00B7} hold fn to speak")
                    .font(Theme.Fonts.footnote).foregroundStyle(Theme.fg3)
            }
            mic
            Button("Steer") { send(.nextStep) }.buttonStyle(NeutralButtonStyle())
            Button("Queue") { send(.queue) }.buttonStyle(NeutralButtonStyle())
            Button("Interrupt") { send(.interrupt) }
                .buttonStyle(NeutralButtonStyle()).keyboardShortcut(".", modifiers: .command)
            Button("Pin Rule") { pin() }.buttonStyle(NeutralButtonStyle())
            Button("Let Go") { target.clear() }.buttonStyle(NeutralButtonStyle())
                .keyboardShortcut(.cancelAction)
            ForEach(1...9, id: \.self) { number in  // ⌘1–9; the cards show their number
                Button("") { target.select(number: number) { n in n <= live.count ? live[n - 1] : nil } }
                    .keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: .command)
                    .frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
            }
            Button("") { togglePause() }  // ⌘⌥P: the steered agent's Pause / Don't Pause / Continue
                .keyboardShortcut("p", modifiers: [.command, .option])
                .frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
                .disabled(target.target == nil)
        }
        .disabled(client == nil)
        .padding(Theme.Spacing.m)
        .onAppear {
            voice.onFinal = { words in note = note.isEmpty ? words : note + " " + words }
            voice.startFnMonitor { target.target != nil }
        }
        .onDisappear { voice.stopFnMonitor() }
    }

    private func togglePause() {
        guard let id = target.target else { return }
        Task { @MainActor in
            do { try await store.togglePause(id); problem = nil } catch { problem = "That didn't reach the agent host." }
        }
    }

    private var mic: some View {
        Icon(.mic, size: 14)
            .foregroundStyle(voice.isTalking ? Theme.accent : Theme.fg2)
            .frame(width: Theme.Size.button, height: Theme.Size.button)
            .background(Theme.neutralFill, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
            .onLongPressGesture(minimumDuration: 0, pressing: { pressing in
                pressing ? voice.begin(fromKey: false) : voice.end()
            }, perform: {})
            .accessibilityLabel("Hold to speak a note")
            .accessibilityAddTraits(.isButton)
    }

    private func modifiers(_ press: KeyPress) -> SteerModifiers {
        var result: SteerModifiers = []
        if press.modifiers.contains(.command) { result.insert(.command) }
        if press.modifiers.contains(.option) { result.insert(.option) }
        if press.modifiers.contains(.shift) { result.insert(.shift) }
        return result
    }

    private func handle(_ action: SteerKeyAction) -> KeyPress.Result {
        switch action {
        case .steer(let how): send(how); return .handled
        case .release: target.clear(); return .handled
        case .none: return .ignored
        }
    }

    private func send(_ how: SteerHow) {
        guard let id = target.target, let client,
              let text = SteeringComposerModel.note(from: note, how: how) else { return }
        note = ""
        Task {
            do { _ = try await client.steerRun(id, text: text, how: how); problem = nil }
            catch { problem = "The note didn't reach the agent." }
        }
    }

    private func pin() {
        guard let id = target.target, let client,
              let rule = SteeringComposerModel.note(from: note, how: .nextStep), rule.count <= 500 else { return }
        note = ""
        Task {
            do { _ = try await client.pinRule(id, rule: rule); problem = nil }
            catch { problem = "The rule didn't reach the agent." }
        }
    }
}

// MARK: - Window

#if os(macOS)
import AppKit

@MainActor
final class RunBoardWindowController: NSObject, NSWindowDelegate {
    static let shared = RunBoardWindowController()
    private var window: NSWindow?

    func show(appState: AppState = .shared) {
        RunStore.shared.client = appState.runsClient
        if window == nil {
            let made = RedesignWindow.make(
                title: "Run Board", size: CGSize(width: 1180, height: 760),
                minSize: CGSize(width: 820, height: 520), nativeChrome: true,
                content: RunBoardView(store: .shared, client: appState.runsClient,
                                      approvals: appState.approvalResponder,
                                      background: appState.ipcClientForSkillsInbox))
            made.delegate = self
            window = made
        }
        if let window { RedesignWindow.bringForward(window) }
    }
}
#endif
