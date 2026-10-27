import Foundation
import Testing
@testable import AIAgentApp

/// Session 2's one-click move on a Run board card (`run.background`), and a run's attachments.
@MainActor
private final class FakeBackgroundSetter: RunBackgroundSetting {
    var calls: [(String, Bool)] = []
    var failure: Error?

    func setRunBackground(id: String, on: Bool) async throws {
        calls.append((id, on))
        if let failure { throw failure }
    }
}

private func snapshot(_ state: RunState, background: Bool) -> RunSnapshot {
    var run = RunSnapshot(id: "run-bg", spec: RunSpec(task: "Tidy Downloads"), state: state, step: "Working",
                          startedMs: 1, tokens: 0, costUSD: 0, filesTouched: 0, approvalsWaiting: 0)
    run.background = background
    return run
}

@MainActor
@Suite struct RunBackgroundToggleTests {
    @Test func aLiveCardOffersTheMoveItHasNotMade() {
        for state in [RunState.queued, .working, .needsYou, .paused] {
            #expect(RunBackgroundToggle.title(state: state, background: false) == "Run in Background")
            #expect(RunBackgroundToggle.title(state: state, background: true) == "Bring to Front")
        }
        for state in [RunState.done, .failed, .stopped] {
            #expect(RunBackgroundToggle.title(state: state, background: true) == nil)
        }
        #expect(RunBackgroundToggle.badge == "Background")
    }

    @Test func movingARunAsksTheBackendThenRefreshesTheInbox() async {
        let setter = FakeBackgroundSetter()
        var reloads = 0
        let problem = await RunBackgroundAction.toggle(snapshot(.working, background: false), setter: setter) {
            reloads += 1
        }
        #expect(problem == nil && reloads == 1)
        #expect(setter.calls.count == 1 && setter.calls[0].0 == "run-bg" && setter.calls[0].1 == true)
        _ = await RunBackgroundAction.toggle(snapshot(.working, background: true), setter: setter) { reloads += 1 }
        #expect(setter.calls.last?.1 == false && reloads == 2)
    }

    @Test func aRefusalSaysWhyAndLeavesTheInboxAlone() async {
        let setter = FakeBackgroundSetter()
        setter.failure = IPCRequestError.refused(reason: "not_found", message: "That task already ended.")
        var reloads = 0
        let problem = await RunBackgroundAction.toggle(snapshot(.working, background: false), setter: setter) {
            reloads += 1
        }
        #expect(problem == "That task already ended." && reloads == 0)
        setter.failure = CancellationError()
        #expect(await RunBackgroundAction.toggle(snapshot(.working, background: false), setter: setter) {}
                == "The backend didn't answer. Try again.")
    }

    @Test func anEndedRunIsNeverMoved() async {
        let setter = FakeBackgroundSetter()
        let problem = await RunBackgroundAction.toggle(snapshot(.done, background: true), setter: setter) {}
        #expect(problem == nil && setter.calls.isEmpty)
    }
}

@Suite struct RunSpecInputPathsTests {
    private static let wireSpec = #"{"task":"Summarize","workspace_id":"general","mode":"direct","skills":[],"#
        + #""skill_mode":"assistant","budget":{"max_tokens":null,"max_seconds":null,"max_cost_usd":null},"#
        + #""parent":null,"model":null,"deep_think":false,"retry_of":null,"continues":null,"continues_session":null"#

    @Test func aSnapshotWithoutAttachmentsDecodesToNone() throws {
        let spec = try JSONDecoder().decode(RunSpec.self, from: Data((Self.wireSpec + "}").utf8))
        #expect(spec.inputPaths.isEmpty && spec.task == "Summarize")
    }

    @Test func attachmentsDecodeAndAreSentOnlyWhenSet() throws {
        let json = Self.wireSpec + #","input_paths":["/Users/me/report.pdf","/Users/me/notes.txt"]}"#
        let spec = try JSONDecoder().decode(RunSpec.self, from: Data(json.utf8))
        #expect(spec.inputPaths == ["/Users/me/report.pdf", "/Users/me/notes.txt"])
        #expect((spec.wireParams()["input_paths"]?.value as? [Any])?.compactMap { $0 as? String }
                == ["/Users/me/report.pdf", "/Users/me/notes.txt"])
        #expect(RunSpec(task: "x").wireParams()["input_paths"] == nil)  // run.start stays as it was
    }
}
