#if os(macOS)
import Darwin
import Foundation
import Testing
@testable import AIAgentApp

@Suite(.serialized)
struct BackgroundJobStatusTests {
    @Test func cancelledReportReaderCannotConsumeAReusedDescriptor() async throws {
        let oldQueue = DispatchQueue(label: "test.report.old")
        let newQueue = DispatchQueue(label: "test.report.new")
        oldQueue.suspend()
        newQueue.suspend()
        let old = try #require(StateReportPipe(readerQueue: oldQueue))
        old.cancel()
        let fresh = try #require(StateReportPipe(readerQueue: newQueue))
        let payload = Array("AIA1\0PWD=/tmp\0KEEP=1\0".utf8)
        #expect(payload.withUnsafeBytes { write(fresh.childFd, $0.baseAddress, $0.count) } == payload.count)
        fresh.closeChildEnd()
        oldQueue.resume()
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            oldQueue.async { c.resume() }
        }
        newQueue.resume()
        let report = try #require(fresh.read())
        #expect(report.env["KEEP"] == "1")
        withExtendedLifetime(old) {}
    }

    @Test func liveLogRemainsPinnedAfterCompletedJobChurn() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let session = fx.session(graceSeconds: 0.1)
        _ = await session.exec("sleep 90", background: true, runId: "long-lived")
        let log = try #require(session.backgroundJobs.job(runId: "long-lived")?.logPath)
        for i in 0...ShellSession.maxHeldJobLogs {
            let id = "short-\(i)"
            _ = await session.exec("true", background: true, runId: id)
            for _ in 0..<100 where session.backgroundJobs.job(runId: id)?.running == true {
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        // Rotation proves the original long-lived log descriptor is still owned.
        try Data(repeating: 65, count: ShellSession.jobLogCap + 1).write(to: URL(fileURLWithPath: log))
        await session.rotateJobLogs()
        let size = try FileManager.default.attributesOfItem(atPath: log)[.size] as? Int
        #expect(size == 0)
        await session.terminate()
        #expect(session.backgroundJobs.list().isEmpty)
    }

    @Test func aChildExitingDuringSnapshotKeepsItsActualStatus() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let session = fx.session(graceSeconds: 0.1)
        _ = await session.exec("sleep 0.6; exit 3", background: true, runId: "race")
        let jobs = session.backgroundJobs
        let snapshot = await Task.detached {
            jobs.snapshot(afterRead: {
                let deadline = Date().addingTimeInterval(3)
                while jobs.job(runId: "race")?.running == true && Date() < deadline {
                    Thread.sleep(forTimeInterval: 0.005)
                }
            })
        }.value
        #expect(snapshot.first { $0.runId == "race" }?.exitCode == 3)
        await session.terminate()
    }

    @Test func realExitStatusAndSignalAreRetained() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let session = fx.session(graceSeconds: 0.1)
        for (id, command, code, signal) in [
            ("exit3", "echo boot; sleep 0.4; exit 3", Int32(3) as Int32?, nil as Int32?),
            ("signal", "sleep 0.4; kill -TERM $$", nil as Int32?, SIGTERM as Int32?)
        ] {
            let result = await session.exec(command, background: true, runId: id).0
            #expect(result.backgroundPid != nil)
            var job = session.backgroundJobs.snapshot().first { $0.runId == id }
            for _ in 0..<100 where job?.running != false {
                try await Task.sleep(for: .milliseconds(20))
                job = session.backgroundJobs.snapshot().first { $0.runId == id }
            }
            #expect(job?.running == false)
            #expect(job?.exitCode == code)
            #expect(job?.signal == signal)
            #expect(session.backgroundJobs.list().isEmpty)
        }
        await session.terminate()
    }
}
#endif
