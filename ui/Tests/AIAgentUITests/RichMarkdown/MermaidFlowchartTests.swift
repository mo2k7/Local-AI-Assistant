import CoreGraphics
import Foundation
import Testing
@testable import AIAgentApp

@Suite struct MermaidFlowchartTests {
    @Test func parsesNodesEdgesAndLabels() throws {
        let graph = try #require(MermaidFlowchart.parse("""
        graph TD
        A[Start] --> B{OK?}
        B -->|yes| C(Done)
        B -- no --> D
        %% a comment
        """))
        #expect(graph.direction == .topDown)
        #expect(graph.nodes.map(\.id) == ["A", "B", "C", "D"])
        #expect(graph.nodes.map(\.label) == ["Start", "OK?", "Done", "D"])
        #expect(graph.nodes.map(\.shape) == [.rect, .diamond, .round, .rect])
        #expect(graph.edges.map { "\($0.from)>\($0.to):\($0.label ?? "")" } == ["A>B:", "B>C:yes", "B>D:no"])
    }

    @Test func chainsSemicolonsAndEdgeStyles() throws {
        let graph = try #require(MermaidFlowchart.parse("flowchart LR; A --> B -.-> C; C ==> D((End))"))
        #expect(graph.direction == .leftRight)
        #expect(graph.edges.map(\.style) == [.solid, .dotted, .thick])
        #expect(graph.nodes.last?.shape == .circle && graph.nodes.last?.label == "End")
    }

    @Test func unsupportedDiagramReturnsNil() {
        #expect(MermaidFlowchart.parse("sequenceDiagram\nA->>B: hi") == nil)
        #expect(MermaidFlowchart.parse("graph TD\nA --> ") == nil)
        #expect(MermaidFlowchart.parse("") == nil)
    }

    @Test func layoutPutsEdgesDownwardForTopDownAndRightwardForLeftRight() throws {
        let down = MermaidLayout.layout(try #require(MermaidFlowchart.parse("graph TD\nA-->B\nA-->C\nB-->D")))
        let a = try #require(down.frames["A"]), b = try #require(down.frames["B"]), d = try #require(down.frames["D"])
        #expect(b.minY > a.maxY && d.minY > b.maxY)
        #expect(down.size.width >= a.maxX && down.size.height >= d.maxY)
        let right = MermaidLayout.layout(try #require(MermaidFlowchart.parse("graph LR\nA-->B")))
        #expect((right.frames["B"]?.minX ?? 0) > (right.frames["A"]?.maxX ?? .infinity))
    }

    @Test func cyclesDoNotHang() throws {
        let placement = MermaidLayout.layout(try #require(MermaidFlowchart.parse("graph TD\nA-->B\nB-->C\nC-->A")))
        #expect(placement.frames.count == 3)
        #expect(placement.frames.values.allSatisfy { $0.minX.isFinite && $0.minY.isFinite })
        #expect(Set(placement.frames.values.map(\.minY)).count == 3)
    }
}
