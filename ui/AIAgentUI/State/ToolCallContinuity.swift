//
//  ToolCallContinuity.swift
//  AIAgentUI
//
//  Gives backend `tool_call` updates a stable identity.
//
//  The backend sends no per-call id: every message parses into a `ToolCall` with a fresh `id`,
//  and the app keeps one identity by continuing the current call while its name and arguments
//  match (`ToolCall.merged(with:)`). Two cases break that chain; this resolves both:
//
//  - An owner-approval card arrives in the middle of a call as its own PENDING tool_call (same
//    tool name, the card's fields as arguments). The decision's executing / success / failed
//    updates carry the ORIGINAL arguments again, so the call the card interrupted is
//    remembered and resumed: it keeps its id, and the timeline shows one row that finishes
//    (not a "Ran" row plus a stuck "Running" twin).
//  - A finished call never starts running again: an executing or pending update after
//    completion — even with the same name and arguments — is a new invocation.
//

import Foundation

enum ToolCallContinuity {
    struct Resolution: Equatable {
        /// The call to show now.
        let call: ToolCall
        /// The call an approval card interrupted, kept until the decision's update resumes it.
        let interrupted: ToolCall?
    }

    static func resolve(current: ToolCall?, interrupted: ToolCall?, incoming: ToolCall) -> Resolution {
        if incoming.isApprovalRequest {
            // The card interrupts the running call of the same tool: show the card, remember the call.
            if let current, !current.isApprovalRequest, !current.status.isComplete,
               current.name == incoming.name {
                return Resolution(call: incoming, interrupted: current)
            }
            let shown = current.map { continuing($0, with: incoming) } ?? incoming
            return Resolution(call: shown, interrupted: interrupted)
        }
        // The decision's update resumes the interrupted call — only while its card is the
        // current call (a cleared current means the request ended; nothing to resume).
        if let interrupted, current?.isApprovalRequest == true,
           interrupted.name == incoming.name, interrupted.arguments == incoming.arguments {
            return Resolution(call: interrupted.merged(with: incoming), interrupted: nil)
        }
        guard let current else { return Resolution(call: incoming, interrupted: nil) }
        return Resolution(call: continuing(current, with: incoming), interrupted: nil)
    }

    /// Continue `current` with `incoming`, unless `current` already finished and `incoming`
    /// starts a run again (a new invocation of the same call).
    private static func continuing(_ current: ToolCall, with incoming: ToolCall) -> ToolCall {
        if current.status.isComplete, !incoming.status.isComplete { return incoming }
        return current.merged(with: incoming)
    }
}
