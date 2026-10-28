//
//  WorkspaceEnvironment+Mission.swift
//  AIAgentUI
//
//  Session 3's requests the workspace window makes beyond Session 4's own (kept here so
//  `WorkspaceEnvironment` stays Session 4's file).
//

import Foundation

extension WorkspaceEnvironment {
    /// A best-of-N group as one report, or nil (with a toast) when the backend can't make it.
    func groupReport(_ group: String) async -> RunReportDocument? {
        guard let mission else { return nil }
        do { return try await mission.bestOfReport(group) } catch {
            toast = "The report isn't available for this group."
            return nil
        }
    }

    // MARK: A chat's helpers (§10)

    /// Steers a helper from its card: lands at its next step (Session 1's `run.steer`).
    func steerHelper(_ id: RunID, text: String) async -> Bool {
        guard let note = SteeringComposerModel.note(from: text, how: .nextStep) else { return false }
        do {
            _ = try await sender.steer(runID: id, text: note, how: SteerHow.nextStep.rawValue)
            toast = "It reads that at its next step."
            return true
        } catch {
            toast = "That note didn't reach the agent. Try again."
            return false
        }
    }

    /// The owner's Stop on helpers (a card, Stop All, or with their chat), audited by the backend.
    func stopHelpers(_ ids: [RunID], withChat: Bool = false) async {
        guard let mission, !ids.isEmpty else { return }
        do { _ = try await mission.helpersStop(ids, withChat: withChat) } catch {
            toast = "That didn't go through. Try again."
        }
    }

    /// Continue Without the Rest: the lead's collect returns now with what finished.
    func continueWithoutHelpers(_ ids: [RunID]) async {
        guard let mission, !ids.isEmpty else { return }
        do {
            let stopped = try await mission.helpersContinue(ids)
            toast = stopped == 1 ? "Went on without 1 agent." : "Went on without \(stopped) agents."
        } catch {
            toast = "The lead isn't waiting for these agents now."
        }
    }
}
