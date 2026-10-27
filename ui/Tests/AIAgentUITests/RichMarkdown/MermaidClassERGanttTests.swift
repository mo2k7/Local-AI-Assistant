import Foundation
import Testing
@testable import AIAgentApp

/// Mermaid class diagrams, entity-relationship diagrams and Gantt charts, drawn natively.
/// Diagram source is model text: anything that can't be drawn faithfully (or would be live,
/// like `click`) shows as code.
@Suite struct MermaidClassERGanttTests {
    // MARK: Class diagrams

    @Test func aClassDiagramHasBoxesWithMembersAndRelationsWithTheirGlyphs() throws {
        let source = """
            classDiagram
            direction LR
            class Animal {
              +String name
              +eat() void
            }
            class Duck~T~
            <<interface>> Swimmer
            Animal <|-- Duck
            Duck ..|> Swimmer : can
            Pond "1" o-- "many" Duck : holds
            Duck *-- Wing
            Duck --> Food
            Duck ..> Water
            Duck -- Friend
            Duck : +quack()
            Duck:::fancy
            classDef fancy fill:#f00
            """
        guard case .flowchart(let graph)? = MermaidDiagram.parse(source) else { Issue.record("not a graph"); return }
        #expect(graph.direction == .leftRight)
        #expect(graph.nodes.map(\.id) == ["Animal", "Duck", "Swimmer", "Pond", "Wing", "Food", "Water", "Friend"])
        #expect(graph.nodes.allSatisfy { $0.shape == .box })
        let node = { (id: String) in graph.nodes.first { $0.id == id } }
        #expect(node("Animal")?.details == ["+String name", "+eat() void"])
        #expect(node("Duck")?.label == "Duck<T>" && node("Duck")?.details == ["+quack()"])
        #expect(node("Swimmer")?.details == ["\u{00AB}interface\u{00BB}"])
        #expect(graph.edges.map { "\($0.from)>\($0.to)" } == [
            "Duck>Animal", "Duck>Swimmer", "Pond>Duck", "Duck>Wing", "Duck>Food", "Duck>Water", "Duck>Friend"])
        #expect(graph.edges.map(\.toMark) == [.triangle, .triangle, .none, .none, .arrow, .arrow, .none])
        #expect(graph.edges.map(\.fromMark) == [.none, .none, .hollowDiamond, .diamond, .none, .none, .none])
        #expect(graph.edges.map(\.style) == [.solid, .dotted, .solid, .solid, .solid, .dotted, .solid])
        #expect(graph.edges[2].label == "holds" && graph.edges[2].fromText == "1" && graph.edges[2].toText == "many")
        #expect(graph.summary == "Class diagram: Duck inherits from Animal, Duck implements Swimmer (can), "
                + "Pond has Duck (holds), Duck is made of Wing, Duck links to Food, Duck depends on Water, "
                + "Duck links to Friend")
    }

    @Test func reversedRelationsReadTheSameWay() throws {
        guard case .flowchart(let graph)? = MermaidDiagram.parse("classDiagram\nDuck --|> Animal\nWing --* Duck") else {
            Issue.record("not a graph"); return
        }
        #expect(graph.edges.map { "\($0.from)>\($0.to)" } == ["Duck>Animal", "Duck>Wing"])
        #expect(graph.edges.map(\.toMark) == [.triangle, .none] && graph.edges.map(\.fromMark) == [.none, .diamond])
    }

    @Test func aClassWithManyMembersIsCapped() throws {
        let members = (1...30).map { "  +field\($0)" }.joined(separator: "\n")
        guard case .flowchart(let graph)? = MermaidDiagram.parse("classDiagram\nclass Big {\n\(members)\n}") else {
            Issue.record("not a graph"); return
        }
        let details = try #require(graph.nodes.first?.details)
        #expect(details.count == MermaidClassDiagram.maxMembers + 1)
        #expect(details.last == "\u{2026}and \(30 - MermaidClassDiagram.maxMembers) more")
    }

    /// `click`, `link` and `callback` would be live (a URL or a script): never drawn, shown as code.
    @Test func interactiveOrUnfaithfulClassLinesAreCode() {
        for line in ["click Duck href \"https://example.com\"", "link Duck \"https://example.com\"",
                     "callback Duck \"run\"", "note for Duck \"hi\"", "namespace Pond {"] {
            #expect(MermaidDiagram.parse("classDiagram\nclass Duck\n\(line)") == nil, "\(line)")
        }
        #expect(MermaidDiagram.parse("classDiagram") == nil)
    }

    // MARK: Entity-relationship diagrams

    @Test func anERDiagramHasEntitiesAttributesAndCardinalities() throws {
        let source = """
            erDiagram
            CUSTOMER ||--o{ ORDER : places
            ORDER ||--|{ LINE-ITEM : "contains"
            CUSTOMER }|..|{ DELIVERY-ADDRESS : uses
            CUSTOMER {
              string name
              string custNumber PK "the id"
            }
            """
        guard case .flowchart(let graph)? = MermaidDiagram.parse(source) else { Issue.record("not a graph"); return }
        #expect(graph.nodes.map(\.id) == ["CUSTOMER", "ORDER", "LINE-ITEM", "DELIVERY-ADDRESS"])
        #expect(graph.nodes.allSatisfy { $0.shape == .box })
        #expect(graph.nodes.first?.details == ["string name", "string custNumber PK \u{2014} the id"])
        #expect(graph.edges.map { "\($0.from)>\($0.to):\($0.label ?? "")" } == [
            "CUSTOMER>ORDER:places", "ORDER>LINE-ITEM:contains", "CUSTOMER>DELIVERY-ADDRESS:uses"])
        #expect(graph.edges.map { [$0.fromText ?? "", $0.toText ?? ""] } == [["1", "0..*"], ["1", "1..*"], ["1..*", "1..*"]])
        #expect(graph.edges.map(\.style) == [.solid, .solid, .dotted])
        #expect(graph.summary == "Entity diagram: CUSTOMER places ORDER (exactly one to zero or more), "
                + "ORDER contains LINE-ITEM (exactly one to one or more), "
                + "CUSTOMER uses DELIVERY-ADDRESS (one or more to one or more)")
    }

    @Test func anERLineItCannotReadIsCode() {
        #expect(MermaidDiagram.parse("erDiagram\nA ||--o{ B") == nil)  // a relationship needs its label
        #expect(MermaidDiagram.parse("erDiagram\nA ||--x{ B : has") == nil)  // not a cardinality
        #expect(MermaidDiagram.parse("erDiagram") == nil)
    }

    // MARK: Gantt charts

    @Test func aGanttChartHasSectionsTasksDependenciesAndMilestones() throws {
        let source = """
            gantt
            title Ship the redesign
            dateFormat YYYY-MM-DD
            axisFormat %b %d
            section Build
            Design :done, des, 2026-10-01, 2026-10-05
            Code :active, code, after des, 10d
            Review :crit, 3d
            Pair : 2026-10-02, 12h
            section Ship
            Launch :milestone, launch, after code, 0d
            """
        guard case .gantt(let gantt)? = MermaidDiagram.parse(source) else { Issue.record("not a gantt"); return }
        #expect(gantt.title == "Ship the redesign")
        #expect(gantt.sections == ["Build", "Ship"])
        #expect(gantt.tasks.map(\.label) == ["Design", "Code", "Review", "Pair", "Launch"])
        #expect(gantt.tasks.map(\.section) == [0, 0, 0, 0, 1])
        #expect(gantt.tasks.map { MermaidGantt.day($0.start) + "/" + MermaidGantt.day($0.end) } == [
            "2026-10-01/2026-10-05", "2026-10-05/2026-10-15", "2026-10-15/2026-10-18",
            "2026-10-02/2026-10-02", "2026-10-15/2026-10-15"])
        #expect(gantt.tasks[3].end.timeIntervalSince(gantt.tasks[3].start) == 12 * 3600)
        #expect(gantt.tasks.map(\.state) == [.done, .active, .critical, .normal, .milestone])
        #expect(gantt.summary == "Gantt chart: Ship the redesign. Build: Design, 2026-10-01 to 2026-10-05, done; "
                + "Code, 2026-10-05 to 2026-10-15, active; Review, 2026-10-15 to 2026-10-18, critical; "
                + "Pair, 2026-10-02 to 2026-10-02. Ship: Launch, 2026-10-15, milestone")
        let layout = MermaidGanttLayout.layout(gantt)
        #expect(layout.rows.count == 7)  // 2 section rows + 5 tasks
        let bars = layout.rows.compactMap(\.bar)
        #expect(bars.count == 5 && bars.allSatisfy { $0.minX >= layout.timelineX && $0.maxX <= layout.size.width })
        #expect(bars[0].maxX <= bars[1].minX + 0.5)  // Code starts where Design ends
    }

    /// Anything that would change what the dates mean is drawn wrong or not at all: code.
    @Test func ganttLinesItCannotDrawFaithfullyAreCode() {
        let head = "gantt\ndateFormat YYYY-MM-DD\n"
        for body in ["excludes weekends\nA : 2026-01-01, 3d", "A : 2026-01-01, 3M", "A : after nope, 3d",
                     "A : 2026-02-30, 3d", "click A href \"https://example.com\"\nA : 2026-01-01, 1d",
                     "A : 2026-01-01, 4000d", "inclusiveEndDates\nA : 2026-01-01, 1d", "A : 3d"] {
            #expect(MermaidDiagram.parse(head + body) == nil, "\(body)")
        }
        #expect(MermaidDiagram.parse("gantt\ndateFormat DD-MM-YYYY\nA : 01-01-2026, 1d") == nil)
        #expect(MermaidDiagram.parse("gantt\ndateFormat YYYY-MM-DD") == nil)  // no tasks
        let many = head + (0...MermaidGantt.maxTasks).map { "T\($0) : 2026-01-01, 1d" }.joined(separator: "\n")
        #expect(MermaidDiagram.parse(many) == nil)
    }

    /// Model text: whatever the mangling, parsing, layout and the spoken summary never trap.
    @Test func aMangledDiagramNeverTraps() {
        let seeds = [
            "classDiagram\nclass A {\n  +x\n}\nA <|-- B : is\nA \"1\" o-- \"*\" C\n<<interface>> B",
            "erDiagram\nA ||--o{ B : has\nA {\n  string id PK \"key\"\n}",
            "gantt\ndateFormat YYYY-MM-DD\nsection S\nT :done, t1, 2026-01-01, 3d\nU :after t1, 2w\nM :milestone, 0d",
        ]
        let alphabet = Array("<|>-.*o{}()\"~:,; \n0123456789dhwAB_[]%")
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next(_ bound: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(max(bound, 1)))
        }
        for seed in seeds {
            for _ in 0..<1_500 {
                var text = Array(seed)
                for _ in 0..<(1 + next(6)) {
                    let at = next(text.count + 1)
                    switch next(3) {
                    case 0 where !text.isEmpty: text.remove(at: min(at, text.count - 1))
                    case 1: text.insert(alphabet[next(alphabet.count)], at: at)
                    default: if !text.isEmpty { text[min(at, text.count - 1)] = alphabet[next(alphabet.count)] }
                    }
                }
                switch MermaidDiagram.parse(String(text)) {
                case .flowchart(let graph)?: _ = (MermaidLayout.layout(graph), graph.summary)
                case .gantt(let gantt)?: _ = (MermaidGanttLayout.layout(gantt), gantt.summary)
                case .sequence(let sequence)?: _ = (MermaidSequenceLayout.columns(sequence), sequence.summary)
                case .pie(let pie)?: _ = (pie.percentages, pie.summary)
                case nil: break
                }
            }
        }
    }

    @Test func ganttLabelsAreShortened() throws {
        let long = String(repeating: "w", count: 300)
        guard case .gantt(let gantt)? = MermaidDiagram.parse("gantt\ndateFormat YYYY-MM-DD\nsection \(long)\n\(long) : 2026-01-01, 1d") else {
            Issue.record("not a gantt"); return
        }
        #expect(gantt.sections[0].count == MermaidDiagram.maxLabelCharacters + 1)
        #expect(gantt.tasks[0].label.count == MermaidDiagram.maxLabelCharacters + 1)
    }
}
