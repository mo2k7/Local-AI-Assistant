#if os(macOS)
import Darwin
import Foundation
@testable import AIAgentApp

// Fix round 5: deterministic drivers for the streaming collector. Time is an
// injected `ManualClock`, so pauses of 50 ms / 200 ms / 1.2 s cost nothing and
// every test is reproducible (no real sleeps).

/// A clock the test advances by hand. Scheduled work runs synchronously inside
/// `advance(by:)`, in deadline order, on the caller (tests run everything
/// inside `queue.sync`, so this is the collector's queue).
final class ManualClock: ShellStreamClock, @unchecked Sendable {
    private let lock = NSLock()
    private var current: TimeInterval = 1000
    private var items: [(at: TimeInterval, seq: Int, work: @Sendable () -> Void)] = []
    private var seq = 0

    func now() -> TimeInterval { lock.withLock { current } }

    func schedule(after delay: TimeInterval, on queue: DispatchQueue, _ work: @escaping @Sendable () -> Void) {
        lock.withLock {
            items.append((current + max(0, delay), seq, work))
            seq += 1
        }
    }

    func advance(by delta: TimeInterval) {
        let target = lock.withLock { current + delta }
        while true {
            let next: (at: TimeInterval, seq: Int, work: @Sendable () -> Void)? = lock.withLock {
                guard let i = items.indices.min(by: { (items[$0].at, items[$0].seq) < (items[$1].at, items[$1].seq) }),
                      items[i].at <= target else { return nil }
                let item = items.remove(at: i)
                current = max(current, item.at)
                return item
            }
            guard let next else { break }
            next.work()
        }
        lock.withLock { current = target }
    }
}

/// One read and the simulated pause after it.
struct StreamStep {
    var bytes: [UInt8]
    var pauseAfter: TimeInterval = 0
}

/// Drives one RunCollector with a ManualClock and records what the drawer saw
/// (with the simulated time of each forward) and the model text.
final class StreamProbe: @unchecked Sendable {
    let queue = DispatchQueue(label: "aiagent.shell.stream.probe")
    let clock = ManualClock()
    private let lock = NSLock()
    private var chunks: [(time: TimeInterval, text: String)] = []
    private(set) var collector: RunCollector!
    private(set) var arrivals: [TimeInterval] = []

    init(cap: Int = 1 << 30, redactor: ShellRedactor = .shared) {
        let sinkLock = lock
        queue.sync {
            collector = RunCollector(cap: cap, forward: { [weak self] text in
                guard let self else { return }
                let t = self.clock.now()
                sinkLock.withLock { self.chunks.append((t, text)) }
            }, detectPrompts: false, queue: queue, redactor: redactor, clock: clock) { _ in }
        }
    }

    /// Feeds the steps (advancing simulated time after each), then ends the run.
    @discardableResult
    func run(_ steps: [StreamStep], finishAfter: TimeInterval = 0.01, finish: Bool = true) -> StreamProbe {
        queue.sync {
            for step in steps {
                arrivals.append(clock.now())
                collector.ingest(step.bytes[...])
                if step.pauseAfter > 0 { clock.advance(by: step.pauseAfter) }
            }
            if finish {
                clock.advance(by: finishAfter)
                collector.finish(.exited)
            }
        }
        return self
    }

    func advance(by t: TimeInterval) { queue.sync { clock.advance(by: t) } }
    func finish() { queue.sync { collector.finish(.exited) } }

    var drawer: String { lock.withLock { chunks.map(\.text).joined() } }
    var forwards: [(time: TimeInterval, text: String)] { lock.withLock { chunks } }
    var model: String { queue.sync { collector.modelOutput } }
}

/// Splits `bytes` into reads at the given cut offsets, pausing `pause` at each cut.
func steps(_ bytes: [UInt8], cuts: [Int], pause: TimeInterval) -> [StreamStep] {
    var out: [StreamStep] = []
    var start = 0
    for cut in cuts.sorted() where cut > start && cut < bytes.count {
        out.append(StreamStep(bytes: Array(bytes[start..<cut]), pauseAfter: pause))
        start = cut
    }
    out.append(StreamStep(bytes: Array(bytes[start...]), pauseAfter: 0))
    return out
}

func chunked(_ bytes: [UInt8], size: Int) -> [StreamStep] {
    stride(from: 0, to: bytes.count, by: size).map { StreamStep(bytes: Array(bytes[$0..<min($0 + size, bytes.count)])) }
}

// MARK: Fake secrets (random bodies, never real)

struct FakeRNG {
    static let alnum = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
    static let upnum = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
    static let b64 = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")
    var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func int(_ n: Int) -> Int { Int(next() % UInt64(max(1, n))) }
    mutating func chance(_ p: Double) -> Bool { Double(next() % 10_000) / 10_000 < p }
    mutating func s(_ n: Int, _ alphabet: [Character] = alnum) -> String {
        String((0..<n).map { _ in alphabet[int(alphabet.count)] })
    }
    mutating func pick<T>(_ a: [T]) -> T { a[int(a.count)] }
}

/// A fake secret in context: `text` is what the command prints, `bodies` the
/// random (secret) parts that must never be visible.
struct FakeSecret {
    let name: String
    let text: String
    let bodies: [String]
}

func fakeSecretCatalog(_ rng: inout FakeRNG) -> [FakeSecret] {
    var f: [FakeSecret] = []
    func add(_ n: String, _ prefix: String, _ body: String, _ suffix: String = "") {
        f.append(FakeSecret(name: n, text: prefix + body + suffix, bodies: [body]))
    }
    let k1 = "MIIE" + rng.s(60, FakeRNG.b64), k2 = rng.s(64, FakeRNG.b64), k3 = rng.s(40, FakeRNG.b64) + "=="
    f.append(FakeSecret(name: "private_key_block",
                        text: "-----BEGIN RSA PRIVATE KEY-----\n\(k1)\n\(k2)\n\(k3)\n-----END RSA PRIVATE KEY-----",
                        bodies: [k1, k2, k3]))
    let u1 = "MHcC" + rng.s(60, FakeRNG.b64), u2 = rng.s(30, FakeRNG.b64)
    f.append(FakeSecret(name: "private_key_unterminated", text: "-----BEGIN EC PRIVATE KEY-----\n\(u1)\n\(u2)",
                        bodies: [u1, u2]))
    add("openssh_key_body", "b3BlbnNzaC1rZXktdjE", rng.s(48, FakeRNG.b64))
    add("pem_body_line", "MII", rng.s(64, FakeRNG.b64))
    add("anthropic_api_key", "sk-ant-api03-", rng.s(48))
    add("openai_api_key", "sk-proj-", rng.s(48))
    add("openai_api_key_plain", "sk-", rng.s(40))
    add("stripe_key", "sk_live_", rng.s(24))
    add("stripe_rk", "rk_test_", rng.s(24))
    add("aws_access_key_id", "AKIA", rng.s(16, FakeRNG.upnum))
    add("aws_access_key_id_abia", "ABIA", rng.s(16, FakeRNG.upnum))
    add("aws_secret_access_key", "aws_secret_access_key = ", rng.s(40))
    add("github_token", "ghp_", rng.s(36))
    add("github_pat", "github_pat_11ABCDEFG0_", rng.s(59))
    add("google_api_key", "AIza", rng.s(35))
    add("google_oauth_token", "ya29.", rng.s(48))
    add("slack_token", "xoxb-", rng.s(36))
    add("slack_webhook", "https://hooks.slack.com/services/T",
        rng.s(8, FakeRNG.upnum) + "/B" + rng.s(8, FakeRNG.upnum) + "/" + rng.s(24))
    let j1 = rng.s(20), j2 = rng.s(40), j3 = rng.s(43)
    f.append(FakeSecret(name: "jwt", text: "eyJ\(j1).eyJ\(j2).\(j3)", bodies: [j1, j2, j3]))
    add("bearer_token", "Authorization: Bearer ", rng.s(40))
    add("basic_auth_header", "Authorization: Basic ", rng.s(32, FakeRNG.b64) + "==")
    add("url_credentials", "postgres://admin:", rng.s(20), "@db.example.com:5432/app")
    add("authorization_token", "Authorization: Token ", rng.s(32))
    add("generic_API_KEY", "API_KEY=", rng.s(24))
    add("generic_password_colon", "password: ", rng.s(20))
    add("generic_client_secret_json", "\"client_secret\": \"", rng.s(24), "\"")
    add("generic_GITHUB_TOKEN_export", "export GITHUB_TOKEN=", rng.s(24))
    return f
}

func b64line(_ rng: inout FakeRNG, _ n: Int, first: String = "") -> String {
    first + rng.s(n - first.count, FakeRNG.b64)
}

/// Verifier C's key-block shapes (A1–A12): headers, CRLF, indentation, JSON,
/// quoting, diff / grep prefixes, and an unterminated key with trailing text.
func keyBlockCases(_ rng: inout FakeRNG) -> [FakeSecret] {
    var c: [FakeSecret] = []
    func body(_ n: Int, first: String = "") -> [String] {
        (0..<n).map { i in i == 0 ? b64line(&rng, 64, first: first) : b64line(&rng, 64) }
    }
    var b = body(4)
    let hex = rng.s(32, Array("0123456789ABCDEF"))
    c.append(FakeSecret(name: "A1-encrypted-PEM", text: "-----BEGIN RSA PRIVATE KEY-----\nProc-Type: 4,ENCRYPTED\n"
        + "DEK-Info: AES-128-CBC,\(hex)\n\n\(b.joined(separator: "\n"))\n-----END RSA PRIVATE KEY-----\nafter the key\n",
        bodies: b))
    b = body(4, first: "MIIE")
    c.append(FakeSecret(name: "A2-CRLF", text: "-----BEGIN PRIVATE KEY-----\r\n\(b.joined(separator: "\r\n"))\r\n"
        + "-----END PRIVATE KEY-----\r\nafter the key\r\n", bodies: b))
    b = body(4, first: "MIIE")
    c.append(FakeSecret(name: "A3-YAML-indented", text: "tls:\n  key: |\n    -----BEGIN RSA PRIVATE KEY-----\n"
        + b.map { "    " + $0 }.joined(separator: "\n") + "\n    -----END RSA PRIVATE KEY-----\n  cert: none\n", bodies: b))
    b = body(4, first: "MIIE")
    c.append(FakeSecret(name: "A4-JSON-escaped", text: "{\"type\": \"service_account\", \"private_key\": "
        + "\"-----BEGIN PRIVATE KEY-----\\n" + b.joined(separator: "\\n")
        + "\\n-----END PRIVATE KEY-----\\n\", \"client_email\": \"x@y.iam\"}\n", bodies: b))
    b = body(4, first: "MIIE")
    c.append(FakeSecret(name: "A5-trailing-comment", text: "-----BEGIN RSA PRIVATE KEY-----\n\(b.joined(separator: "\n"))\n"
        + "-----END RSA PRIVATE KEY-----\n# generated by keygen for test\n", bodies: b))
    b = body(4)
    c.append(FakeSecret(name: "A6-PGP-headers", text: "-----BEGIN PGP PRIVATE KEY BLOCK-----\nVersion: GnuPG v2\n"
        + "Comment: fake test key\n\n\(b.joined(separator: "\n"))\n=\(rng.s(4, FakeRNG.b64))\n"
        + "-----END PGP PRIVATE KEY BLOCK-----\nafter\n", bodies: b))
    b = body(4)
    c.append(FakeSecret(name: "A6b-PGP-plain", text: "-----BEGIN PGP PRIVATE KEY BLOCK-----\n\n\(b.joined(separator: "\n"))\n"
        + "=\(rng.s(4, FakeRNG.b64))\n-----END PGP PRIVATE KEY BLOCK-----\nafter\n", bodies: b))
    b = body(5, first: "b3BlbnNzaC1rZXktdjEAAAAA")
    c.append(FakeSecret(name: "A7-OpenSSH", text: "-----BEGIN OPENSSH PRIVATE KEY-----\n\(b.joined(separator: "\n"))\n"
        + "-----END OPENSSH PRIVATE KEY-----\nafter\n", bodies: b))
    b = body(4, first: "MIIF")
    c.append(FakeSecret(name: "A8-PKCS8-encrypted", text: "-----BEGIN ENCRYPTED PRIVATE KEY-----\n"
        + "\(b.joined(separator: "\n"))\n-----END ENCRYPTED PRIVATE KEY-----\nafter\n", bodies: b))
    b = body(3, first: "MIIE")
    c.append(FakeSecret(name: "A9-unterminated-trailing-text", text: "-----BEGIN RSA PRIVATE KEY-----\n\(b[0])\n\(b[1])\n"
        + "\(b[2]) (truncated)\nnormal text\n", bodies: b))
    b = body(3, first: "MIIE")
    c.append(FakeSecret(name: "A10-quoted-lines", text: "[\n  \"-----BEGIN RSA PRIVATE KEY-----\",\n"
        + b.map { "  \"\($0)\"," }.joined(separator: "\n") + "\n  \"-----END RSA PRIVATE KEY-----\"\n]\n", bodies: b))
    b = body(3, first: "MIIE")
    c.append(FakeSecret(name: "A11-diff-plus-prefix", text: "+-----BEGIN RSA PRIVATE KEY-----\n"
        + b.map { "+" + $0 }.joined(separator: "\n") + "\n+-----END RSA PRIVATE KEY-----\n", bodies: b))
    b = body(3, first: "MIIE")
    c.append(FakeSecret(name: "A12-grep-n-prefix", text: "id_rsa:1:-----BEGIN RSA PRIVATE KEY-----\n"
        + b.enumerated().map { "id_rsa:\($0.offset + 2):\($0.element)" }.joined(separator: "\n")
        + "\nid_rsa:5:-----END RSA PRIVATE KEY-----\n", bodies: b))
    return c
}

/// Longest substring of `body` that appears in `out` (UTF-8, rolling-row DP).
func longestVisible(_ body: String, in out: String) -> Int {
    let b = Array(body.utf8), o = Array(out.utf8)
    if b.isEmpty || o.isEmpty { return 0 }
    var prev = [Int](repeating: 0, count: o.count + 1), best = 0
    var cur = prev
    for i in 1...b.count {
        for j in 1...o.count {
            cur[j] = b[i - 1] == o[j - 1] ? prev[j - 1] + 1 : 0
            if cur[j] > best { best = cur[j] }
        }
        swap(&prev, &cur)
    }
    return best
}

/// True when some run of `minRun` characters of any body is visible (one pass
/// over the output against a set of every body window).
func leaks(_ bodies: [String], in out: String, minRun: Int) -> Bool {
    var windows = Set<[UInt8]>()
    for body in bodies {
        let b = Array(body.utf8)
        guard b.count >= minRun else { continue }
        for i in 0...(b.count - minRun) { windows.insert(Array(b[i..<(i + minRun)])) }
    }
    guard !windows.isEmpty else { return false }
    let o = Array(out.utf8)
    guard o.count >= minRun else { return false }
    for i in 0...(o.count - minRun) where windows.contains(Array(o[i..<(i + minRun)])) { return true }
    return false
}

/// CPU seconds consumed by the calling thread (immune to other tests running
/// in parallel in the same process).
func threadCPUSeconds() -> Double {
    var ts = timespec()
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
    return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1e9
}
#endif
