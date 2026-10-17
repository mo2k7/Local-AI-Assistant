#if os(macOS)
import SwiftUI

final class PresenceModel: ObservableObject { @Published var state: PresenceState = .idle }

struct PresenceOverlayView: View {
    @ObservedObject var model: PresenceModel
    var body: some View {
        GeometryReader { geo in
            ZStack {
                switch model.state {
                case .idle, .done:
                    Color.clear
                case let .acting(x, y, caption):
                    spotlight(at: pt(x, y, geo), color: .clear, dim: 0.55)
                    self.caption(caption, hint: nil, amber: false, geo: geo)
                case let .highStakes(x, y, caption, hint):
                    spotlight(at: pt(x, y, geo), color: Color.orange.opacity(0.5), dim: 0.62)
                    Rectangle().strokeBorder(Color.red.opacity(0.6), lineWidth: 3).ignoresSafeArea()
                    self.caption(caption, hint: hint, amber: true, geo: geo)
                case let .asking(caption):
                    self.caption(caption, hint: "🔊 asking…", amber: false, geo: geo)
                case .listening:
                    self.caption("Listening…", hint: "🎙 speak now", amber: false, geo: geo)
                }
            }
            .animation(.easeInOut(duration: 0.25), value: model.state)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
    private func pt(_ x: Int, _ y: Int, _ geo: GeometryProxy) -> CGPoint { CGPoint(x: CGFloat(x), y: CGFloat(y)) }
    private func spotlight(at p: CGPoint, color: Color, dim: Double) -> some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black.opacity(dim)))
            ctx.blendMode = .destinationOut
            ctx.fill(Path(ellipseIn: CGRect(x: p.x - 90, y: p.y - 90, width: 180, height: 180)),
                     with: .radialGradient(Gradient(colors: [.black, .clear]), center: p, startRadius: 10, endRadius: 90))
        }
        .overlay(Circle().fill(color).frame(width: 60, height: 60).position(p).blur(radius: 18))
    }
    @ViewBuilder private func caption(_ text: String, hint: String?, amber: Bool, geo: GeometryProxy) -> some View {
        VStack(spacing: 6) {
            if let hint { Text(hint).font(.caption.bold()).padding(6).background(.red.opacity(0.85), in: Capsule()).foregroundStyle(.white) }
            Text(text).font(.caption).padding(.horizontal, 12).padding(.vertical, 5)
                .background((amber ? Color.orange : Color.black).opacity(0.85), in: Capsule()).foregroundStyle(.white)
        }
        .position(x: geo.size.width / 2, y: geo.size.height - 40)
    }
}
#endif
