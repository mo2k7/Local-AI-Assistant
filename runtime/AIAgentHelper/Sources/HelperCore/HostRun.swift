import Foundation

/// One host command the app asks the helper to run (agent environment G2).
public struct HostRunRequest: Codable, Equatable, Sendable {
    public var runId: String
    public var argv: [String]
    public var cwd: String
    public var asRoot: Bool
    public var env: [String: String]
    public var stdin: Data
    public var timeoutS: Double

    public init(runId: String, argv: [String], cwd: String, asRoot: Bool, env: [String: String] = [:],
                stdin: Data = Data(), timeoutS: Double = 60) {
        self.runId = runId
        self.argv = argv
        self.cwd = cwd
        self.asRoot = asRoot
        self.env = env
        self.stdin = stdin
        self.timeoutS = timeoutS
    }

    public static let maxArgs = 256
    public static let maxArgvBytes = 256 * 1024
    public static let maxStdin = 1 << 20
    public static let maxTimeout: Double = 30 * 60

    /// Why the request can't run (nil: it may).
    public func problem() -> String? {
        guard !runId.isEmpty, runId.utf8.count <= 128,
              runId.utf8.allSatisfy({ $0 == 45 || $0 == 95 || (48...57).contains($0) || (97...122).contains($0)
                                      || (65...90).contains($0) }) else { return "bad run id" }
        guard !argv.isEmpty, argv.count <= Self.maxArgs, !argv[0].isEmpty,
              argv.reduce(0, { $0 + $1.utf8.count + 1 }) <= Self.maxArgvBytes,
              !argv.contains(where: { $0.contains("\0") }) else { return "bad command words" }
        guard cwd.hasPrefix("/"), !cwd.contains("\0"), cwd.utf8.count <= 4096 else { return "bad working folder" }
        guard stdin.count <= Self.maxStdin else { return "input too large" }
        guard timeoutS.isFinite, timeoutS > 0, timeoutS <= Self.maxTimeout else { return "bad timeout" }
        guard env.keys.allSatisfy(HostEnvironment.passes) else { return "an environment variable isn't allowed" }
        return nil
    }
}

public struct HostRunReply: Codable, Equatable, Sendable {
    public var exitCode: Int32?
    public var signal: Int32?
    public var stdout: Data
    public var stderr: Data
    public var timedOut: Bool
    public var stopped: Bool
    public var error: String?

    public init(exitCode: Int32? = nil, signal: Int32? = nil, stdout: Data = Data(), stderr: Data = Data(),
                timedOut: Bool = false, stopped: Bool = false, error: String? = nil) {
        self.exitCode = exitCode
        self.signal = signal
        self.stdout = stdout
        self.stderr = stderr
        self.timedOut = timedOut
        self.stopped = stopped
        self.error = error
    }

    public static func refused(_ why: String) -> HostRunReply { HostRunReply(error: why) }

    public static let maxOutput = 1 << 20
}

/// The environment a host command gets: a fixed base (never the app's or the backend's),
/// plus only a few harmless names the caller may set. Nothing that changes how programs
/// load or start (DYLD_*, LD_*, BASH_ENV, PATH, ...) gets through.
public enum HostEnvironment {
    public static let passthrough: Set<String> = ["LANG", "LC_ALL", "LC_CTYPE", "TERM", "NO_COLOR", "CI", "TZ",
                                                  "COLUMNS", "LINES"]

    public static func passes(_ name: String) -> Bool { passthrough.contains(name) }

    public static func base(user: String, home: String, root: Bool) -> [String: String] {
        [
            "PATH": root ? "/usr/bin:/bin:/usr/sbin:/sbin"
                : "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": root ? "/var/root" : home,
            "USER": root ? "root" : user,
            "LOGNAME": root ? "root" : user,
            "SHELL": "/bin/zsh",
            "TMPDIR": "/tmp/",
            "LANG": "en_US.UTF-8",
        ]
    }

    public static func compose(_ extra: [String: String], user: String, home: String, root: Bool) -> [String: String] {
        var env = base(user: user, home: home, root: root)
        for (key, value) in extra where passes(key) && !value.contains("\0") { env[key] = value }
        return env
    }

    /// `name` resolved against `path` (an absolute name is taken as is), if executable.
    public static func resolve(_ name: String, path: String) -> String? {
        if name.contains("/") { return name.hasPrefix("/") && access(name, X_OK) == 0 ? name : nil }
        for dir in path.split(separator: ":") where dir.hasPrefix("/") {
            let candidate = "\(dir)/\(name)"
            var info = stat()
            if stat(candidate, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, access(candidate, X_OK) == 0 {
                return candidate
            }
        }
        return nil
    }
}
