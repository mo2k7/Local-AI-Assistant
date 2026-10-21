#if os(macOS)
import SwiftUI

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
            .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
            .overlay(alignment: .topLeading) {
                // Overlays don't change layout size, so the tip maths stays exact.
                Text(verbatim: label.isEmpty ? "AI Agent" : "AI Agent · \(label)")
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 4).fill(color))
                    .fixedSize()
                    .offset(x: 16, y: 24)
            }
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
