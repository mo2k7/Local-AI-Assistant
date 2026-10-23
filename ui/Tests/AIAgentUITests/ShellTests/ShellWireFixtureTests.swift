#if os(macOS)
import Foundation
import Testing
@testable import AIAgentApp

// The app's half of docs/shell-protocol.md, pinned to the SAME fixtures the
// backend's doc tests use (tests/fixtures/shell/protocol/*.json; their
// examples are the doc's `<!-- example: … -->` blocks).

private let repoRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()           // …/ (the repo)

private func fixture(_ name: String) throws -> NSDictionary {
    let url = repoRoot.appendingPathComponent("tests/fixtures/shell/protocol/\(name)")
    let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
    return try #require(object as? NSDictionary)
}

/// What actually goes on the wire: the params encoded the way IPCClient
/// encodes a request, decoded again.
private func wire(_ params: [String: Any]) throws -> NSDictionary {
    let request = IPCRequest(method: "shell.x", params: params.mapValues { AnyCodable($0) })
    let data = try JSONEncoder().encode(request)
    let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    return try #require(object["params"] as? NSDictionary)
}

private func docSection(_ heading: String) throws -> String {
    let text = try String(contentsOf: repoRoot.appendingPathComponent("docs/shell-protocol.md"), encoding: .utf8)
    let after = try #require(text.components(separatedBy: heading).dropFirst().first)
    return after.components(separatedBy: "\n#").first ?? after
}

private func tableFields(_ heading: String) throws -> Set<String> {
    let section = try docSection(heading)
    // Every `name` in a row's first cell ("| `timed_out` / `stopped` |" names two).
    var names = Set<String>()
    for line in section.split(separator: "\n") where line.hasPrefix("| `") {
        let cell = line.dropFirst(2).prefix { $0 != "|" }
        for part in String(cell).components(separatedBy: "`").enumerated() where part.offset % 2 == 1 {
            let name = part.element
            if !name.isEmpty, name.allSatisfy({ $0.isLowercase || $0 == "_" }) { names.insert(name) }
        }
    }
    return names
}

@Suite struct ShellWireFixtureTests {
    @Test func outputMatchesTheFixture() throws {
        let params = ShellWire.outputParams(runId: "shell-0b7c1f6e-3d2a-4c55-9e1b-7a8f2d4c6e10",
                                            text: "README.md\nnotes.txt\n", seq: 1)
        #expect(try wire(params) == fixture("shell_output.json"))
    }

    @Test func doneMatchesTheFixture() throws {
        let result = ShellRunResult(exitCode: 0, durationMs: 41, cwd: "/Users/me/proj", timedOut: false,
                                    stopped: false, refused: nil, truncatedBytes: 0,
                                    modelOutput: "README.md\nnotes.txt\nOPENAI_API_KEY=[REDACTED:openai_api_key]\n",
                                    modelOutputTruncatedBytes: 0)
        let params = ShellWire.doneParams(runId: "shell-0b7c1f6e-3d2a-4c55-9e1b-7a8f2d4c6e10", result: result,
                                          path: "/usr/bin:/bin:/usr/sbin:/sbin", background: false, logPath: nil)
        #expect(try wire(params) == fixture("shell_done.json"))
    }

    @Test func truncatedDoneMatchesTheFixture() throws {
        let result = ShellRunResult(exitCode: 0, durationMs: 812, cwd: "/Users/me/proj", timedOut: false,
                                    stopped: false, refused: nil, truncatedBytes: 734_003,
                                    modelOutput: "line 1\nline 2\n…[734003 bytes not captured]…\n",
                                    modelOutputTruncatedBytes: 734_003)
        let params = ShellWire.doneParams(runId: "shell-5e9d2c41-8a7b-4f3e-b0c6-1d2e3f4a5b6c", result: result,
                                          path: "/usr/bin:/bin:/usr/sbin:/sbin", background: false, logPath: nil)
        #expect(try wire(params) == fixture("shell_done_truncated.json"))
    }

    @Test func backgroundDoneMatchesTheFixture() throws {
        // The engine reports the launching shell's own status (0); a background run has none.
        let result = ShellRunResult(exitCode: 0, durationMs: 18, cwd: "/Users/me/proj", timedOut: false,
                                    stopped: false, refused: nil, truncatedBytes: 0, backgroundPid: 48211)
        let params = ShellWire.doneParams(
            runId: "shell-9a1b2c3d-4e5f-4a6b-8c7d-0e1f2a3b4c5d", result: result,
            path: "/usr/bin:/bin:/usr/sbin:/sbin", background: true,
            logPath: "/Users/me/Library/Caches/com.aiagent.AIAgentApp/shell/jobs/shell-9a1b2c3d.log")
        #expect(try wire(params) == fixture("shell_done_background.json"))
    }

    @Test func refusedDoneUsesNullsAndKeepsEveryRequiredField() throws {
        let result = ShellRunResult(exitCode: nil, durationMs: 0, cwd: "/Users/me", timedOut: false,
                                    stopped: false, refused: "Interactive prompt detected", truncatedBytes: 0,
                                    hint: "a hint", notice: "a notice")
        let sent = try wire(ShellWire.doneParams(runId: "r", result: result, path: "/usr/bin", background: false,
                                                 logPath: nil))
        #expect(sent["exit_code"] is NSNull)
        #expect(sent["refused"] as? String == "Interactive prompt detected")
        #expect(sent["output"] as? String == "")
        #expect(sent["path"] as? String == "/usr/bin")
        #expect(sent["hint"] as? String == "a hint\na notice")
        #expect(sent["background_pid"] == nil)
    }

    @Test func everyDoneFieldIsDocumented() throws {
        let documented = try tableFields("### 3.2 `shell.done`").union(["run_id"])
        let result = ShellRunResult(exitCode: 1, durationMs: 1, cwd: "/", timedOut: true, stopped: true,
                                    refused: "x", truncatedBytes: 1, hint: "h", backgroundPid: 7, notice: "n",
                                    modelOutput: "o", modelOutputTruncatedBytes: 1)
        let sent = try wire(ShellWire.doneParams(runId: "r", result: result, path: "/p", background: true,
                                                 logPath: "/l"))
        let keys = Set(sent.allKeys.compactMap { $0 as? String })
        #expect(keys.isSubset(of: documented), "\(keys.subtracting(documented))")
        // The fields the backend requires are always there.
        for required in ["run_id", "exit_code", "duration_ms", "cwd", "timed_out", "stopped", "refused",
                         "truncated_bytes", "output", "output_truncated_bytes", "path"] {
            #expect(keys.contains(required), "\(required)")
        }
    }

    @Test func theAppReadsExactlyTheDocumentedRunFields() throws {
        let documented = try tableFields("### 2.1 `shell.run`")
        #expect(ShellWire.runFields == documented)
    }

    @Test func jobsAndStopShapes() throws {
        let jobs = try wire(ShellWire.jobsParams(sessionId: "chat-1", runningRunIds: ["a", "b"]))
        #expect(jobs == ["session_id": "chat-1",
                         "jobs": [["run_id": "a", "running": true], ["run_id": "b", "running": true]]] as NSDictionary)
        let empty = try wire(ShellWire.jobsParams(sessionId: "chat-1", runningRunIds: []))
        #expect(empty == ["session_id": "chat-1", "jobs": []] as NSDictionary)
        #expect(try wire(ShellWire.stopParams(runId: "r9")) == ["run_id": "r9"] as NSDictionary)
    }
}
#endif
