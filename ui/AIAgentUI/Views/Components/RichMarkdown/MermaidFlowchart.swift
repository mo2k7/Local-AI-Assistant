//
//  MermaidFlowchart.swift
//  AIAgentUI
//
//  Mermaid flowcharts drawn natively (no JS, no web view): `graph` / `flowchart` with the
//  common node shapes, solid / dotted / thick edges and labels, laid out in layers. Anything
//  else returns nil, and the block shows as code.
//

import SwiftUI

struct MermaidGraph: Equatable, Sendable {
    enum Direction: Equatable, Sendable { case topDown, bottomUp, leftRight, rightLeft }
    enum Shape: Equatable, Sendable { case rect, round, diamond, circle }
    enum EdgeStyle: Equatable, Sendable { case solid, dotted, thick }

    struct Node: Equatable, Sendable { let id: String; var label: String; var shape: Shape }
    struct Edge: Equatable, Sendable {
        let from: String
        let to: String
        let label: String?
        let style: EdgeStyle
        let arrow: Bool
    }

    var direction: Direction
    var nodes: [Node]
    var edges: [Edge]

    /// What VoiceOver reads: each edge as "A to B (label)"; a state diagram's ends as words.
    var summary: String {
        func name(_ id: String) -> String {
            if id == MermaidStateDiagram.startID { return "start" }
            if id == MermaidStateDiagram.endID { return "end" }
            return nodes.first { $0.id == id }?.label ?? id
        }
        return "Diagram: " + edges.map { edge in
            "\(name(edge.from)) to \(name(edge.to))" + (edge.label.map { " (\($0))" } ?? "")
        }.joined(separator: ", ")
    }
}

enum MermaidFlowchart {
    static func parse(_ source: String) -> MermaidGraph? {
        let statements = source.components(separatedBy: CharacterSet(charactersIn: "\n;"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("%%") }
        guard let header = statements.first else { return nil }
        let words = header.split(separator: " ").map(String.init)
        guard let kind = words.first, kind == "graph" || kind == "flowchart" else { return nil }
        let direction: MermaidGraph.Direction
        switch words.dropFirst().first?.uppercased() {
        case nil, "TD", "TB": direction = .topDown
        case "BT": direction = .bottomUp
        case "LR": direction = .leftRight
        case "RL": direction = .rightLeft
        default: return nil
        }
        var graph = MermaidGraph(direction: direction, nodes: [], edges: [])
        let skipped = ["classDef", "class ", "style ", "click ", "linkStyle", "subgraph", "direction "]
        for statement in statements.dropFirst() {
            if statement == "end" || skipped.contains(where: statement.hasPrefix) { continue }
            guard Statement.parse(statement, into: &graph) else { return nil }
        }
        return graph.nodes.isEmpty ? nil : graph
    }

    private struct Statement {
        var chars: [Character]
        var i = 0

        static func parse(_ text: String, into graph: inout MermaidGraph) -> Bool {
            var s = Statement(chars: Array(text))
            guard var previous = s.node(into: &graph) else { return false }
            while true {
                s.skipSpaces()
                if s.i >= s.chars.count { return true }
                guard let edge = s.edge() else { return false }
                s.skipSpaces()
                guard let next = s.node(into: &graph) else { return false }
                graph.edges.append(MermaidGraph.Edge(from: previous, to: next, label: edge.label,
                                                     style: edge.style, arrow: edge.arrow))
                previous = next
            }
        }

        mutating func skipSpaces() { while i < chars.count, chars[i] == " " { i += 1 } }

        func starts(_ text: String) -> Bool {
            let t = Array(text)
            return i + t.count <= chars.count && Array(chars[i..<(i + t.count)]) == t
        }

        mutating func node(into graph: inout MermaidGraph) -> String? {
            skipSpaces()
            var id = ""
            while i < chars.count, chars[i].isLetter || chars[i].isNumber || chars[i] == "_" { id.append(chars[i]); i += 1 }
            guard !id.isEmpty else { return nil }
            var shape: MermaidGraph.Shape?
            var label: String?
            for (open, close, kind) in [("((", "))", MermaidGraph.Shape.circle), ("(", ")", .round),
                                        ("[", "]", .rect), ("{", "}", .diamond)] where starts(open) {
                i += open.count
                var text = ""
                while i < chars.count, !starts(close) { text.append(chars[i]); i += 1 }
                guard i < chars.count else { return nil }
                i += close.count
                shape = kind
                label = text.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                break
            }
            if let index = graph.nodes.firstIndex(where: { $0.id == id }) {
                if let shape, let label { graph.nodes[index].shape = shape; graph.nodes[index].label = label }
            } else {
                graph.nodes.append(MermaidGraph.Node(id: id, label: label ?? id, shape: shape ?? .rect))
            }
            return id
        }

        mutating func edge() -> (label: String?, style: MermaidGraph.EdgeStyle, arrow: Bool)? {
            let forms: [(String, MermaidGraph.EdgeStyle, Bool)] = [
                ("-.->", .dotted, true), ("-.-", .dotted, false), ("-->", .solid, true),
                ("---", .solid, false), ("==>", .thick, true), ("===", .thick, false)]
            for (mark, style, arrow) in forms where starts(mark) {
                i += mark.count
                var label: String?
                if i < chars.count, chars[i] == "|" {
                    i += 1
                    var text = ""
                    while i < chars.count, chars[i] != "|" { text.append(chars[i]); i += 1 }
                    guard i < chars.count else { return nil }
                    i += 1
                    label = text.trimmingCharacters(in: .whitespaces)
                }
                return (label, style, arrow)
            }
            // `-- text -->`, `== text ==>`, `-. text .->`
            for (open, close, style) in [("-- ", "-->", MermaidGraph.EdgeStyle.solid), ("== ", "==>", .thick),
                                         ("-. ", ".->", .dotted)] where starts(open) {
                i += open.count
                var text = ""
                while i < chars.count, !starts(close) { text.append(chars[i]); i += 1 }
                guard i < chars.count else { return nil }
                i += close.count
                return (text.trimmingCharacters(in: .whitespaces), style, true)
            }
            return nil
        }
    }
}

// MARK: - Layout

struct MermaidPlacement: Sendable {
    var frames: [String: CGRect]
    var size: CGSize
}

enum MermaidLayout {
    static let nodeHeight: CGFloat = 34
    static let mainGap: CGFloat = 40
    static let crossGap: CGFloat = 24

    static func width(of node: MermaidGraph.Node) -> CGFloat {
        min(220, max(56, CGFloat(node.label.count) * 7 + 28)) + (node.shape == .diamond ? 24 : 0)
    }

    static func layout(_ graph: MermaidGraph) -> MermaidPlacement {
        let ids = graph.nodes.map(\.id)
        let forward = forwardEdges(graph)
        // Longest-path layers over the edges that don't close a cycle.
        var layer = Dictionary(uniqueKeysWithValues: ids.map { ($0, 0) })
        for _ in ids {
            var changed = false
            for (from, to) in forward where layer[to, default: 0] < layer[from, default: 0] + 1 {
                layer[to] = layer[from, default: 0] + 1
                changed = true
            }
            if !changed { break }
        }
        let depth = (layer.values.max() ?? 0) + 1
        var rows: [[String]] = Array(repeating: [], count: depth)
        for id in ids { rows[layer[id, default: 0]].append(id) }
        // Two barycenter sweeps to cut crossings.
        for sweep in 0..<2 {
            let order = sweep == 0 ? Array(1..<max(depth, 1)) : Array((0..<max(depth - 1, 0)).reversed())
            for k in order {
                let neighborRow = sweep == 0 ? rows[k - 1] : rows[k + 1]
                let position = Dictionary(uniqueKeysWithValues: neighborRow.enumerated().map { ($1, Double($0)) })
                rows[k].sort { lhs, rhs in
                    center(lhs, sweep == 0, forward, position) < center(rhs, sweep == 0, forward, position)
                }
            }
        }
        let widths = Dictionary(uniqueKeysWithValues: graph.nodes.map { ($0.id, width(of: $0)) })
        let vertical = graph.direction == .topDown || graph.direction == .bottomUp
        var frames: [String: CGRect] = [:]
        if vertical {
            let rowWidths = rows.map { row in row.reduce(0) { $0 + widths[$1, default: 56] } + CGFloat(max(0, row.count - 1)) * crossGap }
            let total = rowWidths.max() ?? 0
            for (k, row) in rows.enumerated() {
                var x = (total - rowWidths[k]) / 2
                let y = CGFloat(k) * (nodeHeight + mainGap)
                for id in row {
                    frames[id] = CGRect(x: x, y: y, width: widths[id, default: 56], height: nodeHeight)
                    x += widths[id, default: 56] + crossGap
                }
            }
        } else {
            let columnWidths = rows.map { row in row.map { widths[$0, default: 56] }.max() ?? 56 }
            let tallest = rows.map(\.count).max() ?? 1
            var x: CGFloat = 0
            for (k, row) in rows.enumerated() {
                let offset = CGFloat(tallest - row.count) * (nodeHeight + crossGap) / 2
                for (index, id) in row.enumerated() {
                    let w = widths[id, default: 56]
                    frames[id] = CGRect(x: x + (columnWidths[k] - w) / 2,
                                        y: offset + CGFloat(index) * (nodeHeight + crossGap), width: w, height: nodeHeight)
                }
                x += columnWidths[k] + mainGap
            }
        }
        let size = CGSize(width: frames.values.map(\.maxX).max() ?? 0, height: frames.values.map(\.maxY).max() ?? 0)
        if graph.direction == .bottomUp || graph.direction == .rightLeft {
            for (id, frame) in frames {
                frames[id] = vertical
                    ? CGRect(x: frame.minX, y: size.height - frame.maxY, width: frame.width, height: frame.height)
                    : CGRect(x: size.width - frame.maxX, y: frame.minY, width: frame.width, height: frame.height)
            }
        }
        return MermaidPlacement(frames: frames, size: size)
    }

    /// Edges in graph order, minus those that point back up a depth-first path (cycles).
    private static func forwardEdges(_ graph: MermaidGraph) -> [(String, String)] {
        var state: [String: Int] = [:]  // 1 = on the path, 2 = done
        var back = Set<Int>()
        let outgoing = Dictionary(grouping: graph.edges.enumerated(), by: { $0.element.from })
        func visit(_ id: String) {
            state[id] = 1
            for (index, edge) in outgoing[id] ?? [] {
                switch state[edge.to] {
                case 1: back.insert(index)
                case nil: visit(edge.to)
                default: break
                }
            }
            state[id] = 2
        }
        for node in graph.nodes where state[node.id] == nil { visit(node.id) }
        return graph.edges.enumerated().filter { !back.contains($0.offset) }.map { ($0.element.from, $0.element.to) }
    }

    private static func center(_ id: String, _ downward: Bool, _ edges: [(String, String)],
                               _ position: [String: Double]) -> Double {
        let neighbors = edges.compactMap { downward ? ($0.1 == id ? $0.0 : nil) : ($0.0 == id ? $0.1 : nil) }
            .compactMap { position[$0] }
        return neighbors.isEmpty ? .infinity : neighbors.reduce(0, +) / Double(neighbors.count)
    }
}

// MARK: - View

struct MermaidView: View {
    let graph: MermaidGraph
    /// False for Copy as Image: ImageRenderer can't draw an AppKit scroll view.
    var scrolls = true
    private let placement: MermaidPlacement

    init(graph: MermaidGraph, scrolls: Bool = true) {
        self.graph = graph
        self.scrolls = scrolls
        self.placement = MermaidLayout.layout(graph)
    }

    var body: some View {
        Group {
            if scrolls {
                ScrollView(.horizontal, showsIndicators: false) { drawing }
            } else {
                drawing
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: graph.summary))
    }

    private var drawing: some View {
        ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                for edge in graph.edges {
                    guard let from = placement.frames[edge.from], let to = placement.frames[edge.to] else { continue }
                    draw(edge, from: from, to: to, in: &context)
                }
            }
            ForEach(graph.nodes, id: \.id) { node in
                if let frame = placement.frames[node.id] { nodeView(node).frame(width: frame.width, height: frame.height)
                    .position(x: frame.midX, y: frame.midY) }
            }
            ForEach(Array(graph.edges.enumerated()), id: \.offset) { _, edge in
                if let label = edge.label, !label.isEmpty,
                   let from = placement.frames[edge.from], let to = placement.frames[edge.to] {
                    Text(verbatim: label).font(Theme.Fonts.caption).foregroundStyle(Theme.fg2)
                        .padding(.horizontal, Theme.Spacing.xs)
                        .background(Theme.panelBackground)
                        .position(x: (from.midX + to.midX) / 2, y: (from.midY + to.midY) / 2)
                }
            }
        }
        .frame(width: placement.size.width, height: placement.size.height)
        .padding(Theme.Spacing.s)
    }

    @ViewBuilder private func nodeView(_ node: MermaidGraph.Node) -> some View {
        let label = Text(verbatim: node.label).font(Theme.Fonts.secondaryBody).foregroundStyle(Theme.fg1)
            .lineLimit(2).multilineTextAlignment(.center).padding(.horizontal, Theme.Spacing.xs)
        switch node.shape {
        case .rect:
            label.frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.fg3))
        case .round:
            label.frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.cardBackground, in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.fg3))
        case .circle:
            label.frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.cardBackground, in: Ellipse())
                .overlay(Ellipse().strokeBorder(Theme.fg3))
        case .diamond:
            label.frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.cardBackground, in: DiamondShape())
                .overlay(DiamondShape().stroke(Theme.fg3))
        }
    }

    private func draw(_ edge: MermaidGraph.Edge, from: CGRect, to: CGRect, in context: inout GraphicsContext) {
        let vertical = graph.direction == .topDown || graph.direction == .bottomUp
        let start = vertical ? CGPoint(x: from.midX, y: to.midY >= from.midY ? from.maxY : from.minY)
                             : CGPoint(x: to.midX >= from.midX ? from.maxX : from.minX, y: from.midY)
        let end = vertical ? CGPoint(x: to.midX, y: to.midY >= from.midY ? to.minY : to.maxY)
                           : CGPoint(x: to.midX >= from.midX ? to.minX : to.maxX, y: to.midY)
        var line = Path()
        line.move(to: start)
        line.addLine(to: end)
        let stroke = StrokeStyle(lineWidth: edge.style == .thick ? 2.5 : 1.2,
                                 dash: edge.style == .dotted ? [4, 3] : [])
        context.stroke(line, with: .color(Theme.fg2), style: stroke)
        guard edge.arrow else { return }
        let angle = atan2(end.y - start.y, end.x - start.x)
        var head = Path()
        head.move(to: end)
        head.addLine(to: CGPoint(x: end.x - 8 * cos(angle - .pi / 7), y: end.y - 8 * sin(angle - .pi / 7)))
        head.addLine(to: CGPoint(x: end.x - 8 * cos(angle + .pi / 7), y: end.y - 8 * sin(angle + .pi / 7)))
        head.closeSubpath()
        context.fill(head, with: .color(Theme.fg2))
    }
}

private struct DiamondShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
        path.closeSubpath()
        return path
    }
}
