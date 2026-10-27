//
//  TeXUnicode.swift
//  AIAgentUI
//
//  Math without a typesetter: common TeX as Unicode text (`\int_0^1 x^2\,dx` → `∫₀¹ x² dx`).
//  Used when no `MathTypesetting` is installed, for Copy as Plain Text and for accessibility.
//  Selectable, native and readable; never raw TeX for the usual formulas.
//

import Foundation

enum TeXUnicode {
    static func convert(_ tex: String) -> String {
        var parser = Parser(Array(tex))
        return parser.sequence(until: nil)
    }

    // MARK: Tables

    static let symbols: [String: String] = [
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ε", "varepsilon": "ε",
        "zeta": "ζ", "eta": "η", "theta": "θ", "vartheta": "ϑ", "iota": "ι", "kappa": "κ",
        "lambda": "λ", "mu": "μ", "nu": "ν", "xi": "ξ", "pi": "π", "varpi": "ϖ", "rho": "ρ",
        "sigma": "σ", "tau": "τ", "upsilon": "υ", "phi": "φ", "varphi": "φ", "chi": "χ",
        "psi": "ψ", "omega": "ω", "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ",
        "Xi": "Ξ", "Pi": "Π", "Sigma": "Σ", "Upsilon": "Υ", "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω",
        "int": "∫", "iint": "∬", "iiint": "∭", "oint": "∮", "sum": "∑", "prod": "∏",
        "infty": "∞", "cdot": "·", "times": "×", "div": "÷", "pm": "±", "mp": "∓",
        "le": "≤", "leq": "≤", "ge": "≥", "geq": "≥", "ne": "≠", "neq": "≠", "approx": "≈",
        "equiv": "≡", "sim": "∼", "simeq": "≃", "propto": "∝", "to": "→", "rightarrow": "→",
        "leftarrow": "←", "Rightarrow": "⇒", "Leftarrow": "⇐", "Leftrightarrow": "⇔",
        "iff": "⇔", "implies": "⇒", "mapsto": "↦", "in": "∈", "notin": "∉", "ni": "∋",
        "subset": "⊂", "subseteq": "⊆", "supset": "⊃", "supseteq": "⊇", "cup": "∪", "cap": "∩",
        "forall": "∀", "exists": "∃", "neg": "¬", "land": "∧", "lor": "∨", "partial": "∂",
        "nabla": "∇", "ldots": "…", "dots": "…", "cdots": "⋯", "vdots": "⋮", "prime": "′",
        "circ": "∘", "angle": "∠", "perp": "⊥", "parallel": "∥", "langle": "⟨", "rangle": "⟩",
        "lfloor": "⌊", "rfloor": "⌋", "lceil": "⌈", "rceil": "⌉", "emptyset": "∅",
        "varnothing": "∅", "mid": "∣", "deg": "°", "hbar": "ℏ", "ell": "ℓ", "Re": "ℜ", "Im": "ℑ",
        "{": "{", "}": "}", "$": "$", "%": "%", "&": "&", "#": "#", "_": "_", "|": "‖",
    ]
    private static let spaces: Set<String> = [",", ";", ":", " ", "quad", "qquad", "enspace", "thinspace"]
    private static let ignored: Set<String> = ["left", "right", "big", "Big", "bigg", "Bigg", "bigl",
                                               "bigr", "Bigl", "Bigr", "displaystyle", "textstyle", "!"]
    private static let textLike: Set<String> = ["text", "mathrm", "mathbf", "mathit", "mathsf",
                                                "mathtt", "operatorname", "textbf", "textit",
                                                "boldsymbol", "mathcal", "mathfrak", "hat", "bar",
                                                "vec", "tilde", "overline", "underline"]
    private static let doubleStruck: [Character: String] = [
        "R": "ℝ", "N": "ℕ", "Z": "ℤ", "Q": "ℚ", "C": "ℂ", "P": "ℙ", "H": "ℍ"]
    private static let superscripts: [Character: Character] = {
        let pairs = Array(zip("0123456789+-=()niabcdefghjklmoprstuvwxyzT",
                              "⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻⁼⁽⁾ⁿⁱᵃᵇᶜᵈᵉᶠᵍʰʲᵏˡᵐᵒᵖʳˢᵗᵘᵛʷˣʸᶻᵀ"))
        return Dictionary(uniqueKeysWithValues: pairs)
    }()
    private static let subscripts: [Character: Character] = {
        let pairs = Array(zip("0123456789+-=()aehijklmnoprstuvx", "₀₁₂₃₄₅₆₇₈₉₊₋₌₍₎ₐₑₕᵢⱼₖₗₘₙₒₚᵣₛₜᵤᵥₓ"))
        return Dictionary(uniqueKeysWithValues: pairs)
    }()

    static func script(_ content: String, superscript: Bool) -> String {
        let table = superscript ? superscripts : subscripts
        let mapped = content.compactMap { table[$0] }
        if !content.isEmpty, mapped.count == content.count { return String(mapped) }
        let mark = superscript ? "^" : "_"
        return content.count == 1 ? mark + content : "\(mark)(\(content))"
    }

    static func fraction(_ numerator: String, _ denominator: String) -> String {
        if !numerator.isEmpty, !denominator.isEmpty,
           numerator.allSatisfy(\.isNumber), denominator.allSatisfy(\.isNumber) {
            return script(numerator, superscript: true) + "\u{2044}" + script(denominator, superscript: false)
        }
        return "\(wrap(numerator))/\(wrap(denominator))"
    }

    private static func wrap(_ part: String) -> String {
        part.contains(where: { " +-=±×·".contains($0) }) ? "(\(part))" : part
    }

    // MARK: Parser

    private struct Parser {
        let chars: [Character]
        var i = 0

        init(_ chars: [Character]) { self.chars = chars }

        mutating func sequence(until close: Character?) -> String {
            var out = ""
            while i < chars.count {
                let c = chars[i]
                if let close, c == close { i += 1; return out }
                if c == "^" || c == "_" {
                    i += 1
                    out += TeXUnicode.script(atom(), superscript: c == "^")
                    continue
                }
                out += atom()
            }
            return out
        }

        /// One unit: a `{group}`, a `\command` (with its arguments) or one character.
        mutating func atom() -> String {
            guard i < chars.count else { return "" }
            let c = chars[i]
            if c == "{" { i += 1; return sequence(until: "}") }
            if c == "\\" { return command() }
            i += 1
            return c == "~" ? " " : String(c)
        }

        mutating func command() -> String {
            i += 1  // the backslash
            guard i < chars.count else { return "" }
            var name = ""
            if chars[i].isLetter {
                while i < chars.count, chars[i].isLetter { name.append(chars[i]); i += 1 }
            } else {
                name = String(chars[i]); i += 1
            }
            if TeXUnicode.spaces.contains(name) { return " " }
            if TeXUnicode.ignored.contains(name) { return "" }
            switch name {
            case "frac", "dfrac", "tfrac":
                let numerator = argument(), denominator = argument()
                return TeXUnicode.fraction(numerator, denominator)
            case "sqrt":
                var index = ""
                if i < chars.count, chars[i] == "[" {
                    i += 1
                    while i < chars.count, chars[i] != "]" { index.append(chars[i]); i += 1 }
                    i += 1
                }
                let radicand = argument()
                let root = index == "3" ? "∛" : index == "4" ? "∜" : "√"
                return root + (radicand.count == 1 || radicand.allSatisfy(\.isNumber) ? radicand : "(\(radicand))")
            case "mathbb":
                return argument().map { TeXUnicode.doubleStruck[$0] ?? String($0) }.joined()
            default:
                if TeXUnicode.textLike.contains(name) { return argument() }
                return TeXUnicode.symbols[name] ?? name  // sin, cos, log, lim… read as written
            }
        }

        mutating func argument() -> String {
            while i < chars.count, chars[i] == " " { i += 1 }
            return atom()
        }
    }
}
