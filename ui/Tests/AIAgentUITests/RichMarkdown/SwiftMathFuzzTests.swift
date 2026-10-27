#if os(macOS)
import AppKit
import Foundation
import Testing
@testable import AIAgentApp

/// Opt-in fuzzing of chat math (skipped unless FUZZ_SEED is set): random TeX built from
/// SwiftMath's commands goes through the guarded typesetter and is drawn. Each input is written
/// to stderr first, so a trap names its input. Run after upgrading Vendor/SwiftMath:
///   FUZZ_SEED=1 FUZZ_COUNT=5000 swift test --package-path ui --filter SwiftMathFuzzTests
@MainActor
@Suite struct SwiftMathFuzzTests {
    private static let tokens: [String] = [
        "x", "y", "1", "2", "+", "-", "=", "(", ")", "[", "]", "|", ",", "'", "!", " ",
        "{", "}", "{", "}", "^", "_", "&", #"\\"#, #"\frac"#, #"\sqrt"#, #"\sqrt["#, #"\over"#, #"\atop"#,
        #"\choose"#, #"\binom"#, #"\left("#, #"\right)"#, #"\left."#, #"\right."#, #"\middle|"#,
        #"\begin{matrix}"#, #"\end{matrix}"#, #"\begin{pmatrix}"#, #"\end{pmatrix}"#, #"\begin{cases}"#,
        #"\end{cases}"#, #"\begin{aligned}"#, #"\end{aligned}"#, #"\begin{array}{cc}"#, #"\end{array}"#,
        #"\hat"#, #"\vec"#, #"\bar"#, #"\dot"#, #"\ddot"#, #"\tilde"#, #"\widehat"#, #"\overline"#,
        #"\underline"#, #"\overbrace"#, #"\underbrace"#, #"\sum"#, #"\int"#, #"\prod"#, #"\lim"#,
        #"\limits"#, #"\nolimits"#, #"\text{"#, #"\mathrm{"#, #"\mathbb{"#, #"\mathcal{"#, #"\operatorname{"#,
        #"\boxed{"#, #"\displaystyle"#, #"\textstyle"#, #"\scriptstyle"#, #"\,"#, #"\;"#, #"\quad"#,
        #"\alpha"#, #"\infty"#, #"\to"#, #"\not"#, #"\cdot"#, #"\ldots"#, #"\big("#, #"\Big)"#,
        #"\stackrel"#, #"\overset"#, #"\underset"#, #"\cancel"#, #"\%"#, "%", #"\unknown"#,
    ]

    @Test(.enabled(if: ProcessInfo.processInfo.environment["FUZZ_SEED"] != nil, "set FUZZ_SEED to fuzz"))
    func fuzz() throws {
        let env = ProcessInfo.processInfo.environment
        var seed = try #require(env["FUZZ_SEED"].flatMap(UInt64.init), "FUZZ_SEED must be a number")
        let count = Int(env["FUZZ_COUNT"] ?? "") ?? 2_000
        func next() -> UInt64 {  // SplitMix64
            seed &+= 0x9E3779B97F4A7C15
            var z = seed
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
        let typesetter = SwiftMathTypesetter()
        var typeset = 0
        for _ in 0..<count {
            let length = Int(next() % 14) + 1
            let tex = (0..<length).map { _ in Self.tokens[Int(next() % UInt64(Self.tokens.count))] }.joined()
            FileHandle.standardError.write(Data(("FUZZ-INPUT " + tex + "\n").utf8))
            for display in [false, true] {
                guard let math = typesetter.render(tex, fontSize: 13, color: .black, display: display) else { continue }
                typeset += 1
                var rect = NSRect(origin: .zero, size: math.image.size)
                _ = math.image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
            }
        }
        print("FUZZ-SURVIVED typeset=\(typeset)")
        #expect(typeset > 0, "the alphabet must produce some TeX SwiftMath accepts")
    }
}
#endif
