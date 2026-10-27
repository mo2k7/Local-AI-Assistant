import AgentVM
import Foundation

/// `agentvm mac-selftest`: the set-up hidden Mac, end to end (agent environment H2). Boots it
/// headless with one probe folder shared, then checks the guest agent's identity, the
/// read-only share, the timeout and both lanes. Prints each check; exits 0 only if all pass.
enum MacSelfTest {
    static func run(folder: MacMachine.Folder) async -> Int32 {
        guard folder.isInstalled else {
            print("FAILED: the hidden Mac isn't installed at \(folder.url.path)")
            return 1
        }
        guard folder.isAgentReady else {
            print("FAILED: the hidden Mac needs its one-time setup (Settings › Agent Environment › Hidden Mac)")
            return 1
        }
        let secret: Data
        do {
            secret = try SecretFile.load(path: folder.agentSecret.path, owner: getuid())
        } catch {
            print("FAILED: \(error)")
            return 1
        }
        let probe = FileManager.default.temporaryDirectory.appendingPathComponent("mac-selftest-\(UUID().uuidString)")
        let token = UUID().uuidString
        do {
            try FileManager.default.createDirectory(at: probe, withIntermediateDirectories: true)
            try Data(token.utf8).write(to: probe.appendingPathComponent("probe.txt"))
        } catch {
            print("FAILED: no probe folder: \(error)")
            return 1
        }
        defer { try? FileManager.default.removeItem(at: probe) }
        let shares = MacMachine.readOnlyShares(forRoots: [probe.path])
        let machine = MacMachine(folder: folder, shares: shares)
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String) {
            print("\(ok ? "PASS" : "FAIL")  \(name): \(detail)")
            if !ok { failures += 1 }
        }
        do {
            let started = Date()
            try await machine.start()
            try await machine.connectLanes(secret: secret, timeout: 240)
            print("booted and authenticated both lanes in \(Int(Date().timeIntervalSince(started))) s")
            let guestProbe = MacMachine.guestPath(forHostPath: probe.path, shares: shares) ?? "?"
            let version = try await machine.run("sw_vers -productVersion", lane: 0, cwd: "/", timeout: 30)
            check("macOS", version.exitCode == 0 && !version.output.isEmpty,
                  version.output.trimmingCharacters(in: .whitespacesAndNewlines))
            let who = try await machine.run("printf '%s %s' \"$(id -un)\" \"$(id -u)\"", lane: 0, cwd: "/", timeout: 30)
            let parts = who.output.split(separator: " ")
            check("guest user", parts.first == Substring(MacSetupKit.guestUser) && parts.last != "0", who.output)
            let read = try await machine.run("cat probe.txt", lane: 0, cwd: guestProbe, timeout: 30)
            check("shared folder readable", read.output == token, "\(guestProbe)/probe.txt")
            let write = try await machine.run("touch written.txt", lane: 0, cwd: guestProbe, timeout: 30)
            check("shared folder read-only", write.exitCode != 0
                  && !FileManager.default.fileExists(atPath: probe.appendingPathComponent("written.txt").path),
                  "touch exited \(write.exitCode)")
            let slow = try await machine.run("sleep 30", lane: 0, cwd: "/", timeout: 1)
            check("timeout interrupts", slow.timedOut && slow.signal == SIGINT, "signal \(slow.signal.map(String.init) ?? "none")")
            let overlap = Date()
            async let a = machine.run("sleep 1; echo a", lane: 0, cwd: "/", timeout: 10)
            async let b = machine.run("sleep 1; echo b", lane: 1, cwd: "/", timeout: 10)
            let (ra, rb) = try await (a, b)
            let seconds = Date().timeIntervalSince(overlap)
            check("two lanes at once", ra.output == "a\n" && rb.output == "b\n" && seconds < 1.9,
                  String(format: "%.1f s for two 1 s commands", seconds))
            // A process that leaves its run's process group outlives the run until a sweep.
            _ = try await machine.run("perl -e 'setpgrp(0,0); exec \"sleep\", \"299\"' >/dev/null 2>&1 &",
                                      lane: 0, cwd: "/", timeout: 10)
            let before = try await machine.run("pgrep -u \(MacSetupKit.guestUser) -f 'sleep 299' | wc -l",
                                               lane: 0, cwd: "/", timeout: 10)
            try await machine.sweep()
            let after = try await machine.run("pgrep -u \(MacSetupKit.guestUser) -f 'sleep 299' | wc -l",
                                              lane: 0, cwd: "/", timeout: 10)
            check("sweep ends what escaped a run", Int(before.output.trimmingCharacters(in: .whitespacesAndNewlines)) == 1
                  && Int(after.output.trimmingCharacters(in: .whitespacesAndNewlines)) == 0,
                  "before \(before.output.trimmingCharacters(in: .whitespacesAndNewlines)), after \(after.output.trimmingCharacters(in: .whitespacesAndNewlines))")
            let xcode = try await machine.run("xcodebuild -version 2>&1 | head -1", lane: 0, cwd: "/", timeout: 60)
            print("INFO  Xcode: \(xcode.output.trimmingCharacters(in: .whitespacesAndNewlines)) (decision O2)")
        } catch {
            print("FAILED: \(error)")
            failures += 1
        }
        await machine.stop()
        print(failures == 0 ? "MAC SELFTEST PASS" : "MAC SELFTEST FAIL (\(failures))")
        return failures == 0 ? 0 : 1
    }
}
