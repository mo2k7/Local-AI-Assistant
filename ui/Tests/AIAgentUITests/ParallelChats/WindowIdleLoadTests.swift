#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import AIAgentApp

/// Session 6 · The desktop window under load, idle: three runs working and one waiting on an
/// approval, the waiting run open in the inspector, nothing new arriving. The owner saw his
/// Mac stay busy in a state like this (about a quarter of the main thread in window layout on
/// every display cycle). Idle must mean idle: the window is ordered in (hidden, through
/// `HiddenTestWindow`) so AppKit runs real display cycles, and for three seconds the root view's
/// layout passes and the main thread's CPU are counted.
@MainActor
private struct IdleWindow {
    let store = RunStore()
    let env: WorkspaceEnvironment
    let host: CountingHostingView
    let window: NSWindow

    init(runs: [Int] = [0, 1, 4, 3], selected: String? = "run-demo-4") {
        // Three working, one waiting on an approval ("Approve moving 48 files").
        for index in runs { store.upsert(RunFixtures.snapshot(index)) }
        env = WorkspaceEnvironment(store: store, client: PreviewRunsClient(),
                                   workspaces: WorkspaceStore(persistence: InMemoryWorkspacePersistence(),
                                                              auth: IdleAllowAuth()),
                                   grantFolder: { _ in }, mission: nil)
        env.navigation.destination = .board("ledger-app")
        env.reconcile()
        if let selected { env.select(selected) }
        host = CountingHostingView(rootView: AnyView(WorkspaceRootView(env: env)))
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1512, height: 900),
                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        HiddenTestWindow.orderIn(window)
    }
}

@MainActor
private final class IdleAllowAuth: OwnerAuthorizing {
    func authorize(reason: String) async -> Bool { true }
}

@Suite("Desktop window idle under load", .serialized)
@MainActor
struct WindowIdleLoadTests {
    /// Diagnostics (not a gate): which part of the scene keeps the window busy.
    /// `AI_AGENT_IDLE_BISECT=1 swift test --package-path ui --filter WindowIdleLoadTests`
    @Test(.enabled(if: ProcessInfo.processInfo.environment["AI_AGENT_IDLE_BISECT"] == "1"))
    func whichPartOfTheSceneKeepsTheWindowBusy() async throws {
        let variants: [(String, [Int], String?)] = [
            ("no runs", [], nil), ("3 working, none open", [0, 1, 4], nil),
            ("3 working, one open", [0, 1, 4], "run-demo-1"), ("approval only, open", [3], "run-demo-4"),
            ("approval only, none open", [3], nil), ("all, none open", [0, 1, 4, 3], nil),
            ("all, approval open", [0, 1, 4, 3], "run-demo-4"),
        ]
        for (name, runs, selected) in variants {
            let idle = IdleWindow(runs: runs, selected: selected)
            try await Task.sleep(for: .seconds(1))
            let layouts = idle.host.layouts, cpu = ChatPerf.cpuNanoseconds()
            try await Task.sleep(for: .seconds(2))
            print("BISECT \(name): layouts=\(idle.host.layouts - layouts)/2 s cpu="
                  + "\(String(format: "%.0f", Double(ChatPerf.cpuNanoseconds() - cpu) / 2e7))%")
            if name == "3 working, none open" {
                idle.host.recordInvalidations = 6
                try await Task.sleep(for: .milliseconds(300))
                for (index, stack) in idle.host.invalidations.enumerated() {
                    print("INVALIDATION \(index):\n" + stack.prefix(28).joined(separator: "\n"))
                }
            }
            idle.window.close()
        }
    }

    /// Budget: a working run's clock may tick once a second, so a few layout passes a second
    /// are fine; a pass on every display cycle (60-120 a second) is the loop the owner hit.
    @Test(.enabled(if: ChatPerf.gate, "timing gate: run alone with AI_AGENT_PERF_GATE=1"))
    func threeWorkingRunsAndAPendingApprovalLeaveTheWindowIdle() async throws {
        let idle = IdleWindow()
        defer { idle.window.close() }
        try await Task.sleep(for: .seconds(1))  // first layout, fonts, images
        let layoutsBefore = idle.host.layouts
        let cpuBefore = ChatPerf.cpuNanoseconds()
        // `AI_AGENT_IDLE_SECONDS` lengthens the idle stretch for `/usr/bin/sample <pid>`.
        let seconds = Double(ProcessInfo.processInfo.environment["AI_AGENT_IDLE_SECONDS"] ?? "") ?? 3.0
        try? "\(getpid())".write(toFile: NSTemporaryDirectory() + "window-idle.pid", atomically: true, encoding: .utf8)
        try await Task.sleep(for: .seconds(seconds))
        let layouts = idle.host.layouts - layoutsBefore
        let cpu = Double(ChatPerf.cpuNanoseconds() - cpuBefore) / 1e9
        print("PERF idle window: layouts=\(layouts) in \(seconds) s, main-thread cpu=\(String(format: "%.1f", cpu / seconds * 100))% "
              + "(\(String(format: "%.0f", cpu * 1000)) ms)")
        #expect(idle.window.isVisible, "ordered in, so AppKit really lays it out and draws it")
        #expect(Double(layouts) <= seconds * 4, "the window laid itself out \(layouts) times in \(seconds) s while idle")
        #expect(cpu / seconds < 0.05, "the idle window used \(String(format: "%.0f", cpu / seconds * 100))% of the main thread")
    }

    /// Source rule: a repeating SF Symbol effect inside an `NSHostingView` makes every render
    /// ask for the next update at once, so the whole window lays itself out on every display
    /// cycle. macOS code uses a Core Animation pulse (`LiveDot`) instead.
    @Test func noRepeatingSymbolEffectRunsOnTheMac() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("AIAgentUI")
        var offenders: [String] = []
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        while let url = files?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            var branches: [Bool] = []  // per #if: true while inside the iOS-only side
            for (index, line) in try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n").enumerated() {
                let code = line.trimmingCharacters(in: .whitespaces)
                if code.hasPrefix("#if") { branches.append(code.contains("os(iOS)")) }
                else if code.hasPrefix("#else") { if let last = branches.popLast() { branches.append(!last) } }
                else if code.hasPrefix("#endif") { _ = branches.popLast() }
                else if !code.hasPrefix("//"), code.contains("symbolEffect("), code.contains(".repeating"),
                        !branches.contains(true) {
                    offenders.append("\(url.lastPathComponent):\(index + 1)")
                }
            }
        }
        #expect(offenders.isEmpty, "a repeating symbolEffect on the Mac: \(offenders)")
    }

    /// The chat window with three chats answering off screen (their transcripts kept, hidden)
    /// and an idle chat on screen: hidden transcripts must not animate or lay the window out.
    @Test(.enabled(if: ChatPerf.gate, "timing gate: run alone with AI_AGENT_PERF_GATE=1"))
    func chatsAnsweringOffScreenLeaveTheChatWindowIdle() async throws {
        KeptTranscripts.shared.forgetAll()
        let fixture = try await ChatPerfFixture.make()
        defer { fixture.close() }
        HiddenTestWindow.orderIn(fixture.window)
        for session in ChatPerf.chats.prefix(3) { await fixture.start(session) }
        fixture.stream(frameSeconds: 1, rate: 60)
        await fixture.open("chat-4")  // an idle chat with history on screen
        try await Task.sleep(for: .seconds(1))
        #expect(KeptTranscripts.shared.order.count == 4, "the three answering chats are kept")
        let layouts = fixture.host.layouts, cpu = ChatPerf.cpuNanoseconds()
        let seconds = 3.0
        try await Task.sleep(for: .seconds(seconds))
        let spent = Double(ChatPerf.cpuNanoseconds() - cpu) / 1e9
        print("PERF idle chat window: layouts=\(fixture.host.layouts - layouts) in \(seconds) s, "
              + "main-thread cpu=\(String(format: "%.1f", spent / seconds * 100))%")
        #expect(Double(fixture.host.layouts - layouts) <= seconds * 4)
        #expect(spent / seconds < 0.05)
    }
}
#endif
