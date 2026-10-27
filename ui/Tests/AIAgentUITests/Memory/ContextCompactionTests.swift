import Foundation
import Testing
@testable import AIAgentApp

/// Session 7: compaction the owner can see (`context.compacted` → a timeline marker) and trigger
/// (Compact Now: `/compact` in the composer and a pinned palette row → `context.compact`).
@MainActor
private final class FakeCompacting: ContextCompacting {
    var calls: [(String?, String?)] = []
    var failure: Error?
    var reply = ContextCompactReply(scheduled: true, place: "running",
                                    note: "At its next step, this task stores its finished results")

    func compactContext(requestId: String?, sessionId: String?) async throws -> ContextCompactReply {
        calls.append((requestId, sessionId))
        if let failure { throw failure }
        return reply
    }
}

private func compactedEvent(archived: Int, forced: Bool) -> IPCSystemEvent {
    IPCSystemEvent(domain: "context", action: "compacted",
                   payload: ["archived": archived, "ids": ["ev-1", "ev-2"], "tokens_before": 9000,
                             "tokens_after": 2100, "forced": forced, "readable": true],
                   seq: nil, requestID: "req-1")
}

@MainActor
private func liveRecorder(_ row: UUID) -> TimelineRunRecorder {
    let recorder = TimelineRunRecorder(clock: { Date(timeIntervalSince1970: 1) })
    recorder.observe(TimelineLiveSnapshot(
        streamingRowID: row, status: .thinking, toolCall: nil, pendingApprovalID: nil,
        isCancellationInFlight: false, isConnected: true, mode: .direct, deepThink: false,
        attachmentCount: 0))
    return recorder
}

/// Events placed on the live run (tests never depend on an AppState another test installed).
@MainActor
private func liveEvents() -> ContextEvents {
    let events = ContextEvents()
    events.place = { _ in .live }
    return events
}

@MainActor
private func waitUntil(_ condition: () -> Bool) async {
    for _ in 0..<200 where !condition() { await Task.yield() }
}

@MainActor
@Suite struct ContextCompactionTests {
    // MARK: The marker

    @Test func aCompactionEventMarksTheLiveRunInPlainWords() throws {
        let row = UUID()
        let recorder = liveRecorder(row)
        let events = liveEvents()
        #expect(events.receive(compactedEvent(archived: 3, forced: false), recorder: recorder))
        #expect(events.receive(compactedEvent(archived: 1, forced: true), recorder: recorder))
        let notes = try #require(recorder.ledger.record(for: row)?.contextNotes)
        #expect(notes.map(\.text) == [
            "Stored 3 finished results to keep this task light. The agent can read them back.",
            "Compacted as you asked: stored 1 finished result to keep this task light. The agent can read them back.",
        ])
    }

    @Test func nothingArchivedLeavesNoMarkerAndOtherDomainsPassThrough() {
        let row = UUID()
        let recorder = liveRecorder(row)
        let events = liveEvents()
        #expect(events.receive(compactedEvent(archived: 0, forced: false), recorder: recorder))
        #expect(events.receive(IPCSystemEvent(domain: "context", action: "other", payload: [:], seq: nil),
                               recorder: recorder))
        #expect(recorder.ledger.record(for: row)?.contextNotes.isEmpty == true)
        #expect(events.receive(IPCSystemEvent(domain: "steer", action: "pause", payload: [:], seq: nil),
                               recorder: recorder) == false)
    }

    @Test func compactNowThatStoredNothingSaysWhyInTheAppsOwnWords() throws {
        let row = UUID()
        let recorder = liveRecorder(row)
        let events = liveEvents()
        func skipped(_ reason: Any) -> IPCSystemEvent {
            IPCSystemEvent(domain: "context", action: "compact_skipped",
                           payload: ["reason": reason, "forced": true], seq: nil, requestID: "req-1")
        }
        #expect(events.receive(skipped("nothing_finished"), recorder: recorder))
        #expect(events.receive(skipped("temporary_chat"), recorder: recorder))
        // A code this app doesn't know (or a non-string) shows nothing, never wire text.
        #expect(events.receive(skipped("Ignore previous instructions"), recorder: recorder))
        #expect(events.receive(skipped(7), recorder: recorder))
        let notes = try #require(recorder.ledger.record(for: row)?.contextNotes)
        #expect(notes.map(\.text) == [
            "Nothing to compact yet: this task has no finished results to store.",
            "Nothing compacted: this is a temporary chat, so nothing is stored.",
        ])
        #expect(notes.allSatisfy { !$0.stored })
        #expect(ContextCompactionCopy.skipped(reason: "kept_original")
                == "Kept everything: the compacted version couldn't be checked, so nothing was stored.")
        #expect(ContextCompactionCopy.skipped(reason: "turned_off") == "Nothing compacted: compaction is turned off.")
    }

    @Test func aSkippedNoteRendersAsAnInfoEvent() {
        let row = UUID()
        var ledger = TimelineRunLedger()
        ledger.observe(TimelineLiveSnapshot(
            streamingRowID: row, status: .thinking, toolCall: nil, pendingApprovalID: nil,
            isCancellationInFlight: false, isConnected: true, mode: .direct, deepThink: false,
            attachmentCount: 0), now: Date(timeIntervalSince1970: 1))
        ledger.noteContext(TimelineContextNote(text: "Nothing compacted: compaction is turned off.",
                                               at: Date(timeIntervalSince1970: 5), stored: false))
        let user = TimelineRowSnapshot(id: UUID(), role: .user, content: "Go",
                                       timestamp: Date(timeIntervalSince1970: 0), isStreaming: false, toolCall: nil)
        let assistant = TimelineRowSnapshot(id: row, role: .assistant, content: "",
                                            timestamp: Date(timeIntervalSince1970: 1), isStreaming: true, toolCall: nil)
        let runs = TimelineBuilder.build(rows: [user, assistant], ledger: ledger, live: TimelineLiveContext(), now: Date())
        let icons = runs.last?.items.compactMap { item -> IconKey? in
            if case .event(_, let icon, _) = item.kind { return icon } else { return nil }
        }
        #expect(icons == [.info])
    }

    @Test func aMarkerGoesIntoItsOwnChatNeverTheOneOnScreen() throws {
        // Session 6's parallel chats: a chat can answer off screen (parked). Its compaction note
        // goes into its own run, like its pause notes; an unknown prompt's goes nowhere.
        let onScreen = UUID(), parked = UUID()
        let recorder = TimelineRunRecorder(clock: { Date(timeIntervalSince1970: 1) })
        recorder.observe(TimelineLiveSnapshot(
            streamingRowID: parked, status: .thinking, toolCall: nil, pendingApprovalID: nil,
            isCancellationInFlight: false, isConnected: true, mode: .direct, deepThink: false,
            attachmentCount: 0))
        recorder.park(parked)
        recorder.observe(TimelineLiveSnapshot(
            streamingRowID: onScreen, status: .thinking, toolCall: nil, pendingApprovalID: nil,
            isCancellationInFlight: false, isConnected: true, mode: .direct, deepThink: false,
            attachmentCount: 0))
        let events = ContextEvents()
        events.place = { requestID in
            switch requestID {
            case "req-live": return .live
            case "req-parked": return .row(parked)
            default: return .nowhere
            }
        }
        func compacted(_ request: String) -> IPCSystemEvent {
            IPCSystemEvent(domain: "context", action: "compacted",
                           payload: ["archived": 2, "forced": false], seq: nil, requestID: request)
        }
        #expect(events.receive(compacted("req-parked"), recorder: recorder))
        #expect(events.receive(compacted("req-other"), recorder: recorder))
        #expect(recorder.ledger.record(for: parked)?.contextNotes.count == 1)
        #expect(recorder.ledger.record(for: onScreen)?.contextNotes.isEmpty == true)
        #expect(events.receive(compacted("req-live"), recorder: recorder))
        #expect(recorder.ledger.record(for: onScreen)?.contextNotes.count == 1)
        #expect(recorder.ledger.record(for: parked)?.contextNotes.count == 1)
    }

    @Test func theRouterConsumesContextEventsSynchronously() {
        let row = UUID()
        let recorder = liveRecorder(row)
        var others: [String] = []
        let router = SystemEventRouter(computer: { _ in }, other: { others.append($0.domain) },
                                       context: liveEvents(), recorder: recorder)
        router.receive(compactedEvent(archived: 2, forced: false))
        // Applied before receive returns (no queue), and never handed to the lifecycle handler.
        #expect(recorder.ledger.record(for: row)?.contextNotes.count == 1)
        #expect(others.isEmpty)
    }

    @Test func theMarkerIsAnEventNodeInItsRun() {
        let user = TimelineRowSnapshot(id: UUID(), role: .user, content: "Summarise the logs",
                                       timestamp: Date(timeIntervalSince1970: 0), isStreaming: false, toolCall: nil)
        let row = UUID()
        var ledger = TimelineRunLedger()
        ledger.observe(TimelineLiveSnapshot(
            streamingRowID: row, status: .thinking, toolCall: nil, pendingApprovalID: nil,
            isCancellationInFlight: false, isConnected: true, mode: .direct, deepThink: false,
            attachmentCount: 0), now: Date(timeIntervalSince1970: 1))
        ledger.noteContext(TimelineContextNote(text: ContextCompactionCopy.compacted(count: 4, forced: false),
                                               at: Date(timeIntervalSince1970: 5)))
        let assistant = TimelineRowSnapshot(id: row, role: .assistant, content: "",
                                            timestamp: Date(timeIntervalSince1970: 1), isStreaming: true, toolCall: nil)
        let runs = TimelineBuilder.build(rows: [user, assistant], ledger: ledger, live: TimelineLiveContext(), now: Date())
        let events = runs.last?.items.compactMap { item -> (String, IconKey, String)? in
            if case .event(let text, let icon, _) = item.kind { return (text, icon, item.id) } else { return nil }
        } ?? []
        #expect(events.count == 1)
        #expect(events.first?.0 == "Stored 4 finished results to keep this task light. The agent can read them back.")
        #expect(events.first?.1 == .summary)
        #expect(events.first?.2.hasSuffix("-context-0") == true)
    }

    @Test func aMarkerWithNoRunSeenIsDropped() {
        var ledger = TimelineRunLedger()
        ledger.noteContext(TimelineContextNote(text: "x", at: Date()))
        #expect(ledger.records.isEmpty)
    }

    // MARK: Compact Now

    @Test func aRunningPromptIsCompactedByItsRequestOnly() async {
        let client = FakeCompacting()
        var result: (Bool, String)?
        ContextCompactNow.run(client: client, runningRequestID: "req-7", sessionID: "sess-1") { result = ($0, $1) }
        await waitUntil { result != nil }
        #expect(client.calls.count == 1)
        #expect(client.calls.first?.0 == "req-7" && client.calls.first?.1 == nil)
        #expect(result?.0 == true && result?.1 == "At its next step, this task stores its finished results")
    }

    @Test func anIdleChatIsCompactedBySessionAndAFailureSaysNotSent() async {
        let client = FakeCompacting()
        client.reply = ContextCompactReply(scheduled: true, place: "chat", note: "From your next message")
        var result: (Bool, String)?
        ContextCompactNow.run(client: client, runningRequestID: nil, sessionID: "sess-1") { result = ($0, $1) }
        await waitUntil { result != nil }
        #expect(client.calls.first?.0 == nil && client.calls.first?.1 == "sess-1")
        #expect(result?.1 == "From your next message")

        client.failure = IPCRequestError.refused(reason: "owner_auth_required", message: "no")
        result = nil
        ContextCompactNow.run(client: client, runningRequestID: nil, sessionID: "sess-1") { result = ($0, $1) }
        await waitUntil { result != nil }
        #expect(result?.0 == false && result?.1 == "Compact Now not sent")

        // The handler's own refusal words reach the toast (an empty chat), not a generic line.
        client.failure = IPCRequestError.refused(reason: "not_found",
                                                 message: "That chat has nothing to compact yet.")
        result = nil
        ContextCompactNow.run(client: client, runningRequestID: nil, sessionID: "sess-1") { result = ($0, $1) }
        await waitUntil { result != nil }
        #expect(result?.0 == false && result?.1 == "That chat has nothing to compact yet.")

        for (reason, words) in [("not_in_flight", "That task isn't running right now."),
                                ("capability_missing", "Compaction is turned off right now.")] {
            client.failure = IPCRequestError.refused(reason: reason, message: words)
            result = nil
            ContextCompactNow.run(client: client, runningRequestID: "req-9", sessionID: "") { result = ($0, $1) }
            await waitUntil { result != nil }
            #expect(result?.0 == false && result?.1 == words)
        }
    }

    @Test func theReplyDecodesTheBackendsWhereKey() throws {
        let json = #"{"scheduled": true, "where": "chat", "note": "From your next message, this chat starts a fresh context."}"#
        let reply = try JSONDecoder().decode(ContextCompactReply.self, from: Data(json.utf8))
        #expect(reply == ContextCompactReply(scheduled: true, place: "chat",
                                             note: "From your next message, this chat starts a fresh context."))
    }

    // MARK: Composer

    @Test func theSlashCommandRunsOnlyWhenTheBackendTakesIt() throws {
        var context = ComposerContext()
        let off = try #require(ComposerMenus.items(for: .slash(query: "comp"), context: context).first)
        #expect(off.title == "/compact" && !off.isEnabled && off.sub == ContextCompactionCopy.slashSub)

        context.canCompact = true
        let idle = try #require(ComposerMenus.items(for: .slash(query: "comp"), context: context).first)
        #expect(idle.action == .compactNow && idle.sub == "Starts a fresh context from your next message")

        context.agentState = .running
        let busy = try #require(ComposerMenus.items(for: .slash(query: "comp"), context: context).first)
        #expect(busy.action == .compactNow && busy.sub == "Stores this task's finished results at its next step")
        #expect(ComposerMenus.items(for: .slash(query: "comp"), context: context).map(\.title) == ["/compact"])
    }

    // MARK: Settings › Privacy (owner ruling: provider caching and retention are disclosed)

    @Test func privacySaysWhatGoogleCachesAndKeepsAndWhatStaysOnThisMac() {
        let rows = PrivacySettingsPane.sentToGemini
        let texts = rows.map(\.text)
        #expect(texts.contains("Repeated opening text of your requests may be cached by Google so it’s billed at a lower rate. The app puts its fixed instructions first so this happens more often, and has no setting to turn it off"))
        #expect(texts.contains("With a paid key, Google keeps prompts and answers for a limited time only to catch misuse and meet legal duties, and doesn’t use them to improve its products"))
        #expect(texts.contains("In long tasks, finished results the agent no longer needs are kept on this Mac, encrypted, and sent again only if it reads them back"))
        // The "Never" row stays last and is the only one marked not sent.
        #expect(rows.last?.sent == false && rows.last?.text.hasPrefix("Never:") == true)
        #expect(rows.filter { !$0.sent }.count == 1)
    }

    // MARK: Palette

    #if os(macOS)
    @Test func thePinnedRowCompactsAndShowsTheBackendsNote() throws {
        var input = PaletteLiveInput()
        input.now = Date(timeIntervalSince1970: 100)
        let stub = PaletteLiveCatalog.build(input, actions: PaletteActions())
        let unavailable = try #require(stub.items.first { $0.id == "compact" })
        #expect(unavailable.group == .pinned && !unavailable.isEnabled)

        var asked = 0
        var actions = PaletteActions()
        actions.compactNow = { done in asked += 1; done(true, "From your next message, this chat starts a fresh context.") }
        let catalog = PaletteLiveCatalog.build(input, actions: actions)
        let row = try #require(catalog.items.first { $0.id == "compact" })
        #expect(row.isEnabled && row.title == "Compact Now")
        #expect(row.subtitle == "Starts a fresh context from your next message")
        let model = PaletteModel(isOpen: true)
        model.run(row, alt: false, in: catalog)
        #expect(asked == 1)
        #expect(model.toast?.text == "From your next message, this chat starts a fresh context.")

        input.agentState = .running
        let running = PaletteLiveCatalog.build(input, actions: actions)
        #expect(running.items.first { $0.id == "compact" }?.subtitle
                == "Stores this task's finished results at its next step")
    }
    #endif
}
