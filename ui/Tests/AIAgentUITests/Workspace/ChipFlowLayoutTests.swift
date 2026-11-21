import SwiftUI
import Testing
@testable import AIAgentApp

@Suite("Workspace chip wrapping")
@MainActor
struct ChipFlowLayoutTests {
    @Test func unboundedAndFiniteWidths() {
        let renderer = ImageRenderer(content: ChipFlow {
            Color.clear.frame(width: 20, height: 12)
            Color.clear.frame(width: 36, height: 16)
        })

        for (width, expected) in [
            (CGFloat?.none, CGSize(width: 60, height: 16)),
            (.infinity, CGSize(width: 60, height: 16)),
            (100, CGSize(width: 100, height: 16)),
            (42, CGSize(width: 42, height: 32)),
        ] {
            renderer.proposedSize = ProposedViewSize(width: width, height: nil)
            var measured: CGSize?
            renderer.render { size, _ in measured = size }
            #expect(measured == expected)
        }
    }
}
