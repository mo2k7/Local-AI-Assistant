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

    /// Lands the reviewed version (Touch ID first): exactly the diff in `review`.
    func landVariant(_ review: LandReview) async {
        guard let mission else { return }
        do {
            let group = try await mission.bestOfLand(review.groupID, run: review.runID, digest: review.diff.digest)
            landReview = nil
            toast = Self.landedToast(group)
        } catch let error as IPCRequestError where error.reason == "version_conflict" {
            landReview = nil
            toast = "That version's copy changed after you reviewed it. Nothing landed; review it again."
        } catch {
            await refreshBestOf()
            if let group = bestOfGroups.first(where: { $0.groupID == review.groupID }),
               group.chosenRunID == review.runID {
                landReview = nil
                toast = Self.landedToast(group)
            } else {
                toast = "Couldn't confirm whether the changes landed. Check this version before trying again."
            }
            return
        }
        await refreshBestOf()
    }

    static func landedToast(_ group: BestOfGroup) -> String {
        guard let landing = group.landing else { return "Kept that version." }
        var text = "Landed this version: \(landing.landed) change\(landing.landed == 1 ? "" : "s")."
        if landing.refused > 0 || landing.conflicts > 0 {
            text += " \(landing.refused) not landed, \(landing.conflicts) conflict\(landing.conflicts == 1 ? "" : "s") to resolve."
        }
        text += group.clonesLeft == 0 ? " The other versions' copies were removed."
            : " \(group.clonesLeft) other cop\(group.clonesLeft == 1 ? "y" : "ies") couldn't be removed yet."
        return text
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
