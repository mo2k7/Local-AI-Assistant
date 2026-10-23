#if os(macOS)
import Foundation
import Testing
@testable import AIAgentApp

// Fix round 5 (verifiers A/B/C + Ruling 62h). Every verifier-C probe is pinned
// here against BOTH outputs: the drawer stream (best-effort, fail-closed) and
// the model text (`modelOutput`: one redaction pass over the raw output).
// Time is simulated (ManualClock), so the 200 ms / 1.2 s pauses are exact.

@Suite struct ShellRedactionStreamFixRound5Tests {

    // MARK: C2 — UTF-8 split across reads

    @Test func validUTF8PrefixLengthNeverNegativeAndKeepsCompleteCharacters() {
        #expect(RunCollector.validUTF8PrefixLength([0xE2]) == 0)
        #expect(RunCollector.validUTF8PrefixLength([0xE2, 0x82]) == 0)
        #expect(RunCollector.validUTF8PrefixLength([0xE2, 0x82, 0xAC]) == 3)
        #expect(RunCollector.validUTF8PrefixLength([0xF0, 0x9F]) == 0)
        #expect(RunCollector.validUTF8PrefixLength([0xF0, 0x9F, 0x98]) == 0)
        #expect(RunCollector.validUTF8PrefixLength([0xF0, 0x9F, 0x98, 0x80]) == 4)
        #expect(RunCollector.validUTF8PrefixLength([0x41, 0xE2, 0x82]) == 1)
        #expect(RunCollector.validUTF8PrefixLength([0x63, 0x61, 0x66, 0xC3, 0xA9]) == 5)      // "café"
        #expect(RunCollector.validUTF8PrefixLength([0x63, 0xC3]) == 1)
        #expect(RunCollector.validUTF8PrefixLength([]) == 0)
    }

    /// Every 2/3/4-byte character (and an emoji ZWJ sequence) delivered split at
    /// every byte, and one byte per read: no crash, exact text in both outputs.
    @Test func everyMultibyteCharacterSplitAtEveryByteIsExact() {
        let samples = ["café", "naïve ─ box", "price: €5", "𝄞 clef", "emoji 😀 ok", "family 👨‍👩‍👧‍👦 done",
                       "flag 🇦🇪 end", "日本語テキスト"]
        for text in samples {
            let line = "x " + text + "\n"
            let bytes = Array(line.utf8)
            for cut in 1..<bytes.count {
                let p = StreamProbe().run(steps(bytes, cuts: [cut], pause: 0.2))
                #expect(p.drawer == line, "\(text) cut \(cut): \(p.drawer.debugDescription)")
                #expect(p.model == line, "\(text) cut \(cut) model: \(p.model.debugDescription)")
            }
            let one = StreamProbe().run(bytes.map { StreamStep(bytes: [$0], pauseAfter: 0.05) })
            #expect(one.drawer == line, "\(text) 1-byte reads: \(one.drawer.debugDescription)")
            #expect(one.model == line)
        }
    }

    // MARK: C1 / I6 — private-key blocks

    /// A1–A12 (encrypted PEM, PGP headers, CRLF, YAML, JSON, quoted, diff, grep -n,
    /// unterminated with trailing text): no body line visible in the drawer or the
    /// model, whether the key arrives in one read, a line at a time 200 ms apart,
    /// in 64-byte reads, or after 10 KB of other output in 1 KB reads.
    @Test func keyBlocksNeverShowABodyLine() {
        var rng = FakeRNG(seed: 1)
        for kc in keyBlockCases(&rng) {
            let bytes = Array(kc.text.utf8)
            var lines: [StreamStep] = []
            var cur: [UInt8] = []
            for b in bytes { cur.append(b); if b == 0x0A { lines.append(StreamStep(bytes: cur, pauseAfter: 0.2)); cur = [] } }
            if !cur.isEmpty { lines.append(StreamStep(bytes: cur)) }
            let filler = Array(String(repeating: "ordinary build output line ok\n", count: 350).utf8)
            let variants: [(String, [StreamStep])] = [
                ("one", [StreamStep(bytes: bytes)]),
                ("p200lines", lines),
                ("reads64", chunked(bytes, size: 64)),
                ("big", chunked(filler + bytes + filler, size: 1024)),
            ]
            for (variant, s) in variants {
                let p = StreamProbe().run(s)
                if kc.text.hasSuffix("after\n") || kc.text.hasSuffix("after the key\n") {
                    #expect(p.drawer.contains("after"), "\(kc.name)/\(variant): text after the key lost: \(p.drawer)")
                    #expect(p.model.contains("after"), "\(kc.name)/\(variant): model lost the text after the key")
                }
                #expect(!leaks(kc.bodies, in: p.drawer, minRun: 12), "\(kc.name)/\(variant) drawer: \(p.drawer)")
                #expect(!leaks(kc.bodies, in: p.model, minRun: 12), "\(kc.name)/\(variant) model: \(p.model)")
                #expect(p.drawer.contains("[REDACTED:"), "\(kc.name)/\(variant)")
            }
        }
    }

    /// I6: an unterminated key whose last body line carries same-line text,
    /// split at every byte offset.
    @Test func unterminatedKeyWithTrailingTextAtEverySplit() {
        var rng = FakeRNG(seed: 2)
        let kc = keyBlockCases(&rng).first { $0.name.hasPrefix("A9") }!
        let bytes = Array(("out: " + kc.text + "next line\n").utf8)
        for cut in 1..<bytes.count {
            let p = StreamProbe().run(steps(bytes, cuts: [cut], pause: 0))
            #expect(!leaks(kc.bodies, in: p.drawer, minRun: 8), "cut \(cut): \(p.drawer)")
            #expect(!leaks(kc.bodies, in: p.model, minRun: 8), "cut \(cut) model: \(p.model)")
        }
    }

    /// C1: once a BEGIN is seen, a header, blank, quoted or single prose-looking
    /// line inside the block never resumes output; two clearly-prose lines do.
    @Test func unterminatedKeyResumesOnlyAfterClearProse() {
        var rng = FakeRNG(seed: 3)
        let b1 = b64line(&rng, 64, first: "MIIE"), b2 = b64line(&rng, 64), b3 = b64line(&rng, 64)
        let text = "-----BEGIN RSA PRIVATE KEY-----\n\(b1)\nComment: one line of text here\n\(b2)\n"
            + "a single prose line in the middle\n\(b3)\nhello world 1\nhello world 2\nhello world 3\n"
        for s in [[StreamStep(bytes: Array(text.utf8))], chunked(Array(text.utf8), size: 7)] {
            let p = StreamProbe().run(s)
            for body in [b1, b2, b3] {
                #expect(!p.drawer.contains(String(body.prefix(12))), "\(p.drawer)")
                #expect(!p.model.contains(String(body.prefix(12))), "\(p.model)")
            }
            #expect(p.drawer.contains("hello world 1\nhello world 2\nhello world 3\n"), "\(p.drawer)")
            #expect(p.model.contains("hello world 1\nhello world 2\nhello world 3\n"), "\(p.model)")
            #expect(p.drawer.components(separatedBy: "[REDACTED:private_key_block]").count == 2)
        }
    }

    /// C1: an unterminated key followed only by non-prose output resumes after
    /// 64 KB of dropped body, with one marker; the run ends promptly.
    @Test func unterminatedKeyDropIsBounded() {
        var text = "-----BEGIN RSA PRIVATE KEY-----\n"
        for i in 0..<3000 { text += "row\(i)_" + String(repeating: "x", count: 40) + "\n" }   // ~150 KB, no spaces
        let p = StreamProbe().run(chunked(Array(text.utf8), size: 1024))
        #expect(p.drawer.components(separatedBy: "[REDACTED:private_key_block]").count == 2)
        #expect(p.drawer.contains("row2999_"), "output never resumed")
        #expect(!p.drawer.contains("row0_"), "the block's first lines were shown")
    }

    // MARK: I3 — prefix / value pauses and mid-prefix splits

    /// Every catalog secret split at every byte offset, with no pause and with
    /// a 200 ms pause at the split: nothing of the secret is visible.
    @Test(arguments: [0.0, 0.05, 0.2])
    func secretSplitAtEveryOffsetIsNeverShown(pause: Double) {
        var rng = FakeRNG(seed: 4)
        for f in fakeSecretCatalog(&rng) {
            let bytes = Array(("out: " + f.text + " end\nnext line\n").utf8)
            for cut in 1..<(5 + f.text.utf8.count + 1) {
                let p = StreamProbe().run(steps(bytes, cuts: [cut], pause: pause))
                #expect(!leaks(f.bodies, in: p.drawer, minRun: 6), "\(f.name) cut \(cut) pause \(pause): \(p.drawer)")
                #expect(!leaks(f.bodies, in: p.model, minRun: 6), "\(f.name) cut \(cut) model: \(p.model)")
            }
        }
    }

    /// I3: a `KEY=` / `password:` / `Bearer ` held when its value comes later
    /// (on the same line, after a pause) — the verifier's `printf 'API_KEY='; sleep 0.3`.
    @Test func keyAwaitingItsValueIsHeldOrTheValueMasked() {
        var rng = FakeRNG(seed: 5)
        for lead in ["API_KEY=", "export API_KEY=", "password: ", "Authorization: Bearer ", "Authorization: Basic ",
                     "Authorization: Token ", "aws_secret_access_key = ", "postgres://admin:", "{\"token\": \""] {
            let value = lead.hasPrefix("aws") ? rng.s(40) : rng.s(28)
            let tail = lead.hasPrefix("postgres") ? "@db:5432/app\n" : (lead.hasSuffix("\"") ? "\"}\n" : "\n")
            for pause in [0.13, 0.3, 0.9, 1.2, 3.0] {
                let p = StreamProbe().run([StreamStep(bytes: Array(lead.utf8), pauseAfter: pause),
                                           StreamStep(bytes: Array((value + tail).utf8))])
                #expect(!leaks([value], in: p.drawer, minRun: 6), "\(lead) pause \(pause): \(p.drawer)")
                #expect(!leaks([value], in: p.model, minRun: 6), "\(lead) model: \(p.model)")
            }
        }
    }

    // MARK: I2 — stale hold time

    /// 1.5 s of continuous output (a line every 50 ms), then a token split by
    /// a 200 ms pause: the token is held (not emitted raw on a stale timer).
    @Test func pauseAfterContinuousOutputDoesNotLeak() {
        var rng = FakeRNG(seed: 6)
        for f in fakeSecretCatalog(&rng) {
            let bytes = Array(("out: " + f.text + " end\n").utf8)
            for cut in stride(from: 6, to: 5 + f.text.utf8.count, by: 3) {
                var s = (0..<30).map { StreamStep(bytes: Array("progress line \($0)\n".utf8), pauseAfter: 0.05) }
                s += steps(bytes, cuts: [cut], pause: 0.2)
                let p = StreamProbe().run(s)
                #expect(!leaks(f.bodies, in: p.drawer, minRun: 6), "\(f.name) cut \(cut): \(p.drawer.suffix(200))")
            }
        }
    }

    // MARK: I5 — a pause longer than the hold bound

    /// A pause over 1 s mid-secret: the open token is masked WHOLE and its
    /// continuation swallowed — nothing raw in the drawer, nothing in the model.
    @Test func longPauseMidSecretMasksTheWholeToken() {
        var rng = FakeRNG(seed: 7)
        for f in fakeSecretCatalog(&rng) {
            let bytes = Array(("out: " + f.text + " end\nnext line\n").utf8)
            for cut in 6..<(5 + f.text.utf8.count) {
                let p = StreamProbe().run(steps(bytes, cuts: [cut], pause: 1.2))
                #expect(!leaks(f.bodies, in: p.drawer, minRun: 6), "\(f.name) cut \(cut): \(p.drawer)")
                #expect(!leaks(f.bodies, in: p.model, minRun: 6), "\(f.name) cut \(cut) model: \(p.model)")
                #expect(p.drawer.contains("next line"), "\(f.name) cut \(cut): output after the secret lost")
            }
        }
    }

    /// Coordinator B's case: `sk-` + 10/19/20 chars, a 1.2 s pause, then the rest.
    @Test func skPrefixThenLongPauseThenRest() {
        var rng = FakeRNG(seed: 8)
        let t = rng.s(20), u = rng.s(20)
        let bytes = Array("sk-\(t)\(u)\n".utf8)
        for k in [3 + 10, 3 + 19, 3 + 20] {
            let p = StreamProbe().run(steps(bytes, cuts: [k], pause: 1.2))
            #expect(!leaks([t + u], in: p.drawer, minRun: 6), "cut \(k): \(p.drawer)")
            #expect(p.drawer.contains("[REDACTED:"), "cut \(k): \(p.drawer)")
            #expect(p.model == "[REDACTED:openai_api_key]\n", "cut \(k): \(p.model)")
        }
    }

    // MARK: I4 — long tokens are never split in bursts

    @Test func longJWTsInALogAreNeverShown() {
        var rng = FakeRNG(seed: 9)
        for jl in [2600, 4096, 8192] {
            var text = ""
            var bodies: [String] = []
            for i in 0..<12 {
                text += String(repeating: "2026-10-23 INFO request \(i) handled ok\n", count: 60)
                let h = rng.s(20), pl = rng.s(jl - 20 - 8 - 43), sg = rng.s(43)
                bodies.append(pl)
                text += "auth header: eyJ\(h).eyJ\(pl).\(sg)\n"
            }
            for size in [1024, 16_384, 65_536] {
                let p = StreamProbe().run(chunked(Array(text.utf8), size: size))
                #expect(!leaks(bodies, in: p.drawer, minRun: 16), "jwt \(jl) reads \(size)")
                #expect(!leaks(bodies, in: p.model, minRun: 16))
                #expect(p.drawer.components(separatedBy: "[REDACTED:jwt]").count == 13, "jwt \(jl) reads \(size)")
            }
        }
        // An 8 KB JWT in a single read.
        let h = rng.s(20), pl = rng.s(8000), sg = rng.s(43)
        let p = StreamProbe().run([StreamStep(bytes: Array("tok eyJ\(h).eyJ\(pl).\(sg) done\n".utf8))])
        #expect(p.drawer == "tok [REDACTED:jwt] done\n", "\(p.drawer.prefix(80))")
    }

    // MARK: I1 / 1c — latency

    /// Output arriving faster than the 120 ms flush (lines every 100 ms, dots
    /// every 100 ms, continuous 50 ms lines) is visible within ~120 ms of arrival.
    @Test func fastCadenceOutputIsVisiblePromptly() {
        let lines = (0..<20).map { StreamStep(bytes: Array("line \($0) of a build log\n".utf8), pauseAfter: 0.1) }
        let p = StreamProbe().run(lines, finishAfter: 5)
        for i in 0..<20 {
            let seen = firstVisible("line \(i) of a build log\n", in: p)
            #expect(seen != nil && seen! - p.arrivals[i] <= 0.125, "line \(i) lag \(seen.map { $0 - p.arrivals[i] } ?? -1)")
        }
        let dots = StreamProbe().run((0..<20).map { _ in StreamStep(bytes: Array(".".utf8), pauseAfter: 0.1) }, finishAfter: 5)
        for i in 0..<20 {
            let seen = firstTime(in: dots) { $0.filter { $0 == "." }.count >= i + 1 }
            #expect(seen != nil && seen! - dots.arrivals[i] <= 0.125, "dot \(i)")
        }
        let fast = StreamProbe().run((0..<60).map { StreamStep(bytes: Array("tick \($0)\n".utf8), pauseAfter: 0.05) },
                                     finishAfter: 5)
        for i in 0..<60 {
            let seen = firstVisible("tick \(i)\n", in: fast)
            #expect(seen != nil && seen! - fast.arrivals[i] <= 0.125, "tick \(i)")
        }
    }

    /// 1c: output after `ESC ( B` (tput sgr0), `ESC =`, `ESC 7`/`ESC 8`, and a
    /// split escape, is shown within ~120 ms (not held to the next output).
    @Test func outputAfterCharsetAndKeypadEscapesIsPrompt() {
        for esc in ["\u{1B}(B", "\u{1B}=", "\u{1B}>", "\u{1B}7", "\u{1B}8", "\u{1B}c", "\u{1B}[0m", "\u{1B}]0;t\u{07}"] {
            let p = StreamProbe().run([StreamStep(bytes: Array("first\n".utf8), pauseAfter: 0.5),
                                       StreamStep(bytes: Array((esc + "after the escape\n").utf8), pauseAfter: 3)])
            let seen = firstVisible("after the escape\n", in: p)
            #expect(seen != nil && seen! - p.arrivals[1] <= 0.125, "\(esc.debugDescription)")
            #expect(p.drawer == "first\nafter the escape\n", "\(esc.debugDescription): \(p.drawer.debugDescription)")
        }
        // A lone ESC / `ESC (` at a read end is consumed as a control, and the
        // text before it is not held back.
        for partial in ["\u{1B}", "\u{1B}("] {
            let p = StreamProbe().run([StreamStep(bytes: Array(("shown now " + partial).utf8), pauseAfter: 2),
                                       StreamStep(bytes: Array("Bmore\n".utf8))])
            let seen = firstVisible("shown now ", in: p)
            #expect(seen != nil && seen! - p.arrivals[0] <= 0.125, "\(partial.debugDescription)")
        }
    }

    // MARK: M1 / L1 — escapes before or inside tokens

    @Test func escapeDirectlyBeforeATokenStillMasked() {
        let tokens = ["sk-proj-AbCdEfGhIjKlMnOpQrStUvWxYz0123456789", "ghp_AbCdEfGhIjKlMnOpQrStUvWxYz0123456789",
                      "AKIAABCDEFGHIJKLMNOP"]
        for esc in ["\u{1B}(B", "\u{1B}7", "\u{1B}8", "\u{1B}=", "\u{1B}>", "\u{1B}c", "\u{1B})0", "\u{1B}[0m", "\u{07}",
                    "\u{0E}", "\u{08}"] {
            for token in tokens {
                let text = "x " + esc + token + " more\n"
                let p = StreamProbe().run([StreamStep(bytes: Array(text.utf8))])
                #expect(!p.drawer.contains(String(token.dropFirst(4).prefix(12))), "\(esc.debugDescription): \(p.drawer)")
                #expect(!p.model.contains(String(token.dropFirst(4).prefix(12))), "\(esc.debugDescription) model")
                #expect(!ShellRedactor.shared.redact(text).contains(String(token.dropFirst(4).prefix(12))))
            }
        }
    }

    /// L1: an OSC split inside a token at every offset (no pause and 200 ms).
    @Test func oscSplitInsideATokenStillMasked() {
        let o = "AbCdEfGhIj", o2 = "KlMnOpQrStUvWxYz0123456789abcd"
        let bytes = Array("out: sk-proj-\(o)\u{1B}]0;title\u{07}\(o2) end\n".utf8)
        for pause in [0.0, 0.2] {
            for cut in 1..<bytes.count {
                let p = StreamProbe().run(steps(bytes, cuts: [cut], pause: pause))
                #expect(!leaks([o + o2], in: p.drawer, minRun: 6), "cut \(cut) pause \(pause): \(p.drawer)")
                #expect(!leaks([o + o2], in: p.model, minRun: 6))
            }
        }
    }

    // MARK: M4 — the cap

    @Test func escapeStateNeverSurvivesTheCap() {
        let text = String(repeating: "y", count: 980) + "\n\u{1B} sk-proj-AbCdEfGhIjKlMnOpQrStUvWxYz0123456789 more\n"
        let p = StreamProbe(cap: 1000).run([StreamStep(bytes: Array(text.utf8))])
        #expect(!p.drawer.contains("AbCdEfGh"), "\(p.drawer.suffix(60).debugDescription)")
        #expect(!p.model.contains("AbCdEfGh"), "\(p.model.suffix(60).debugDescription)")
        #expect(p.collector.truncated > 0)
        // The same for a secret straddling the cap at every position.
        for pos in stride(from: 900, through: 1010, by: 1) {
            let body = "AbCdEfGhIjKlMnOpQrStUvWxYz01234567890123"
            var t = String(repeating: "x", count: pos - 1) + "\n" + "sk-proj-" + body + " tail\n"
            t += String(repeating: "after cap line\n", count: 20)
            let q = StreamProbe(cap: 1000).run(chunked(Array(t.utf8), size: 256))
            #expect(!leaks([body], in: q.drawer, minRun: 6), "pos \(pos): \(q.drawer.suffix(90).debugDescription)")
            #expect(!leaks([body], in: q.model, minRun: 6), "pos \(pos) model \(q.model.suffix(40))")
            // Ruling 82c: the drawer keeps rolling past the model budget.
            #expect(q.drawer.contains("after cap line\n"), "pos \(pos): the drawer froze")
        }
    }

    // MARK: Ruling 62h — the model text

    /// modelOutput is one redaction pass over the RAW output: control sequences
    /// (CSI, OSC, charset designations, keypad, 2-byte, C0) stripped, an
    /// unterminated OSC replacing its line with the fixed marker (62j),
    /// `\r\n` and `\r` progress normalised to the final line content, invalid
    /// UTF-8 decoded as U+FFFD — independent of how the drawer chunked it.
    @Test func modelOutputIsOneRedactionOfTheRawOutput() {
        let raw: [UInt8] = Array("\u{1B}[1mbold\u{1B}[0m \u{1B}(Bplain\u{1B}7\u{1B}8 \u{1B}=keypad\u{1B}>\r\n".utf8)
            + Array("progress 10%\rprogress 50%\rprogress 100%\n".utf8)
            + Array("bell\u{07} back\u{08}space \u{1B}]0;window title\u{07}after-osc\n".utf8)
            + [0x62, 0x61, 0x64, 0xFF, 0x0A]
            + Array("API_KEY=FaKeValue0123456789\n".utf8)
            + Array("tail \u{1B}]2;partial osc never ends".utf8)
        let expected = "bold plain keypad\nprogress 100%\nbell backspace after-osc\nbad\u{FFFD}\n"
            + "API_KEY=[REDACTED:generic_secret_assignment]\n[control sequence removed]"
        for size in [1, 3, 1024] {
            let p = StreamProbe().run(chunked(raw, size: size).map { StreamStep(bytes: $0.bytes, pauseAfter: 0.3) })
            #expect(p.model == expected, "reads \(size): \(p.model.debugDescription)")
            #expect(p.collector.modelOutputTruncatedBytes == 0)
        }
        let (text, dropped) = ShellRedactor.shared.modelText(raw: raw, truncatedBytes: 0)
        #expect(text == expected)
        #expect(dropped == 0)
    }

    /// Ruling 82c: past the budget the model text is the head and a rolling tail around an
    /// omitted-bytes marker added AFTER redaction; the head's incomplete last line and the
    /// tail's incomplete first line (either could be a cut secret) are dropped and counted.
    @Test func modelOutputTruncationDropsTheCutLinesAndAddsAMarker() {
        let text = "first line\nsecond API_KEY=FaKeVal" + String(repeating: "z", count: 2000) + "\nlast line\n"
        let p = StreamProbe(cap: 400).run([StreamStep(bytes: Array(text.utf8))])
        #expect(p.model.hasPrefix("first line\n[… "), "\(p.model.debugDescription)")
        #expect(!p.model.contains("FaKeVal"), "\(p.model.debugDescription)")
        #expect(p.model.hasSuffix(" bytes omitted …]\nlast line\n"), "\(p.model.debugDescription)")
        #expect(p.collector.modelOutputTruncatedBytes
                == text.utf8.count - "first line\n".utf8.count - "last line\n".utf8.count)
    }

    // MARK: Rulings 62i / 62j — \r overwrites, string bounds, escapes touching a secret

    /// A lone `\r` before a value, after a BEGIN line, or splitting a token at
    /// every offset never hides the secret from masking (model and drawer).
    @Test func carriageReturnOverwritesNeverHideASecret() {
        var rng = FakeRNG(seed: 21)
        let v = rng.s(30)
        for text in ["Authorization: Bearer \r\(v)\n", "API_KEY=\r\(v)\n", "password:\r \(v)\n",
                     "AWS_SECRET_ACCESS_KEY=\r\(rng.s(10))\(v)\n"] {
            let p = StreamProbe().run([StreamStep(bytes: Array(text.utf8))])
            #expect(!leaks([v], in: p.model, minRun: 8), "\(text.debugDescription): \(p.model.debugDescription)")
            #expect(!leaks([v], in: p.drawer, minRun: 8), "\(text.debugDescription) drawer: \(p.drawer.debugDescription)")
        }
        let b1 = b64line(&rng, 64, first: "MIIE"), b2 = b64line(&rng, 64)
        for key in ["-----BEGIN RSA PRIVATE KEY-----\r\(b1)\r\(b2)\r-----END RSA PRIVATE KEY-----\rafter\n",
                    "-----BEGIN RSA PRI\rVATE KEY-----\n\(b1)\n\(b2)\n-----END RSA PRIVATE KEY-----\nafter\n"] {
            let p = StreamProbe().run(chunked(Array(key.utf8), size: 17))
            #expect(!leaks([b1, b2], in: p.model, minRun: 8), "\(p.model.debugDescription)")
            #expect(!leaks([b1, b2], in: p.drawer, minRun: 8), "\(p.drawer.debugDescription)")
        }
        var rng2 = FakeRNG(seed: 22)
        for f in fakeSecretCatalog(&rng2) where !f.name.hasPrefix("private_key") {
            for off in 1..<f.text.utf16.count {
                var units = Array(f.text.utf16)
                units.insert(0x0D, at: off)
                let line = "out: " + String(decoding: units, as: UTF16.self) + " end\n"
                let p = StreamProbe().run([StreamStep(bytes: Array(line.utf8))])
                #expect(!leaks(f.bodies, in: p.model, minRun: 8), "\(f.name) cr@\(off): \(p.model.debugDescription)")
                #expect(!leaks(f.bodies, in: p.drawer, minRun: 8), "\(f.name) cr@\(off) drawer: \(p.drawer.debugDescription)")
            }
        }
    }

    /// 62j: an unterminated, over-long (> 2,048) or in-word string sequence, or
    /// an in-word CSI other than `m`/`K`, replaces its whole line with the fixed
    /// marker; a sequence that ate a secret's first letter masks the line with
    /// the pattern's name; ordinary colour output is unchanged.
    @Test func controlSequenceLineRules() {
        let tok = "sk-ant-api03-AbCdEfGhIjKlMnOpQrStUvWxYz0123456789"
        let body = "AbCdEfGhIjKlMnOpQrSt"
        let long = "\u{1B}]0;" + String(repeating: "t", count: 2100)
        let cases: [(String, String)] = [
            ("pre " + long + "\u{07} " + tok + "\nnext\n", "[control sequence removed]\nnext\n"),       // over-long
            ("pre sk-ant-api03-AbCd" + long + "\nnext\n", "[control sequence removed]\nnext\n"),         // bound inside a token
            ("pre \u{1B}]0;title\nnext\n", "[control sequence removed]\nnext\n"),                       // unterminated
            ("word\u{1B}]0;title\u{07}word\nnext\n", "[control sequence removed]\nnext\n"),             // in-word OSC
            ("ab\u{1B}[2Ccd\nnext\n", "[control sequence removed]\nnext\n"),                            // in-word CSI
            ("x \u{1B}[" + tok + " y\nnext\n", "[REDACTED:anthropic_api_key]\nnext\n"),                 // CSI ate `s`
            ("x \u{1B}(" + "A" + "KIAABCDEFGHIJKLMNOP y\nnext\n", "[REDACTED:aws_access_key_id]\nnext\n"),
            ("\u{1B}[1;32mOK\u{1B}[0m build \u{1B}[33mwarn\u{1B}[0m\u{1B}[K\n", "OK build warn\n"),        // colour
            ("ab\u{1B}[31mcd\u{1B}[0mef\n", "abcdef\n"),                                                 // in-word colour
        ]
        for (raw, expected) in cases {
            let p = StreamProbe().run([StreamStep(bytes: Array(raw.utf8))])
            #expect(p.model == expected, "\(raw.prefix(60).debugDescription): \(p.model.prefix(120).debugDescription)")
            #expect(!p.drawer.contains(body), "\(raw.prefix(60).debugDescription) drawer: \(p.drawer.prefix(120))")
        }
    }

}

/// The CPU-heavy cases run one at a time (`.serialized`) so they never starve
/// the cooperative pool that the timing-sensitive session tests run on.
@Suite(.serialized) struct ShellRedactionStreamHeavyTests {
    // MARK: Property: random secrets, random escapes, random reads and pauses

    /// ≥ 5,000 random cases (10 × 520): fake secrets from every secrets.json
    /// pattern (plus key blocks) embedded in random text with random ANSI /
    /// charset escapes (also inside the secret), split into random reads with
    /// random simulated pauses of 0 / 50 / 200 / 1200 ms. No 8-character run of
    /// any secret body may appear in the model text or the drawer.
    @Test(arguments: 0..<10)
    func randomSecretsRandomReadsRandomPauses(shard: Int) {
        var rng = FakeRNG(seed: 0xC0FFEE &+ UInt64(shard) &* 7919)
        let words = ["build", "ok", "done", "INFO", "warn:", "key", "token", "=", "status=ok", "path/to/file.txt",
                     "id=42", "x", "-", "--", "[1/3]", "100%", "user@host", "a.b.c", "s", "e", "M", "AK", "gh",
                     "https://example.com/x", "value:", "café", "─", "😀"]
        let escapes = ["\u{1B}[31m", "\u{1B}[0m", "\u{1B}[1;32m", "\u{1B}(B", "\u{1B}7", "\u{1B}8", "\u{1B}=",
                       "\u{1B}>", "\u{1B}]0;title\u{07}", "\u{1B}]2;t\u{1B}\\", "\u{1B}[?25l", "\u{0E}"]
        for _ in 0..<520 {
            var secrets: [FakeSecret] = []
            var pool = fakeSecretCatalog(&rng)
            if rng.chance(0.2) { pool += keyBlockCases(&rng) }
            for _ in 0..<(1 + rng.int(2)) { secrets.append(rng.pick(pool)) }
            // Plain text, as a list of characters, with the secrets set off by delimiters.
            var plain: [String] = []
            func noise() { for _ in 0..<rng.int(12) { plain.append(rng.pick(words)); plain.append(rng.pick([" ", " ", "\n"])) } }
            noise()
            for s in secrets {
                plain.append(rng.pick(["\n", " "]))
                for ch in s.text { plain.append(String(ch)) }
                plain.append(rng.pick(["\n", " "]))
                noise()
            }
            plain.append("\n")
            // Complete escape sequences at random character positions (also inside a secret).
            var withEscapes: [String] = []
            for piece in plain {
                if rng.chance(0.04) { withEscapes.append(rng.pick(escapes)) }
                withEscapes.append(piece)
            }
            // Ruling 62i: a lone \r overwrite at a random offset (also inside a
            // secret), and an over-long unterminated string sequence (bound hit)
            // before or inside a token.
            if rng.chance(0.25) { withEscapes.insert("\r", at: rng.int(withEscapes.count)) }
            if rng.chance(0.05) {
                withEscapes.insert("\u{1B}]0;" + String(repeating: "t", count: 2100), at: rng.int(withEscapes.count))
            }
            let bytes = Array(withEscapes.joined().utf8)
            // Random reads with random pauses.
            var cuts: Set<Int> = []
            for _ in 0..<rng.int(14) { cuts.insert(1 + rng.int(max(1, bytes.count - 1))) }
            if rng.chance(0.1) { for i in stride(from: 1, to: bytes.count, by: 1 + rng.int(3)) { cuts.insert(i) } }
            var stepsList: [StreamStep] = []
            var start = 0
            for cut in cuts.sorted() where cut > start && cut < bytes.count {
                let pause = rng.pick([0.0, 0.0, 0.0, 0.05, 0.2, 1.2])
                stepsList.append(StreamStep(bytes: Array(bytes[start..<cut]), pauseAfter: pause))
                start = cut
            }
            stepsList.append(StreamStep(bytes: Array(bytes[start...])))
            let p = StreamProbe().run(stepsList)
            let bodies = secrets.flatMap(\.bodies)
            let drawerLeak = leaks(bodies, in: p.drawer, minRun: 8)
            let modelLeak = leaks(bodies, in: p.model, minRun: 8)
            #expect(!drawerLeak, "drawer leak: \(secrets.map(\.name)) \(bytes.count)B \(p.drawer.debugDescription) RAW \(String(decoding: bytes, as: UTF8.self).debugDescription) STEPS \(stepsList.map { "\($0.bytes.count)/\($0.pauseAfter)" })")
            #expect(!modelLeak, "model leak: \(secrets.map(\.name)) \(p.model.debugDescription) RAW \(String(decoding: bytes, as: UTF8.self).debugDescription)")
            if drawerLeak || modelLeak { return }
        }
    }

    // MARK: Performance (CPU time + linearity, not wall clock)

    /// 10 MB of mixed log output (a secret line every 200 lines) in 1 KB reads:
    /// linear, and within the CPU budget in a debug build. Measured on the
    /// calling thread so parallel tests don't skew it.
    @Test func mixedOutputIsLinearAndWithinBudget() {
        var rng = FakeRNG(seed: 11)
        func corpus(_ megabytes: Int) -> [UInt8] {
            var mixed = ""
            let logl = "2026-10-23T02:00:00Z INFO worker[42] processed batch id=7781 items=128 elapsed=12ms status=ok\n"
            while mixed.utf8.count < megabytes * 1_048_576 {
                for _ in 0..<200 { mixed += logl }
                mixed += "\u{1B}[33mWARN\u{1B}[0m config API_KEY=\(rng.s(24)) token ghp_\(rng.s(36)) "
                    + "jwt eyJ\(rng.s(20)).eyJ\(rng.s(30)).\(rng.s(43))\n"
            }
            return Array(mixed.utf8)
        }
        func cost(_ bytes: [UInt8]) -> (Double, StreamProbe) {
            let p = StreamProbe()
            let s = chunked(bytes, size: 1024)
            var dt = 0.0
            p.queue.sync {
                let t0 = threadCPUSeconds()
                for step in s { p.collector.ingest(step.bytes[...]) }
                p.collector.finish(.exited)
                dt = threadCPUSeconds() - t0
            }
            return (dt, p)
        }
        let (small, _) = cost(corpus(2))
        let bigBytes = corpus(10)
        let (big, p) = cost(bigBytes)
        let t0 = threadCPUSeconds()
        _ = ShellRedactor.shared.modelText(raw: bigBytes, truncatedBytes: 0)
        print("perf: model text alone for 10 MB: \(threadCPUSeconds() - t0)s CPU")
        #expect(big / max(small, 1e-3) < 7.5, "not linear: 2 MB \(small)s, 10 MB \(big)s")
        #expect(big < 4, "10 MB mixed took \(big)s CPU")
        #expect(!p.drawer.contains("ghp_A") && !p.model.contains("ghp_A"))
        print("perf: 2 MB \(small)s CPU, 10 MB \(big)s CPU (stream + model text)")
    }
}

/// The simulated time at which `needle` first became visible in the drawer.
func firstVisible(_ needle: String, in p: StreamProbe) -> TimeInterval? {
    firstTime(in: p) { $0.contains(needle) }
}

func firstTime(in p: StreamProbe, _ condition: (String) -> Bool) -> TimeInterval? {
    var acc = ""
    for (t, text) in p.forwards {
        acc += text
        if condition(acc) { return t }
    }
    return nil
}
#endif

// MARK: The literal-gated engine equals whole-text matching

#if os(macOS)
@Suite struct ShellRedactorEngineTests {
    /// Every bundled pattern keeps its literal spec (pinned to its exact
    /// source), every group pattern has a derivable context, and every
    /// whole-match pattern that isn't a key block starts at a drawer anchor.
    @Test func everyBundledRuleIsCovered() {
        let r = ShellRedactor.shared
        for rule in r.rules {
            #expect(rule.spec != nil, "\(rule.name) lost its literal spec (source changed?)")
            if rule.group > 0 { #expect(rule.context != nil, "\(rule.name) has no derivable context") }
            if rule.group == 0, !rule.isUnbounded {
                #expect(RunCollector.anchoredRuleNames.contains(rule.name), "\(rule.name) has no drawer anchor")
            }
        }
        #expect(!r.hasUnscannedRule)
    }

    /// The reference: each pattern applied to the whole text, in file order.
    private func naive(_ r: ShellRedactor, _ text: String) -> String {
        var out = text
        for rule in r.rules {
            let ns = out as NSString
            let m = rule.regex.matches(in: out, range: NSRange(location: 0, length: ns.length))
            guard !m.isEmpty else { continue }
            let mutable = NSMutableString(string: ns)
            for x in m.reversed() {
                let g = x.range(at: rule.group)
                guard g.location != NSNotFound, g.length > 0 else { continue }
                mutable.replaceCharacters(in: g, with: r.mask(for: rule.name))
            }
            out = mutable as String
        }
        return out
    }

    /// 3,000 random texts built from the examples, case variants (incl. the
    /// Kelvin sign and long s that case-fold onto ASCII), adjacency and noise:
    /// the engine's output equals whole-text matching exactly.
    @Test func engineEqualsWholeTextMatching() {
        let r = ShellRedactor.shared
        var rng = FakeRNG(seed: 99)
        let noise = ["x", " ", "\n", "=", ":", "\"", "'", "key", "token", "Pass", "AUTH", "\u{212A}EY", "\u{017F}ecret",
                     "https://", "user:pw@", "-----", "MII", "sk-", "eyJ", "[REDACTED:x]\n", "\t", "é", "😀", "_", "."]
        for _ in 0..<3000 {
            var parts: [String] = []
            for _ in 0..<(1 + rng.int(6)) {
                if rng.chance(0.5) {
                    var ex = rng.pick(r.samples).text
                    if rng.chance(0.2) { ex = ex.uppercased() }
                    if rng.chance(0.2) { ex = ex.lowercased() }
                    parts.append(ex)
                } else {
                    parts.append(rng.pick(noise))
                }
                if rng.chance(0.6) { parts.append(rng.pick([" ", "\n", "", "=", "/"])) }
            }
            let text = parts.joined()
            #expect(r.mask(text) == naive(r, text), "\(text.debugDescription)")
        }
    }
}
#endif
