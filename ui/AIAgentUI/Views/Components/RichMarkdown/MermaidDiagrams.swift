//
//  MermaidDiagrams.swift
//  AIAgentUI
//
//  The Mermaid kinds drawn natively besides flowcharts (no JS, no web view): state diagrams
//  (laid out like a flowchart), sequence diagrams and pie charts. Anything else, or anything
//  these can't draw faithfully, returns nil and the block shows as code.
//

import Charts
import SwiftUI

enum MermaidDiagram: Equatable, Sendable {
    /// Flowcharts, state, class and entity-relationship diagrams: one native graph.
    case flowchart(MermaidGraph)
    case sequence(MermaidSequence)
    case pie(MermaidPie)
    case gantt(MermaidGantt)

    /// Diagram source is model text: past these limits it shows as code, so a huge diagram can't
    /// stall the main thread (the flowchart layout is about nodes² × edges) or stretch the canvas.
    static let maxSourceCharacters = 20_000
    static let maxNodes = 120
    static let maxEdges = 300
    static let maxParticipants = 24
    static let maxRows = 400
    static let maxLabelCharacters = 40
    static let maxTextCharacters = 120

    static func parse(_ source: String) -> MermaidDiagram? {
        guard source.count <= maxSourceCharacters else { return nil }
        if let graph = MermaidFlowchart.parse(source) ?? MermaidStateDiagram.parse(source)
            ?? MermaidClassDiagram.parse(source) ?? MermaidERDiagram.parse(source) {
            guard graph.nodes.count <= maxNodes, graph.edges.count <= maxEdges else { return nil }
            return .flowchart(graph)
        }
        if let sequence = MermaidSequence.parse(source) {
            guard sequence.participants.count <= maxParticipants, sequence.rows.count <= maxRows else { return nil }
            return .sequence(sequence)
        }
        if let pie = MermaidPie.parse(source) { return .pie(pie) }
        if let gantt = MermaidGantt.parse(source) { return .gantt(gantt) }
        return nil
    }

    /// `text` cut to `limit` characters with "…".
    static func shortened(_ text: String, _ limit: Int) -> String {
        text.count > limit ? String(text.prefix(limit)) + "\u{2026}" : text
    }

    /// Mermaid statements: one per line (or `;`), comments and blank lines dropped.
    static func statements(_ source: String) -> [String] {
        source.components(separatedBy: CharacterSet(charactersIn: "\n;"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("%%") }
    }
}

// MARK: - State diagrams

enum MermaidStateDiagram {
    static let startID = "[*]start"
    static let endID = "[*]end"

    /// `stateDiagram` / `stateDiagram-v2`: transitions with labels, `state "…" as X`, `X : text`.
    /// Composite states (`state X {`), forks and notes return nil (shown as code).
    static func parse(_ source: String) -> MermaidGraph? {
        let statements = MermaidDiagram.statements(source)
        guard let header = statements.first, header == "stateDiagram" || header == "stateDiagram-v2" else { return nil }
        var graph = MermaidGraph(direction: .topDown, nodes: [], edges: [])
        func node(_ raw: String, start: Bool) -> String? {
            let name = raw.trimmingCharacters(in: .whitespaces)
            if name == "[*]" {
                let id = start ? startID : endID
                if !graph.nodes.contains(where: { $0.id == id }) {
                    graph.nodes.append(.init(id: id, label: start ? "\u{25CF}" : "\u{25C9}", shape: .circle))
                }
                return id
            }
            guard !name.isEmpty, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { return nil }
            if !graph.nodes.contains(where: { $0.id == name }) {
                graph.nodes.append(.init(id: name, label: name, shape: .round))
            }
            return name
        }
        for statement in statements.dropFirst() {
            if statement.hasPrefix("direction ") || statement.hasPrefix("classDef ") || statement.hasPrefix("class ") {
                continue
            }
            if statement.hasPrefix("note ") || statement.hasSuffix("{") || statement == "}"
                || statement.contains("<<") || statement == "--" {
                return nil  // composites, forks, notes: not drawn faithfully here
            }
            if statement.hasPrefix("state ") {  // state "Long name" as X  /  state X
                let rest = statement.dropFirst(6).trimmingCharacters(in: .whitespaces)
                if rest.hasPrefix("\""), let close = rest.dropFirst().firstIndex(of: "\""),
                   let asRange = rest.range(of: " as ") {
                    let label = String(rest[rest.index(after: rest.startIndex)..<close])
                    guard let id = node(String(rest[asRange.upperBound...]), start: false) else { return nil }
                    if let index = graph.nodes.firstIndex(where: { $0.id == id }) {
                        graph.nodes[index].label = MermaidDiagram.shortened(label, MermaidDiagram.maxLabelCharacters)
                    }
                } else if node(rest, start: false) == nil {
                    return nil
                }
                continue
            }
            if let arrow = statement.range(of: "-->") {
                let left = String(statement[..<arrow.lowerBound])
                var right = String(statement[arrow.upperBound...])
                var label: String?
                if let colon = right.firstIndex(of: ":") {
                    label = right[right.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    right = String(right[..<colon])
                }
                guard let from = node(left, start: true), let to = node(right, start: false) else { return nil }
                graph.edges.append(.init(from: from, to: to, label: label?.isEmpty == false ? label : nil,
                                         style: .solid, arrow: true))
                continue
            }
            if let colon = statement.firstIndex(of: ":") {  // Idle : waits for a task
                guard let id = node(String(statement[..<colon]), start: false),
                      let index = graph.nodes.firstIndex(where: { $0.id == id }) else { return nil }
                let text = statement[statement.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if !text.isEmpty {
                    graph.nodes[index].label = MermaidDiagram.shortened(
                        graph.nodes[index].label + " \u{2014} " + text, MermaidDiagram.maxTextCharacters)
                }
                continue
            }
            if node(statement, start: false) == nil { return nil }
        }
        return graph.nodes.isEmpty ? nil : graph
    }
}

// MARK: - Sequence diagrams

struct MermaidSequence: Equatable, Sendable {
    struct Participant: Equatable, Sendable {
        let id: String
        var label: String
        var isActor: Bool
    }

    enum Row: Equatable, Sendable {
        case message(from: Int, to: Int, text: String, dashed: Bool, head: Head)
        /// A note over participants `first...last` (the same index: beside one).
        case note(first: Int, last: Int, text: String)
        /// `loop`, `alt`, `else`, `opt`, `par`, `and`, `critical`, `break`: a caption row.
        case section(String)
    }

    enum Head: Equatable, Sendable { case none, arrow, cross, open }

    var participants: [Participant]
    var rows: [Row]
    var autonumber: Bool

    static let sectionWords = ["loop", "alt", "else", "opt", "par", "and", "critical", "break", "rect"]

    static func parse(_ source: String) -> MermaidSequence? {
        let statements = MermaidDiagram.statements(source)
        guard statements.first == "sequenceDiagram" else { return nil }
        var diagram = MermaidSequence(participants: [], rows: [], autonumber: false)
        func participant(_ raw: String, label: String? = nil, actor: Bool = false) -> Int? {
            let id = raw.trimmingCharacters(in: .whitespaces)
            guard !id.isEmpty, !id.contains(" ") || label != nil else { return nil }
            if let index = diagram.participants.firstIndex(where: { $0.id == id }) {
                if let label {
                    diagram.participants[index].label = MermaidDiagram.shortened(label, MermaidDiagram.maxLabelCharacters)
                }
                return index
            }
            diagram.participants.append(Participant(
                id: id, label: MermaidDiagram.shortened(label ?? id, MermaidDiagram.maxLabelCharacters), isActor: actor))
            return diagram.participants.count - 1
        }
        let arrows: [(String, Bool, Head)] = [("-->>", true, .arrow), ("->>", false, .arrow), ("--x", true, .cross),
                                               ("-x", false, .cross), ("--)", true, .open), ("-)", false, .open),
                                               ("-->", true, .none), ("->", false, .none)]
        for statement in statements.dropFirst() {
            let lower = statement.lowercased()
            if lower == "autonumber" { diagram.autonumber = true; continue }
            if lower == "end" || lower.hasPrefix("activate ") || lower.hasPrefix("deactivate ")
                || lower.hasPrefix("box") || lower.hasPrefix("create ") || lower.hasPrefix("destroy ") { continue }
            if let word = sectionWords.first(where: { lower == $0 || lower.hasPrefix($0 + " ") }) {
                if word != "rect" { diagram.rows.append(.section(statement)) }
                continue
            }
            for keyword in ["participant ", "actor "] where lower.hasPrefix(keyword) {
                let rest = String(statement.dropFirst(keyword.count))
                let parts = rest.components(separatedBy: " as ")
                guard participant(parts[0], label: parts.count > 1 ? parts[1...].joined(separator: " as ") : nil,
                                  actor: keyword == "actor ") != nil else { return nil }
            }
            if lower.hasPrefix("participant ") || lower.hasPrefix("actor ") { continue }
            if lower.hasPrefix("note ") {
                guard let colon = statement.firstIndex(of: ":") else { return nil }
                let place = statement[statement.index(statement.startIndex, offsetBy: 5)..<colon]
                    .trimmingCharacters(in: .whitespaces)
                let text = statement[statement.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                let placeLower = place.lowercased()
                var names: [String]
                if placeLower.hasPrefix("over ") {
                    names = place.dropFirst(5).components(separatedBy: ",")
                } else if placeLower.hasPrefix("right of ") || placeLower.hasPrefix("left of ") {
                    names = [String(place.drop(while: { $0 != "f" }).dropFirst())]
                } else {
                    return nil
                }
                let indices = names.compactMap { participant($0) }
                guard indices.count == names.count, let first = indices.min(), let last = indices.max() else { return nil }
                diagram.rows.append(.note(first: first, last: last,
                                          text: MermaidDiagram.shortened(text, MermaidDiagram.maxTextCharacters)))
                continue
            }
            guard let colon = statement.firstIndex(of: ":") else { return nil }
            let head = String(statement[..<colon])
            let text = statement[statement.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard let (mark, dashed, kind) = arrows.first(where: { head.contains($0.0) }),
                  let range = head.range(of: mark) else { return nil }
            let left = head[..<range.lowerBound]
            let right = head[range.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: "+- "))
            guard let from = participant(String(left)), let to = participant(right) else { return nil }
            diagram.rows.append(.message(from: from, to: to, text: MermaidDiagram.shortened(text, MermaidDiagram.maxTextCharacters),
                                         dashed: dashed, head: kind))
        }
        return diagram.participants.isEmpty ? nil : diagram
    }

    /// The words VoiceOver reads for the diagram.
    var summary: String {
        var number = 0
        let lines = rows.map { row -> String in
            switch row {
            case .message(let from, let to, let text, _, _):
                number += 1
                let prefix = autonumber ? "\(number). " : ""
                return "\(prefix)\(participants[from].label) to \(participants[to].label): \(text)"
            case .note(let first, _, let text): return "Note at \(participants[first].label): \(text)"
            case .section(let text): return text
            }
        }
        return (["Sequence diagram"] + lines).joined(separator: ". ")
    }
}

enum MermaidSequenceLayout {
    static let headHeight: CGFloat = 30
    static let rowHeight: CGFloat = 38
    static let minColumn: CGFloat = 96
    static let padding: CGFloat = 8

    /// Column centres (x) and the drawing's size.
    static func columns(_ diagram: MermaidSequence) -> (centers: [CGFloat], size: CGSize) {
        var x = padding
        var centers: [CGFloat] = []
        for participant in diagram.participants {
            let width = max(minColumn, CGFloat(participant.label.count) * 7.5 + 24)
            centers.append(x + width / 2)
            x += width + 16
        }
        let height = headHeight * 2 + CGFloat(diagram.rows.count) * rowHeight + padding * 2
        return (centers, CGSize(width: x - 16 + padding + 40, height: height))  // room for self-messages
    }
}

struct MermaidSequenceView: View {
    let diagram: MermaidSequence
    /// False for Copy as Image: ImageRenderer can't draw an AppKit scroll view.
    var scrolls = true

    var body: some View {
        let layout = MermaidSequenceLayout.columns(diagram)
        Group {
            if scrolls {
                ScrollView(.horizontal, showsIndicators: false) { drawing(layout) }
            } else {
                drawing(layout)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: diagram.summary))
    }

    private func drawing(_ layout: (centers: [CGFloat], size: CGSize)) -> some View {
        ZStack(alignment: .topLeading) {
            Canvas { context, _ in draw(in: &context, centers: layout.centers, size: layout.size) }
            ForEach(Array(diagram.participants.enumerated()), id: \.offset) { index, participant in
                head(participant, at: layout.centers[index], y: MermaidSequenceLayout.padding)
                head(participant, at: layout.centers[index],
                     y: layout.size.height - MermaidSequenceLayout.padding - MermaidSequenceLayout.headHeight)
            }
            ForEach(Array(diagram.rows.enumerated()), id: \.offset) { index, row in
                label(row, index: index, centers: layout.centers, width: layout.size.width)
            }
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
    }

    private func rowY(_ index: Int) -> CGFloat {
        MermaidSequenceLayout.padding + MermaidSequenceLayout.headHeight + CGFloat(index) * MermaidSequenceLayout.rowHeight
            + MermaidSequenceLayout.rowHeight * 0.72
    }

    /// A participant's box; an actor (a person) is a capsule.
    private func head(_ participant: MermaidSequence.Participant, at x: CGFloat, y: CGFloat) -> some View {
        let radius: CGFloat = participant.isActor ? MermaidSequenceLayout.headHeight / 2 : 6
        return Text(verbatim: participant.label).font(Theme.Fonts.secondaryBody).lineLimit(1)
            .foregroundStyle(Theme.fg1)
            .padding(.horizontal, 10)
            .frame(height: MermaidSequenceLayout.headHeight)
            .background(RoundedRectangle(cornerRadius: radius).fill(Theme.inputBackground))
            .overlay(RoundedRectangle(cornerRadius: radius).stroke(Theme.fg3.opacity(0.6), lineWidth: 1))
            .fixedSize()
            .position(x: x, y: y + MermaidSequenceLayout.headHeight / 2)
    }

    @ViewBuilder
    private func label(_ row: MermaidSequence.Row, index: Int, centers: [CGFloat], width: CGFloat) -> some View {
        let y = rowY(index)
        switch row {
        case .message(let from, let to, let text, _, _):
            let number = diagram.autonumber ? messageNumber(at: index).map { "\($0). " } ?? "" : ""
            let mid = from == to ? centers[from] + 34 : (centers[from] + centers[to]) / 2
            Text(verbatim: number + text).font(Theme.Fonts.caption).foregroundStyle(Theme.fg2).lineLimit(1)
                .fixedSize().position(x: mid, y: y - 11)
        case .note(let first, let last, let text):
            let left = centers[first] - 44, right = centers[last] + 44
            Text(verbatim: text).font(Theme.Fonts.caption).foregroundStyle(Theme.fg1).lineLimit(2)
                .padding(.horizontal, 6).padding(.vertical, 3)
                .frame(width: max(88, right - left))
                .background(RoundedRectangle(cornerRadius: 4).fill(Theme.warning.opacity(0.18)))
                .position(x: (left + right) / 2, y: y - 6)
        case .section(let text):
            Text(verbatim: text).font(Theme.Fonts.capsLabel).foregroundStyle(Theme.fg2).lineLimit(1)
                .fixedSize().position(x: MermaidSequenceLayout.padding + 4, y: y - 6)
                .offset(x: CGFloat(text.count) * 3)
        }
    }

    private func messageNumber(at index: Int) -> Int? {
        var number = 0
        for (i, row) in diagram.rows.enumerated() {
            if case .message = row { number += 1 }
            if i == index { return number }
        }
        return nil
    }

    private func draw(in context: inout GraphicsContext, centers: [CGFloat], size: CGSize) {
        let top = MermaidSequenceLayout.padding + MermaidSequenceLayout.headHeight
        let bottom = size.height - MermaidSequenceLayout.padding - MermaidSequenceLayout.headHeight
        for x in centers {  // lifelines
            var line = Path()
            line.move(to: CGPoint(x: x, y: top))
            line.addLine(to: CGPoint(x: x, y: bottom))
            context.stroke(line, with: .color(Theme.fg3), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        }
        for (index, row) in diagram.rows.enumerated() {
            let y = rowY(index)
            switch row {
            case .message(let from, let to, _, let dashed, let head):
                let style = StrokeStyle(lineWidth: 1.4, dash: dashed ? [5, 3] : [])
                var path = Path()
                let start = CGPoint(x: centers[from], y: y)
                let end: CGPoint
                if from == to {  // a message to itself: a small loop to the right
                    end = CGPoint(x: centers[from], y: y + 10)
                    path.move(to: start)
                    path.addLine(to: CGPoint(x: start.x + 30, y: y))
                    path.addLine(to: CGPoint(x: start.x + 30, y: end.y))
                    path.addLine(to: end)
                } else {
                    end = CGPoint(x: centers[to], y: y)
                    path.move(to: start)
                    path.addLine(to: end)
                }
                context.stroke(path, with: .color(Theme.fg1), style: style)
                drawHead(head, at: end, pointingLeft: from == to || centers[to] < centers[from], in: &context)
            case .section:
                var rule = Path()
                rule.move(to: CGPoint(x: MermaidSequenceLayout.padding, y: y + 4))
                rule.addLine(to: CGPoint(x: size.width - MermaidSequenceLayout.padding, y: y + 4))
                context.stroke(rule, with: .color(Theme.fg3.opacity(0.5)), lineWidth: 0.5)
            case .note:
                break
            }
        }
    }

    private func drawHead(_ head: MermaidSequence.Head, at point: CGPoint, pointingLeft: Bool,
                          in context: inout GraphicsContext) {
        let dx: CGFloat = pointingLeft ? 8 : -8
        switch head {
        case .none:
            return
        case .arrow:
            var tip = Path()
            tip.move(to: point)
            tip.addLine(to: CGPoint(x: point.x + dx, y: point.y - 4))
            tip.addLine(to: CGPoint(x: point.x + dx, y: point.y + 4))
            tip.closeSubpath()
            context.fill(tip, with: .color(Theme.fg1))
        case .open:
            var tip = Path()
            tip.move(to: CGPoint(x: point.x + dx, y: point.y - 4))
            tip.addLine(to: point)
            tip.addLine(to: CGPoint(x: point.x + dx, y: point.y + 4))
            context.stroke(tip, with: .color(Theme.fg1), lineWidth: 1.4)
        case .cross:
            var cross = Path()
            cross.move(to: CGPoint(x: point.x - 4, y: point.y - 4))
            cross.addLine(to: CGPoint(x: point.x + 4, y: point.y + 4))
            cross.move(to: CGPoint(x: point.x - 4, y: point.y + 4))
            cross.addLine(to: CGPoint(x: point.x + 4, y: point.y - 4))
            context.stroke(cross, with: .color(Theme.fg1), lineWidth: 1.4)
        }
    }
}

// MARK: - Pie charts

struct MermaidPie: Equatable, Sendable {
    struct Slice: Equatable, Sendable {
        let label: String
        let value: Double
    }

    var title: String?
    var slices: [Slice]
    var showData: Bool

    /// Model text past these limits shows as code: sums stay finite, the legend readable.
    static let maxSlices = 64
    static let maxValue: Double = 1e15

    /// `pie [showData] [title …]` then `"Label" : value` lines (positive numbers).
    static func parse(_ source: String) -> MermaidPie? {
        let statements = MermaidDiagram.statements(source)
        guard let header = statements.first, header == "pie" || header.hasPrefix("pie ") else { return nil }
        var pie = MermaidPie(title: nil, slices: [], showData: false)
        var headerWords = header.dropFirst(3).trimmingCharacters(in: .whitespaces)
        if headerWords.hasPrefix("showData") { pie.showData = true; headerWords = headerWords.dropFirst(8).trimmingCharacters(in: .whitespaces) }
        if headerWords.hasPrefix("title ") { pie.title = String(headerWords.dropFirst(6)) }
        for statement in statements.dropFirst() {
            if statement == "showData" { pie.showData = true; continue }
            if statement.hasPrefix("title ") { pie.title = String(statement.dropFirst(6)); continue }
            guard statement.hasPrefix("\""), let close = statement.dropFirst().firstIndex(of: "\""),
                  let colon = statement[close...].firstIndex(of: ":"),
                  let value = Double(statement[statement.index(after: colon)...].trimmingCharacters(in: .whitespaces)),
                  value.isFinite, value > 0, value <= maxValue, pie.slices.count < maxSlices else { return nil }
            let label = String(statement[statement.index(after: statement.startIndex)..<close])
            pie.slices.append(Slice(label: MermaidDiagram.shortened(label, MermaidDiagram.maxLabelCharacters), value: value))
        }
        return pie.slices.isEmpty ? nil : pie
    }

    /// Whole percentages that add up to 100 (largest remainder).
    var percentages: [Int] {
        let total = slices.reduce(0) { $0 + $1.value }
        // Shares first (never overflows); a sum that isn't finite gives zeros, never a trap.
        let exact = slices.map { $0.value / total * 100 }
        guard total.isFinite, total > 0, exact.allSatisfy({ $0.isFinite && $0 >= 0 }) else {
            return slices.map { _ in 0 }
        }
        var whole = exact.map { Int($0.rounded(.down)) }
        // Largest remainder first; a tie goes to the bigger slice, then the earlier one.
        let order = exact.indices.sorted { a, b in
            let ra = exact[a] - Double(whole[a]), rb = exact[b] - Double(whole[b])
            if abs(ra - rb) > 1e-9 { return ra > rb }
            if slices[a].value != slices[b].value { return slices[a].value > slices[b].value }
            return a < b
        }
        for index in order.prefix(max(0, 100 - whole.reduce(0, +))) { whole[index] += 1 }
        return whole
    }

    var summary: String {
        let parts = zip(slices, percentages).map { slice, percent in
            "\(slice.label) \(Self.number(slice.value)) (\(percent)%)"
        }
        return ([title.map { "Pie chart: \($0)" } ?? "Pie chart"] + parts).joined(separator: ". ")
    }

    static func number(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value)) : String(format: "%.2f", value)
    }
}

struct MermaidPieView: View {
    let pie: MermaidPie
    /// Theme colors only, in turn.
    static let palette: [Color] = [Theme.accent, Theme.success, Theme.warning, Theme.info, Theme.danger,
                                   Theme.statusToolCall, Theme.fg2]

    var body: some View {
        let percentages = pie.percentages
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            if let title = pie.title {
                Text(verbatim: title).font(Theme.Fonts.rowTitle).foregroundStyle(Theme.fg1)
            }
            HStack(alignment: .center, spacing: Theme.Spacing.l) {
                Chart(Array(pie.slices.enumerated()), id: \.offset) { index, slice in
                    SectorMark(angle: .value("Value", slice.value), innerRadius: .ratio(0.45), angularInset: 1)
                        .foregroundStyle(Self.palette[index % Self.palette.count])
                }
                .chartLegend(.hidden)
                .frame(width: 140, height: 140)
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    ForEach(Array(pie.slices.enumerated()), id: \.offset) { index, slice in
                        HStack(spacing: Theme.Spacing.xs) {
                            Circle().fill(Self.palette[index % Self.palette.count]).frame(width: 8, height: 8)
                            Text(verbatim: slice.label).font(Theme.Fonts.secondaryBody).foregroundStyle(Theme.fg1)
                            Text(verbatim: pie.showData ? "\(MermaidPie.number(slice.value)) · \(percentages[index])%"
                                                        : "\(percentages[index])%")
                                .font(Theme.Fonts.caption).foregroundStyle(Theme.fg2)
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: pie.summary))
    }
}
