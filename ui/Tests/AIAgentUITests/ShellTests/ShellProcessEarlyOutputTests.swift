#if os(macOS)
import Foundation
import Testing
@testable import AIAgentApp

/// W1 workload finding: `ShellProcess` starts reading the PTY as soon as the child is
/// spawned, but a run's `RunCollector` is attached a moment later. Bytes read in that
/// window were dropped. A fast program with no bash bootstrap in front of it (the
/// privileged `sudo -k` path) lost its whole output: the model got "" with exit 0, and a
/// prompt printed at once (sudo's "Password:") could be missed by prompt detection.
@Suite struct ShellProcessEarlyOutputTests {
    private static func collect(_ process: ShellProcess) async -> String {
        await withCheckedContinuation { (cont: CheckedContinuation<String, Never>) in
            final class Holder: @unchecked Sendable { var collector: RunCollector? }
            let holder = Holder()
            let collector = RunCollector(cap: 1 << 20, forward: nil, detectPrompts: false,
                                         queue: process.queue) { _ in
                cont.resume(returning: holder.collector?.modelOutput ?? "<none>")
            }
            holder.collector = collector
            process.attach(collector)
        }
    }

    @Test func outputWrittenBeforeTheCollectorIsAttachedIsKept() async throws {
        let launched = ShellProcess.launchRaw(arguments: ["/bin/echo", "early-bytes"],
                                              environment: ["PATH": "/usr/bin:/bin"],
                                              workingDirectory: "/",
                                              disclaim: DisclaimedSpawn.systemDisclaim)
        guard case .success(let process) = launched else {
            Issue.record("launch failed: \(launched)")
            return
        }
        // Let the child write and exit before anything is attached (the race, made certain).
        let deadline = Date().addingTimeInterval(5)
        while !process.isExited, Date() < deadline { try await Task.sleep(nanoseconds: 5_000_000) }
        #expect(process.isExited)
        let output = await Self.collect(process)
        #expect(output == "early-bytes\n")
        _ = await process.terminate(grace: 0, keepGroups: [])
    }

    @Test func privilegedSeamKeepsTheOutputOfAFastProgram() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session(privilegedProgram: "/bin/echo")
        for i in 0..<20 {
            let (r, _) = await s.exec("", privilegedArgv: ["sudo", "-k", "whoami", "run\(i)"])
            #expect(r.modelOutput == "-k -- whoami run\(i)\n", "run \(i): \(r.modelOutput.debugDescription)")
        }
        await s.terminate()
    }
}
#endif
