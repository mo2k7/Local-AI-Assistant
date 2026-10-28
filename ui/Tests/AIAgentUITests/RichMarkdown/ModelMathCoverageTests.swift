#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import AIAgentApp

/// The TeX models actually write (Gemini answers: algebra, calculus, statistics, physics,
/// linear algebra) typesets natively: never the Unicode fallback, never raw source.
@MainActor
@Suite struct ModelMathCoverageTests {
    nonisolated static let inline: [String] = [
        #"x^2"#, #"x_i"#, #"e^{i\pi} + 1 = 0"#, #"\frac{a}{b}"#, #"\dfrac{1}{2}"#, #"\tfrac{1}{2}"#,
        #"\sqrt{2}"#, #"\sqrt[3]{x}"#, #"\mathbb{R}"#, #"\mathbb{N}"#, #"\mathcal{O}(n \log n)"#,
        #"\mathbf{v}"#, #"\vec{v}"#, #"\hat{x}"#, #"\bar{x}"#, #"\overline{AB}"#, #"\text{if } x > 0"#,
        #"9.8\,\text{m/s}^2"#, #"\mathrm{d}x"#, #"\operatorname{argmax}_x f(x)"#, #"\boxed{x = 5}"#,
        #"\binom{n}{k}"#, #"a \pm b"#, #"a \times b"#, #"a \cdot b"#, #"a \div b"#, #"a \leq b"#,
        #"a \le b"#, #"a \geq b"#, #"a \ge b"#, #"a \neq b"#, #"a \ne b"#, #"\pi \approx 3.14"#,
        #"a \equiv b \pmod{n}"#, #"a \bmod b"#, #"x \sim N(0, 1)"#, #"y \propto x"#, #"\infty"#,
        #"\partial f"#, #"\nabla f"#, #"\forall x \in A"#, #"\exists y"#, #"A \Rightarrow B"#,
        #"A \implies B"#, #"A \iff B"#, #"x \to 0"#, #"x \rightarrow \infty"#, #"f: x \mapsto x^2"#,
        #"\alpha, \beta, \gamma, \Delta, \theta, \lambda, \mu, \sigma, \Omega"#, #"1, 2, \ldots, n"#,
        #"1 + 2 + \cdots + n"#, #"1, \dots, n"#, #"90^\circ"#, #"90^{\circ}"#, #"50\%"#, #"\$5"#,
        #"\{1, 2, 3\}"#, #"a \quad b \qquad c \, d \; e \! f"#, #"f'(x)"#, #"f''(x)"#,
        #"\frac{\partial f}{\partial x}"#, #"\frac{d}{dx} x^2 = 2x"#, #"a \mid b"#,
        #"\lfloor x \rfloor"#, #"\lceil x \rceil"#, #"\langle u, v \rangle"#, #"\log_2 n"#, #"\ln x"#,
        #"\sin^2\theta + \cos^2\theta = 1"#, #"\max(a, b)"#, #"\min_i x_i"#, #"\det(A)"#,
        #"\gcd(a, b)"#, #"\left( \frac{a}{b} \right)^2"#, #"\left[ x \right]"#,
        #"\left\{ x \right\}"#, #"\left| x \right|"#, #"\lvert x \rvert"#, #"\lVert v \rVert"#,
        #"\|v\|"#, #"\textbf{v}"#, #"\textit{word}"#, #"\mathit{word}"#, #"\mathsf{A}"#, #"\mathtt{x}"#,
        #"H_2O"#, #"\displaystyle \sum_{i=1}^{n} i"#, #"x \in [0, 1]"#, #"A \cup B"#, #"A \cap B"#,
        #"A \subseteq B"#, #"\emptyset"#, #"\varnothing"#, #"\neg p \land q \lor r"#, #"\hbar"#,
        #"\ell"#, #"\Re(z)"#, #"z^*"#, #"\bar{z}"#, #"\overset{?}{=}"#, #"\underset{x}{\arg\min}\, f(x)"#,
        #"\tilde{x}"#, #"\dot{x}"#, #"\ddot{x}"#, #"x~\text{cm}"#, #"P(A \mid B)"#, #"\mathbb{E}[X]"#,
        #"\operatorname{Var}(X)"#, #"\sigma^2"#, #"\hat{\beta}"#, #"\bar{x} \pm 1.96 \frac{s}{\sqrt{n}}"#,
    ]

    nonisolated static let display: [String] = [
        #"\sum_{i=1}^{n} i = \frac{n(n+1)}{2}"#,
        #"\int_0^1 x^2 \, dx = \frac{1}{3}"#,
        #"\int_{-\infty}^{\infty} e^{-x^2} \, dx = \sqrt{\pi}"#,
        #"\lim_{x \to 0} \frac{\sin x}{x} = 1"#,
        #"x = \frac{-b \pm \sqrt{b^2 - 4ac}}{2a}"#,
        #"f(x) = \begin{cases} 1 & \text{if } x > 0 \\ 0 & \text{otherwise} \end{cases}"#,
        #"\begin{aligned} (a + b)^2 &= a^2 + 2ab + b^2 \\ &= a^2 + b^2 + 2ab \end{aligned}"#,
        #"\begin{align} a &= b + c \\ c &= d \end{align}"#,
        #"\begin{align*} a &= b + c \\ c &= d \end{align*}"#,
        #"\begin{equation} E = mc^2 \end{equation}"#,
        #"\begin{equation*} E = mc^2 \end{equation*}"#,
        #"\begin{gather} a = b \\ c = d \end{gather}"#,
        #"A = \begin{pmatrix} 1 & 2 \\ 3 & 4 \end{pmatrix}"#,
        #"\begin{bmatrix} a & b \\ c & d \end{bmatrix}"#,
        #"\det \begin{vmatrix} a & b \\ c & d \end{vmatrix} = ad - bc"#,
        #"\begin{matrix} 1 & 0 \\ 0 & 1 \end{matrix}"#,
        #"\begin{array}{cc} a & b \\ c & d \end{array}"#,
        #"E = mc^2 \tag{1}"#,
        #"E = mc^2 \label{eq:energy}"#,
        #"a = b \nonumber"#,
        #"a + b \\ c + d"#,
        #"\boxed{x = \frac{1}{2}}"#,
        #"\underbrace{1 + 1 + \cdots + 1}_{n \text{ times}} = n"#,
        #"P(A \mid B) = \frac{P(B \mid A) \, P(A)}{P(B)}"#,
        #"\nabla \cdot \mathbf{E} = \frac{\rho}{\varepsilon_0}"#,
        #"\frac{d}{dt} \left( \frac{\partial L}{\partial \dot{q}} \right) - \frac{\partial L}{\partial q} = 0"#,
        #"\hat{\beta} = (X^\top X)^{-1} X^\top y"#,
        #"\sigma = \sqrt{\frac{1}{N} \sum_{i=1}^{N} (x_i - \mu)^2}"#,
    ]

    @Test(arguments: inline)
    func inlineMathTypesets(_ tex: String) {
        let math = SwiftMathTypesetter().render(tex, fontSize: 13, color: .black, display: false)
        #expect(math != nil, "inline `\(tex)` fell back to Unicode")
    }

    @Test(arguments: display)
    func displayMathTypesets(_ tex: String) {
        let math = SwiftMathTypesetter().render(tex, fontSize: 13, color: .black, display: true)
        #expect(math != nil, "display `\(tex)` fell back to Unicode")
    }
}
#endif
