//
//  DiagramImage.swift
//  AIAgentUI
//
//  Copy as Image for a native Mermaid diagram (Session 1): the drawing on the panel's
//  background, in the current appearance, as PNG and TIFF on the pasteboard. The labels are
//  the model's text drawn as pixels: nothing in the image can open or run anything.
//

import SwiftUI
#if os(macOS)
import AppKit
#endif

/// One native diagram of any kind; `scrolls` false draws it whole (for ImageRenderer).
struct MermaidDiagramDrawing: View {
    let diagram: MermaidDiagram
    var scrolls = true

    var body: some View {
        switch diagram {
        case .flowchart(let graph): MermaidView(graph: graph, scrolls: scrolls)
        case .sequence(let sequence): MermaidSequenceView(diagram: sequence, scrolls: scrolls)
        case .pie(let pie): MermaidPieView(pie: pie)
        case .gantt(let gantt): MermaidGanttView(gantt: gantt, scrolls: scrolls)
        }
    }
}

#if os(macOS)
@MainActor
enum DiagramImage {
    static let copyImageTitle = "Copy as Image"
    static let copySourceTitle = "Copy Source"
    static let copiedTitle = "Copied"
    /// The longest side in pixels: a wide diagram copies at a lower scale, never as a huge bitmap.
    nonisolated static let maxPixels: CGFloat = 8192
    nonisolated static let preferredScale: CGFloat = 2

    struct Rendered {
        let png: Data
        let tiff: Data
        /// The drawing's size in points (pixels are this times the scale).
        let points: CGSize
    }

    nonisolated static func scale(for size: CGSize) -> CGFloat {
        let side = max(size.width, size.height)
        guard side > 0 else { return preferredScale }
        return min(preferredScale, maxPixels / side)
    }

    static func render(_ diagram: MermaidDiagram, colorScheme: ColorScheme) -> Rendered? {
        let content = MermaidDiagramDrawing(diagram: diagram, scrolls: false)
            .padding(Theme.Spacing.m)
            .background(Theme.panelBackground)
            .environment(\.colorScheme, colorScheme)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 1
        guard let points = renderer.nsImage?.size, points.width > 0, points.height > 0 else { return nil }
        renderer.scale = scale(for: points)
        guard let image = renderer.cgImage else { return nil }
        let bitmap = NSBitmapImageRep(cgImage: image)
        guard let png = bitmap.representation(using: .png, properties: [:]),
              let tiff = bitmap.tiffRepresentation else { return nil }
        return Rendered(png: png, tiff: tiff, points: points)
    }

    /// Replaces the pasteboard's contents with the diagram as PNG and TIFF.
    @discardableResult
    static func copy(_ diagram: MermaidDiagram, colorScheme: ColorScheme,
                     to pasteboard: NSPasteboard = .general) -> Bool {
        guard let image = render(diagram, colorScheme: colorScheme) else { return false }
        pasteboard.clearContents()
        pasteboard.setData(image.png, forType: .png)
        pasteboard.setData(image.tiff, forType: .tiff)
        return true
    }
}
#endif
