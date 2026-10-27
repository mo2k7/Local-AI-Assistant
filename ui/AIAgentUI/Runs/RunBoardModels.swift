//
//  RunBoardModels.swift
//  AIAgentUI
//
//  Pure models behind the Run board and live steering (power features Session 1):
//  board columns and state chips, which run the composer steers, and how its keys map
//  to steering. Views (the minimal board here, Session 4's workspace) build on these.
//

import Foundation
import Observation

// MARK: - Card actions

enum RunCardAction: Hashable, Sendable {
    case steer, resume, rewind
}

/// What a run's card offers. Stop is never among the leading actions: it sits apart at the
/// card's trailing edge, styled as destructive, and asks first (the owner stopped a run by
/// accident when it sat beside Steer).
enum RunCardActions {
    static func leading(state: RunState, hasCheckpoints: Bool) -> [RunCardAction] {
        var actions: [RunCardAction] = []
        if !state.isTerminal { actions.append(.steer) }
        if state == .stopped || state == .failed { actions.append(.resume) }
        if hasCheckpoints { actions.append(.rewind) }
        return actions
    }

    static func showsStop(state: RunState) -> Bool { !state.isTerminal }

    static let keepRunning = "Keep Running"
    static let stopAgent = "Stop Agent"
    static let stopMessage = "It stops now. You can resume it later from where it stopped."
    static let resume = "Resume"

    static func stopTitle(task: String) -> String {
        let line = task.split(whereSeparator: \.isNewline).first.map(String.init) ?? task
        let short = line.count > 60 ? String(line.prefix(59)) + "\u{2026}" : line
        return "Stop \u{201C}\(short)\u{201D}?"
    }
}

// MARK: - Board columns and chips

enum RunBoardColumn: String, CaseIterable, Hashable, Sendable {
    case queued, working, needsYou, done

    var title: String {
        switch self {
        case .queued: "Queued"
        case .working: "Working"
        case .needsYou: "Needs You"
        case .done: "Done"
        }
    }
}

struct RunChip: Equatable, Sendable {
    let title: String
    let icon: IconKey
    let tone: TimelineTone
}

enum RunListModel {
    static func column(for state: RunState) -> RunBoardColumn {
        switch state {
        case .queued: .queued
        case .working, .paused: .working
        case .needsYou: .needsYou
        case .done, .failed, .stopped: .done
        }
    }

    /// Live columns in start order; Done newest-ended first.
    static func columns(_ runs: [RunSnapshot]) -> [RunBoardColumn: [RunSnapshot]] {
        var columns: [RunBoardColumn: [RunSnapshot]] = [:]
        for run in runs.sorted(by: startOrder) {
            columns[column(for: run.state), default: []].append(run)
        }
        columns[.done]?.sort { ($0.endedMs ?? 0, $0.id) > ($1.endedMs ?? 0, $1.id) }
        return columns
    }

    /// The live runs (not ended) in start order: what ⌘1–9 number on the minimal board.
    static func liveOrder(_ runs: [RunSnapshot]) -> [RunID] {
        runs.filter { !$0.state.isTerminal }.sorted(by: startOrder).map(\.id)
    }

    static func chip(for state: RunState) -> RunChip {
        switch state {
        case .queued: RunChip(title: "Queued", icon: .clock, tone: .idle)
        case .working: RunChip(title: "Working", icon: .play, tone: .thinking)
        case .needsYou: RunChip(title: "Needs You", icon: .hand, tone: .waiting)
        case .paused: RunChip(title: "Paused", icon: .pause, tone: .idle)
        case .done: RunChip(title: "Done", icon: .checkCircle, tone: .ok)
        case .failed: RunChip(title: "Failed", icon: .fail, tone: .error)
        case .stopped: RunChip(title: "Stopped", icon: .stop, tone: .idle)
        }
    }

    private static func startOrder(_ lhs: RunSnapshot, _ rhs: RunSnapshot) -> Bool {
        (lhs.startedMs, lhs.id) < (rhs.startedMs, rhs.id)
    }
}

// MARK: - Pause after this step

/// Pause a live run; Don't Pause while it's about to (`run.continue` takes the pause back);
/// Continue once it waits.
enum RunPauseControl: Equatable, Sendable { case pause, cancelPause, continueRun }

extension RunCardActions {
    static let pauseTitle = "Pause"
    static let cancelPauseTitle = "Don't Pause"
    static let continueTitle = "Continue"
    static let pauseHelp = "Pause after this step: it finishes the step it is on, then waits"
    static let cancelPauseHelp = "It goes on after this step instead of waiting"
    static let continueHelp = "Go on from the next step"
    /// One shortcut for the one control, on the board and in the chat composer.
    static let pauseShortcut = "\u{2318}\u{2325}P"
    /// The backend's reason while a pause waits for the step boundary (§2.12).
    static let pausingReason = "Pauses after this step"

    static func pauseControl(state: RunState, reason: String) -> RunPauseControl? {
        guard !state.isTerminal else { return nil }
        if state == .paused { return .continueRun }
        return reason == pausingReason ? .cancelPause : .pause
    }

    static func title(_ control: RunPauseControl) -> String {
        switch control {
        case .pause: return pauseTitle
        case .cancelPause: return cancelPauseTitle
        case .continueRun: return continueTitle
        }
    }

    static func help(_ control: RunPauseControl) -> String {
        let help: String
        switch control {
        case .pause: help = pauseHelp
        case .cancelPause: help = cancelPauseHelp
        case .continueRun: help = continueHelp
        }
        return "\(help) (\(pauseShortcut))"
    }

    /// Don't Pause and Continue both mean it goes on.
    static func icon(_ control: RunPauseControl) -> IconKey { control == .pause ? .pause : .play }
}

// MARK: - Background (Session 2)

/// `run.background` (IPCClient conforms).
@MainActor
protocol RunBackgroundSetting: AnyObject {
    func setRunBackground(id: String, on: Bool) async throws
}

#if os(macOS)
extension IPCClient: RunBackgroundSetting {}
#endif

/// The one-click move on a live card: into the background (its cards wait in the Inbox) and back.
enum RunBackgroundToggle {
    static let runInBackground = "Run in Background"
    static let bringToFront = "Bring to Front"
    static let badge = "Background"

    /// nil once the run ended: there is nothing left to move.
    static func title(state: RunState, background: Bool) -> String? {
        state.isTerminal ? nil : (background ? bringToFront : runInBackground)
    }
}

@MainActor
enum RunBackgroundAction {
    /// Moves `run` the other way, then refreshes the Inbox. Returns why it didn't, if it didn't.
    static func toggle(_ run: RunSnapshot, setter: RunBackgroundSetting,
                       reloadInbox: () async -> Void) async -> String? {
        guard !run.state.isTerminal else { return nil }
        do {
            try await setter.setRunBackground(id: run.id, on: !run.background)
        } catch {
            return error.skillsInboxMessage
        }
        await reloadInbox()
        return nil
    }
}

// MARK: - Lead and workers (Session 3)

/// One card in a column. A worker sits under its lead's card when both are in the column;
/// otherwise it says which task it came from.
struct RunBoardCard: Equatable, Identifiable, Sendable {
    let run: RunSnapshot
    var isNested = false
    var from: String?
    var id: RunID { run.id }
}

/// A column's cards: its own runs (leads with their workers), then one "From chat" group per
/// chat session that delegated (depth is 1: a worker never has workers).
struct RunBoardGroup: Equatable, Identifiable, Sendable {
    let header: String?
    let id: String
    let cards: [RunBoardCard]
}

extension RunListModel {
    static let fromChat = "From chat"
    static let fromUnknownLead = "From a lead task"
    static let leadTitleCharacters = 40

    /// `column` in its column order, nested by `spec.parent` / grouped by `spec.leadSession`;
    /// `all` names the leads that sit in other columns.
    static func groups(_ column: [RunSnapshot], all: [RunSnapshot]) -> [RunBoardGroup] {
        let leads = Set(column.filter { $0.spec.parent == nil && $0.spec.leadSession == nil }.map(\.id))
        var workers: [RunID: [RunSnapshot]] = [:]
        var chats: [(session: String, runs: [RunSnapshot])] = []
        var own: [RunSnapshot] = []
        for run in column {
            if let lead = run.spec.parent, leads.contains(lead) {
                workers[lead, default: []].append(run)
            } else if let session = run.spec.leadSession {
                if let index = chats.firstIndex(where: { $0.session == session }) {
                    chats[index].runs.append(run)
                } else {
                    chats.append((session, [run]))
                }
            } else {
                own.append(run)
            }
        }
        let tasks = Dictionary(all.map { ($0.id, $0.spec.task) }, uniquingKeysWith: { first, _ in first })
        var cards: [RunBoardCard] = []
        for run in own {
            cards.append(RunBoardCard(run: run, from: run.spec.parent.map { fromLabel(leadTask: tasks[$0]) }))
            cards += (workers[run.id] ?? []).map { RunBoardCard(run: $0, isNested: true) }
        }
        var groups = cards.isEmpty ? [] : [RunBoardGroup(header: nil, id: "", cards: cards)]
        groups += chats.map { chat in
            RunBoardGroup(header: fromChat, id: "chat:" + chat.session,
                          cards: chat.runs.map { RunBoardCard(run: $0, isNested: true) })
        }
        return groups
    }

    /// "From “<lead task>”": the lead's first line, shortened.
    static func fromLabel(leadTask: String?) -> String {
        guard let line = leadTask?.split(whereSeparator: \.isNewline).first.map(String.init),
              !line.isEmpty else { return fromUnknownLead }
        let title = line.count > leadTitleCharacters
            ? String(line.prefix(leadTitleCharacters)).trimmingCharacters(in: .whitespaces) + "\u{2026}"
            : line
        return "From \u{201C}" + title + "\u{201D}"
    }
}

// MARK: - Steer target

/// Which run the composer is talking to. Keyed by run id, so it survives the board
/// reordering; numbering (⌘1–9) is the caller's, passed in as a lookup.
@MainActor
@Observable
final class SteerTargetModel {
    private(set) var target: RunID?

    init() {}

    func select(_ id: RunID) { target = id }

    func clear() { target = nil }

    /// ⌘1–9: the run the caller numbers `number`. False if there is none.
    @discardableResult
    func select(number: Int, lookup: (Int) -> RunID?) -> Bool {
        guard (1...9).contains(number), let id = lookup(number) else { return false }
        target = id
        return true
    }

    /// Let go of a target that ended or went away; keep it across any reordering.
    func reconcile(liveIDs: [RunID]) {
        if let target, !liveIDs.contains(target) { self.target = nil }
    }
}

// MARK: - Steering composer

enum SteerKey: Sendable { case returnKey, period, escape }

struct SteerModifiers: OptionSet, Sendable {
    let rawValue: Int
    static let command = SteerModifiers(rawValue: 1 << 0)
    static let option = SteerModifiers(rawValue: 1 << 1)
    static let shift = SteerModifiers(rawValue: 1 << 2)
}

enum SteerKeyAction: Equatable, Sendable {
    case steer(SteerHow)
    case release
    case none
}

enum SteeringComposerModel {
    static let maxNoteCharacters = 4_000
    static let targetTitleCharacters = 40
    /// What ⌘. sends when the field is empty: the step stops and the agent waits for a note.
    static let defaultInterruptNote =
        "I stopped that step. Tell me briefly where you are, then wait for my next note."

    /// Return = steer at the next step · ⌥Return = queue for the turn's end · ⌘. = interrupt
    /// now · ⇧Return = new line · Esc = let go of the target.
    static func action(for key: SteerKey, modifiers: SteerModifiers) -> SteerKeyAction {
        switch key {
        case .returnKey:
            if modifiers.contains(.shift) { return .none }
            return .steer(modifiers.contains(.option) ? .queue : .nextStep)
        case .period:
            return modifiers.contains(.command) ? .steer(.interrupt) : .none
        case .escape:
            return .release
        }
    }

    static func placeholder(targetTask: String?) -> String {
        guard let task = targetTask?.trimmingCharacters(in: .whitespacesAndNewlines), !task.isEmpty else {
            return "Pick an agent to steer"
        }
        let title = task.count > targetTitleCharacters
            ? String(task.prefix(targetTitleCharacters - 1)) + "\u{2026}" : task
        return "Steer \u{201C}\(title)\u{201D}"
    }

    /// The note to send, or nil when there is nothing valid to send.
    static func note(from text: String, how: SteerHow) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return how == .interrupt ? defaultInterruptNote : nil }
        return trimmed.count <= maxNoteCharacters ? trimmed : nil
    }
}
