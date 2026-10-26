// agentvm: boots the agent's Linux machine and proves lanes run commands in parallel.
// Usage: agentvm <kernel Image> <initramfs> [lanes]
// The binary must be signed with com.apple.security.virtualization (see runtime/AgentVM/README.md).
import AgentVM
import Foundation

let args = CommandLine.arguments
if args.count == 6, args[1] == "build-image" {
    Task {
        do {
            try await GuestImageBuilder.build(
                kernel: URL(fileURLWithPath: args[2]), bootInitramfs: URL(fileURLWithPath: args[3]),
                minirootfs: URL(fileURLWithPath: args[4]), outDir: URL(fileURLWithPath: args[5]))
            print("image built"); exit(0)
        } catch { print("FAILED:", error); exit(1) }
    }
    RunLoop.main.run()
}
guard args.count >= 3 else {
    FileHandle.standardError.write(Data("usage: agentvm <Image> <initramfs> [lanes]\n".utf8))
    exit(2)
}
var config = LinuxMachine.Configuration(kernel: URL(fileURLWithPath: args[1]),
                                        initialRamdisk: URL(fileURLWithPath: args[2]))
config.laneCount = args.count > 3 ? max(1, Int(args[3]) ?? 4) : 4
let sharePath = ProcessInfo.processInfo.environment["AGENTVM_SHARE"]
if let sharePath { config.sharedFolders = ["work": URL(fileURLWithPath: sharePath)] }
// AGENTVM_HOSTPATH=1: the app's settings (mount at the host path, lane uid = the owner's).
let hostPaths = ProcessInfo.processInfo.environment["AGENTVM_HOSTPATH"] == "1"
if hostPaths { config.mountAtHostPaths = true; config.laneUID = Int(getuid()) }
let machine = LinuxMachine(config)

Task {
    do {
        try await machine.start()
        print(String(format: "booted with %d lanes in %.3f s", machine.laneCount, machine.bootSeconds))

        let identity = try await machine.run("uname -sr; id -u; echo pid=$$", lane: 0)
        print("lane 0 [exit \(identity.exitCode)]:", identity.output.split(separator: "\n").joined(separator: " | "))

        // Same 1-second job on every lane at once: parallel lanes finish in ~1 s, not N s.
        let started = Date()
        let results = try await withThrowingTaskGroup(of: (Int, CommandResult).self) { group in
            for lane in 0..<machine.laneCount {
                group.addTask { (lane, try await machine.run("sleep 1; echo lane-\(lane) done", lane: lane)) }
            }
            return try await group.reduce(into: [(Int, CommandResult)]()) { $0.append($1) }
        }
        let wall = Date().timeIntervalSince(started)
        for (lane, result) in results.sorted(by: { $0.0 < $1.0 }) {
            print(String(format: "lane %d: exit %d, %.3f s, %@", lane, result.exitCode, result.seconds,
                         result.output.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        print(String(format: "%d x 1 s jobs in parallel: wall %.3f s", results.count, wall))

        let failing = try await machine.run("echo oops >&2; exit 7", lane: 1 % machine.laneCount)
        print("exit code passthrough:", failing.exitCode, failing.output.trimmingCharacters(in: .whitespacesAndNewlines))

        let isolated = try await machine.run("echo pid=$$; ls /proc | grep -c '^[0-9]'", lane: 0)
        print("isolated lane sees:", isolated.output.split(separator: "\n").joined(separator: " | "))

        if sharePath != nil {
            let shared = try await machine.run(
                "cd \(LaneProtocol.shellQuote(hostPaths ? LaneProtocol.realPath(sharePath!) : "/mac/work")) && "
                + "echo cwd=$(pwd) uid=$(id -u) && ls && rg -c . notes.txt && "
                + "touch agent-wrote-this 2>/dev/null && echo WROTE || echo WRITE-REFUSED",
                lane: 2 % machine.laneCount)
            print("granted folder in lane:", shared.output.split(separator: "\n").joined(separator: " | "))
        }

        let tools = try await machine.run(
            "python3 -c 'print(6*7)'; node -e 'console.log(6*7)'; git --version; "
            + "rg --version | head -1; cd /tmp && git init -q demo && echo git-init-ok",
            lane: 3 % machine.laneCount, timeout: 30)
        print("tools in lane [exit \(tools.exitCode)]:",
              tools.output.split(separator: "\n").joined(separator: " | "))
        let probe = try await machine.run(
            "echo uid=$(id -u); cat /dev/hvc0 </dev/null >/dev/null 2>&1 && echo CONSOLE-OPEN || echo CONSOLE-DENIED; "
            + "touch /tmp/x && echo TMP-OK; ls /proc | grep -c '^[0-9]'", lane: 1 % machine.laneCount, timeout: 10)
        print("unprivileged lane:", probe.output.split(separator: "\n").joined(separator: " | "))
        let root = try await machine.run("echo uid=$(id -u)", lane: 0, privileged: true)
        print("privileged lane:", root.output.trimmingCharacters(in: .whitespacesAndNewlines))

        await machine.stop()
        print("stopped")
        exit(0)
    } catch {
        print("FAILED:", error)
        exit(1)
    }
}
RunLoop.main.run()
