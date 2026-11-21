//
//  SteeringController.swift
//  AIAgentUI
//
//  Session 4 (Steering pick A: the composer becomes the selected agent's steer box). Routes
//  what the owner types to the run they picked, and turns `run.steer.status` into the chip
//  the run's card shows. No target: the composer starts a new run. A target that has ended:
//  the note starts a follow-up run that continues its conversation (owner decision).
//
//  Wire values (`docs/runs-protocol.md` §2.5, §5): how = next_step | queue | interrupt.
//

import Foundation
import Observation

enum SteeringCopy {
    static let sendFailed = "Couldn't send. Your note is still here."
    static let tooLong = "Keep the note under 4,000 characters."
    static let livePlaceholder = "Tell it what to change…"
    static let endedPlaceholder = "This run has finished. Your note starts a follow-up."
    static func newRunPlaceholder(_ workspace: String) -> String { "Describe a new run in \(workspace)…" }
    /// Session 1's title rule (truncated to 40 characters).
    static func steerTitle(_ task: String) -> String { SteeringComposerModel.placeholder(targetTask: task) }
    static func followUpTitle(_ task: String) -> String { "Follow Up on “\(task)”" }
}

@MainActor
protocol SteeringSending: AnyObject {
    /// `run.steer`; returns the steer id.
    func steer(runID: String, text: String, how: String) async throws -> String
    /// `run.pin`; returns the rule id.
    func pin(runID: String, rule: String) async throws -> String
    /// `run.start{continues: runID}`; returns the new run id.
    func startFollowUp(of runID: String, task: String) async throws -> String
    /// `run.start` in the current workspace; returns the new run id.
    func startRun(task: String) async throws -> String
}

struct SteerTargetInfo: Equatable, Sendable {
    let id: String
    let task: String
    let isLive: Bool
    let stepLabel: String
}

/// The delivery chip on a run's card.
struct SteerChip: Equatable, Sendable {
    enum Tone: Sendable { case accent, success, warning, neutral, danger }

    let text: String
    let tone: Tone
    let symbol: String
    var spinning: Bool = false

    static func chip(status: String, step: Int?) -> SteerChip? {
        switch status {
        case "sent": return SteerChip(text: "Sent", tone: .accent, symbol: "arrow.up.circle", spinning: true)
        case "applied":
            return SteerChip(text: step.map { "Applied at step \($0)" } ?? "Applied", tone: .success,
                             symbol: "checkmark")
        case "queued": return SteerChip(text: "Queued", tone: .neutral, symbol: "clock")
        case "interrupted": return SteerChip(text: "Interrupted", tone: .warning, symbol: "bolt")
        case "dropped": return SteerChip(text: "Ended first · Start Follow-Up", tone: .danger,
                                         symbol: "arrow.uturn.right")
        default: return nil
        }
    }
}

@MainActor
@Observable
final class SteeringController {
    var draft: String = "" {
        // Session 6: typing warms the model connection, and a draft for a new run (no steer
        // target) is prepared for memory search, so Send starts at once.
        didSet {
            guard draft != oldValue else { return }
            composerRevision &+= 1
            lastError = nil
            if !draft.isEmpty { ModelWarmup.shared.ownerIsTyping() }
            if target == nil { SpeculativePrep.shared.draftChanged(draft) }
        }
    }
    private(set) var target: SteerTargetInfo?
    private(set) var lastError: String?
    private(set) var isSending = false
    /// Names the workspace a new run starts in.
    var workspaceName: String = "General"

    @ObservationIgnored private let sender: SteeringSending
    /// A reply belongs to the draft and destination that were current at dispatch.
    @ObservationIgnored private var composerRevision: UInt64 = 0

    init(sender: SteeringSending) {
        self.sender = sender
    }

    /// Click, ⌘1–9 or a refresh of the same run (its state changed). The draft stays.
    func select(_ info: SteerTargetInfo?) {
        if target?.id != info?.id {
            composerRevision &+= 1
            lastError = nil
        }
        target = info
    }

    func letGo() {
        select(nil)
    }

    var headerTitle: String {
        guard let target else { return "" }
        return target.isLive ? SteeringCopy.steerTitle(target.task) : SteeringCopy.followUpTitle(target.task)
    }

    var placeholder: String {
        guard let target else { return SteeringCopy.newRunPlaceholder(workspaceName) }
        return target.isLive ? SteeringCopy.livePlaceholder : SteeringCopy.endedPlaceholder
    }

    private var trimmedDraft: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    var canSend: Bool { !trimmedDraft.isEmpty && !isSending }

    /// Interrupt works with an empty draft (it sends a fixed note) while the target is live.
    var canInterrupt: Bool { target?.isLive == true && !isSending }

    /// Keys map through Session 1's `SteeringComposerModel` (⏎ next step, ⌥⏎ queue, ⌘. interrupt,
    /// ⇧⏎ new line, Esc let go).
    func handle(_ key: SteerKey, modifiers: SteerModifiers = []) async {
        switch SteeringComposerModel.action(for: key, modifiers: modifiers) {
        case .steer(let how): await send(how: how.rawValue)
        case .release: letGo()
        case .none: break
        }
    }

    func send(how: String) async {
        let text = trimmedDraft
        guard !isSending else { return }
        guard let target else {
            guard how != SteerHow.interrupt.rawValue, !text.isEmpty else { return }
            await perform { _ = try await self.sender.startRun(task: text) }
            return
        }
        guard target.isLive else {
            guard how != SteerHow.interrupt.rawValue, !text.isEmpty else { return }
            await perform { _ = try await self.sender.startFollowUp(of: target.id, task: text) }
            return
        }
        guard let steerHow = SteerHow(rawValue: how) else { return }
        guard let note = SteeringComposerModel.note(from: draft, how: steerHow) else {
            if text.count > SteeringComposerModel.maxNoteCharacters { lastError = SteeringCopy.tooLong }
            return
        }
        await perform { _ = try await self.sender.steer(runID: target.id, text: note, how: how) }
    }

    func pinDraftAsRule() async {
        let text = trimmedDraft
        guard let target, target.isLive, !text.isEmpty, !isSending else { return }
        await perform { _ = try await self.sender.pin(runID: target.id, rule: text) }
    }

    private func perform(_ work: @escaping @MainActor () async throws -> Void) async {
        let submittedRevision = composerRevision
        lastError = nil
        isSending = true
        defer { isSending = false }
        do {
            try await work()
            guard composerRevision == submittedRevision else { return }
            draft = ""
        } catch {
            guard composerRevision == submittedRevision else { return }
            lastError = SteeringCopy.sendFailed
        }
    }
}
