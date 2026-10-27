import Foundation
import Testing
@testable import AIAgentApp

/// Mermaid state diagrams, sequence diagrams and pie charts, drawn natively; anything else is code.
@Suite struct MermaidDiagramsTests {
    @Test func aStateDiagramBecomesAGraphWithStartAndEnd() throws {
        let source = """
            stateDiagram-v2
            [*] --> Idle
            state "Waiting for you" as Waiting
            Idle --> Working : a task
            Working --> Waiting : a card
            Waiting --> Working
            Working --> [*]
            Idle : nothing to do
            """
        guard case .flowchart(let graph)? = MermaidDiagram.parse(source) else { Issue.record("not a graph"); return }
        #expect(graph.nodes.map(\.id) == [MermaidStateDiagram.startID, "Idle", "Waiting", "Working", MermaidStateDiagram.endID])
        #expect(graph.nodes.first { $0.id == "Waiting" }?.label == "Waiting for you")
        #expect(graph.nodes.first { $0.id == "Idle" }?.label == "Idle \u{2014} nothing to do")
        #expect(graph.edges.map { "\($0.from)>\($0.to):\($0.label ?? "")" } == [
            "\(MermaidStateDiagram.startID)>Idle:", "Idle>Working:a task", "Working>Waiting:a card",
            "Waiting>Working:", "Working>\(MermaidStateDiagram.endID):"])
    }

    @Test func compositeStatesAndNotesStayCode() {
        #expect(MermaidDiagram.parse("stateDiagram\nstate Busy {\n  A --> B\n}") == nil)
        #expect(MermaidDiagram.parse("stateDiagram\nnote right of A : hi") == nil)
    }

    @Test func aSequenceDiagramKeepsParticipantsMessagesNotesAndSections() throws {
        let source = """
            sequenceDiagram
            autonumber
            actor O as Owner
            participant A as Agent
            O->>A: Tidy Downloads
            loop Every folder
            A->>+A: scan
            end
            A-->>O: Found 12 files
            Note over O,A: Owner approves
            A-xO: Can't move one
            A-)O: Done
            """
        guard case .sequence(let diagram)? = MermaidDiagram.parse(source) else { Issue.record("not a sequence"); return }
        #expect(diagram.autonumber)
        #expect(diagram.participants == [.init(id: "O", label: "Owner", isActor: true),
                                         .init(id: "A", label: "Agent", isActor: false)])
        #expect(diagram.rows == [
            .message(from: 0, to: 1, text: "Tidy Downloads", dashed: false, head: .arrow),
            .section("loop Every folder"),
            .message(from: 1, to: 1, text: "scan", dashed: false, head: .arrow),
            .message(from: 1, to: 0, text: "Found 12 files", dashed: true, head: .arrow),
            .note(first: 0, last: 1, text: "Owner approves"),
            .message(from: 1, to: 0, text: "Can't move one", dashed: false, head: .cross),
            .message(from: 1, to: 0, text: "Done", dashed: false, head: .open)])
        #expect(diagram.summary.hasPrefix("Sequence diagram. 1. Owner to Agent: Tidy Downloads. loop Every folder. 2. Agent to Agent: scan"))
        let layout = MermaidSequenceLayout.columns(diagram)
        #expect(layout.centers.count == 2 && layout.centers[0] < layout.centers[1])
    }

    @Test func aSequenceLineItCannotReadIsCode() {
        #expect(MermaidDiagram.parse("sequenceDiagram\nA -> B no colon") == nil)
        #expect(MermaidDiagram.parse("sequenceDiagram") == nil)
    }

    @Test func aPieChartHasSlicesAndWholePercentagesThatAddUp() throws {
        let source = """
            pie showData title Where the time went
            "Reading" : 42.5
            "Writing" : 30
            "Waiting" : 27.5
            """
        guard case .pie(let pie)? = MermaidDiagram.parse(source) else { Issue.record("not a pie"); return }
        #expect(pie.title == "Where the time went" && pie.showData)
        #expect(pie.slices == [.init(label: "Reading", value: 42.5), .init(label: "Writing", value: 30),
                               .init(label: "Waiting", value: 27.5)])
        #expect(pie.percentages == [43, 30, 27] && pie.percentages.reduce(0, +) == 100)
        #expect(pie.summary == "Pie chart: Where the time went. Reading 42.50 (43%). Writing 30 (30%). Waiting 27.50 (27%)")
        let thirds = try #require(MermaidPie.parse("pie\n\"a\" : 1\n\"b\" : 1\n\"c\" : 1"))
        #expect(thirds.percentages.reduce(0, +) == 100)
    }

    @Test func aPieWithANegativeOrMissingValueIsCode() {
        #expect(MermaidDiagram.parse("pie\n\"a\" : -3") == nil)
        #expect(MermaidDiagram.parse("pie\n\"a\" : lots") == nil)
    }

    @Test func otherKindsStayCodeAndFlowchartsStillParse() {
        #expect(MermaidDiagram.parse("gantt\ntitle Plan") == nil)
        #expect(MermaidDiagram.parse("classDiagram\nA <|-- B") == nil)
        if case .flowchart(let graph)? = MermaidDiagram.parse("graph LR\nA --> B") {
            #expect(graph.nodes.count == 2)
        } else {
            Issue.record("a flowchart must still parse")
        }
    }
}
