import Foundation
import Testing
@testable import AIAgentApp

private func run(_ id: RunID, _ state: RunState, started: Int, ended: Int? = nil,
                 task: String = "Task") -> RunSnapshot {
    var snapshot = RunSnapshot(id: id, spec: RunSpec(task: task), state: state, step: "",
                               startedMs: started, tokens: 0, costUSD: 0, filesTouched: 0,
                               approvalsWaiting: 0)
    snapshot.endedMs = ended
    return snapshot
}

// MARK: - RunListModelTests

@Suite struct RunListModelTests {
    @Test func columnsGroupRunsByState() {
        let columns = RunListModel.columns([
            run("q", .queued, started: 1), run("w", .working, started: 2),
            run("p", .paused, started: 3), run("n", .needsYou, started: 4),
            run("d", .done, started: 5, ended: 9), run("f", .failed, started: 6, ended: 8),
            run("s", .stopped, started: 7, ended: 7),
        ])
        #expect(columns[.queued]?.map(\.id) == ["q"])
        #expect(columns[.working]?.map(\.id) == ["w", "p"])
        #expect(columns[.needsYou]?.map(\.id) == ["n"])
        #expect(columns[.done]?.map(\.id) == ["d", "f", "s"])  // newest ended first
        #expect(RunBoardColumn.allCases.map(\.title) == ["Queued", "Working", "Needs You", "Done"])
    }

    @Test func liveRunsKeepStartOrder() {
        let columns = RunListModel.columns([run("b", .working, started: 20), run("a", .working, started: 10)])
        #expect(columns[.working]?.map(\.id) == ["a", "b"])
        #expect(RunListModel.liveOrder([run("x", .done, started: 1, ended: 2),
                                        run("b", .working, started: 20), run("a", .needsYou, started: 10)])
                == ["a", "b"])
    }

    @Test func stateChips() {
        let chips = RunState.allCases.map { RunListModel.chip(for: $0) }
        #expect(chips.map(\.title) == ["Queued", "Working", "Needs You", "Paused", "Done", "Failed", "Stopped"])
        #expect(RunListModel.chip(for: .needsYou).icon == .hand && RunListModel.chip(for: .needsYou).tone == .waiting)
        #expect(RunListModel.chip(for: .failed).tone == .error && RunListModel.chip(for: .done).tone == .ok)
    }
}

// MARK: - SteerTargetModelTests

@MainActor
@Suite struct SteerTargetModelTests {
    @Test func clickSelectsAndEscapeClears() {
        let model = SteerTargetModel()
        model.select("run-a")
        #expect(model.target == "run-a")
        model.clear()
        #expect(model.target == nil)
    }

    @Test func numberSelectsThroughTheLookup() {
        let model = SteerTargetModel()
        let numbers: [Int: RunID] = [1: "run-a", 2: "run-b"]
        #expect(model.select(number: 2, lookup: { numbers[$0] }))
        #expect(model.target == "run-b")
        #expect(model.select(number: 7, lookup: { numbers[$0] }) == false)
        #expect(model.target == "run-b")
        #expect(model.select(number: 0, lookup: { numbers[$0] }) == false)
    }

    @Test func targetSurvivesReorderingButNotTheRunEnding() {
        let model = SteerTargetModel()
        model.select("run-b")
        model.reconcile(liveIDs: ["run-c", "run-b", "run-a"])
        #expect(model.target == "run-b")
        model.reconcile(liveIDs: ["run-a", "run-c"])
        #expect(model.target == nil)
    }
}

// MARK: - SteeringComposerModelTests

@Suite struct SteeringComposerModelTests {
    @Test func returnSteersAtTheNextStep() {
        #expect(SteeringComposerModel.action(for: .returnKey, modifiers: []) == .steer(.nextStep))
    }

    @Test func optionReturnQueues() {
        #expect(SteeringComposerModel.action(for: .returnKey, modifiers: [.option]) == .steer(.queue))
    }

    @Test func commandPeriodInterrupts() {
        #expect(SteeringComposerModel.action(for: .period, modifiers: [.command]) == .steer(.interrupt))
        #expect(SteeringComposerModel.action(for: .period, modifiers: []) == .none)
    }

    @Test func shiftReturnIsANewLineAndEscapeLetsGo() {
        #expect(SteeringComposerModel.action(for: .returnKey, modifiers: [.shift]) == .none)
        #expect(SteeringComposerModel.action(for: .escape, modifiers: []) == .release)
    }

    @Test func placeholderNamesTheTarget() {
        #expect(SteeringComposerModel.placeholder(targetTask: nil) == "Pick an agent to steer")
        #expect(SteeringComposerModel.placeholder(targetTask: "Compare M4 laptop prices") ==
                "Steer \u{201C}Compare M4 laptop prices\u{201D}")
        let long = String(repeating: "a", count: 60)
        #expect(SteeringComposerModel.placeholder(targetTask: long) ==
                "Steer \u{201C}\(String(repeating: "a", count: 39))\u{2026}\u{201D}")
    }

    @Test func notesAreTrimmedAndBoundedAndAnInterruptMayBeEmpty() {
        #expect(SteeringComposerModel.note(from: "  Skip refurbished  ", how: .nextStep) == "Skip refurbished")
        #expect(SteeringComposerModel.note(from: "   ", how: .nextStep) == nil)
        #expect(SteeringComposerModel.note(from: String(repeating: "x", count: 4001), how: .queue) == nil)
        #expect(SteeringComposerModel.note(from: "", how: .interrupt) == SteeringComposerModel.defaultInterruptNote)
    }
}
