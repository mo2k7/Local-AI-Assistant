//
//  RunCardFacts.swift
//  AIAgentUI
//
//  Session 4 (Run card pick B: Detailed). Everything a run's card says, from its snapshot
//  alone: the card never reads the run's events, so a streaming answer never re-renders it.
//

import Foundation

struct RunCardFacts: Equatable, Sendable {
    struct Chip: Equatable, Sendable {
        enum Kind: Sendable { case approval, question, pin, background }
        let kind: Kind
        let text: String
    }

    struct Strip: Equatable, Sendable {
        /// Steps so far (the protocol has no planned total), at most 12.
        let count: Int
        /// The last segment pulses while the run works.
        let live: Bool
    }

    let title: String
    let stateTitle: String
    let stepLine: String
    let elapsed: String
    let tokens: String
    let cost: String
    let files: String
    let chips: [Chip]
    let strip: Strip
    let showsActions: Bool
    /// Session 1's Resume: a stopped or failed run goes on with its whole history.
    let showsResume: Bool

    var accessibilityLabel: String { "\(title), \(stateTitle)" }

    static let maxStripSegments = 12

    static func make(_ snapshot: RunSnapshot, nowMs: Int) -> RunCardFacts {
        var chips: [Chip] = []
        if snapshot.approvalsWaiting > 0 {
            let n = snapshot.approvalsWaiting
            chips.append(Chip(kind: .approval, text: n == 1 ? "1 approval waiting" : "\(n) approvals waiting"))
        } else if snapshot.state == .needsYou {
            chips.append(Chip(kind: .question, text: "Question"))
        }
        chips += snapshot.pinnedRules.map { Chip(kind: .pin, text: $0.text) }
        if snapshot.background { chips.append(Chip(kind: .background, text: "Background")) }
        return RunCardFacts(
            title: snapshot.spec.task,
            stateTitle: stateTitle(snapshot.state),
            stepLine: stepLine(snapshot),
            elapsed: elapsed(ms: (snapshot.endedMs ?? nowMs) - snapshot.startedMs),
            tokens: tokens(snapshot.tokens),
            cost: String(format: "$%.2f", snapshot.costUSD),
            files: files(snapshot.filesTouched),
            chips: chips,
            strip: Strip(count: snapshot.state == .queued ? 0 : min(snapshot.stepIndex + 1, maxStripSegments),
                         live: snapshot.state == .working),
            showsActions: !snapshot.state.isTerminal,
            showsResume: RunCardActions.leading(state: snapshot.state, hasCheckpoints: false).contains(.resume))
    }

    static func stateTitle(_ state: RunState) -> String {
        switch state {
        case .queued: return "Queued"
        case .working: return "Working"
        case .needsYou: return "Needs You"
        case .paused: return "Paused"
        case .done: return "Done"
        case .failed: return "Failed"
        case .stopped: return "Stopped"
        }
    }

    static func stepLine(_ snapshot: RunSnapshot) -> String {
        switch snapshot.state {
        case .working:
            let label = RunPresentation.stepLabel(snapshot)
            return snapshot.step.isEmpty ? label : "\(label) · \(snapshot.step)"
        case .paused: return RunPresentation.stepLabel(snapshot)
        case .queued: return "Queued · waiting for a free slot"
        case .needsYou:
            if !snapshot.reason.isEmpty { return snapshot.reason }
            return snapshot.approvalsWaiting > 0 ? "Waiting for your approval" : "Waiting for your answer"
        case .done: return "Finished · \(files(snapshot.filesTouched)) changed"
        case .failed:
            let why = snapshot.error ?? snapshot.reason
            return why.isEmpty ? "Failed" : "Failed · \(why)"
        case .stopped: return snapshot.reason.isEmpty ? "Stopped" : snapshot.reason  // who stopped it (Session 1)
        }
    }

    static func tokens(_ count: Int) -> String {
        if count < 1_000 { return "\(count) tok" }
        if count < 1_000_000 { return String(format: "%.1fk tok", Double(count) / 1_000) }
        return String(format: "%.1fM tok", Double(count) / 1_000_000)
    }

    static func elapsed(ms: Int) -> String {
        let seconds = max(ms, 0) / 1_000
        if seconds < 60 { return "\(seconds)s" }
        if seconds < 3_600 { return "\(seconds / 60)m " + String(format: "%02ds", seconds % 60) }
        return "\(seconds / 3_600)h " + String(format: "%02dm", (seconds % 3_600) / 60)
    }

    static func files(_ count: Int) -> String { count == 1 ? "1 file" : "\(count) files" }
}
