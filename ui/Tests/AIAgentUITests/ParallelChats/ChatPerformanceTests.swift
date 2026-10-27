#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import AIAgentApp

/// Session 6 performance gates for the chat window: the real `AppState`, its `IPCClient`
/// (frames fed through the real socket parser and dispatcher), and the real window view
/// (sidebar with live dots, timeline, composer) drawn offscreen. Main-thread CPU per frame is
/// measured (store updates, IPC hops, SwiftUI update, layout and draw), not wall time, so other
/// processes on the machine don't count. Timing gates need the machine to themselves:
/// `AI_AGENT_PERF_GATE=1 swift test --package-path ui --filter ChatPerformanceTests`.
enum ChatPerf {
    static let gate = ProcessInfo.processInfo.environment["AI_AGENT_PERF_GATE"] == "1"
    static let chats = (1...6).map { "chat-\($0)" }

    static func cpuNanoseconds() -> UInt64 { clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) }

    @MainActor static func framesPerSecond() -> Int {
        max(NSScreen.screens.map(\.maximumFramesPerSecond).max() ?? 0, 120)
    }

    static func ms(_ ns: UInt64) -> String { String(format: "%.2fms", Double(ns) / 1_000_000) }

    static func percentile(_ values: [UInt64], _ fraction: Double) -> UInt64 {
        let sorted = values.sorted()
        return sorted[min(sorted.count - 1, Int(Double(sorted.count) * fraction))]
    }

    /// A realistic stored conversation: 50 turns of Markdown, code and lists.
    static let historyCount = Int(ProcessInfo.processInfo.environment["AI_AGENT_PERF_HISTORY"] ?? "") ?? 50

    static var history: String {
        let messages = (0..<historyCount).map { index -> String in
            let role = index.isMultiple(of: 2) ? "user" : "assistant"
            let content = index.isMultiple(of: 2)
                ? "Question \(index): how do I make the importer handle the March statements?"
                : "Here is the plan for step \(index):\\n\\n1. Parse the **CSV** header.\\n2. Map the columns.\\n\\n"
                  + "```swift\\nlet rows = try parse(file)\\nfor row in rows { importer.add(row) }\\n```\\n\\n"
                  + "That keeps the totals right for every account."
            return "{\"message_id\":\"m\(index)\",\"role\":\"\(role)\",\"content\":\"\(content)\","
                + "\"created_at\":\(1_700_000_000 + index),\"turn_index\":\(index)}"
        }
        return "{\"messages\":[\(messages.joined(separator: ","))],\"direction\":\"latest\","
            + "\"oldest_turn_index\":0,\"newest_turn_index\":\(historyCount - 1),\"has_older\":false}"
    }

    static var rpc: [String: String] {
        let sessions = chats.enumerated().map { index, id in
            "{\"session_id\":\"\(id)\",\"title\":\"Project chat \(index + 1)\",\"memory_mode\":\"on\","
                + "\"created_at\":1,\"updated_at\":\(100 - index),\"last_activity\":\(100 - index),"
                + "\"status\":\"active\",\"store_version\":1}"
        }
        var table = ChatFixtures.rpc
        table["session.list"] = "[\(sessions.joined(separator: ","))]"
        table["session.list_since"] = "{\"sessions\":[\(sessions.joined(separator: ","))],\"max_version\":1}"
        table["session.history_page"] = history
        return table
    }
}

@MainActor
final class ChatPerfFixture {
    let backend: FakeChatBackend
    let app = AppState.shared
    let client: IPCClient
    let host: NSHostingView<AnyView>
    let window: NSWindow
    /// Session id → its prompt's request id.
    var prompts: [String: String] = [:]
    private var tokens: [String: Double] = [:]
    private var sent: [String: Int] = [:]

    private init(backend: FakeChatBackend) {
        self.backend = backend
        client = app.ipcClientForSkillsInbox
        host = NSHostingView(rootView: AnyView(DesktopWorkspaceView(model: AgentWindowModel(), appState: AppState.shared)))
        window = NSWindow(contentRect: CGRect(x: -4_000, y: -4_000, width: 1280, height: 860),
                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
    }

    static func make() async throws -> ChatPerfFixture {
        let fixture = ChatPerfFixture(backend: try FakeChatBackend(rpcContent: ChatPerf.rpc))
        fixture.client.configureAuthToken("chat-perf-\(UUID().uuidString)")
        try await fixture.client.connect(toWebSocketURL: fixture.backend.start())
        #expect(await eventually(10) {
            fixture.app.isConnected && fixture.app.sessions.count == ChatPerf.chats.count
                && !fixture.app.isSessionHistoryLoading
        })
        return fixture
    }

    func open(_ sessionID: String) async {
        guard let session = app.sessions.first(where: { $0.sessionId == sessionID }) else { return }
        await app.switchSession(session)
        _ = await eventually(5) { self.app.activeSessionId == sessionID && !self.app.isSessionHistoryLoading }
    }

    /// Opens `sessionID` and starts a prompt in it.
    func start(_ sessionID: String) async {
        await open(sessionID)
        let before = backend.requests("prompt").count
        _ = await app.sendPrompt(text: "Write a long, careful answer for \(sessionID)", extraInputPaths: [])
        _ = await eventually(5) { self.backend.requests("prompt").count > before }
        prompts[sessionID] = backend.requests("prompt").last?.id
    }

    /// The backend's frames, through the real parser and dispatcher.
    func ingest(_ message: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: message) else { return }
        data.append(0x0A)
        client.socketManager.ingest(data)
    }

    /// `rate` tokens a second into every running chat for one frame; a usage.changed every 12th.
    func stream(frameSeconds: Double, rate: Double) {
        for (session, request) in prompts {
            tokens[session, default: 0] += rate * frameSeconds
            while Double(sent[session, default: 0]) + 1 <= tokens[session, default: 0] {
                let n = sent[session, default: 0] + 1
                sent[session] = n
                let delta = n.isMultiple(of: 40) ? "word\(n).\n\n" : (n.isMultiple(of: 9) ? "**word\(n)** " : "word\(n) ")
                ingest(["jsonrpc": "2.0", "id": request, "type": "stream", "delta": delta, "done": false])
                if n.isMultiple(of: 12) {
                    let totals: [String: Any] = ["calls": 1, "tokens_in": 12_000, "tokens_out": n * 3,
                                                 "tokens_thinking": 0, "tokens_cached": 8_000,
                                                 "cost_usd": Double(n) * 0.00001, "estimated": false]
                    ingest(["jsonrpc": "2.0", "id": UUID().uuidString, "type": "system",
                            "system": ["event": "lifecycle", "domain": "usage", "action": "changed",
                                       "payload": ["session_id": session, "request_id": request,
                                                   "request": totals, "chat": totals, "today": totals]]])
                }
            }
        }
    }

    func drawFrame() {
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
    }

    /// The composer's real text view (a keystroke goes through AppKit, as the owner's does).
    var composer: NSTextView? {
        func find(_ view: NSView) -> NSTextView? {
            if let text = view as? NSTextView, text.isEditable { return text }
            for child in view.subviews { if let found = find(child) { return found } }
            return nil
        }
        return find(host)
    }

    /// One keystroke into the composer, through `NSTextView.insertText` like a key press.
    func type(_ character: String) {
        guard let composer else { return }
        composer.insertText(character, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    func close() {
        client.disconnect()
        backend.stop()
        window.close()
    }
}

@Suite("Chat performance gate", .serialized)
@MainActor
struct ChatPerformanceTests {
    /// Five chats answer at once (four off screen) at 30 tokens/s each, with usage events,
    /// while the owner types into the visible chat's composer (through AppKit, as a key press).
    /// Main-thread CPU per frame at the display's highest rate: streaming frames p95 under half
    /// the frame and none over 8 ms (no stall while replies stream); a frame with a keystroke
    /// under 16 ms. Best of three 3-second trials, after a second for the window to settle.
    @Test(.enabled(if: ChatPerf.gate, "timing gate: run alone with AI_AGENT_PERF_GATE=1"))
    func severalChatsStreamWhileTheOwnerTypes() async throws {
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
        let fps = ChatPerf.framesPerSecond()
        let frame = 1.0 / Double(fps)
        let budget = UInt64(frame * 1_000_000_000)
        var p95s: [UInt64] = [], maxes: [UInt64] = [], keyMaxes: [UInt64] = []
        for trial in 1...3 {
            let fixture = try await ChatPerfFixture.make()
            defer { fixture.close() }
            for session in ChatPerf.chats.prefix(5) { await fixture.start(session) }
            #expect(fixture.prompts.count == 5)
            for _ in 0..<fps { fixture.drawFrame(); try? await Task.sleep(for: .milliseconds(8)) }
            var cpu: [UInt64] = [], keys: [UInt64] = []
            for index in 0..<(fps * 3) {
                let start = ChatPerf.cpuNanoseconds()
                fixture.stream(frameSeconds: frame, rate: 30)
                let typing = index.isMultiple(of: 4)
                if typing { fixture.type(index.isMultiple(of: 40) ? " " : "a") }
                await Task.yield()
                await Task.yield()
                fixture.drawFrame()
                let spent = ChatPerf.cpuNanoseconds() - start
                if typing { keys.append(spent) } else { cpu.append(spent) }
            }
            let p95 = ChatPerf.percentile(cpu, 0.95), maximum = cpu.max()!, keyMax = keys.max()!
            p95s.append(p95); maxes.append(maximum); keyMaxes.append(keyMax)
            print("PERF chats trial=\(trial) fps=\(fps) frames=\(cpu.count) cpu p50=\(ChatPerf.ms(ChatPerf.percentile(cpu, 0.5))) "
                  + "p95=\(ChatPerf.ms(p95)) max=\(ChatPerf.ms(maximum)) | keystroke frames max=\(ChatPerf.ms(keyMax)) "
                  + "| budget=\(ChatPerf.ms(budget))")
            #expect(ChatState.shared.currentInput.count >= fps * 3 / 4 - 1, "every keystroke reached the draft")
            ChatState.shared.currentInput = ""
            #expect(fixture.client.inFlightRequestIds.count == 5, "every chat kept answering")
        }
        #expect(p95s.min()! < budget / 2, "streaming p95 over half the \(fps) Hz frame")
        #expect(maxes.min()! < 8_000_000, "a main-thread stall over 8 ms while replies stream, in every trial")
        #expect(keyMaxes.min()! < 16_000_000, "a keystroke frame took 16 ms or more in every trial")
    }

    /// Switching chats: from a chat answering, to a chat answering off screen (restore and
    /// replay) and to an idle chat (its 50-message history over the socket), each drawn.
    /// Wall time from the click to the first frame drawn: p95 of 20 switches under 100 ms.
    @Test(.enabled(if: ChatPerf.gate, "timing gate: run alone with AI_AGENT_PERF_GATE=1"))
    func switchingChatsTakesUnder100Milliseconds() async throws {
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
        let fixture = try await ChatPerfFixture.make()
        defer { fixture.close() }
        for session in ChatPerf.chats.prefix(3) { await fixture.start(session) }
        fixture.stream(frameSeconds: 2, rate: 120)  // 240 tokens each, mostly off screen
        for _ in 0..<10 { fixture.drawFrame(); await Task.yield() }
        let clock = ContinuousClock()
        var walls: [Duration] = []
        let order = ["chat-1", "chat-4", "chat-2", "chat-5", "chat-3", "chat-6", "chat-1", "chat-2", "chat-4", "chat-3"]
        let targets = order + order.reversed()
        for target in targets {
            let start = clock.now
            let cpuStart = ChatPerf.cpuNanoseconds()
            await fixture.open(target)
            let switched = clock.now
            let cpuSwitch = ChatPerf.cpuNanoseconds() - cpuStart
            fixture.drawFrame()
            walls.append(clock.now - start)
            print("PERF switch \(target): switch wall=\(switched - start) cpu=\(ChatPerf.ms(cpuSwitch)) | first frame wall=\(clock.now - switched)")
            #expect(fixture.app.activeSessionId == target)
            for _ in 0..<5 { fixture.drawFrame(); await Task.yield() }
        }
        let worst = walls.sorted()[Int(Double(walls.count) * 0.95)]
        print("PERF switch walls=\(walls.map { String(format: "%.1fms", Double($0.components.attoseconds) / 1e15 + Double($0.components.seconds) * 1000) }) worst=\(worst)")
        #expect(worst < .milliseconds(100), "chat switch p95 was \(worst)")
        #expect(fixture.client.inFlightRequestIds.count == 3, "no chat stopped answering when switching")
    }
}
#endif

#if os(macOS)
/// Diagnostics (not a gate): which source of main-thread work costs what.
/// `AI_AGENT_PERF_PROFILE=1 swift test --package-path ui --filter ChatPerformanceProfile`
@Suite("Chat performance profile", .serialized)
@MainActor
struct ChatPerformanceProfile {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["AI_AGENT_PERF_PROFILE"] == "1"))
    func profileEachSource() async throws {
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
        let fps = ChatPerf.framesPerSecond()
        let frame = 1.0 / Double(fps)
        let fixture = try await ChatPerfFixture.make()
        defer { fixture.close() }
        for session in ChatPerf.chats.prefix(5) { await fixture.start(session) }
        let all = fixture.prompts
        let visible = fixture.app.activeSessionId
        func run(_ label: String, prompts: [String: String], typing: Bool) async {
            fixture.prompts = prompts
            for _ in 0..<20 { fixture.drawFrame(); await Task.yield() }
            var cpu: [UInt64] = []
            for index in 0..<(fps * 2) {
                let start = ChatPerf.cpuNanoseconds()
                fixture.stream(frameSeconds: frame, rate: 30)
                if typing, index.isMultiple(of: 4) { fixture.type("a") }
                await Task.yield()
                await Task.yield()
                fixture.drawFrame()
                cpu.append(ChatPerf.cpuNanoseconds() - start)
            }
            print("PROFILE \(label): p50=\(ChatPerf.ms(ChatPerf.percentile(cpu, 0.5))) p95=\(ChatPerf.ms(ChatPerf.percentile(cpu, 0.95))) max=\(ChatPerf.ms(cpu.max()!))")
        }
        await run("idle", prompts: [:], typing: false)
        await run("typing only", prompts: [:], typing: true)
        await run("background chats only", prompts: all.filter { $0.key != visible }, typing: false)
        await run("visible chat only", prompts: all.filter { $0.key == visible }, typing: false)
        await run("all chats", prompts: all, typing: false)
        await run("all chats + typing", prompts: all, typing: true)
        fixture.prompts = all
    }
}
#endif

#if os(macOS)
@Suite("Composer keystroke profile", .serialized)
@MainActor
struct ComposerKeystrokeProfile {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["AI_AGENT_PERF_PROFILE"] == "1"))
    func composerAlone() async throws {
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
        let host = NSHostingView(rootView: AnyView(
            MainInputAreaView(appState: .shared, recorder: .shared, isFileDropTargeted: .constant(false),
                              showFilePicker: .constant(false)).frame(width: 900)))
        let window = NSWindow(contentRect: CGRect(x: -4_000, y: -4_000, width: 900, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        func find(_ view: NSView) -> NSTextView? {
            if let text = view as? NSTextView, text.isEditable { return text }
            for child in view.subviews { if let found = find(child) { return found } }
            return nil
        }
        for _ in 0..<10 { host.layoutSubtreeIfNeeded(); host.displayIfNeeded(); await Task.yield() }
        let textView = try #require(find(host))
        var cpu: [UInt64] = []
        for index in 0..<200 {
            let start = ChatPerf.cpuNanoseconds()
            textView.insertText(index.isMultiple(of: 10) ? " " : "a", replacementRange: NSRange(location: NSNotFound, length: 0))
            await Task.yield(); await Task.yield()
            host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
            cpu.append(ChatPerf.cpuNanoseconds() - start)
        }
        print("PROFILE composer alone keystroke: p50=\(ChatPerf.ms(ChatPerf.percentile(cpu, 0.5))) p95=\(ChatPerf.ms(ChatPerf.percentile(cpu, 0.95))) max=\(ChatPerf.ms(cpu.max()!))")
        ChatState.shared.currentInput = ""
    }
}
#endif

#if os(macOS)
@Suite("Idle spike profile", .serialized)
@MainActor
struct IdleSpikeProfile {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["AI_AGENT_PERF_PROFILE"] == "2"))
    func idleSpikes() async throws {
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
        let fixture = try await ChatPerfFixture.make()
        defer { fixture.close() }
        for session in ChatPerf.chats.prefix(3) { await fixture.start(session) }
        let clock = ContinuousClock()
        let origin = clock.now
        for _ in 0..<(120 * 6) {
            let start = ChatPerf.cpuNanoseconds()
            await Task.yield(); await Task.yield()
            fixture.drawFrame()
            let spent = ChatPerf.cpuNanoseconds() - start
            if spent > 8_000_000 { print("SPIKE t=\(clock.now - origin) cpu=\(ChatPerf.ms(spent))") }
            try? await Task.sleep(for: .milliseconds(8))
        }
    }
}
#endif

#if os(macOS)
@Suite("Switch profile", .serialized)
@MainActor
struct SwitchProfile {
    /// For `sample`: switches chats for ~10 s and prints the process id first.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["AI_AGENT_PERF_PROFILE"] == "3"))
    func switchLoop() async throws {
        let fixture = try await ChatPerfFixture.make()
        defer { fixture.close() }
        for session in ChatPerf.chats.prefix(3) { await fixture.start(session) }
        fixture.stream(frameSeconds: 2, rate: 120)
        try "\(getpid())".write(toFile: "/tmp/s6/switch.pid", atomically: true, encoding: .utf8)
        let clock = ContinuousClock()
        let end = clock.now + .seconds(10)
        var index = 0
        let idleOnly = ProcessInfo.processInfo.environment["AI_AGENT_PERF_IDLE_SWITCH"] == "1"
        let targets = idleOnly ? Array(ChatPerf.chats.suffix(3)) : ChatPerf.chats
        while clock.now < end {
            await fixture.open(targets[index % targets.count])
            if !idleOnly { fixture.drawFrame() }
            index += 1
        }
        print("SWITCHES \(index) in 10 s")
    }
}
#endif
