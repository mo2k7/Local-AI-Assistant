import Foundation
import Testing
@testable import AIAgentApp

private func tex(_ source: String, display: Bool = true) -> String {
    ModelTeX.prepare(source, display: display).tex
}

/// The commands and environments models write that SwiftMath 1.7.3 lacks become ones it has,
/// read the same way; nothing is added that the model didn't write.
@Suite struct ModelTeXTests {
    @Test func environmentsSwiftMathLacksBecomeOnesItHas() {
        #expect(tex(#"\begin{align} a &= b \\ c &= d \end{align}"#) == #"\begin{aligned} a &= b \\ c &= d \end{aligned}"#)
        #expect(tex(#"\begin{align*} a &= b \end{align*}"#) == #"\begin{aligned} a &= b \end{aligned}"#)
        #expect(tex(#"\begin{alignat}{2} a &= b \end{alignat}"#) == #"\begin{aligned} a &= b \end{aligned}"#)
        #expect(tex(#"\begin{equation} E = mc^2 \end{equation}"#) == "E = mc^2")
        #expect(tex(#"\begin{equation*} E = mc^2 \end{equation*}"#) == "E = mc^2")
        #expect(tex(#"\begin{gather*} a \\ b \end{gather*}"#) == #"\begin{gather} a \\ b \end{gather}"#)
        #expect(tex(#"\begin{array}{c|cc} a & b \\ \hline c & d \end{array}"#)
                == #"\begin{matrix} a & b \\  c & d \end{matrix}"#)
    }

    @Test func commandsWithArgumentsKeepTheirReading() {
        #expect(tex(#"\operatorname{argmax}_x f(x)"#) == #"\mathrm{argmax}_x f(x)"#)
        #expect(tex(#"\operatorname*{arg\,min}_x"#) == #"\mathrm{arg\,min}_x"#)
        #expect(tex(#"a \overset{?}{=} b"#) == #"a {=}^{?} b"#)
        #expect(tex(#"\underset{x}{\arg\min}\, f(x)"#) == #"{\arg\min}_{x}\, f(x)"#)
        #expect(tex(#"\underbrace{1 + \cdots + 1}_{n}"#) == #"{1 + \cdots + 1}_{n}"#)
        #expect(tex(#"a \xrightarrow{f} b"#) == #"a {\rightarrow}^{f} b"#)
        #expect(tex(#"a \equiv b \pmod{n}"#) == #"a \equiv b \;(\mathrm{mod}\;n)"#)
        #expect(tex(#"\emph{note}"#) == #"\textit{note}"#)
    }

    @Test func numberingAndLabelsAreDropped() {
        #expect(tex(#"E = mc^2 \tag{1}"#) == "E = mc^2")
        #expect(tex(#"E = mc^2 \label{eq:energy}"#) == "E = mc^2")
        #expect(tex(#"a = b \nonumber"#) == "a = b")
    }

    @Test func renamesRespectWordBoundaries() {
        #expect(tex(#"\dfrac{1}{2} + \tfrac{1}{3}"#) == #"\frac{1}{2} + \frac{1}{3}"#)
        #expect(tex(#"1, \dots, n"#) == #"1, \ldots, n"#)
        #expect(tex(#"a, \dotsc, z"#) == #"a, \ldots, z"#)
        #expect(tex(#"\lvert x \rvert + \lVert v \rVert"#) == #"| x | + \| v \|"#)
        #expect(tex(#"A \implies B"#) == #"A \Rightarrow B"#)
        #expect(tex(#"\varnothing"#) == #"\emptyset"#)
        #expect(tex(#"\left( x \middle| y \right)"#) == #"\left( x | y \right)"#)
        #expect(tex(#"\vertex"#) == #"\vertex"#)  // not \vert
    }

    @Test func aWholeBoxedFormulaIsDrawnInABox() {
        #expect(ModelTeX.prepare(#"\boxed{x = \frac{1}{2}}"#, display: true)
                == ModelTeX.Prepared(tex: #"x = \frac{1}{2}"#, boxed: true))
        #expect(ModelTeX.prepare(#"x = \boxed{5}"#, display: false) == ModelTeX.Prepared(tex: "x = {5}", boxed: false))
    }

    @Test func lineBreaksOutsideAnEnvironmentBecomeRows() {
        #expect(tex(#"a + b \\ c + d"#) == #"\begin{gather}a + b \\ c + d\end{gather}"#)
        #expect(tex(#"a &= b \\ c &= d \\"#) == #"\begin{aligned}a &= b \\ c &= d\end{aligned}"#)
        #expect(tex(#"a \\ b"#, display: false) == #"a \quad  b"#)
        #expect(tex(#"\begin{cases} 1 & x \\ 0 & y \end{cases}"#) == #"\begin{cases} 1 & x \\ 0 & y \end{cases}"#)
    }

    @Test func aCallMissingItsArgumentStaysAsWritten() {
        #expect(tex(#"\overset{a}"#) == #"\overset{a}"#)
        #expect(tex(#"\operatorname"#) == #"\operatorname"#)
    }

    @Test func aMatrixCellsLeadingMinusIsASign() {
        #expect(tex(#"\begin{bmatrix} 3 & -1 \\ -1 & 2 \end{bmatrix}"#)
                == #"\begin{bmatrix} 3 & {-}1 \\ {-}1 & 2 \end{bmatrix}"#)
        #expect(tex(#"\begin{pmatrix}-a & b\end{pmatrix}"#) == #"\begin{pmatrix}{-}a & b\end{pmatrix}"#)
        #expect(tex("a - b") == "a - b")
    }

    @Test func aTildeIsASpace() {
        #expect(tex(#"x~\text{cm}"#) == #"x\;\text{cm}"#)
        #expect(tex(#"\~x"#) == #"\~x"#)
    }
}
