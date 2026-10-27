import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp
#if os(macOS)
import PDFKit
#endif

@Test @MainActor
func focusToggleNeedsARun() {
    let focus = FocusModeModel()
    focus.toggle(current: nil)
    #expect(!focus.isOn && focus.focusedRunID == nil)
    focus.toggle(current: "run-a")
    #expect(focus.isOn && focus.focusedRunID == "run-a")
    focus.toggle(current: "run-b")      // same key turns it off
    #expect(!focus.isOn && focus.focusedRunID == nil)
}

@Test @MainActor
func focusClearsWhenItsRunGoesAway() {
    let focus = FocusModeModel()
    focus.toggle(current: "run-a")
    focus.runRemoved("run-b")
    #expect(focus.isOn)
    focus.runRemoved("run-a")
    #expect(!focus.isOn && focus.focusedRunID == nil)
}

@Test
func focusShortcutIsCommandShiftF() {
    #expect(FocusModeModel.shortcut.key == KeyEquivalent("f"))
    #expect(FocusModeModel.shortcut.modifiers == [.command, .shift])
}

#if os(macOS)
@Test
func pdfStartsWithHeaderAndHasPages() throws {
    let doc = try JSONDecoder().decode(RunReportDocument.self, from: missionFixture("run_report"))
    let data = try RunReportPDF.render(doc)
    #expect(data.starts(with: Array("%PDF".utf8)))
    let pdf = try #require(PDFDocument(data: data))
    #expect(pdf.pageCount == 1)
    let text = pdf.string ?? ""
    #expect(text.contains("Fix the flaky test") && text.contains("npm test"))
    #expect(text.contains("Retry the request."))
    #expect(!text.contains("##") && !text.contains("|---"))
}

@Test
func longReportPaginates() throws {
    let steps = (1...400).map { "\($0). Step number \($0)" }.joined(separator: "\n")
    let doc = RunReportDocument(title: "Long", filename: "Run report - Long.md",
                                markdown: "# Long\n\n## Steps\n\n\(steps)\n")
    let pdf = try #require(PDFDocument(data: try RunReportPDF.render(doc)))
    #expect(pdf.pageCount > 1)
}

@Test
func escapesAndEntitiesRenderAsText() throws {
    let doc = RunReportDocument(title: "T", filename: "T.md",
                                markdown: "# A \\| B\n\n## Result\n\nUse &lt;b> and **bold**.\n")
    let text = try #require(PDFDocument(data: try RunReportPDF.render(doc))?.string)
    #expect(text.contains("A | B") && text.contains("Use <b> and bold."))
}
#endif
