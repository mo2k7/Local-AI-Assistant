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
    /// `box`: a class or an entity (its name, then a line per member or attribute).
    enum Shape: Equatable, Sendable { case rect, round, diamond, circle, box }
    enum EdgeStyle: Equatable, Sendable { case solid, dotted, thick }
    /// What an edge's end shows: an arrowhead, a hollow triangle (inherits, implements), a
    /// filled diamond (is made of) or a hollow one (has).
    enum EdgeMark: Equatable, Sendable { case none, arrow, triangle, diamond, hollowDiamond }
    enum Kind: Equatable, Sendable { case flowchart, classes, entities }

    struct Node: Equatable, Sendable {
        let id: String
        var label: String
        var shape: Shape
        var details: [String] = []
    }

    struct Edge: Equatable, Sendable {
        let from: String
        let to: String
        let label: String?
        let style: EdgeStyle
        let arrow: Bool
        var fromMark: EdgeMark = .none
        /// A glyph at `to` other than the plain arrowhead `arrow` draws.
        var toGlyph: EdgeMark = .none
        /// Small text by each end (a class's or an entity's cardinality).
        var fromText: String?
        var toText: String?
        /// What VoiceOver says between the ends ("inherits from"); nil reads "to".
        var relation: String?
        /// What VoiceOver says after them, in place of the label (an entity's cardinality).
        var spokenNote: String?

        var toMark: EdgeMark { toGlyph != .none ? toGlyph : (arrow ? .arrow : .none) }
    }

    var direction: Direction
    var nodes: [Node]
    var edges: [Edge]
    var kind: Kind = .flowchart

    /// What VoiceOver reads: each edge as "A to B (label)", or with its relation ("B inherits
    /// from A"); a state diagram's ends as words.
    var summary: String {
        func name(_ id: String) -> String {
            if id == MermaidStateDiagram.startID { return "start" }
            if id == MermaidStateDiagram.endID { return "end" }
            if kind == .classes { return id }  // "Duck", not "Duck<T>": the generic reads badly aloud
            return nodes.first { $0.id == id }?.label ?? id
        }
        let prefix: String
        switch kind {
        case .flowchart: prefix = "Diagram: "
        case .classes: prefix = "Class diagram: "
        case .entities: prefix = "Entity diagram: "
        }
        return prefix + edges.map { edge in
            "\(name(edge.from)) \(edge.relation ?? "to") \(name(edge.to))"
                + ((edge.spokenNote ?? edge.label).map { " (\($0))" } ?? "")
        }.joined(separator: ", ")
    }
}

enum MermaidFlowchart {
    /// `TD`/`TB`, `BT`, `LR`, `RL` (any case); nil for anything else.
    static func direction(_ token: String) -> MermaidGraph.Direction? {
        switch token.trimmingCharacters(in: .whitespaces).uppercased() {
        case "TD", "TB": return .topDown
        case "BT": return .bottomUp
        case "LR": return .leftRight
        case "RL": return .rightLeft
        default: return nil
        }
    }

    static func parse(_ source: String) -> MermaidGraph? {
        let statements = source.components(separatedBy: CharacterSet(charactersIn: "\n;"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("%%") }
        guard let header = statements.first else { return nil }
        let words = header.split(separator: " ").map(String.init)
        guard let kind = words.first, kind == "graph" || kind == "flowchart",
              let direction = direction(words.dropFirst().first ?? "TD") else { return nil }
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

    static let boxHeaderHeight: CGFloat = 28
    static let detailLineHeight: CGFloat = 16

    static func width(of node: MermaidGraph.Node) -> CGFloat {
        if node.shape == .box {
            let longest = ([node.label] + node.details).map(\.count).max() ?? 0
            return min(260, max(80, CGFloat(longest) * 6.6 + 28))
        }
        return min(220, max(56, CGFloat(node.label.count) * 7 + 28)) + (node.shape == .diamond ? 24 : 0)
    }

    /// A box grows a line per member; every other shape is one line.
    static func height(of node: MermaidGraph.Node) -> CGFloat {
        node.details.isEmpty ? nodeHeight : boxHeaderHeight + CGFloat(node.details.count) * detailLineHeight + 8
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
        let heights = Dictionary(uniqueKeysWithValues: graph.nodes.map { ($0.id, height(of: $0)) })
        let vertical = graph.direction == .topDown || graph.direction == .bottomUp
        var frames: [String: CGRect] = [:]
        if vertical {
            let rowWidths = rows.map { row in row.reduce(0) { $0 + widths[$1, default: 56] } + CGFloat(max(0, row.count - 1)) * crossGap }
            let total = rowWidths.max() ?? 0
            var y: CGFloat = 0
            for (k, row) in rows.enumerated() {
                var x = (total - rowWidths[k]) / 2
                let rowHeight = row.map { heights[$0, default: nodeHeight] }.max() ?? nodeHeight
                for id in row {
                    let h = heights[id, default: nodeHeight]
                    frames[id] = CGRect(x: x, y: y + (rowHeight - h) / 2, width: widths[id, default: 56], height: h)
                    x += widths[id, default: 56] + crossGap
                }
                y += rowHeight + mainGap
            }
        } else {
            let columnWidths = rows.map { row in row.map { widths[$0, default: 56] }.max() ?? 56 }
            let columnHeights = rows.map { row in
                row.reduce(0) { $0 + heights[$1, default: nodeHeight] } + CGFloat(max(0, row.count - 1)) * crossGap
            }
            let tallest = columnHeights.max() ?? nodeHeight
            var x: CGFloat = 0
            for (k, row) in rows.enumerated() {
                var y = (tallest - columnHeights[k]) / 2
                for id in row {
                    let w = widths[id, default: 56], h = heights[id, default: nodeHeight]
                    frames[id] = CGRect(x: x + (columnWidths[k] - w) / 2, y: y, width: w, height: h)
                    y += h + crossGap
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
                if let from = placement.frames[edge.from], let to = placement.frames[edge.to] {
                    if let label = edge.label, !label.isEmpty {
                        Text(verbatim: label).font(Theme.Fonts.caption).foregroundStyle(Theme.fg2)
                            .padding(.horizontal, Theme.Spacing.xs)
                            .background(Theme.panelBackground)
                            .position(x: (from.midX + to.midX) / 2, y: (from.midY + to.midY) / 2)
                    }
                    let ends = endpoints(from: from, to: to)
                    if let text = edge.fromText { endText(text, near: ends.start, toward: ends.end) }
                    if let text = edge.toText { endText(text, near: ends.end, toward: ends.start) }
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
        case .box:
            VStack(spacing: 0) {
                Text(verbatim: node.label).font(Theme.Fonts.secondaryBody.weight(.semibold)).foregroundStyle(Theme.fg1)
                    .lineLimit(1).padding(.horizontal, Theme.Spacing.xs)
                    .frame(maxWidth: .infinity).frame(height: MermaidLayout.boxHeaderHeight)
                if !node.details.isEmpty {
                    Rectangle().fill(Theme.fg3).frame(height: 1)
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(node.details.enumerated()), id: \.offset) { _, line in
                            Text(verbatim: line).font(Theme.Fonts.caption).foregroundStyle(Theme.fg2).lineLimit(1)
                                .frame(height: MermaidLayout.detailLineHeight)
                        }
                    }
                    .padding(.horizontal, Theme.Spacing.s).padding(.vertical, 3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Spacer(minLength: 0)
            }
            .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.fg3))
        }
    }

    /// A cardinality by an edge's end, a little along the line and off to its side.
    private func endText(_ text: String, near point: CGPoint, toward other: CGPoint) -> some View {
        let angle = atan2(other.y - point.y, other.x - point.x)
        return Text(verbatim: text).font(Theme.Fonts.caption).foregroundStyle(Theme.fg3)
            .fixedSize()
            .position(x: point.x + 14 * cos(angle) + 9 * cos(angle - .pi / 2),
                      y: point.y + 14 * sin(angle) + 9 * sin(angle - .pi / 2))
    }

    private func endpoints(from: CGRect, to: CGRect) -> (start: CGPoint, end: CGPoint) {
        let vertical = graph.direction == .topDown || graph.direction == .bottomUp
        let start = vertical ? CGPoint(x: from.midX, y: to.midY >= from.midY ? from.maxY : from.minY)
                             : CGPoint(x: to.midX >= from.midX ? from.maxX : from.minX, y: from.midY)
        let end = vertical ? CGPoint(x: to.midX, y: to.midY >= from.midY ? to.minY : to.maxY)
                           : CGPoint(x: to.midX >= from.midX ? to.minX : to.maxX, y: to.midY)
        return (start, end)
    }

    /// `mark` at `tip`, pointing along `angle` (into the node it touches).
    private func draw(_ mark: MermaidGraph.EdgeMark, at tip: CGPoint, angle: CGFloat, in context: inout GraphicsContext) {
        func point(_ length: CGFloat, _ turn: CGFloat) -> CGPoint {
            CGPoint(x: tip.x - length * cos(angle + turn), y: tip.y - length * sin(angle + turn))
        }
        var shape = Path()
        switch mark {
        case .none:
            return
        case .arrow, .triangle:
            let size: CGFloat = mark == .arrow ? 8 : 11
            shape.move(to: tip)
            shape.addLine(to: point(size, -.pi / 7))
            shape.addLine(to: point(size, .pi / 7))
            shape.closeSubpath()
        case .diamond, .hollowDiamond:
            shape.move(to: tip)
            shape.addLine(to: point(8, -.pi / 6))
            shape.addLine(to: point(16 * cos(.pi / 6), 0))
            shape.addLine(to: point(8, .pi / 6))
            shape.closeSubpath()
        }
        let hollow = mark == .triangle || mark == .hollowDiamond
        context.fill(shape, with: .color(hollow ? Theme.panelBackground : Theme.fg2))
        if hollow { context.stroke(shape, with: .color(Theme.fg2), lineWidth: 1.2) }
    }

    private func draw(_ edge: MermaidGraph.Edge, from: CGRect, to: CGRect, in context: inout GraphicsContext) {
        let (start, end) = endpoints(from: from, to: to)
        var line = Path()
        line.move(to: start)
        line.addLine(to: end)
        let stroke = StrokeStyle(lineWidth: edge.style == .thick ? 2.5 : 1.2,
                                 dash: edge.style == .dotted ? [4, 3] : [])
        context.stroke(line, with: .color(Theme.fg2), style: stroke)
        let angle = atan2(end.y - start.y, end.x - start.x)
        draw(edge.toMark, at: end, angle: angle, in: &context)
        draw(edge.fromMark, at: start, angle: angle + .pi, in: &context)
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
