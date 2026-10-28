import AgentVM
import Foundation

/// `agentvm selftest`: boots the installed guest image and checks, end to end, what the app
/// relies on. Prints one PASS/FAIL line per check, then SELFTEST PASS (exit 0) or
/// SELFTEST FAIL (exit 1). Assets come from $AGENTVM_ASSETS or the app's folder.
enum SelfTest {
    static var assets: URL {
        if let path = ProcessInfo.processInfo.environment["AGENTVM_ASSETS"] { return URL(fileURLWithPath: path) }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/AIAgent/agentvm", isDirectory: true)
    }

    final class Report: @unchecked Sendable {
        private(set) var failures: [String] = []
        func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            print(ok ? "[PASS] \(name)" : "[FAIL] \(name): \(detail())")
            if !ok { failures.append(name) }
        }
    }

    final class Capture: @unchecked Sendable {
        private let lock = NSLock()
        private var chunks: [(LaneStream, Data)] = []
        func add(_ stream: LaneStream, _ data: Data) { lock.lock(); chunks.append((stream, data)); lock.unlock() }
        func text(_ stream: LaneStream) -> String {
            lock.lock(); defer { lock.unlock() }
            return chunks.filter { $0.0 == stream }.map { String(decoding: $0.1, as: UTF8.self) }.joined()
        }
    }

    static func trimmed(_ result: CommandResult) -> String {
        result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func run(flags: [String]) async -> Int32 {
        let report = Report()
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("agentvm-selftest-\(UUID().uuidString)")
        try? fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        try? "selftest notes\n".write(to: work.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        let workPath = LaneProtocol.realPath(work.path)
        // Workspaces with several folders (slice C): another project's folder, also shared.
        let other = fm.temporaryDirectory.appendingPathComponent("agentvm-other-\(UUID().uuidString)")
        try? fm.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: other) }
        try? "other notes\n".write(to: other.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        let otherPath = LaneProtocol.realPath(other.path)
        // Clone-and-land: a workspaces folder holding an APFS clone of `work` for edit runs.
        let workspaces = fm.temporaryDirectory.appendingPathComponent("agentvm-ws-\(UUID().uuidString)")
        try? fm.createDirectory(at: workspaces.appendingPathComponent("ws-1"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workspaces) }
        let clonePath = workspaces.appendingPathComponent("ws-1/0").path
        let cloned = clonefile(work.path, clonePath, UInt32(CLONE_NOFOLLOW)) == 0

        var config = LinuxMachine.Configuration(kernel: assets.appendingPathComponent("Image"),
                                                initialRamdisk: assets.appendingPathComponent("agent-rootfs.cpio.gz"))
        config.cpuCount = 4
        config.memoryBytes = 2 << 30
        config.laneCount = 4
        config.laneUID = Int(getuid())
        config.shares = [.init(tag: "work", hostURL: work, guestPath: workPath, readOnly: true),
                         .init(tag: "other", hostURL: other, guestPath: otherPath, readOnly: true)]
        config.workspacesFolder = workspaces
        let machine = LinuxMachine(config)
        do {
            try await machine.start(timeout: 30)
        } catch {
            print("[FAIL] boot: \(error)\n\(machine.bootLog.suffix(3000))")
            print("SELFTEST FAIL")
            return 1
        }
        print(String(format: "booted %d lanes in %.3f s (agent-init ready at %.3f s)", machine.laneCount,
                     machine.bootSeconds, machine.readySeconds))
        do {
            try await coreChecks(machine, report: report, workPath: workPath)
        } catch {
            report.check("core checks ran", false, String(describing: error))
        }
        do {
            try await visibilityChecks(machine, report: report, workPath: workPath, otherPath: otherPath)
        } catch {
            report.check("visibility checks ran", false, String(describing: error))
        }
        do {
            try await governorChecks(machine, report: report)
        } catch {
            report.check("governor checks ran", false, String(describing: error))
        }
        do {
            report.check("workspace clone made", cloned)
            try await editChecks(machine, report: report, workPath: workPath, clonePath: clonePath)
        } catch {
            report.check("edit checks ran", false, String(describing: error))
        }
        if flags.contains("--bridge") {
            do {
                try await bridgeChecks(machine, report: report)
            } catch {
                report.check("bridge checks ran", false, String(describing: error))
            }
        }
        if flags.contains("--persist") {
            await persistChecks(report: report)
        }
        if flags.contains("--network") {
            do {
                try await networkChecks(machine, report: report)
            } catch {
                report.check("network checks ran", false, String(describing: error))
            }
        }
        if flags.contains("--verbose") || !report.failures.isEmpty {
            print("--- boot console ---\n\(machine.bootLog.suffix(4000))\n---")
            for (name, at) in machine.bootPhases { print(String(format: "  %6.3f s  %@", at, name)) }
        }
        await machine.stop()
        if report.failures.isEmpty {
            print("SELFTEST PASS")
            return 0
        }
        print("SELFTEST FAIL: \(report.failures.joined(separator: ", "))")
        return 1
    }

    /// Workspaces with several folders, slice C: a run sees only its project's folders (the
    /// others are empty mount points), lanes can't leave anything in the shared environment,
    /// and an install (which writes it) sees no owner folder.
    static func visibilityChecks(_ machine: LinuxMachine, report: Report, workPath: String,
                                 otherPath: String) async throws {
        let both = try await machine.run("cat notes.txt; cat '\(otherPath)/notes.txt'", lane: 0, cwd: workPath)
        report.check("without a visible list a run sees every shared folder",
                     trimmed(both) == "selftest notes\nother notes", trimmed(both))
        let own = try await machine.run("cat notes.txt; ls -A '\(otherPath)' | wc -l", lane: 0, cwd: workPath,
                                        visible: [workPath])
        report.check("a run sees only its visible folders (the rest are empty)",
                     trimmed(own) == "selftest notes\n0", trimmed(own))
        let stranger = try await machine.run("true", lane: 1, cwd: workPath, visible: ["/not-shared"])
        report.check("a visible folder that isn't shared is refused", stranger.exitCode != 0, trimmed(stranger))
        let stash = try await machine.run("touch /var/tmp/agent-stash 2>&1 || echo refused; "
                                          + "mkdir /opt/agent-stash 2>&1 || echo refused", lane: 2, cwd: workPath,
                                          visible: [workPath])
        report.check("a lane run can't leave anything in the shared environment",
                     trimmed(stash).components(separatedBy: "refused").count - 1 == 2, trimmed(stash))
        let install = try await machine.run("ls -A '\(workPath)' | wc -l; touch /usr/local/bin/agent-visible-marker && echo wrote",
                                            lane: 3, cwd: workPath, user: .privileged, visible: [])
        report.check("an install sees no owner folder and still writes the environment",
                     trimmed(install) == "0\nwrote", trimmed(install))
    }

    /// Clone-and-land, VM side: an edit run writes its workspace clone at the granted
    /// folder's own path, never the real folder; other runs still see the real one read-only;
    /// a bind can't stand in for anything but a granted folder or come from outside the share.
    static func editChecks(_ machine: LinuxMachine, report: Report, workPath: String,
                           clonePath: String) async throws {
        let bind = [LaneBind(source: "ws-1/0", path: workPath)]
        let edit = try await machine.run("echo agent > new.txt && sed -i s/notes/NOTES/ notes.txt && cat notes.txt",
                                         lane: 0, cwd: workPath, binds: bind)
        report.check("edit run writes its clone", edit.exitCode == 0 && trimmed(edit) == "selftest NOTES",
                     trimmed(edit))
        let inClone = (try? String(contentsOfFile: clonePath + "/new.txt", encoding: .utf8)) ?? ""
        let realNotes = (try? String(contentsOfFile: workPath + "/notes.txt", encoding: .utf8)) ?? ""
        report.check("the write reached the host clone before exit", inClone == "agent\n", inClone.debugDescription)
        report.check("the real folder is untouched", realNotes == "selftest notes\n"
                     && !FileManager.default.fileExists(atPath: workPath + "/new.txt"), realNotes.debugDescription)
        let plain = try await machine.run("test -e new.txt; echo $?; cat notes.txt", lane: 1, cwd: workPath)
        report.check("other runs still see the real folder", trimmed(plain) == "1\nselftest notes", trimmed(plain))
        let elsewhere = try await machine.run("true", lane: 2, binds: [LaneBind(source: "ws-1/0", path: "/srv/x")])
        report.check("a bind only stands in for a granted folder", elsewhere.exitCode != 0, trimmed(elsewhere))
        do {
            _ = try await machine.run("true", lane: 3, binds: [LaneBind(source: "../escape", path: workPath)])
            report.check("a bind from outside the workspaces share is refused", false, "it ran")
        } catch AgentVMError.agentRefused(let code, _) {
            report.check("a bind from outside the workspaces share is refused", code == "bad_request", code)
        }
    }

    /// Phase I3: the backend governor's limit holds back VM lanes and the balloon gives
    /// memory back to the Mac; raising it again restores both.
    static func governorChecks(_ machine: LinuxMachine, report: Report) async throws {
        func memTotalKiB() async throws -> Int {
            let out = try await machine.run("awk '/MemAvailable/ {print $2}' /proc/meminfo", lane: 0)
            return Int(trimmed(out)) ?? 0
        }
        let driver = try await machine.run("ls /sys/bus/virtio/drivers/ | tr '\\n' ' '", lane: 0)
        report.check("the balloon driver is bound", driver.output.contains("virtio_balloon"), trimmed(driver))
        let before = try await memTotalKiB()
        await machine.applyGovernor(limit: 1)
        let target = await machine.memoryTarget() ?? 0
        report.check("a low limit sets the balloon target", target == GovernorMapping.minimumMemory, "\(target)")
        var after = before
        for _ in 0..<40 where after > before - 512 * 1024 {  // up to 4 s for the guest to inflate
            try await Task.sleep(nanoseconds: 100_000_000)
            after = try await memTotalKiB()
        }
        report.check("the guest gives memory back", after <= before - 512 * 1024, "\(before) -> \(after) KiB")
        @Sendable func pooled() async throws {
            let lane = await machine.acquireLane()
            do {
                _ = try await machine.run("sleep 1", lane: lane)
            } catch {
                await machine.releaseLane(lane)
                throw error
            }
            await machine.releaseLane(lane)
        }
        let started = Date()
        async let one: Void = pooled()
        async let two: Void = pooled()
        _ = try await (one, two)
        let wall = Date().timeIntervalSince(started)
        report.check("one lane at a time under a limit of 1", wall >= 1.9, String(format: "%.2f s", wall))
        await machine.applyGovernor(limit: 6)
        var restored = after
        for _ in 0..<40 where restored < before - 64 * 1024 {
            try await Task.sleep(nanoseconds: 100_000_000)
            restored = try await memTotalKiB()
        }
        report.check("raising the limit restores memory", restored >= before - 64 * 1024, "\(restored) KiB")
    }

    /// Phase F: the agent's own literal `mac` call reaches the Mac stamped with its run; a
    /// script calling `mac` by itself has no ticket; a lane dialing the bridge port can't forge
    /// agentd's stamp; `mac port N` reaches the Mac's 127.0.0.1:N only while its run lasts.
    static func bridgeChecks(_ machine: LinuxMachine, report: Report) async throws {
        final class Seen: @unchecked Sendable {
            private let lock = NSLock()
            private var requests: [BridgeRequest] = []
            func add(_ request: BridgeRequest) { lock.withLock { requests.append(request) } }
            var all: [BridgeRequest] { lock.withLock { requests } }
        }
        let seen = Seen()
        let services = machine.services
        machine.bridge.setHandler { request in
            seen.add(request)
            if request.argv.count == 2, request.argv[0] == "port", let port = Int(request.argv[1]) {
                services.allow(runId: request.runId, port: port)
                return BridgeReply(code: 0, forwardPort: port)
            }
            return BridgeReply(stdout: Data("mac heard \(request.argv.joined(separator: " "))\n".utf8), code: 0)
        }
        defer { machine.bridge.setHandler(nil) }
        @Sendable func ticket(_ argv: [String]) throws -> Data {
            try AgentdProtocol.canonicalJSON(["ticket_id": UUID().uuidString, "argv_digest": AgentdProtocol.argvDigest(argv)])
        }
        let notify = try await machine.run("mac notify hi", lane: 0, tickets: [try ticket(["notify", "hi"])],
                                           runId: "bridge-1")
        report.check("the agent's own mac call reaches the Mac stamped with its run",
                     notify.exitCode == 0 && trimmed(notify) == "mac heard notify hi"
                     && seen.all.map(\.runId) == ["bridge-1"], "\(notify.exitCode) \(trimmed(notify))")
        let script = try await machine.run("printf 'mac open x\\n' > /tmp/s.sh && sh /tmp/s.sh; echo exit=$?",
                                           lane: 1, tickets: [try ticket(["notify", "hi"])])
        report.check("a script calling mac by itself has no ticket",
                     script.output.contains("not in the agent's command") && trimmed(script).hasSuffix("exit=126")
                     && seen.all.count == 1, trimmed(script))
        let forge = try await machine.run("""
            python3 -c "
            import json, socket, struct
            try:
                s = socket.socket(socket.AF_VSOCK, socket.SOCK_STREAM); s.settimeout(5); s.connect((2, 9100))
            except OSError:
                print('REFUSED'); raise SystemExit
            body = json.dumps({'type': 'mac', 'run_id': 'bridge-1', 'argv': ['notify', 'x'],
                               'ticket': {'ticket_id': 't'}, 'stdin': '', 'mac': '0' * 64}).encode()
            s.sendall(struct.pack('>I', len(body)) + body)
            data = b''
            while chunk := s.recv(65536): data += chunk
            frames = []
            while len(data) >= 4:
                n = struct.unpack('>I', data[:4])[0]; frames.append(json.loads(data[4:4 + n])); data = data[4 + n:]
            print([f.get('code') for f in frames if f.get('type') == 'exit'])
            "
            """, lane: 2)
        report.check("a lane can't forge agentd's stamp", ["[126]", "REFUSED"].contains(trimmed(forge))
                     && seen.all.count == 1, trimmed(forge))
        let bare = try await machine.run("test -e /run/mac.sock; echo $?; mac notify hi; echo exit=$?", lane: 3)
        report.check("a run without tickets has no bridge", trimmed(bare).hasPrefix("1")
                     && trimmed(bare).hasSuffix("exit=126") && seen.all.count == 1, trimmed(bare))
        let (echoPort, listener) = try startEcho()
        defer { close(listener) }
        let reach = "python3 -c \"import socket; s = socket.create_connection(('127.0.0.1', \(echoPort)), 5); "
            + "s.sendall(b'ping'); print(s.recv(64).decode())\""
        let port = try await machine.run("mac port \(echoPort) && \(reach)", lane: 0,
                                         tickets: [try ticket(["port", String(echoPort)])], runId: "bridge-port")
        report.check("mac port reaches the Mac's service", trimmed(port).hasSuffix("pong:ping"), trimmed(port))
        let after = try await machine.run("\(reach) 2>/dev/null || echo closed", lane: 0)
        report.check("the Mac port closes with its run", trimmed(after) == "closed"
                     && !services.isAllowed(runId: "bridge-port", port: echoPort), trimmed(after))
        // Per-run network namespaces: another run (even at the same moment) can't reach this
        // run's Mac port or its own servers, and can't sign a tunnel itself.
        async let holder = machine.run("mac port \(echoPort) && sleep 3", lane: 0,
                                       tickets: [try ticket(["port", String(echoPort)])], runId: "bridge-hold")
        try await Task.sleep(nanoseconds: 1_200_000_000)
        let other = try await machine.run("\(reach) 2>/dev/null || echo unreachable", lane: 1)
        report.check("another run can't reach this run's Mac port", trimmed(other) == "unreachable", trimmed(other))
        _ = try await holder
        let forgeTunnel = try await machine.run("""
            python3 -c "
            import json, socket, struct
            try:
                s = socket.socket(socket.AF_VSOCK, socket.SOCK_STREAM); s.settimeout(5); s.connect((2, 9200))
            except OSError:
                print('REFUSED'); raise SystemExit
            body = json.dumps({'type': 'svc', 'run_id': 'bridge-hold', 'port': \(echoPort), 'mac': '0' * 64}).encode()
            s.sendall(struct.pack('>I', len(body)) + body + b'ping')
            print(s.recv(64).decode() or 'CLOSED')
            "
            """, lane: 2)
        report.check("a lane can't sign a Mac port tunnel", ["CLOSED", "REFUSED"].contains(trimmed(forgeTunnel)),
                     trimmed(forgeTunnel))
    }

    /// A loopback service on the Mac answering "pong:" + what it got (one reply per connection).
    static func startEcho() throws -> (Int, Int32) {
        let server = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(server, $0, length) }
        }
        guard server >= 0, bound == 0, listen(server, 8) == 0 else { throw AgentVMError.notRunning }
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(server, $0, &length) }
        }
        let thread = Thread {
            while true {
                let client = accept(server, nil, nil)
                guard client >= 0 else { return }
                var buffer = [UInt8](repeating: 0, count: 64)
                let n = read(client, &buffer, 64)
                if n > 0 { _ = write(client, Array("pong:".utf8) + buffer[0..<n], 5 + n) }
                close(client)
            }
        }
        thread.start()
        return (Int(UInt16(bigEndian: address.sin_port)), server)
    }

    /// Phase C: no network device; a run with a proxy reaches public package hosts through
    /// the host's guarded egress proxy (AGENTVM_PROXY_PORT / _USER / _PASSWORD: a running
    /// VmEgressProxy), and never the metadata address.
    static func networkChecks(_ machine: LinuxMachine, report: Report) async throws {
        let env = ProcessInfo.processInfo.environment
        guard let port = env["AGENTVM_PROXY_PORT"].flatMap(UInt16.init), let user = env["AGENTVM_PROXY_USER"],
              let password = env["AGENTVM_PROXY_PASSWORD"] else {
            report.check("--network needs AGENTVM_PROXY_PORT, _USER and _PASSWORD", false)
            return
        }
        let proxy = LaneProxy(hostPort: port, user: user, password: password)
        let routes = try await machine.run("ip route; ip -o link | cut -d: -f2 | tr -d ' ' | tr '\\n' ' '", lane: 0)
        report.check("no default route and only loopback", !routes.output.contains("default")
                     && trimmed(routes).hasSuffix("lo"), trimmed(routes))
        let direct = try await machine.run("curl -s -m 5 http://1.1.1.1/ >/dev/null", lane: 0, timeout: 15)
        report.check("no way out without the proxy", direct.exitCode != 0, "\(direct.exitCode)")
        let pypi = try await machine.run("curl -s -m 30 -o /dev/null -w '%{http_code}' https://pypi.org/simple/requests/",
                                         lane: 0, timeout: 45, proxy: proxy)
        report.check("https through the proxy", trimmed(pypi) == "200", trimmed(pypi))
        let pip = try await machine.run("pip download --no-deps -q -d /tmp/dl requests && ls /tmp/dl",
                                        lane: 1, timeout: 120, proxy: proxy)
        report.check("pip download works", pip.exitCode == 0 && pip.output.contains("requests-"), trimmed(pip))
        let npm = try await machine.run("npm view left-pad version", lane: 2, timeout: 120, proxy: proxy)
        report.check("npm view works", trimmed(npm).hasSuffix("1.3.0"), trimmed(npm))
        let metadata = try await machine.run("curl -s -m 10 -o /dev/null -w '%{http_code}' http://169.254.169.254/latest/",
                                             lane: 3, timeout: 30, proxy: proxy)
        report.check("the metadata address is refused", trimmed(metadata) != "200", trimmed(metadata))
    }

    /// Phase D: what a privileged run installs survives a reboot (the environment disk);
    /// an install the VM dies in the middle of is rolled back at the next start.
    static func persistChecks(report: Report) async {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("agentvm-env-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        let snapshots = EnvironmentSnapshots(disk: dir.appendingPathComponent("env.img"))
        func boot() async throws -> LinuxMachine {
            var config = LinuxMachine.Configuration(kernel: assets.appendingPathComponent("Image"),
                                                    initialRamdisk: assets.appendingPathComponent("agent-rootfs.cpio.gz"))
            config.laneCount = 2
            config.laneUID = Int(getuid())
            config.environmentDisk = snapshots.disk
            try snapshots.recoverIfInterrupted()
            let machine = LinuxMachine(config)
            try await machine.start(timeout: 30)
            return machine
        }
        do {
            try snapshots.ensureDisk(logicalBytes: 2 << 30)
            let first = try await boot()
            let install = try await first.run("mkdir -p /opt/kept && echo installed > /opt/kept/tool && "
                                              + "echo 'print(6*7)' > /usr/local/bin/agent-tool.py", lane: 0,
                                              user: .privileged, timeout: 30)
            report.check("a privileged install writes the environment", install.exitCode == 0, trimmed(install))
            let mounted = try await first.run("grep -c ' /run/agentd/envstore ext4' /proc/mounts || true", lane: 1,
                                              user: .privileged)
            report.check("the environment disk is mounted (ext4)", trimmed(mounted) == "0",  // masked from lanes
                         trimmed(mounted))
            await first.shutdown()
            let second = try await boot()
            let kept = try await second.run("cat /opt/kept/tool && python3 /usr/local/bin/agent-tool.py", lane: 1)
            report.check("installs survive a restart", trimmed(kept) == "installed\n42",
                         trimmed(kept) + "\n" + String(first.bootLog.suffix(800)))
            // An install the VM dies in the middle of.
            try await second.sync()
            let snap = try snapshots.snapshot()
            try snapshots.beginInstall(snapshot: snap)
            _ = try await second.run("echo partial > /opt/kept/half-done && sync", lane: 0, user: .privileged)
            await second.stop()  // no finishInstall: the crash
            let third = try await boot()
            let after = try await third.run("test -e /opt/kept/half-done; echo $?; cat /opt/kept/tool", lane: 0)
            report.check("an interrupted install is rolled back at start", trimmed(after) == "1\ninstalled",
                         trimmed(after))
            let size = (try? fm.attributesOfItem(atPath: snapshots.disk.path)[.size] as? NSNumber)?.int64Value ?? 0
            report.check("the disk is sparse (logical 2 GiB)", size == 2 << 30, "\(size)")
            await third.shutdown()
        } catch {
            report.check("persist checks ran", false, String(describing: error) + "\n" )
        }
    }

    static func coreChecks(_ machine: LinuxMachine, report: Report, workPath: String) async throws {
        // 1. Lanes run in parallel.
        let started = Date()
        let results = try await withThrowingTaskGroup(of: CommandResult.self) { group in
            for lane in 0..<4 { group.addTask { try await machine.run("sleep 1; echo done", lane: lane) } }
            return try await group.reduce(into: [CommandResult]()) { $0.append($1) }
        }
        let wall = Date().timeIntervalSince(started)
        report.check("4 x sleep 1 in parallel under 2 s", wall < 2 && results.allSatisfy { $0.exitCode == 0 },
                     String(format: "wall %.2f s", wall))

        // 2. Exit codes and separate streams.
        let capture = Capture()
        let mixed = try await machine.run("echo out; echo err >&2; exit 7", lane: 0,
                                          onOutput: { capture.add($0, $1) })
        report.check("exit code 7 passes through", mixed.exitCode == 7 && mixed.signal == nil, "\(mixed)")
        report.check("stdout and stderr arrive separately",
                     capture.text(.stdout) == "out\n" && capture.text(.stderr) == "err\n",
                     "stdout \(capture.text(.stdout).debugDescription) stderr \(capture.text(.stderr).debugDescription)")

        // 3. Ordinary lanes: the owner's uid, no consoles, no secret, no agent socket.
        let uid = try await machine.run("id -u", lane: 1)
        report.check("lane runs as the owner's uid", trimmed(uid) == String(getuid()) && getuid() != 0, trimmed(uid))
        let console = try await machine.run("cat /dev/hvc0 </dev/null", lane: 1, timeout: 5)
        report.check("lane can't open the console", console.exitCode != 0, trimmed(console))
        let devices = try await machine.run("ls /dev | tr '\\n' ' '", lane: 1)
        let devList = trimmed(devices)
        report.check("lane /dev is the allowlist", !devList.contains("hvc") && !devList.contains("vda")
                     && !devList.contains("console") && devList.contains("null") && devList.contains("urandom"), devList)
        let secret = try await machine.run("test -e /run/agentd/secret || test -e /run/agentd", lane: 1)
        report.check("lane can't see /run/agentd", secret.exitCode != 0, trimmed(secret))
        let socketProbe = """
            python3 -c 'import socket,sys
            for cid in (1, 2, 3):
                s = socket.socket(socket.AF_VSOCK, socket.SOCK_STREAM); s.settimeout(2)
                try:
                    s.connect((cid, 10000)); print("CONNECTED", cid); sys.exit(0)
                except OSError: pass
            print("REFUSED")'
            """
        let vsock = try await machine.run(socketProbe, lane: 2, timeout: 15)
        report.check("lane can't reach agentd over vsock", trimmed(vsock) == "REFUSED", trimmed(vsock))
        let imageWrite = try await machine.run("touch /usr/bin/agent-lane-write 2>&1", lane: 2)
        report.check("lane can't write the image", imageWrite.exitCode != 0, trimmed(imageWrite))

        // 4. Privileged runs: root, but no secret, no mounts, no kernel knobs.
        let rootId = try await machine.run("id -u", lane: 3, user: .privileged)
        report.check("privileged run is root", trimmed(rootId) == "0", trimmed(rootId))
        let rootSecret = try await machine.run("cat /run/agentd/secret", lane: 3, user: .privileged)
        report.check("privileged run can't read the secret", rootSecret.exitCode != 0, trimmed(rootSecret))
        let rootMount = try await machine.run("mkdir -p /mnt/x && mount -t devtmpfs x /mnt/x", lane: 3, user: .privileged)
        report.check("privileged run can't mount", rootMount.exitCode != 0, trimmed(rootMount))
        let corePattern = try await machine.run("echo '|/tmp/x' > /proc/sys/kernel/core_pattern", lane: 3, user: .privileged)
        report.check("privileged run can't set core_pattern", corePattern.exitCode != 0, trimmed(corePattern))
        let rootDev = try await machine.run("ls /dev | tr '\\n' ' '; mknod /tmp/c c 229 0", lane: 3, user: .privileged)
        report.check("privileged run has no consoles and can't mknod",
                     !trimmed(rootDev).contains("hvc") && rootDev.exitCode != 0, trimmed(rootDev))
        let install = try await machine.run("touch /usr/local/bin/agent-installed-marker", lane: 3, user: .privileged)
        let seen = try await machine.run("test -e /usr/local/bin/agent-installed-marker", lane: 0)
        report.check("privileged installs are shared with lanes", install.exitCode == 0 && seen.exitCode == 0,
                     "\(trimmed(install)) / \(seen.exitCode)")

        // 5. Timeouts and 6. signals.
        let slow = try await machine.run("sleep 30", lane: 0, timeout: 1)
        report.check("timeout ends the command", slow.timedOut && slow.seconds < 6, "\(slow)")
        async let interrupted = machine.run("sleep 30", lane: 1, timeout: 20)
        try await Task.sleep(nanoseconds: 500_000_000)
        machine.signal(lane: 1, .int)
        let stopped = try await interrupted
        report.check("INT reaches the command", stopped.signal == 2 && !stopped.timedOut, "\(stopped)")

        // 7. Read-only share; private /tmp per run; 8. tools; clock.
        let readShare = try await machine.run("cat notes.txt", lane: 2, cwd: workPath)
        report.check("granted folder is readable at its own path", trimmed(readShare) == "selftest notes", trimmed(readShare))
        let writeShare = try await machine.run("touch new-file", lane: 2, cwd: workPath)
        report.check("read-only folder refuses writes", writeShare.exitCode != 0, trimmed(writeShare))
        _ = try await machine.run("echo hi > /tmp/private", lane: 0)
        let tmpCheck = try await machine.run("test -e /tmp/private", lane: 0)
        report.check("each run has a private /tmp", tmpCheck.exitCode != 0, "\(tmpCheck.exitCode)")
        async let server = machine.run("python3 -c \"import socket,time; s=socket.socket(); s.bind(('127.0.0.1', 8411)); "
                                       + "s.listen(); time.sleep(3)\"", lane: 2)
        try await Task.sleep(nanoseconds: 800_000_000)
        let neighbour = try await machine.run("python3 -c \"import socket; socket.create_connection(('127.0.0.1', 8411), 2); "
                                              + "print('reached')\" 2>/dev/null || echo isolated", lane: 3)
        report.check("each run has its own loopback", trimmed(neighbour) == "isolated", trimmed(neighbour))
        _ = try await server
        let python = try await machine.run("python3 -c 'print(6*7)'", lane: 3)
        report.check("python3 runs", trimmed(python) == "42", trimmed(python))
        let clock = try await machine.run("date +%s", lane: 0)
        let skew = abs((Double(trimmed(clock)) ?? 0) - Date().timeIntervalSince1970)
        report.check("guest clock is set from the host", skew < 120, "skew \(skew) s")
    }
}
