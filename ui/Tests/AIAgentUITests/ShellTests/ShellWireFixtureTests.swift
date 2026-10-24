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

/// Deep JSON equality that also tells a JSON boolean from a number (M-6):
/// `NSNumber` alone says `false == 0`, and the backend reads a flag as true only
/// when it is the JSON `true`.
func jsonEqual(_ a: Any, _ b: Any) -> Bool {
    switch (a, b) {
    case (let x as NSDictionary, let y as NSDictionary):
        guard x.count == y.count else { return false }
        return x.allSatisfy { key, value in y[key].map { jsonEqual(value, $0) } ?? false }
    case (let x as NSArray, let y as NSArray):
        return x.count == y.count && zip(x, y).allSatisfy { jsonEqual($0, $1) }
    case (let x as NSNumber, let y as NSNumber):
        let xBool = CFGetTypeID(x) == CFBooleanGetTypeID(), yBool = CFGetTypeID(y) == CFBooleanGetTypeID()
        return xBool == yBool && x == y
    case (is NSNull, is NSNull):
        return true
    case (let x as String, let y as String):
        return x == y
    default:
        return false
    }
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
        let sent = try wire(params)
        let expected = try fixture("shell_output.json")
        #expect(jsonEqual(sent, expected))
    }

    @Test func doneMatchesTheFixture() throws {
        let result = ShellRunResult(exitCode: 0, durationMs: 41, cwd: "/Users/me/proj", timedOut: false,
                                    stopped: false, refused: nil, truncatedBytes: 0,
                                    modelOutput: "README.md\nnotes.txt\nOPENAI_API_KEY=[REDACTED:openai_api_key]\n",
                                    modelOutputTruncatedBytes: 0)
        let params = ShellWire.doneParams(runId: "shell-0b7c1f6e-3d2a-4c55-9e1b-7a8f2d4c6e10", result: result,
                                          path: "/usr/bin:/bin:/usr/sbin:/sbin", background: false, logPath: nil)
        let sent = try wire(params)
        let expected = try fixture("shell_done.json")
        #expect(jsonEqual(sent, expected))
    }

    @Test func truncatedDoneMatchesTheFixture() throws {
        let result = ShellRunResult(exitCode: 0, durationMs: 812, cwd: "/Users/me/proj", timedOut: false,
                                    stopped: false, refused: nil, truncatedBytes: 734_003,
                                    modelOutput: "line 1\nline 2\n…[734003 bytes not captured]…\n",
                                    modelOutputTruncatedBytes: 734_003)
        let params = ShellWire.doneParams(runId: "shell-5e9d2c41-8a7b-4f3e-b0c6-1d2e3f4a5b6c", result: result,
                                          path: "/usr/bin:/bin:/usr/sbin:/sbin", background: false, logPath: nil)
        let sent = try wire(params)
        let expected = try fixture("shell_done_truncated.json")
        #expect(jsonEqual(sent, expected))
    }

    @Test func backgroundDoneMatchesTheFixture() throws {
        // A running background job has no exit status yet; log identity is pinned.
        let result = ShellRunResult(exitCode: 0, durationMs: 18, cwd: "/Users/me/proj", timedOut: false,
                                    stopped: false, refused: nil, truncatedBytes: 0, backgroundPid: 48211,
                                    logDevice: 17, logInode: 23)
        let params = ShellWire.doneParams(
            runId: "shell-9a1b2c3d-4e5f-4a6b-8c7d-0e1f2a3b4c5d", result: result,
            path: "/usr/bin:/bin:/usr/sbin:/sbin", background: true,
            logPath: "/Users/me/Library/Caches/com.aiagent.AIAgentApp/shell/jobs/shell-9a1b2c3d.log")
        let sent = try wire(params)
        let expected = try fixture("shell_done_background.json")
        #expect(jsonEqual(sent, expected))
    }

    @Test func selectedDoneMatchesTheFixture() throws {
        let result = ShellRunResult(exitCode: 1, durationMs: 900, cwd: "/Users/me/proj", timedOut: false,
                                    stopped: false, refused: nil, truncatedBytes: 5_000_000,
                                    modelOutput: "start\n… [lines 41–900 omitted] …\nsrc/main.c:7: error: missing declaration\n",
                                    modelOutputTruncatedBytes: 0, modelOutputHasGaps: true,
                                    modelOutputOmittedBytes: 2_500_000)
        let params = ShellWire.doneParams(runId: "shell-selected", result: result,
                                          path: "/usr/bin:/bin:/usr/sbin:/sbin", background: false, logPath: nil)
        #expect(jsonEqual(try wire(params), try fixture("shell_done_selected.json")))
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

    @Test func jsonEqualTellsABooleanFromANumber() throws {
        let done = try fixture("shell_done.json")
        let mutated = done.mutableCopy() as! NSMutableDictionary
        mutated["timed_out"] = 0
        #expect(!jsonEqual(done, mutated))
        mutated["timed_out"] = false
        #expect(jsonEqual(done, mutated))
        mutated["exit_code"] = false
        #expect(!jsonEqual(done, mutated))
    }

    @Test func aDoneWithoutAKnownPathLeavesPathOut() throws {
        let result = ShellRunResult(exitCode: nil, durationMs: 0, cwd: "", timedOut: false, stopped: false,
                                    refused: "x", truncatedBytes: 0)
        for path in [nil, ""] as [String?] {
            let sent = try wire(ShellWire.doneParams(runId: "r", result: result, path: path, background: false,
                                                     logPath: nil))
            #expect(sent["path"] == nil)
        }
    }

    @Test func everyDoneFieldIsDocumented() throws {
        let documented = try tableFields("### 3.2 `shell.done`").union(["run_id"])
        let result = ShellRunResult(exitCode: 1, durationMs: 1, cwd: "/", timedOut: true, stopped: true,
                                    refused: "x", truncatedBytes: 1, hint: "h", backgroundPid: 7, notice: "n",
                                    modelOutput: "o", modelOutputTruncatedBytes: 1,
                                    modelOutputHasGaps: true, modelOutputOmittedBytes: 1)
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
        let first = BackgroundJobs.Job(runId: "a", pid: 1, command: "", startedAt: Date(), logPath: "", identity: nil)
        var ended = BackgroundJobs.Job(runId: "b", pid: 2, command: "", startedAt: Date(), logPath: "", identity: nil)
        ended.running = false
        ended.exitCode = 3
        let jobs = try wire(ShellWire.jobsParams(sessionId: "chat-1", jobs: [first, ended]))
        #expect(jsonEqual(jobs, try fixture("shell_jobs.json")))
        let empty = try wire(ShellWire.jobsParams(sessionId: "chat-1", jobs: []))
        #expect(jsonEqual(empty, ["session_id": "chat-1", "jobs": []] as NSDictionary))
        let stop = try wire(ShellWire.stopParams(runId: "r9"))
        #expect(jsonEqual(stop, ["run_id": "r9"] as NSDictionary))
    }
}
#endif
