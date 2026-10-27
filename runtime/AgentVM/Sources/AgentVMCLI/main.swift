// agentvm: the agent's Linux machine from the command line.
//   agentvm selftest [--…]       boot the installed image and prove lanes, isolation and limits
//   agentvm build-image <kernel Image> <boot initramfs> <minirootfs> <modloop> <guest dir> <out dir>
//   agentvm mac-install <restore.ipsw> <folder>   install macOS into a hidden Mac VM (Phase H)
//   agentvm mac-boot <folder> [seconds]           boot it headless and look for its guest agent
//   agentvm mac-selftest [folder]                 prove the set-up hidden Mac: user, folders, limits
//   agentvm <Image> <initramfs> [lanes]   boot and run a short demo
// The binary must be signed with com.apple.security.virtualization (agentvm.entitlements).
import AgentVM
import Foundation

func runAsync(_ body: @escaping @Sendable () async -> Int32) -> Never {
    Task { exit(await body()) }
    RunLoop.main.run()
    exit(0)
}

let args = CommandLine.arguments
// Phase H: the hidden macOS VM.
if args.count == 4, args[1] == "mac-install" {
    runAsync {
        let folder = MacMachine.Folder(URL(fileURLWithPath: args[3]))
        let step = Progress(totalUnitCount: 100)
        do {
            try await MacMachine.install(ipsw: URL(fileURLWithPath: args[2]), into: folder) { fraction in
                let percent = Int64(fraction * 100)
                if percent >= step.completedUnitCount + 5 {
                    step.completedUnitCount = percent
                    print("installing macOS: \(percent)%")
                }
            }
            print("installed: \(folder.url.path)")
            return 0
        } catch {
            print("FAILED:", error)
            return 1
        }
    }
}
if args.count >= 3, args[1] == "mac-boot" {
    runAsync {
        let machine = MacMachine(folder: MacMachine.Folder(URL(fileURLWithPath: args[2])))
        let seconds = args.count > 3 ? Double(args[3]) ?? 60 : 60
        do {
            try await machine.start()
            print("booted; waiting up to \(Int(seconds)) s for the guest agent on vsock \(MacMachine.agentPort)")
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline {
                if (try? await machine.connectAgent()) != nil {
                    print("guest agent answered")
                    await machine.stop()
                    return 0
                }
                try await Task.sleep(nanoseconds: 2_000_000_000)
            }
            let state = machine.state == .running ? "running" : "state \(machine.state.map { String($0.rawValue) } ?? "gone")"
            print("\(state), no guest agent yet: finish setup in the guest")
            await machine.stop()
            return 2
        } catch {
            print("FAILED:", error)
            return 1
        }
    }
}
if args.count >= 2, args[1] == "mac-selftest" {
    runAsync {
        let folder = args.count > 2 ? MacMachine.Folder(URL(fileURLWithPath: args[2])) : MacMachine.Folder.standard
        return await MacSelfTest.run(folder: folder)
    }
}
if args.count == 8, args[1] == "build-image" {
    runAsync {
        do {
            try await GuestImageBuilder.build(
                kernel: URL(fileURLWithPath: args[2]), bootInitramfs: URL(fileURLWithPath: args[3]),
                minirootfs: URL(fileURLWithPath: args[4]), modloop: URL(fileURLWithPath: args[5]),
                guestDir: URL(fileURLWithPath: args[6]), outDir: URL(fileURLWithPath: args[7]))
            print("image built")
            return 0
        } catch {
            print("FAILED:", error)
            return 1
        }
    }
}
if args.count >= 2, args[1] == "selftest" {
    runAsync { await SelfTest.run(flags: Array(args.dropFirst(2))) }
}
guard args.count >= 3 else {
    FileHandle.standardError.write(Data("""
        usage: agentvm selftest [--bridge] [--network] [--persist] [--verbose]
               agentvm build-image <Image> <initramfs> <minirootfs> <modloop> <guest-dir> <out-dir>
               agentvm <Image> <initramfs> [lanes]

        """.utf8))
    exit(2)
}

runAsync {
    var config = LinuxMachine.Configuration(kernel: URL(fileURLWithPath: args[1]),
                                            initialRamdisk: URL(fileURLWithPath: args[2]))
    config.laneCount = args.count > 3 ? max(1, Int(args[3]) ?? 4) : 4
    config.laneUID = Int(getuid())
    let machine = LinuxMachine(config)
    do {
        try await machine.start()
        print(String(format: "booted with %d lanes in %.3f s", machine.laneCount, machine.bootSeconds))
        let started = Date()
        let results = try await withThrowingTaskGroup(of: (Int, CommandResult).self) { group in
            for lane in 0..<machine.laneCount {
                group.addTask { (lane, try await machine.run("sleep 1; echo lane-\(lane) done", lane: lane)) }
            }
            return try await group.reduce(into: [(Int, CommandResult)]()) { $0.append($1) }
        }
        for (lane, result) in results.sorted(by: { $0.0 < $1.0 }) {
            print(String(format: "lane %d: exit %d, %.3f s, %@", lane, result.exitCode, result.seconds,
                         result.output.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        print(String(format: "%d x 1 s jobs in parallel: wall %.3f s", results.count, Date().timeIntervalSince(started)))
        await machine.stop()
        return 0
    } catch {
        print("FAILED:", error, "\n", machine.bootLog.suffix(2000))
        return 1
    }
}
