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

struct MovingAgentCursorView: View {
    let arrow: LiveArrow
    let color: Color
    let reduceMotion: Bool
    @State private var motion: AgentPointerMotion?
    @State private var animating = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduceMotion || !animating)) { context in
            let point = reduceMotion ? arrow.point :
                (motion?.sample(at: context.date.timeIntervalSinceReferenceDate).point ?? arrow.point)
            AgentCursorView(label: arrow.label, color: color)
                .position(LiveOverlayGeometry.arrowCenter(forTip: point))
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

/// The agent's own purple arrow (macOS pointer shape) labelled "AI Agent".
/// Purely visual: it never moves the owner's real cursor (spec §6.3).
/// Sized `LiveOverlayGeometry.arrowSize`; place it with
/// `.position(LiveOverlayGeometry.arrowCenter(forTip:))` so the tip lands on
/// the target centre.
struct AgentCursorView: View {
    let label: String
    let color: Color

    var body: some View {
        AgentArrowShape()
            .fill(color)
            .overlay(AgentArrowShape().stroke(Color.white, style: StrokeStyle(lineWidth: 1.8, lineJoin: .round)))
            .frame(width: LiveOverlayGeometry.arrowSize.width, height: LiveOverlayGeometry.arrowSize.height)
            .background(alignment: .topLeading) {
                Circle()
                    .fill(color.opacity(0.18))
                    .overlay(Circle().strokeBorder(.white.opacity(0.85), lineWidth: 1.5))
                    .frame(width: 38, height: 38)
                    .offset(x: LiveOverlayGeometry.arrowTip.x - 19, y: LiveOverlayGeometry.arrowTip.y - 19)
            }
            .shadow(color: .black.opacity(0.65), radius: 3, y: 1)
            .overlay(alignment: .topLeading) {
                // Overlays don't change layout size, so the tip maths stays exact.
                Text(verbatim: label.isEmpty ? "AI Agent" : "AI Agent · \(label)")
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 4).fill(color))
                    .frame(maxWidth: 260, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)
                    .offset(x: 20, y: 32)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// A short-lived target/click marker stays behind when the next action moves
/// immediately. It never delays input or intercepts a click.
struct AgentPointerHighlightView: View {
    let color: Color

    var body: some View {
        Circle()
            .strokeBorder(.white.opacity(0.9), lineWidth: 5)
            .overlay(Circle().strokeBorder(color, lineWidth: 3))
            .frame(width: 48, height: 48)
            .shadow(color: .black.opacity(0.45), radius: 3)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The mockup's pointer path (`viewBox 0 0 22 28`), scaled to the rect.
struct AgentArrowShape: Shape {
    private static let points: [CGPoint] = [
        CGPoint(x: 1.5, y: 1.5), CGPoint(x: 1.5, y: 22), CGPoint(x: 7, y: 16.8),
        CGPoint(x: 10.6, y: 25.5), CGPoint(x: 14, y: 24), CGPoint(x: 10.4, y: 15.6),
        CGPoint(x: 18, y: 15.6),
    ]

    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 22
        let sy = rect.height / 28
        var path = Path()
        for (i, p) in Self.points.enumerated() {
            let q = CGPoint(x: rect.minX + p.x * sx, y: rect.minY + p.y * sy)
            if i == 0 { path.move(to: q) } else { path.addLine(to: q) }
        }
        path.closeSubpath()
        return path
    }
}
#endif
