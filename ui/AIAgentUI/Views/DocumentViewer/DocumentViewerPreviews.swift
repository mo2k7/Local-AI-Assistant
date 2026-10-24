//
//  DocumentViewerPreviews.swift
//  AIAgentUI
//
//  Redesign (T09): every prototype state of the document viewer 1a (the demo switcher in
//  design/components/09 Document Viewer.dc.html), plus the transient and live states, in
//  light, dark and Reduce Motion. PHYS 210 fixtures only (DEBUG).
//

#if DEBUG && os(macOS)
import SwiftUI

private struct DocViewerPreviewGallery: View {
    @State private var demo: DocViewerDemo = .start

    var body: some View {
        VStack(spacing: 16) {
            Picker("State", selection: $demo) {
                ForEach(DocViewerDemo.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .frame(width: 1100)
            DocViewerFixtureView(demo: demo).id(demo)
        }
        .padding(24)
        .redesignPreviewCanvas()
    }
}

@MainActor
private func state(_ demo: DocViewerDemo) -> some View {
    DocViewerFixtureView(demo: demo)
        .padding(24)
        .redesignPreviewCanvas()
}

#Preview("Switcher · Light") { DocViewerPreviewGallery() }
#Preview("Switcher · Dark") { DocViewerPreviewGallery().preferredColorScheme(.dark) }
#Preview("Switcher · Reduce Motion") { DocViewerPreviewGallery().forceReducedMotion() }

#Preview("Start") { state(.start) }
#Preview("Start · Dark") { state(.start).preferredColorScheme(.dark) }
#Preview("Answer with Links") { state(.answer) }
#Preview("Answer with Links · Dark") { state(.answer).preferredColorScheme(.dark) }
#Preview("Answer with Links · Reduce Motion") { state(.answer).forceReducedMotion() }
#Preview("Text Selected") { state(.select) }
#Preview("Text Selected · Dark") { state(.select).preferredColorScheme(.dark) }
#Preview("Asked About a Passage") { state(.quote) }
#Preview("Asked About a Passage · Dark") { state(.quote).preferredColorScheme(.dark) }
#Preview("Proposed Edit") { state(.edit) }
#Preview("Proposed Edit · Dark") { state(.edit).preferredColorScheme(.dark) }
#Preview("Proposed Edit · Reduce Motion") { state(.edit).forceReducedMotion() }
#Preview("Saved Copy") { state(.saved) }
#Preview("Saved Copy · Dark") { state(.saved).preferredColorScheme(.dark) }
#Preview("Edit Denied") { state(.discarded) }
#Preview("Passage Attached (not sent)") { state(.attached) }
#Preview("Passage Attached · Dark") { state(.attached).preferredColorScheme(.dark) }
#Preview("Reading Pages") { state(.reading) }
#Preview("Reading Pages · Reduce Motion") { state(.reading).forceReducedMotion() }
#Preview("Streaming Answer") { state(.streaming) }
#Preview("Not in the Document") { state(.notFound) }
#Preview("Live, no page data") { state(.live) }
#Preview("Live, no page data · Dark") { state(.live).preferredColorScheme(.dark) }
#endif
