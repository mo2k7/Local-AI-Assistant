#if os(macOS)
import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp

// Session 4 binds Session 1's Resume (`run.resume`), RunStore's rewind (an ended run that
// starts again is followed again) and RichMarkdownView for a run's answer.

@MainActor
private final class S1AllowAuth: OwnerAuthorizing {
    func authorize(reason: String) async -> Bool { true }
}

@MainActor
private func snap(_ id: String, _ state: RunState) -> RunSnapshot {
    RunSnapshot(id: id, spec: RunSpec(task: "Update dependencies", workspaceID: "general"), state: state, step: "",
                startedMs: 1, tokens: 0, costUSD: 0, filesTouched: 0, approvalsWaiting: 0)
}

@MainActor
private func environment(store: RunStore, client: PreviewRunsClient) -> WorkspaceEnvironment {
    WorkspaceEnvironment(store: store, client: client,
                         workspaces: WorkspaceStore(persistence: InMemoryWorkspacePersistence(), auth: S1AllowAuth()),
                         grantFolder: { _ in })
}

@Suite("Session 1 bindings: resume, rewind, rich answers")
@MainActor
struct Session1BindingTests {
    @Test func resumeGoesOnFromWhereItStoppedAndFollowsTheRun() async {
        let store = RunStore()
        store.upsert(snap("r1", .stopped))
        let client = PreviewRunsClient()
        let env = environment(store: store, client: client)
        await env.resume("r1")
        env.openRun("r1")
        await Task.yield()
        #expect(client.resumed == ["r1"])
        #expect(client.subscribed == ["r1"])
        #expect(store.entry("r1")?.snapshot.state == .working)
        #expect(env.index.liveIDs.contains("r1"))
        #expect(env.toast == "Resumed. It goes on from where it stopped.")
    }

    /// The card and the steer box say who stopped a run, as the backend tells it: only the
    /// owner's own stop reads "Stopped by you" (a restart under a working agent doesn't).
    @Test func aStoppedRunSaysWhoStoppedIt() {
        var restarted = snap("s1", .stopped)
        restarted.reason = "Stopped when the agent restarted"
        #expect(RunCardFacts.stepLine(restarted) == "Stopped when the agent restarted")
        #expect(RunPresentation.stepLabel(restarted) == "Stopped when the agent restarted")
        var mine = snap("s2", .stopped)
        mine.reason = "Stopped by you"
        #expect(RunCardFacts.stepLine(mine) == "Stopped by you" && RunPresentation.stepLabel(mine) == "Stopped by you")
        let unknown = snap("s3", .stopped)
        #expect(RunCardFacts.stepLine(unknown) == "Stopped" && RunPresentation.stepLabel(unknown) == "Stopped")
        #expect(RunCardFacts.make(restarted, nowMs: 0).showsResume)  // it can go on
    }

    @Test func onlyStoppedAndFailedRunsOfferResume() {
        #expect(RunCardFacts.make(snap("a", .stopped), nowMs: 0).showsResume)
        #expect(RunCardFacts.make(snap("b", .failed), nowMs: 0).showsResume)
        #expect(!RunCardFacts.make(snap("c", .done), nowMs: 0).showsResume)
        #expect(!RunCardFacts.make(snap("d", .working), nowMs: 0).showsResume)
    }

    @Test func rewindingAnEndedRunFollowsItAgain() async {
        let store = RunStore()
        store.upsert(snap("r2", .done))
        let client = PreviewRunsClient()
        let env = environment(store: store, client: client)
        await env.rewind("r2", checkpoint: "ckpt-1")
        env.openRun("r2")
        await Task.yield()
        #expect(client.rewound == ["ckpt-1"])
        #expect(client.subscribed == ["r2"])
    }

    /// The inspector's one pause control and ⌘⌥P: Pause, Don't Pause while it's about to,
    /// Continue once it waits.
    @Test func pauseDontPauseAndContinueFromTheWindow() async {
        let store = RunStore()
        var working = snap("r4", .working)
        store.upsert(working)
        let client = PreviewRunsClient()
        let env = environment(store: store, client: client)
        await env.togglePause("r4")
        #expect(client.paused == ["r4"] && store.entry("r4")?.snapshot.state == .paused)
        await env.togglePause("r4")
        #expect(client.continued == ["r4"] && store.entry("r4")?.snapshot.state == .working)
        working.reason = RunCardActions.pausingReason
        store.upsert(working)
        #expect(RunCardActions.pauseControl(state: .working, reason: working.reason) == .cancelPause)
        await env.togglePause("r4")  // about to pause: Don't Pause takes it back
        #expect(client.continued == ["r4", "r4"] && client.paused == ["r4"])

        env.select("r4")  // ⌘⌥P acts on the agent the composer steers
        await env.togglePauseOfTarget()
        #expect(client.paused == ["r4", "r4"])
        store.upsert(snap("r5", .done))
        env.select("r5")
        await env.togglePauseOfTarget()  // an ended run has nothing to pause
        #expect(client.paused == ["r4", "r4"] && client.continued == ["r4", "r4"])
    }

    @Test func theInspectorShowsThePauseControlForALiveRun() throws {
        let store = RunStore()
        store.upsert(snap("r6", .working))
        let entry = try #require(store.entry("r6"))
        let shots = WorkspaceRender.allModes(
            AnyView(RunInspectorView(entry: entry, layout: LocalLayoutProvider(), actions: RunInspectorActions())
                .frame(width: 420, height: 520)), name: "inspector-pause")
        let light = try #require(shots.light)
        let dark = try #require(shots.dark)
        #expect(WorkspaceRender.meanLuminance(dark) < WorkspaceRender.meanLuminance(light))
    }

    @Test func stoppedCardsAndTheInspectorRenderResume() throws {
        let store = RunStore()
        store.upsert(snap("r3", .failed))
        let entry = try #require(store.entry("r3"))
        let views: [(String, AnyView)] = [
            ("card-resume", AnyView(AgentRunCard(entry: entry, number: nil, isTarget: false, isSelected: false, onSelect: {},
                                                 onSteer: {}, onStop: {}, onResume: {}).frame(width: 260))),
            ("inspector-resume", AnyView(RunInspectorView(entry: entry, layout: LocalLayoutProvider(),
                                                          actions: RunInspectorActions()).frame(width: 420, height: 520))),
        ]
        for (name, view) in views {
            let shots = WorkspaceRender.allModes(view, name: name)
            let light = try #require(shots.light, "\(name)")
            let dark = try #require(shots.dark, "\(name)")
            #expect(WorkspaceRender.meanLuminance(dark) < WorkspaceRender.meanLuminance(light), "\(name)")
        }
    }
}

/// The answer is model text: an untrusted principal. It renders through Session 1's
/// RichMarkdownView (Markdown, math, code) fail-closed: no link opens anything (not even a
/// web page), invisible characters are escaped, and its size is capped in characters,
/// paragraphs and lines (each line is at most one block or list item).
@Suite("Run answer text")
@MainActor
struct RunAnswerTextTests {
    @Test func linksKeepTheirWordsAndNothingOpens() throws {
        let prepared = RunAnswerText.prepared(
            "See [the file](file:///etc/passwd) and [the docs](https://example.com/a) and [app](x-app://do)")
        let attributed = RichMarkdownText.attributed(prepared)
        #expect(String(attributed.characters).contains("the file"))
        #expect(String(attributed.characters).contains("the docs"))
        // Session 1's guard hands allowed (web) links to the surrounding handler; the answer's
        // handler discards every one, so a run's answer opens nothing.
        let source = try Self.panelSource()
        #expect(source.contains(".environment(\\.openURL, OpenURLAction { _ in .discarded })"))
        #expect(source.contains(".tint(Theme.fg1)"))
    }

    @Test func aWallOfLinesIsCappedInWhatTheParserMakes() {
        for line in ["# heading", "- item", "| a | b |", "plain"] {
            let wall = Array(repeating: line, count: 10_000).joined(separator: "\n")
            let prepared = RunAnswerText.prepared(wall)
            #expect(prepared.split(separator: "\n", omittingEmptySubsequences: false).count <= RunAnswerText.maxLines + 1, "\(line)")
            let blocks = RichMarkdownParser.parse(prepared, streaming: false)
            let views = blocks.reduce(0) { total, block in
                switch block {
                case .bullet(let items, _), .numbered(_, let items, _): return total + items.count
                case .table(_, let rows): return total + rows.count + 1
                default: return total + 1
                }
            }
            #expect(views <= RunAnswerText.maxLines + 1, "\(line): \(views)")
        }
    }

    @Test func invisibleControlCharactersAreEscaped() {
        let prepared = RunAnswerText.prepared("safe\u{202E}txt.exe\r\nnext")
        #expect(!prepared.contains("\u{202E}"))
        #expect(prepared.contains("⟨U+202E⟩"))
        #expect(prepared == "safe⟨U+202E⟩txt.exe\nnext")
    }

    @Test func markdownMathAndCodeArePassedThrough() {
        let text = "**Area** is $\\pi r^2$.\n\n```swift\nlet r = 2\n```"
        #expect(RunAnswerText.prepared(text) == text)
    }

    @Test func veryLongAnswersAreCapped() {
        let prepared = RunAnswerText.prepared(String(repeating: "a", count: RunAnswerText.maxCharacters + 500))
        #expect(prepared.count == RunAnswerText.maxCharacters + 1)
        #expect(prepared.hasSuffix("…"))
    }

    @Test func manyParagraphsAreCappedInTotal() {
        let huge = Array(repeating: "b", count: RunAnswerText.maxParagraphs + 300).joined(separator: "\n\n")
        let prepared = RunAnswerText.prepared(huge)
        #expect(prepared.components(separatedBy: "\n\n").count == RunAnswerText.maxParagraphs)
    }

    static func panelSource() throws -> String {
        try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../AIAgentUI/Workspace/Views/RunTimelinePanel.swift").standardized, encoding: .utf8)
    }

    @Test func theAnswerDrawsThroughRichMarkdown() throws {
        let source = try Self.panelSource()
        #expect(source.contains("RichMarkdownView(text: Self.prepared(text), isStreaming: isStreaming)"))
        #expect(!source.contains("AttributedString(markdown"))
    }

    @Test func aStreamingAnswerWithMathRenders() throws {
        let view = RunAnswerText(text: "The area is $\\pi r^2$.\n\nNext, **the volume** is", isStreaming: true)
            .frame(width: 420)
        let shots = WorkspaceRender.allModes(view, name: "answer-rich")
        let light = try #require(shots.light)
        let dark = try #require(shots.dark)
        #expect(WorkspaceRender.meanLuminance(dark) < WorkspaceRender.meanLuminance(light))
    }
}
#endif
