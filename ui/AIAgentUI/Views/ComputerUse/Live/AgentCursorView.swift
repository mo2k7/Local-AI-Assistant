#if os(macOS)
import SwiftUI

/// One replaceable trajectory: new targets inherit the current position and velocity.
/// The owner pointer and actual input coordinates never depend on this animation.
struct AgentPointerMotion {
    private var origin: CGPoint
    private var target: CGPoint
    private var velocity = CGPoint.zero
    private var started: TimeInterval
    private(set) var duration: TimeInterval = 0

    init(point: CGPoint, time: TimeInterval) {
        origin = point; target = point; started = time
    }

    mutating func retarget(_ point: CGPoint, at time: TimeInterval, animated: Bool = true) {
        guard point.x.isFinite, point.y.isFinite, time.isFinite else { return }
        let current = sample(at: time)
        origin = animated ? current.point : point
        velocity = animated ? current.velocity : .zero
        target = point
        started = time
        duration = animated ? min(0.4, 0.12 + hypot(point.x - origin.x, point.y - origin.y) / 3_500) : 0
    }

    func sample(at time: TimeInterval) -> (point: CGPoint, velocity: CGPoint) {
        guard duration > 0, time < started + duration else { return (target, .zero) }
        let t = CGFloat(max(0, (time - started) / duration))
        let d = CGFloat(duration)
        // Cubic Hermite interpolation: exact endpoints, zero ending velocity.
        let blend = t * t * (3 - 2 * t)
        let carry = t * (1 - t) * (1 - t)
        let blendRate = 6 * t * (1 - t) / d
        let carryRate = 1 - 4 * t + 3 * t * t
        let dx = target.x - origin.x, dy = target.y - origin.y
        return (CGPoint(x: origin.x + dx * blend + velocity.x * d * carry,
                        y: origin.y + dy * blend + velocity.y * d * carry),
                CGPoint(x: dx * blendRate + velocity.x * carryRate,
                        y: dy * blendRate + velocity.y * carryRate))
    }

    func isComplete(at time: TimeInterval) -> Bool { time >= started + duration }
}


/// Follows the agent's latest target with one replaceable trajectory. The ring's
/// centre lands on the point (1b: a ring, never an arrow, so it can't be taken for
/// the owner's pointer).
struct MovingAgentCursorView: View {
    let arrow: LiveArrow
    let label: String
    let tone: LiveTone
    let reduceMotion: Bool
    @State private var motion: AgentPointerMotion?
    @State private var animating = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduceMotion || !animating)) { context in
            let point = reduceMotion ? arrow.point :
                (motion?.sample(at: context.date.timeIntervalSinceReferenceDate).point ?? arrow.point)
            AgentCursorView(label: label, color: tone.color, pulsing: tone == .running && !reduceMotion)
                .position(point)
                .transaction { $0.animation = nil }
                .onChange(of: context.date) { _, date in
                    if motion?.isComplete(at: date.timeIntervalSinceReferenceDate) == true { animating = false }
                }
        }
        .onAppear { motion = AgentPointerMotion(point: arrow.point, time: Date().timeIntervalSinceReferenceDate) }
        .onChange(of: arrow.point) { _, point in
            let now = Date().timeIntervalSinceReferenceDate
            if motion == nil { motion = AgentPointerMotion(point: point, time: now) }
            motion?.retarget(point, at: now, animated: !reduceMotion)
            animating = !reduceMotion
        }
        .onChange(of: reduceMotion) { _, _ in
            motion = AgentPointerMotion(point: arrow.point, time: Date().timeIntervalSinceReferenceDate)
            animating = false
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The agent's cursor (reference/ComputerUse.logic.md `cursorEl`): a 34 pt ring in the
/// state colour (blue working, orange waiting for you, grey paused) with a centre dot,
/// and the "AI Agent · …" label below right. Purely visual: it never moves the
/// owner's real cursor (spec §6.3) and never takes a click.
struct AgentCursorView: View {
    let label: String
    let color: Color
    var pulsing: Bool = false

    static let size: CGFloat = 34
    /// The label sits at the ring's top-left plus (30, 30), 20 high, at most 260 wide.
    static let labelOffset: CGFloat = 30
    static let labelHeight: CGFloat = 20
    static let labelMaxWidth: CGFloat = 260
    /// ComputerUse.logic.md `cursorEl`: ring `0 2px 6px rgba(0,0,0,.25)`, label `0 2px 6px rgba(0,0,0,.2)`.
    static let ringShadow = ThemeShadow(y: 2, blur: 6, color: ThemeRGBA(0, 0, 0, 0.25))
    static let labelShadow = ThemeShadow(y: 2, blur: 6, color: ThemeRGBA(0, 0, 0, 0.2))
    @State private var pulse = false

    var body: some View {
        ZStack {
            if pulsing {
                Circle()
                    .strokeBorder(color, lineWidth: 1.5)
                    .padding(-6)
                    .scaleEffect(pulse ? 1.25 : 1)
                    .opacity(pulse ? 0.15 : 0.5)
                    .onAppear {
                        withAnimation(.easeInOut(duration: Motion.scanPeriod / 2).repeatForever(autoreverses: true)) {
                            pulse = true
                        }
                    }
            }
            Circle()
                .fill(color.tint(14))
                .overlay(Circle().strokeBorder(color, lineWidth: 2))
                .background(Circle().stroke(Theme.onFill.opacity(0.9), lineWidth: 1.5).padding(-0.75))
                .themeShadow(Self.ringShadow)
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
                .background(Circle().stroke(Theme.onFill, lineWidth: 1.5).padding(-0.75))
        }
        .frame(width: Self.size, height: Self.size)
        .overlay(alignment: .topLeading) {
            // Overlays don't change layout size, so the centre stays on the target.
            HStack(spacing: 5) {
                Icon(.brain, size: 11)
                Text(verbatim: label.isEmpty ? "AI Agent" : "AI Agent · \(label)")
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .foregroundStyle(Theme.onFill)
            .padding(.horizontal, 7)
            .frame(height: Self.labelHeight)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(color))
            .themeShadow(Self.labelShadow)
            .frame(maxWidth: Self.labelMaxWidth, alignment: .leading)
            .fixedSize(horizontal: true, vertical: false)
            .offset(x: Self.labelOffset, y: Self.labelOffset)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A short-lived target/click marker stays behind when the next action moves
/// immediately. It never delays input or intercepts a click.
struct AgentPointerHighlightView: View {
    let color: Color
    static let shadow = ThemeShadow(y: 0, blur: 6, color: ThemeRGBA(0, 0, 0, 0.3))

    var body: some View {
        Circle()
            .strokeBorder(Theme.onFill.opacity(0.9), lineWidth: 5)
            .overlay(Circle().strokeBorder(color, lineWidth: 3))
            .frame(width: 48, height: 48)
            .themeShadow(Self.shadow)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
#endif
