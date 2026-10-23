#if os(macOS)
import Foundation
import Testing
@testable import AIAgentApp

// I3: the streaming redaction engine. Each case feeds RunCollector directly so a
// secret split across reads, invalid UTF-8, a long multi-part token, an ANSI
// escape at the cut, and floods are all handled without a leak or a stall.

private final class Sink: @unchecked Sendable {
    let lock = NSLock(); var text = ""; var bytes = 0
    var handler: @Sendable (String) -> Void {
        { c in self.lock.withLock { self.text += c; self.bytes += c.utf8.count } }
    }
    var out: String { lock.withLock { text } }
}

private func run(_ chunks: [[UInt8]], cap: Int = 1 << 30) -> (Sink, Double) {
    let queue = DispatchQueue(label: "aiagent.shell.redstream.test")
    let sink = Sink()
    let c = RunCollector(cap: cap, forward: sink.handler,
                         detectPrompts: false, queue: queue) { _ in }
    let t0 = Date()
    queue.sync { for ch in chunks { c.ingest(ch[...]) }; c.finish(.exited) }
    return (sink, Date().timeIntervalSince(t0))
}

/// Invalid UTF-8 bytes right before a secret must not shift it so masking drops
/// the first characters (I3 #1).
@Test func invalidUTF8BeforeSecretStillFullyMasked() {
    let token = "sk-ant-FaKe0123456789abcdefXYZ0123"
    for offset in [0, 1, 2, 3, 7] {
        var first = [UInt8](repeating: UInt8(ascii: "x"), count: 100 + offset)
        first.append(0xFF); first.append(0xFE)                 // invalid bytes
        first.append(contentsOf: Array("sk-ant-FaKe".utf8))     // token start, no newline
        let second = Array(("0123456789abcdefXYZ0123\n").utf8)  // rest of the token
        let (sink, _) = run([first, second])
        #expect(!sink.out.contains(token), "token leaked at offset \(offset): \(sink.out.suffix(60).debugDescription)")
        #expect(sink.out.contains("[REDACTED:anthropic_api_key]"))
    }
}

/// A multi-part JWT larger than the base overlap, split at many offsets, is
/// still masked whole (I3 #2).
@Test func longJWTSplitAtEveryOffsetStillMasked() {
    func jwt(_ total: Int) -> String {
        let seg = String(repeating: "A", count: total / 3)
        return "eyJ" + seg + ".eyJ" + seg + "." + seg          // header.payload.signature, ~total bytes
    }
    for size in [1024, 4096, 8000] {
        let token = jwt(size)
        let bytes = Array(("start " + token + " end\n").utf8)
        for cut in stride(from: 8, to: bytes.count - 1, by: 997) {
            let (sink, _) = run([Array(bytes[..<cut]), Array(bytes[cut...])])
            #expect(!sink.out.contains(token), "JWT(\(size)) leaked at cut \(cut)")
            #expect(sink.out.contains("[REDACTED:jwt]"))
        }
    }
}

/// An ANSI colour escape inside a token at the flush cut can't hide it — the
/// collector strips ANSI before matching and before deciding the boundary (#3).
@Test func ansiEscapeInsideTokenAtCutStillMasked() {
    let visible = "ghp_FaKe0123456789abcdefXYZFaKe012345678"
    // The escape lands near the holdBytes boundary of a long line.
    var bytes = [UInt8](repeating: UInt8(ascii: "x"), count: 9000)
    bytes.append(UInt8(ascii: " "))                           // word boundary before the token
    bytes.append(contentsOf: Array("ghp_FaKe0123456789".utf8))
    bytes.append(contentsOf: Array("\u{1B}[0m".utf8))          // escape in the middle of the token
    bytes.append(contentsOf: Array("abcdefXYZFaKe012345678\n".utf8))
    let (sink, _) = run([bytes])
    #expect(!sink.out.contains(visible), "token leaked across an ANSI escape")
    #expect(sink.out.contains("[REDACTED:github_token]"))
    #expect(!sink.out.contains("\u{1B}["))                     // escapes stripped from display
}

/// A private-key block followed by lots of output is masked once and does not
/// stall the pipeline (I3 #4). Fed in realistic PTY-sized reads.
@Test func privateKeyBlockThenFloodIsFastAndMasked() {
    let body = String(repeating: "b3BlbnNzaC1rZXktdjEAAAAA\n", count: 2000)     // ~50 KB key body
    var chunks: [[UInt8]] = [Array(("-----BEGIN OPENSSH PRIVATE KEY-----\n" + body
                                    + "-----END OPENSSH PRIVATE KEY-----\n").utf8)]
    for _ in 0..<75 { chunks.append([UInt8](repeating: UInt8(ascii: "x"), count: 16384)) }   // ~1.2 MB
    let (sink, dt) = run(chunks)
    #expect(!sink.out.contains("b3BlbnNzaC1rZXktdjEAAAAA"), "key body leaked")
    #expect(sink.out.contains("[REDACTED:private_key_block]"))
    #expect(dt < 3, "stalled: \(dt)s")                         // debug build; release is far faster
}

/// A 1 MB flood of random printable bytes (realistic reads) is processed well
/// under budget (I3 #4).
@Test func randomFloodIsFast() {
    var rng = SystemRandomNumberGenerator()
    var chunks: [[UInt8]] = []
    for _ in 0..<64 {
        var ch = [UInt8](); ch.reserveCapacity(16384)
        for _ in 0..<16384 { ch.append(UInt8(0x20 + (rng.next() % 90))) }
        chunks.append(ch)
    }
    let (_, dt) = run(chunks)
    #expect(dt < 2, "slow: \(dt)s")
}
#endif

// MARK: Fix round 4 (F6–F9)

#if os(macOS)
private func liveCollector(_ sink: Sink, queue: DispatchQueue) -> RunCollector {
    RunCollector(cap: 1 << 30, forward: sink.handler, detectPrompts: false, queue: queue) { _ in }
}

/// F6: a complete line, and an unterminated tail that can't be a secret
/// prefix, are shown within 150 ms without more output arriving.
@Test func heldOutputIsFlushedOnATimer() async throws {
    let queue = DispatchQueue(label: "aiagent.shell.timed.test")
    let sink = Sink()
    let c = liveCollector(sink, queue: queue)
    queue.async { c.ingest(Array("first line\n".utf8)[...]) }
    try await Task.sleep(nanoseconds: 200_000_000)
    #expect(sink.out == "first line\n")
    queue.async { c.ingest(Array("progress 45% ".utf8)[...]) }
    try await Task.sleep(nanoseconds: 200_000_000)
    #expect(sink.out == "first line\nprogress 45% ")
    // An open secret prefix is held (not shown at 200 ms) and then emitted
    // redacted after at most ~1 s.
    queue.async { c.ingest(Array("key sk-ant-FaKe0123456789abcdefXYZ".utf8)[...]) }
    try await Task.sleep(nanoseconds: 200_000_000)
    #expect(!sink.out.contains("sk-ant"))
    try await Task.sleep(nanoseconds: 1_200_000_000)
    #expect(sink.out.contains("key [REDACTED:anthropic_api_key]"), "\(sink.out)")
    queue.sync { c.finish(.exited) }
}

/// F7: a private-key block with no END line: the body is dropped, and normal
/// output after it is shown, in linear time.
@Test func unterminatedKeyBlockResumesAtNormalText() {
    var chunks: [[UInt8]] = [Array("-----BEGIN RSA PRIVATE KEY-----\nMIIEowIBAAKCAQEAFaKeBodyLineOne0123456789abcdef\nQUJDREVGRaKeBodyLineTwo+/==\n".utf8)]
    var normal = ""
    for i in 0..<70_000 { normal += "hello world \(i)\n" }        // ~1 MB of ordinary lines
    let bytes = Array(normal.utf8)
    stride(from: 0, to: bytes.count, by: 16384).forEach { chunks.append(Array(bytes[$0..<min($0 + 16384, bytes.count)])) }
    let (sink, dt) = run(chunks)
    #expect(!sink.out.contains("FaKeBodyLine"), "key body leaked")
    #expect(sink.out.contains("[REDACTED:private_key_block]"))
    #expect(sink.out.contains("hello world 0\n"))
    #expect(sink.out.contains("hello world 69999\n"))
    #expect(dt < 3, "slow: \(dt)s")
}

/// F8: an incomplete UTF-8 sequence at the end of a run is shown as U+FFFD.
@Test func trailingIncompleteUTF8BecomesReplacementCharacter() {
    let (sink, _) = run([Array("abc".utf8) + [0xE2, 0x82]])
    #expect(sink.out == "abc\u{FFFD}")
}

/// F9: a single token longer than the hold bound: no crash, linear time, and
/// its start is masked (the tail past the bound is the documented residual).
@Test func overlongTokenIsBoundedAndStartMasked() {
    let token = "sk-ant-" + String(repeating: "A", count: 40_000)
    let bytes = Array(("x " + token).utf8)
    var chunks: [[UInt8]] = []
    stride(from: 0, to: bytes.count, by: 4096).forEach { chunks.append(Array(bytes[$0..<min($0 + 4096, bytes.count)])) }
    let (sink, dt) = run(chunks)
    #expect(!sink.out.contains(String(token.prefix(1024))))
    #expect(sink.out.contains("[REDACTED:anthropic_api_key]"))
    #expect(dt < 2, "slow: \(dt)s")
}
#endif
