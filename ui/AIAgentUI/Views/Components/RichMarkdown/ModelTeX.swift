//
//  ModelTeX.swift
//  AIAgentUI
//
//  The TeX models write, in the TeX SwiftMath 1.7.3 typesets (power features Session 1). Pure
//  text rewrites of commands and environments it lacks (`\dfrac`, `\operatorname`, `align`,
//  `equation`, `\tag`, `\implies`, `\lvert`, `\pmod`, `\overset`…) into ones it has, read the
//  same way. A rewrite only drops numbering and labels; it never adds words of its own. A whole
//  formula in `\boxed{…}` is typeset inside a drawn box.
//

import Foundation

enum ModelTeX {
    struct Prepared: Equatable {
        let tex: String
        /// The whole formula was `\boxed{…}`: draw a box around `tex`.
        let boxed: Bool
    }

    static func prepare(_ source: String, display: Bool) -> Prepared {
        var tex = source.trimmingCharacters(in: .whitespacesAndNewlines)
        var boxed = false
        if let inner = wholeGroup(tex, command: "boxed") {
            tex = inner.trimmingCharacters(in: .whitespacesAndNewlines)
            boxed = true
        }
        tex = environments(tex)
        for (command, replacement) in withArguments {
            tex = rewrite(tex, command: command, count: replacement.count, replacement.build)
        }
        for (command, replacement) in renames {
            tex = rename(tex, command: command, to: replacement)
        }
        tex = tex.replacingOccurrences(of: #"(?<!\\)~"#, with: #"\\;"#, options: .regularExpression)
        // A cell's leading minus (`\begin{bmatrix} 3 & -1 \\ -1 & 2`) is a sign, not a binary minus.
        tex = tex.replacingOccurrences(of: #"(&|\\\\|\\begin\{[A-Za-z]*matrix\})(\s*)-"#,
                                       with: "$1$2{-}", options: .regularExpression)
        tex = lineBreaks(tex, display: display)
        return Prepared(tex: tex.trimmingCharacters(in: .whitespacesAndNewlines), boxed: boxed)
    }

    // MARK: Environments

    private static let environmentNames: [(String, String?)] = [
        ("align*", "aligned"), ("align", "aligned"), ("alignat*", "aligned"), ("alignat", "aligned"),
        ("flalign*", "aligned"), ("flalign", "aligned"), ("eqnarray*", "aligned"), ("eqnarray", "aligned"),
        ("gather*", "gather"), ("gathered", "gather"), ("multline*", "gather"), ("multline", "gather"),
        ("smallmatrix", "matrix"), ("equation*", nil), ("equation", nil), ("math", nil),
        ("displaymath", nil),
    ]

    private static func environments(_ source: String) -> String {
        var tex = source
        for (name, replacement) in environmentNames {
            let begin = #"\begin{"# + name + "}"
            let end = #"\end{"# + name + "}"
            guard tex.contains(begin) || tex.contains(end) else { continue }
            if name.hasPrefix("alignat") {  // \begin{alignat}{2}: the column count goes too
                tex = tex.replacingOccurrences(
                    of: NSRegularExpression.escapedPattern(for: begin) + #"\s*\{\d+\}"#,
                    with: NSRegularExpression.escapedTemplate(for: begin), options: .regularExpression)
            }
            tex = tex.replacingOccurrences(of: begin, with: replacement.map { #"\begin{"# + $0 + "}" } ?? "")
            tex = tex.replacingOccurrences(of: end, with: replacement.map { #"\end{"# + $0 + "}" } ?? "")
        }
        // \begin{array}{c|cc}: a matrix without its column spec or rules.
        tex = tex.replacingOccurrences(of: #"\\begin\{array\}\s*\{[^{}]*\}"#, with: #"\\begin{matrix}"#,
                                       options: .regularExpression)
        tex = tex.replacingOccurrences(of: #"\end{array}"#, with: #"\end{matrix}"#)
        return rename(tex, command: "hline", to: "")
    }

    // MARK: Commands

    private struct Replacement: Sendable {
        let count: Int
        let build: @Sendable ([String]) -> String
    }

    private static let withArguments: [(String, Replacement)] = [
        ("tag", Replacement(count: 1) { _ in "" }),
        ("label", Replacement(count: 1) { _ in "" }),
        ("operatorname", Replacement(count: 1) { #"\mathrm{"# + $0[0] + "}" }),
        ("boxed", Replacement(count: 1) { "{" + $0[0] + "}" }),
        ("overset", Replacement(count: 2) { "{" + $0[1] + "}^{" + $0[0] + "}" }),
        ("stackrel", Replacement(count: 2) { "{" + $0[1] + "}^{" + $0[0] + "}" }),
        ("underset", Replacement(count: 2) { "{" + $0[1] + "}_{" + $0[0] + "}" }),
        ("underbrace", Replacement(count: 1) { "{" + $0[0] + "}" }),
        ("overbrace", Replacement(count: 1) { "{" + $0[0] + "}" }),
        ("xrightarrow", Replacement(count: 1) { #"{\rightarrow}^{"# + $0[0] + "}" }),
        ("xleftarrow", Replacement(count: 1) { #"{\leftarrow}^{"# + $0[0] + "}" }),
        ("pmod", Replacement(count: 1) { #"\;(\mathrm{mod}\;"# + $0[0] + ")" }),
        ("emph", Replacement(count: 1) { #"\textit{"# + $0[0] + "}" }),
        ("mbox", Replacement(count: 1) { #"\text{"# + $0[0] + "}" }),
        ("textrm", Replacement(count: 1) { #"\text{"# + $0[0] + "}" }),
        ("textup", Replacement(count: 1) { #"\text{"# + $0[0] + "}" }),
        ("textnormal", Replacement(count: 1) { #"\text{"# + $0[0] + "}" }),
    ]

    private static let renames: [(String, String)] = [
        ("dfrac", #"\frac"#), ("tfrac", #"\frac"#), ("cfrac", #"\frac"#),
        ("implies", #"\Rightarrow"#), ("impliedby", #"\Leftarrow"#),
        ("lvert", "|"), ("rvert", "|"), ("vert", "|"), ("lVert", #"\|"#), ("rVert", #"\|"#), ("Vert", #"\|"#),
        ("bmod", #"\;\mathrm{mod}\;"#), ("dotsc", #"\ldots"#), ("dotsb", #"\cdots"#), ("dotsm", #"\cdots"#),
        ("dotso", #"\ldots"#), ("dots", #"\ldots"#), ("varnothing", #"\emptyset"#),
        ("nonumber", ""), ("notag", ""), ("middle", ""), ("coloneqq", ":="), ("eqqcolon", "=:"),
    ]

    /// `\command` followed by a non-letter (so `\dots` never touches `\dotsc`).
    private static func rename(_ tex: String, command: String, to replacement: String) -> String {
        let pattern = #"\\"# + command + #"(?![A-Za-z])"#
        return tex.replacingOccurrences(of: pattern, with: NSRegularExpression.escapedTemplate(for: replacement),
                                        options: .regularExpression)
    }

    /// `\command{a}{b}…` (optional `*`) through `build`; a call missing an argument stays.
    private static func rewrite(_ source: String, command: String, count: Int,
                                _ build: ([String]) -> String) -> String {
        let chars = Array(source)
        let name = Array("\\" + command)
        var out = ""
        var i = 0
        while i < chars.count {
            if chars[i] == "\\", i + name.count <= chars.count, Array(chars[i..<(i + name.count)]) == name,
               i + name.count == chars.count || !chars[i + name.count].isLetter {
                var j = i + name.count
                if j < chars.count, chars[j] == "*" { j += 1 }
                var arguments: [String] = []
                while arguments.count < count, let (argument, next) = group(chars, from: j) {
                    arguments.append(argument); j = next
                }
                if arguments.count == count {
                    out += build(arguments); i = j
                    continue
                }
            }
            out.append(chars[i]); i += 1
        }
        return out
    }

    /// A `{…}` group after optional spaces: its inside and the index after its `}`.
    private static func group(_ chars: [Character], from start: Int) -> (String, Int)? {
        var i = start
        while i < chars.count, chars[i] == " " { i += 1 }
        guard i < chars.count, chars[i] == "{" else { return nil }
        var depth = 0
        var j = i
        while j < chars.count {
            if chars[j] == "\\" { j += 2; continue }
            if chars[j] == "{" { depth += 1 }
            if chars[j] == "}" {
                depth -= 1
                if depth == 0 { return (String(chars[(i + 1)..<j]), j + 1) }
            }
            j += 1
        }
        return nil
    }

    /// `\command{…}` as the whole formula: its inside.
    private static func wholeGroup(_ tex: String, command: String) -> String? {
        let chars = Array(tex)
        let name = Array("\\" + command)
        guard chars.count > name.count, Array(chars[0..<name.count]) == name,
              let (inside, end) = group(chars, from: name.count), end == chars.count else { return nil }
        return inside
    }

    // MARK: Line breaks

    /// `a \\ b` outside any environment: rows of a `gather` (or `aligned` with `&`) in display
    /// math; a wide space inline, where there are no rows.
    private static func lineBreaks(_ tex: String, display: Bool) -> String {
        guard tex.contains(#"\\"#), !tex.contains(#"\begin{"#) else { return tex }
        let rows = tex.replacingOccurrences(of: #"\s*\\\\\s*$"#, with: "", options: .regularExpression)
        guard rows.contains(#"\\"#) else { return rows }
        if !display {
            return rows.replacingOccurrences(of: #"\\"#, with: #"\quad "#)
        }
        let environment = rows.contains("&") ? "aligned" : "gather"
        return #"\begin{"# + environment + "}" + rows + #"\end{"# + environment + "}"
    }
}
