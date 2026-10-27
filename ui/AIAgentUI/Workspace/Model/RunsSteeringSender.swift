//
//  RunsSteeringSender.swift
//  AIAgentUI
//
//  Session 4. The steering composer's sends, over Session 1's `RunsClient`. A new or
//  follow-up run goes into the store and is subscribed at once, so its card appears and
//  streams (`docs/runs-protocol.md` §2.4: a connection gets a run's events only after
//  `run.subscribe`).
//

import Foundation

@MainActor
final class RunsSteeringSender: SteeringSending {
    enum Failure: Error, Equatable { case unknownHow(String) }

    private let client: RunsClient
    private let store: RunStore
    /// The workspace a new run starts in (set by the composition root).
    var currentWorkspace: @MainActor () -> String

    init(client: RunsClient, store: RunStore, currentWorkspace: @escaping @MainActor () -> String) {
        self.client = client
        self.store = store
        self.currentWorkspace = currentWorkspace
    }

    func steer(runID: String, text: String, how: String) async throws -> String {
        guard let how = SteerHow(rawValue: how) else { throw Failure.unknownHow(how) }
        return try await client.steerRun(runID, text: text, how: how)
    }

    func pin(runID: String, rule: String) async throws -> String {
        try await client.pinRule(runID, rule: rule)
    }

    /// Continues the finished run's conversation in its own workspace.
    func startFollowUp(of runID: String, task: String) async throws -> String {
        var spec = RunSpec(task: task, workspaceID: store.entry(runID)?.snapshot.spec.workspaceID ?? currentWorkspace())
        spec.continues = runID
        return try await start(spec)
    }

    /// Continues an old chat session (General › History) as a new run.
    func startFollowUp(ofSession sessionID: String, task: String) async throws -> String {
        var spec = RunSpec(task: task, workspaceID: Workspace.generalID)
        spec.continuesSession = sessionID
        return try await start(spec)
    }

    func startRun(task: String) async throws -> String {
        try await start(RunSpec(task: task, workspaceID: currentWorkspace()))
    }

    func start(_ spec: RunSpec) async throws -> String {
        let snapshot = try await client.startRun(spec)
        store.upsert(snapshot)
        _ = try? await client.subscribeRun(snapshot.id, fromSeq: 0)
        return snapshot.id
    }
}
