#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import AIAgentApp

/// Copy as Image for a native diagram: a PNG (and TIFF) of the drawing on the panel's
/// background, in the current appearance, at 2x unless that would make a huge bitmap.
@MainActor
@Suite struct DiagramImageTests {
    private func diagram(_ source: String) throws -> MermaidDiagram {
        try #require(MermaidDiagram.parse(source))
    }

    @Test func theScaleIsCappedSoAWideDiagramStaysASaneBitmap() {
        #expect(DiagramImage.scale(for: CGSize(width: 300, height: 120)) == 2)
        #expect(DiagramImage.scale(for: CGSize(width: DiagramImage.maxPixels, height: 40)) == 1)
        #expect(DiagramImage.scale(for: CGSize(width: 40, height: DiagramImage.maxPixels * 4)) == 0.25)
        #expect(DiagramImage.scale(for: .zero) == 2)
    }

    @Test func everyKindRendersAPNGAtTwiceItsSizeInBothAppearances() throws {
        for source in ["graph LR\nA[Plan] --> B[Apply]", "sequenceDiagram\nA->>B: hi",
                       "pie\n\"a\" : 1\n\"b\" : 3", "stateDiagram\n[*] --> Idle\nIdle --> [*]",
                       "classDiagram\nclass A {\n  +run()\n}\nA <|-- B", "erDiagram\nA ||--o{ B : has",
                       "gantt\ndateFormat YYYY-MM-DD\nsection S\nT : 2026-01-01, 3d"] {
            let kind = try diagram(source)
            let light = try #require(DiagramImage.render(kind, colorScheme: .light), "\(source)")
            let dark = try #require(DiagramImage.render(kind, colorScheme: .dark), "\(source)")
            #expect(light.png.starts(with: [0x89, 0x50, 0x4E, 0x47]), "\(source)")  // PNG signature
            #expect(!light.tiff.isEmpty)
            let bitmap = try #require(NSBitmapImageRep(data: light.png))
            #expect(abs(CGFloat(bitmap.pixelsWide) - light.points.width * 2) <= 1, "\(source)")
            #expect(Self.meanLuminance(dark.png) < Self.meanLuminance(light.png), "\(source)")
            #expect(Self.distinctLevels(light.png) > 2, "\(source): drew something, not a blank card")
        }
    }

    @Test func copyPutsAPNGAndATIFFOnThePasteboard() throws {
        let board = NSPasteboard(name: NSPasteboard.Name("aiagent-diagram-test-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.setString("old", forType: .string)
        #expect(DiagramImage.copy(try diagram("graph TD\nA --> B"), colorScheme: .light, to: board))
        #expect(board.data(forType: .png)?.starts(with: [0x89, 0x50, 0x4E, 0x47]) == true)
        #expect(board.data(forType: .tiff) != nil)
        #expect(board.string(forType: .string) == nil)  // the old contents are replaced
    }

    @Test func theDiagramBlockOffersBothCopies() {
        #expect(DiagramImage.copyImageTitle == "Copy as Image")
        #expect(DiagramImage.copySourceTitle == "Copy Source")
    }

    private static func pixels(_ png: Data) -> [UInt8] {
        guard let rep = NSBitmapImageRep(data: png) else { return [] }
        var values: [UInt8] = []
        for y in stride(from: 0, to: rep.pixelsHigh, by: 4) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 4) {
                guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let luminance = 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
                values.append(UInt8(max(0, min(255, luminance * 255))))
            }
        }
        return values
    }

    private static func meanLuminance(_ png: Data) -> Double {
        let values = pixels(png)
        return values.isEmpty ? 0 : Double(values.reduce(0) { $0 + Int($1) }) / Double(values.count)
    }

    private static func distinctLevels(_ png: Data) -> Int { Set(pixels(png).map { $0 / 16 }).count }
}
#endif
