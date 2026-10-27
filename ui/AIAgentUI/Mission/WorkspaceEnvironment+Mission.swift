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
}
