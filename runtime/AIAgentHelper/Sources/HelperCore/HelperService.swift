import Darwin
import Foundation

/// The helper's exported object for one app connection. Every host command needs the
/// connection's process to hold Full Access (a Touch ID-signed token for this epoch).
/// Owner commands drop to the app's own user through `ExecAs`; root commands run as root.
public final class HelperService: NSObject, AIAgentHelperXPC, @unchecked Sendable {
    private let state: HelperState
    private let runner: ProcessRunner
    private let peerPID: Int32
    private let peerUID: uid_t
    private let log: (String) -> Void

    public init(state: HelperState, runner: ProcessRunner, peerPID: Int32, peerUID: uid_t,
                log: @escaping (String) -> Void = { _ in }) {
        self.state = state
        self.runner = runner
        self.peerPID = peerPID
        self.peerUID = peerUID
        self.log = log
    }

    public func status(reply: @escaping (Data) -> Void) {
        reply((try? JSONEncoder().encode(state.status(peerPID: peerPID))) ?? Data())
    }

    public func enroll(ownerKey: Data, reply: @escaping (String?) -> Void) {
        reply(state.enroll(ownerKeySPKI: ownerKey))
    }

    public func beginFull(token: Data, signature: Data, reply: @escaping (String?) -> Void) {
        let refusal = state.beginFull(token: token, signature: signature, peerPID: peerPID)
        log(refusal == nil ? "full access on for pid \(peerPID)" : "full access refused: \(refusal!)")
        reply(refusal)
    }

    public func revoke(reply: @escaping () -> Void) {
        state.revoke()
        log("full access revoked")
        reply()
    }

    public func stop(runId: String, reply: @escaping () -> Void) {
        runner.stop(runId: runId)
        reply()
    }

    public func createRestorePoint(reply: @escaping (String?, String?) -> Void) {
        if let refusal = state.mayRun(peerPID: peerPID) { return reply(nil, refusal) }
        let runner = self.runner
        DispatchQueue.global(qos: .userInitiated).async {
            let (name, error) = RestorePoints.create(runner: runner)
            reply(name, error)
        }
    }

    /// At most this many host commands at once per app connection.
    static let maxConcurrent = 8
    private let lock = NSLock()
    private var running = 0

    /// Replies when the command ends, off the connection's queue: XPC delivers one
    /// connection's messages in order, so a Stop must not wait behind a long command.
    public func runHost(_ request: Data, reply: @escaping (Data) -> Void) {
        let admitted = lock.withLock {
            guard running < Self.maxConcurrent else { return false }
            running += 1
            return true
        }
        guard admitted else {
            return reply((try? JSONEncoder().encode(HostRunReply.refused("too many Mac commands at once"))) ?? Data())
        }
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let answer = handle(request)
            lock.withLock { running -= 1 }
            reply((try? JSONEncoder().encode(answer)) ?? Data())
        }
    }

    /// The owner's group list, as the login session has it.
    static func groups(user: String, gid: gid_t) -> [gid_t] {
        var count: Int32 = 64
        var groups = [Int32](repeating: 0, count: Int(count))
        guard getgrouplist(user, Int32(bitPattern: gid), &groups, &count) >= 0 || count > 0 else {
            return [gid]
        }
        return groups.prefix(Int(max(0, count))).map { gid_t(bitPattern: $0) }
    }

    func handle(_ data: Data) -> HostRunReply {
        guard let request = try? JSONDecoder().decode(HostRunRequest.self, from: data) else {
            return .refused("malformed request")
        }
        if let problem = request.problem() { return .refused(problem) }
        if let refusal = state.mayRun(peerPID: peerPID) { return .refused(refusal) }
        guard peerUID != 0, let entry = getpwuid(peerUID) else { return .refused("the owner's account wasn't found") }
        let user = String(cString: entry.pointee.pw_name), home = String(cString: entry.pointee.pw_dir)
        let gid = entry.pointee.pw_gid
        var isDir: ObjCBool = false
        let cwd = FileManager.default.fileExists(atPath: request.cwd, isDirectory: &isDir) && isDir.boolValue
            ? request.cwd : home
        let env = HostEnvironment.compose(request.env, user: user, home: home, root: request.asRoot)
        guard let program = HostEnvironment.resolve(request.argv[0], path: env["PATH"] ?? "/usr/bin:/bin") else {
            return HostRunReply(exitCode: 127, stderr: Data("mac: \(request.argv[0]): command not found\n".utf8))
        }
        let account = request.asRoot ? nil
            : ProcessRunner.Account(uid: peerUID, gid: gid, groups: Self.groups(user: user, gid: gid))
        let spec = ProcessRunner.Spec(executable: program, argv: request.argv, environment: env, cwd: cwd,
                                      stdin: request.stdin, timeout: request.timeoutS, account: account)
        log("run \(request.runId) as \(request.asRoot ? "root" : user): \(request.argv.count) words")
        return runner.run(spec, runId: request.runId)
    }
}
