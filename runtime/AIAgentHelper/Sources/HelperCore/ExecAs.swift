import Darwin
import Foundation

/// The helper re-runs itself as `AIAgentHelper --exec-as <uid> <gid> <cwd> -- argv…` to drop
/// from root to the owner before running an owner command: groups, gid, then uid, and it
/// checks root can't be regained before anything of the command's runs.
public enum ExecAs {
    public static let flag = "--exec-as"

    public static func arguments(helper: String, uid: uid_t, gid: gid_t, cwd: String, argv: [String]) -> [String] {
        [helper, flag, String(uid), String(gid), cwd, "--"] + argv
    }

    public struct Parsed: Equatable {
        public let uid: uid_t
        public let gid: gid_t
        public let cwd: String
        public let argv: [String]
    }

    public static func parse(_ args: [String]) -> Parsed? {
        guard args.count >= 7, args[1] == flag, args[5] == "--",
              let uid = uid_t(args[2]), let gid = gid_t(args[3]), uid != 0,
              args[4].hasPrefix("/") else { return nil }
        return Parsed(uid: uid, gid: gid, cwd: args[4], argv: Array(args[6...]))
    }

    /// Never returns: execs the command as the owner, or exits 126/127 saying why not.
    public static func run(_ parsed: Parsed) -> Never {
        func fail(_ why: String, _ code: Int32) -> Never {
            FileHandle.standardError.write(Data("mac: \(why)\n".utf8))
            exit(code)
        }
        guard let entry = getpwuid(parsed.uid) else { fail("the owner's account wasn't found", 126) }
        let name = String(cString: entry.pointee.pw_name)
        guard initgroups(name, Int32(bitPattern: parsed.gid)) == 0, setgid(parsed.gid) == 0,
              setuid(parsed.uid) == 0 else { fail("couldn't switch to the owner's account", 126) }
        guard setuid(0) != 0, getuid() == parsed.uid, geteuid() == parsed.uid else {
            fail("the command could still become root, so it was not run", 126)
        }
        guard chdir(parsed.cwd) == 0 else { fail("the working folder isn't there: \(parsed.cwd)", 126) }
        let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
        guard let program = HostEnvironment.resolve(parsed.argv[0], path: path) else {
            fail("\(parsed.argv[0]): command not found", 127)
        }
        let argv = parsed.argv.map { strdup($0) } + [nil]
        execv(program, argv)
        fail("couldn't run \(parsed.argv[0]): \(String(cString: strerror(errno)))", 126)
    }
}
