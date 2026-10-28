import Foundation

/// Answers in the shape Gemini writes them: Markdown and LaTeX mixed in every way the chat
/// meets (inline and display math in paragraphs, lists, tables, bold and headings; environments;
/// currency and code spans with `$` that must stay text). The rich-chat golden gate renders each
/// in light and dark.
enum GeminiGoldenAnswers {
    static let quadratic = #"""
    ## Solving $ax^2 + bx + c = 0$

    The **quadratic formula** gives both roots at once:

    $$
    x = \frac{-b \pm \sqrt{b^2 - 4ac}}{2a}
    $$

    The *discriminant* $\Delta = b^2 - 4ac$ tells you how many real roots there are:

    - **Two real roots** when $\Delta > 0$
    - **One repeated root** when $\Delta = 0$
    - **No real roots** when $\Delta < 0$ (the roots are complex: $x = \frac{-b}{2a} \pm \frac{\sqrt{|\Delta|}}{2a}\,i$)

    For $x^2 - 5x + 6 = 0$ we get $\Delta = 25 - 24 = 1$, so

    $$\boxed{x = 2 \quad \text{or} \quad x = 3}$$
    """#

    static let calculus = #"""
    ### Step by step

    1. Write the limit: \(\lim_{x \to 0} \frac{\sin x}{x}\).
    2. Use the squeeze theorem, since \(\cos x \le \frac{\sin x}{x} \le 1\) near 0:
       \[
       \lim_{x \to 0} \cos x = 1 \implies \lim_{x \to 0} \frac{\sin x}{x} = 1
       \]
    3. Then integrate:

    \[
    \begin{aligned}
    \int_0^1 x^2 \, dx &= \left[ \frac{x^3}{3} \right]_0^1 \\
                       &= \frac{1}{3}
    \end{aligned}
    \]

    > **Note:** the area under $e^{-x^2}$ is $\int_{-\infty}^{\infty} e^{-x^2}\,dx = \sqrt{\pi}$.
    """#

    static let statistics = #"""
    Here are the core formulas (a tutoring session costs $5 and a book $10, so budget about $15):

    | Statistic | Formula | Meaning |
    |---|---|---|
    | Mean | $\bar{x} = \frac{1}{n}\sum_{i=1}^{n} x_i$ | the average |
    | Variance | $s^2 = \frac{1}{n-1}\sum (x_i - \bar{x})^2$ | the spread |
    | Deviation | $|x_i - \bar{x}|$ | distance from the mean |
    | Interval | $\bar{x} \pm 1.96 \frac{s}{\sqrt{n}}$ | a 95% range |

    Run `echo $HOME` to see your folder; the variable `$PATH` is unchanged.
    """#

    static let linearAlgebra = #"""
    Let $A = \begin{pmatrix} 2 & 1 \\ 1 & 3 \end{pmatrix}$. Then

    \begin{align}
    \det(A) &= 2 \cdot 3 - 1 \cdot 1 \\
            &= 5 \tag{1}
    \end{align}

    and the inverse is

    $$
    A^{-1} = \frac{1}{5} \begin{bmatrix} 3 & -1 \\ -1 & 2 \end{bmatrix}
    $$

    The eigenvalues solve $\det(A - \lambda I) = 0$, i.e. $\lambda^2 - 5\lambda + 5 = 0$.
    """#

    static let physics = #"""
    **Newton's second law** is $\vec{F} = m\vec{a}$. For a ball dropped from rest:

    - Acceleration: $g = 9.8\,\text{m/s}^2$
      - after $t = 2\,\text{s}$ it falls $d = \tfrac{1}{2} g t^2 = 19.6\,\text{m}$
    - Kinetic energy: $E_k = \dfrac{1}{2} m v^2$
    - Momentum: $\vec{p} = m\vec{v}$, and $\operatorname{Var}(X) = \mathbb{E}[X^2] - \mathbb{E}[X]^2$ for a noisy reading

    A piecewise speed limit:

    $$
    v(t) = \begin{cases} g t & \text{if } t < t_{\max} \\ v_{\max} & \text{otherwise} \end{cases}
    $$

    so $v \le v_{\max} \iff t \ge 0$.
    """#

    static let code = #"""
    The recurrence $F_n = F_{n-1} + F_{n-2}$ with $F_0 = 0, F_1 = 1$ in Python:

    ```python
    def fib(n: int) -> int:
        a, b = 0, 1
        for _ in range(n):
            a, b = b, a + b
        return a  # costs O(n): $ signs here are code, never math
    ```

    It runs in $\mathcal{O}(n)$ time, while the closed form $F_n = \frac{\varphi^n - \psi^n}{\sqrt{5}}$ is $\mathcal{O}(1)$.
    """#

    static let byName: [String: String] = [
        "quadratic": quadratic, "calculus": calculus, "statistics": statistics,
        "linear-algebra": linearAlgebra, "physics": physics, "code": code,
    ]
    static let names = ["quadratic", "calculus", "statistics", "linear-algebra", "physics", "code"]
}
