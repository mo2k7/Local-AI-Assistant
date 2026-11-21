//
//  RunPresentation.swift
//  AIAgentUI
//
//  Session 4. What the run views show, derived from Session 1's run snapshot and events
//  (`docs/runs-protocol.md` §4.3–4.6). Pure functions: the timeline is rebuilt from the
//  run's own events only, so only the selected run's inspector ever reads `events`.
//

import Foundation

enum RunTimelineItem: Identifiable, Equatable, Sendable {
    /// Tool activity. Shell starts and finishes retain their individual event IDs.
    case tool(id: String, name: String, status: String, summary: String)
    /// The owner's steer, a blue "You" node; `how` next_step | queue | interrupt.
    case you(id: String, text: String, how: String)
    /// A rewind point; `id` is the checkpoint id `run.rewind` takes.
    case checkpoint(id: String, label: String, step: Int)
    case answer(id: String, text: String, streaming: Bool)
    case question(id: String, text: String, choices: [String])
    case approval(id: String, title: String, risk: String)
    case pin(id: String, text: String, pinned: Bool)
    case problem(id: String, message: String)
    case finished(id: String, outcome: String, sentence: String?)

    var id: String {
        switch self {
        case .tool(let id, _, _, _), .you(let id, _, _), .checkpoint(let id, _, _), .answer(let id, _, _),
             .question(let id, _, _), .approval(let id, _, _), .pin(let id, _, _), .problem(let id, _),
             .finished(let id, _, _):
            return id
        }
    }
}

/// The run protocol supplies a command description at start and a result summary at finish.
struct RunCommandUpdate: Identifiable, Equatable {
    let id: String
    let status: String
    let summary: String

    static func isCommandTool(_ name: String) -> Bool {
        // Keep the workspace Terminal panel’s existing tool-name matching.
        name.contains("shell") || name.contains("terminal")
    }

    init?(_ item: RunTimelineItem) {
        guard case .tool(let id, let name, let status, let summary) = item,
              Self.isCommandTool(name) else { return nil }
        self.id = id
        self.status = status
        self.summary = summary
    }

    var label: String {
        switch status {
        case "executing": return "Started"
        case "success": return "Succeeded"
        case "failed": return "Failed"
        default: return "Updated"
        }
    }
}

/// Display groups stop at every intervening event, especially decisions and steer messages.
enum RunTimelineSection: Identifiable, Equatable {
    case event(RunTimelineItem)
    case commands(id: String, updates: [RunCommandUpdate])

    var id: String {
        switch self {
        case .event(let item): return item.id
        case .commands(let id, _): return id
        }
    }

    static func group(_ items: [RunTimelineItem]) -> [Self] {
        var sections: [Self] = []
        var updates: [RunCommandUpdate] = []

        func finishCommands() {
            if let first = updates.first {
                sections.append(.commands(id: first.id, updates: updates))
                updates = []
            }
        }

        for item in items {
            if let update = RunCommandUpdate(item) {
                updates.append(update)
            } else {
                finishCommands()
                sections.append(.event(item))
            }
        }
        finishCommands()
        return sections
    }
}

enum RunPresentation {
    static func isLive(_ state: RunState) -> Bool { !state.isTerminal }

    static func timeline(events: [AgentRunEvent], isLive: Bool) -> [RunTimelineItem] {
        let resolved = Set(events.filter { $0.kind == .approvalResolved }
            .compactMap { $0.payload["approval_id"]?.string })
        var items: [RunTimelineItem] = []
        var openTools: [String: Int] = [:]   // tool name → index of its unfinished row
        for event in events {
            let p = event.payload
            let eid = "e\(event.seq)"
            switch event.kind {
            case .tool:
                let name = p["name"]?.string ?? "tool"
                let status = p["status"]?.string ?? "executing"
                let summary = p["summary"]?.string ?? ""
                // Run events carry no invocation ID. Parallel commands can finish in any
                // order. Keep their start and result summaries as separate events in sequence.
                if RunCommandUpdate.isCommandTool(name) {
                    items.append(.tool(id: eid, name: name, status: status, summary: summary))
                    continue
                }
                if let index = openTools[name], case .tool(let id, _, _, _) = items[index] {
                    items[index] = .tool(id: id, name: name, status: status, summary: summary)
                } else {
                    items.append(.tool(id: eid, name: name, status: status, summary: summary))
                    openTools[name] = items.count - 1
                }
                if status != "executing" { openTools[name] = nil }
            case .steer:
                items.append(.you(id: eid, text: p["text"]?.string ?? "", how: p["how"]?.string ?? "next_step"))
            case .checkpoint:
                items.append(.checkpoint(id: p["checkpoint"]?.string ?? eid, label: p["label"]?.string ?? "",
                                         step: p["step"]?.int ?? 0))
            case .text:
                items.append(.answer(id: eid, text: p["delta"]?.string ?? "", streaming: false))
            case .question:
                items.append(.question(id: p["question_id"]?.string ?? eid, text: p["text"]?.string ?? "",
                                       choices: p["choices"]?.strings ?? []))
            case .approval:
                let approvalID = p["approval_id"]?.string ?? eid
                if !resolved.contains(approvalID) {
                    items.append(.approval(id: approvalID, title: p["title"]?.string ?? "",
                                           risk: p["risk"]?.string ?? "medium"))
                }
            case .pin:
                items.append(.pin(id: eid, text: p["text"]?.string ?? "", pinned: p["pinned"]?.bool ?? true))
            case .budget:
                items.append(.problem(id: eid, message: "Budget reached: \(p["limit"]?.string ?? "cap")"))
            case .error:
                items.append(.problem(id: eid, message: p["message"]?.string ?? ""))
            case .finished:
                items.append(.finished(id: eid, outcome: p["outcome"]?.string ?? "done",
                                       sentence: p["sentence"]?.string))
            case .status, .thought, .approvalResolved, .steerStatus, .state:
                continue
            }
        }
        if isLive, case .answer(let id, let text, _)? = items.last {
            items[items.count - 1] = .answer(id: id, text: text, streaming: true)
        }
        return items
    }

    /// Tool names in first-use order, for the layout intent.
    static func toolNames(events: [AgentRunEvent]) -> [String] {
        events.filter { $0.kind == .tool && $0.payload["status"]?.string == "executing" }
            .compactMap { $0.payload["name"]?.string }
    }

    static func stepLabel(_ snapshot: RunSnapshot) -> String {
        switch snapshot.state {
        case .queued: return "Waiting for a free slot"
        case .working:
            return snapshot.reason == RunCardActions.pausingReason ? snapshot.reason : "Step \(snapshot.stepIndex + 1)"
        case .paused: return snapshot.reason.isEmpty ? "Paused" : snapshot.reason
        case .needsYou: return snapshot.reason.isEmpty ? "Waiting for you" : snapshot.reason
        case .done: return "Finished"
        case .failed: return "Failed"
        case .stopped: return snapshot.reason.isEmpty ? "Stopped" : snapshot.reason  // who stopped it (Session 1)
        }
    }

    static func steerChip(_ update: SteerStatusUpdate?) -> SteerChip? {
        guard let update else { return nil }
        return SteerChip.chip(status: update.status.rawValue, step: update.step)
    }

    static func targetInfo(_ snapshot: RunSnapshot) -> SteerTargetInfo {
        SteerTargetInfo(id: snapshot.id, task: snapshot.spec.task, isLive: isLive(snapshot.state),
                        stepLabel: stepLabel(snapshot))
    }
}
