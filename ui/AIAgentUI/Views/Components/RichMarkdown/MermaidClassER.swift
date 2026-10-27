//
//  MermaidClassER.swift
//  AIAgentUI
//
//  Mermaid class diagrams and entity-relationship diagrams, parsed into the native graph
//  (boxes with their members or attributes, relations with their glyphs and cardinalities).
//  Diagram source is model text: a line that would be live (`click`, `link`, `callback`) or
//  that this can't draw faithfully makes the whole diagram show as code.
//

import Foundation

enum MermaidClassDiagram {
    /// Members shown per class; past this a last line says how many more.
    static let maxMembers = 12

    /// A relation's token, its glyphs and what it says, written as `A <token> B`.
    private struct Relation {
        let token: String
        /// The edge runs B → A (the arrow points left in the source).
        let reversed: Bool
        let fromMark: MermaidGraph.EdgeMark
        let toGlyph: MermaidGraph.EdgeMark
        let arrow: Bool
        let dotted: Bool
        let spoken: String
    }

    // Longest tokens first, so `<|--` isn't read as `--`.
    private static let relations: [Relation] = [
        .init(token: "<|--", reversed: true, fromMark: .none, toGlyph: .triangle, arrow: false, dotted: false, spoken: "inherits from"),
        .init(token: "--|>", reversed: false, fromMark: .none, toGlyph: .triangle, arrow: false, dotted: false, spoken: "inherits from"),
        .init(token: "<|..", reversed: true, fromMark: .none, toGlyph: .triangle, arrow: false, dotted: true, spoken: "implements"),
        .init(token: "..|>", reversed: false, fromMark: .none, toGlyph: .triangle, arrow: false, dotted: true, spoken: "implements"),
        .init(token: "*--", reversed: false, fromMark: .diamond, toGlyph: .none, arrow: false, dotted: false, spoken: "is made of"),
        .init(token: "--*", reversed: true, fromMark: .diamond, toGlyph: .none, arrow: false, dotted: false, spoken: "is made of"),
        .init(token: "o--", reversed: false, fromMark: .hollowDiamond, toGlyph: .none, arrow: false, dotted: false, spoken: "has"),
        .init(token: "--o", reversed: true, fromMark: .hollowDiamond, toGlyph: .none, arrow: false, dotted: false, spoken: "has"),
        .init(token: "<--", reversed: true, fromMark: .none, toGlyph: .none, arrow: true, dotted: false, spoken: "links to"),
        .init(token: "-->", reversed: false, fromMark: .none, toGlyph: .none, arrow: true, dotted: false, spoken: "links to"),
        .init(token: "<..", reversed: true, fromMark: .none, toGlyph: .none, arrow: true, dotted: true, spoken: "depends on"),
        .init(token: "..>", reversed: false, fromMark: .none, toGlyph: .none, arrow: true, dotted: true, spoken: "depends on"),
        .init(token: "--", reversed: false, fromMark: .none, toGlyph: .none, arrow: false, dotted: false, spoken: "links to"),
        .init(token: "..", reversed: false, fromMark: .none, toGlyph: .none, arrow: false, dotted: true, spoken: "links to"),
    ]

    /// Lines that would be live or aren't drawn faithfully: the diagram shows as code.
    private static let refused = ["click ", "link ", "callback ", "note ", "note\t", "namespace "]
    /// Styling only: skipped.
    private static let ignored = ["classDef ", "style ", "cssClass "]

    static func parse(_ source: String) -> MermaidGraph? {
        let statements = MermaidDiagram.statements(source)
        guard let header = statements.first, header == "classDiagram" || header == "classDiagram-v2" else { return nil }
        var graph = MermaidGraph(direction: .topDown, nodes: [], edges: [], kind: .classes)
        var members: [String: [String]] = [:]
        var annotations: [String: [String]] = [:]
        var openClass: String?

        func node(_ raw: String) -> String? {
            var name = raw.trimmingCharacters(in: .whitespaces)
            if let styled = name.range(of: ":::") { name = String(name[..<styled.lowerBound]) }
            var label = name
            if let tilde = name.firstIndex(of: "~") {  // Duck~T~: a generic class
                let generic = name[name.index(after: tilde)...].replacingOccurrences(of: "~", with: "")
                name = String(name[..<tilde])
                label = name + "<" + generic + ">"
            }
            guard !name.isEmpty, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { return nil }
            if !graph.nodes.contains(where: { $0.id == name }) {
                graph.nodes.append(.init(id: name, label: MermaidDiagram.shortened(label, MermaidDiagram.maxLabelCharacters),
                                         shape: .box))
            }
            return name
        }

        for statement in statements.dropFirst() {
            if let owner = openClass {  // inside `class X { … }`
                if statement == "}" {
                    openClass = nil
                } else if statement.hasPrefix("<<"), statement.hasSuffix(">>") {
                    annotations[owner, default: []].append(annotation(statement))
                } else {
                    members[owner, default: []].append(MermaidDiagram.shortened(statement, MermaidDiagram.maxTextCharacters))
                }
                continue
            }
            if refused.contains(where: { statement.hasPrefix($0) }) || statement == "note" { return nil }
            if ignored.contains(where: { statement.hasPrefix($0) }) { continue }
            if statement.hasPrefix("direction ") {
                guard let direction = MermaidFlowchart.direction(String(statement.dropFirst(10))) else { return nil }
                graph.direction = direction
                continue
            }
            if statement.hasPrefix("<<") {  // <<interface>> Swimmer
                guard let close = statement.range(of: ">>"),
                      let id = node(String(statement[close.upperBound...])) else { return nil }
                annotations[id, default: []].append(annotation(String(statement[..<close.upperBound])))
                continue
            }
            if statement.hasPrefix("class ") {
                var rest = statement.dropFirst(6).trimmingCharacters(in: .whitespaces)
                let opens = rest.hasSuffix("{")
                if opens { rest = rest.dropLast().trimmingCharacters(in: .whitespaces) }
                guard let id = node(rest) else { return nil }
                if opens { openClass = id }
                continue
            }
            if let edge = relation(statement, node: node) {
                graph.edges.append(edge)
                continue
            }
            if let colon = statement.firstIndex(of: ":"), !statement.contains(":::") {  // Duck : +quack()
                guard let id = node(String(statement[..<colon])) else { return nil }
                let member = statement[statement.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if !member.isEmpty {
                    members[id, default: []].append(MermaidDiagram.shortened(member, MermaidDiagram.maxTextCharacters))
                }
                continue
            }
            if node(statement) == nil { return nil }  // a bare class name (or Duck:::style)
        }
        guard openClass == nil, !graph.nodes.isEmpty else { return nil }
        for index in graph.nodes.indices {
            let id = graph.nodes[index].id
            graph.nodes[index].details = capped(annotations[id, default: []] + members[id, default: []])
        }
        return graph
    }

    private static func annotation(_ text: String) -> String {
        let inner = text.dropFirst(2).dropLast(2).trimmingCharacters(in: .whitespaces)
        return "\u{00AB}" + MermaidDiagram.shortened(inner, MermaidDiagram.maxLabelCharacters) + "\u{00BB}"
    }

    static func capped(_ lines: [String]) -> [String] {
        guard lines.count > maxMembers else { return lines }
        return Array(lines.prefix(maxMembers)) + ["\u{2026}and \(lines.count - maxMembers) more"]
    }

    /// `A ["1"] <token> ["many"] B [: label]`, the token a word of its own; nil when the line
    /// isn't a relation.
    private static func relation(_ statement: String, node: (String) -> String?) -> MermaidGraph.Edge? {
        var body = statement
        var label: String?
        if let colon = body.range(of: " : ") ?? body.range(of: ":", options: .backwards), !body.contains(":::") {
            label = body[colon.upperBound...].trimmingCharacters(in: .whitespaces)
            body = String(body[..<colon.lowerBound])
        }
        let words = quotedWords(body)
        guard let at = words.firstIndex(where: { word in relations.contains { $0.token == word } }),
              let kind = relations.first(where: { $0.token == words[at] }) else { return nil }
        let left = Array(words[..<at]), right = Array(words[(at + 1)...])
        var leftText: String?, rightText: String?
        var leftName = left, rightName = right
        if let last = left.last, last.hasPrefix("\"") { leftText = unquoted(last); leftName = Array(left.dropLast()) }
        if let first = right.first, first.hasPrefix("\"") { rightText = unquoted(first); rightName = Array(right.dropFirst()) }
        guard leftName.count == 1, rightName.count == 1, let a = node(leftName[0]), let b = node(rightName[0]) else {
            return nil
        }
        if kind.reversed { swap(&leftText, &rightText) }  // the edge runs B → A
        return MermaidGraph.Edge(
            from: kind.reversed ? b : a, to: kind.reversed ? a : b,
            label: label?.isEmpty == false ? MermaidDiagram.shortened(label ?? "", MermaidDiagram.maxLabelCharacters) : nil,
            style: kind.dotted ? .dotted : .solid, arrow: kind.arrow, fromMark: kind.fromMark, toGlyph: kind.toGlyph,
            fromText: leftText, toText: rightText, relation: kind.spoken)
    }

    /// Words split on spaces, a "quoted text" kept as one word (quotes included).
    private static func quotedWords(_ text: String) -> [String] {
        var words: [String] = [], current = "", quoted = false
        for character in text {
            if character == "\"" { quoted.toggle() }
            if character == " " && !quoted {
                if !current.isEmpty { words.append(current) }
                current = ""
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { words.append(current) }
        return words
    }

    private static func unquoted(_ word: String) -> String? {
        let inner = word.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        return inner.isEmpty ? nil : MermaidDiagram.shortened(inner, 12)
    }
}

enum MermaidERDiagram {
    private static let left = ["||": ("1", "exactly one"), "|o": ("0..1", "zero or one"),
                               "}|": ("1..*", "one or more"), "}o": ("0..*", "zero or more")]
    private static let right = ["||": ("1", "exactly one"), "o|": ("0..1", "zero or one"),
                                "|{": ("1..*", "one or more"), "o{": ("0..*", "zero or more")]

    static func parse(_ source: String) -> MermaidGraph? {
        let statements = MermaidDiagram.statements(source)
        guard statements.first == "erDiagram" else { return nil }
        var graph = MermaidGraph(direction: .topDown, nodes: [], edges: [], kind: .entities)
        var attributes: [String: [String]] = [:]
        var openEntity: String?

        func node(_ raw: String) -> String? {
            let name = raw.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) else { return nil }
            if !graph.nodes.contains(where: { $0.id == name }) {
                graph.nodes.append(.init(id: name, label: MermaidDiagram.shortened(name, MermaidDiagram.maxLabelCharacters),
                                         shape: .box))
            }
            return name
        }

        for statement in statements.dropFirst() {
            if let owner = openEntity {
                if statement == "}" {
                    openEntity = nil
                } else {
                    guard let attribute = attribute(statement) else { return nil }
                    attributes[owner, default: []].append(attribute)
                }
                continue
            }
            if statement.hasPrefix("direction ") {
                guard let direction = MermaidFlowchart.direction(String(statement.dropFirst(10))) else { return nil }
                graph.direction = direction
                continue
            }
            if statement.hasSuffix("{") {
                guard let id = node(String(statement.dropLast())) else { return nil }
                openEntity = id
                continue
            }
            guard let colon = statement.firstIndex(of: ":") else {
                if node(statement) == nil { return nil }  // an entity on its own
                continue
            }
            let parts = statement[..<colon].split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            var label = statement[statement.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if label.count >= 2, label.hasPrefix("\""), label.hasSuffix("\"") { label = String(label.dropFirst().dropLast()) }
            guard parts.count == 3, !label.isEmpty else { return nil }
            let token = parts[1]
            guard token.count == 6, let from = left[String(token.prefix(2))], let to = right[String(token.suffix(2))] else {
                return nil
            }
            let line = String(token.dropFirst(2).prefix(2))
            guard line == "--" || line == "..", let a = node(parts[0]), let b = node(parts[2]) else { return nil }
            let text = MermaidDiagram.shortened(label, MermaidDiagram.maxLabelCharacters)
            graph.edges.append(.init(from: a, to: b, label: text, style: line == ".." ? .dotted : .solid, arrow: false,
                                     fromText: from.0, toText: to.0, relation: text,
                                     spokenNote: "\(from.1) to \(to.1)"))
        }
        guard openEntity == nil, !graph.nodes.isEmpty else { return nil }
        for index in graph.nodes.indices {
            graph.nodes[index].details = MermaidClassDiagram.capped(attributes[graph.nodes[index].id, default: []])
        }
        return graph
    }

    /// `type name [PK|FK|UK…] ["comment"]` → "type name PK — comment".
    private static func attribute(_ statement: String) -> String? {
        var text = statement
        var comment: String?
        if let quote = text.firstIndex(of: "\"") {
            let tail = text[text.index(after: quote)...]
            guard let close = tail.firstIndex(of: "\"") else { return nil }
            comment = String(tail[..<close])
            text = String(text[..<quote])
        }
        let words = text.split(separator: " ", omittingEmptySubsequences: true)
        guard words.count >= 2 else { return nil }
        let line = words.joined(separator: " ") + (comment.map { $0.isEmpty ? "" : " \u{2014} " + $0 } ?? "")
        return MermaidDiagram.shortened(line, MermaidDiagram.maxTextCharacters)
    }
}
