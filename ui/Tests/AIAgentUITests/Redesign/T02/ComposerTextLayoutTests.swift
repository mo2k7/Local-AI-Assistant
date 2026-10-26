#if os(macOS)
import AppKit
import SwiftUI
import Testing
#if COMPOSER_LAYOUT_STANDALONE
@testable import ComposerLayoutSubject
#else
@testable import AIAgentApp
#endif

@MainActor
private final class ComposerLayoutState: ObservableObject {
    @Published var text = ""
    @Published var height: CGFloat = 20 { didSet { heightWrites += 1 } }
    @Published var focused = false
    var heightWrites = 0
}

private struct ComposerLayoutHost: View {
    @ObservedObject var state: ComposerLayoutState
    var body: some View {
        ComposerTextView(text: $state.text, placeholder: "Ask", isEditable: true,
                         isFocused: $state.focused, height: $state.height,
                         focusRequest: 0, onKey: { _ in false })
            .frame(height: state.height)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

@MainActor
private func nativeComposer(_ state: ComposerLayoutState, width: CGFloat) -> NSWindow {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 220),
                          styleMask: [.borderless], backing: .buffered, defer: true)
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: ComposerLayoutHost(state: state))
    host.sizingOptions = []
    window.contentView = host
    return window // invisible: never ordered front or made first responder
}

@MainActor
private func settleComposer(_ window: NSWindow) async throws {
    for _ in 0..<5 {
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(20))
    }
}

@MainActor
private func composerScroll(_ view: NSView) -> NSScrollView? {
    if let scroll = view as? NSScrollView { return scroll }
    return view.subviews.lazy.compactMap(composerScroll).first
}

@Suite("T02 native composer layout") @MainActor
struct ComposerTextLayoutTests {
    @Test func emptyInitialLayoutHasFiniteWidthAndNoScroller() async throws {
        let state = ComposerLayoutState()
        let window = nativeComposer(state, width: 400)
        defer { window.orderOut(nil); window.close() }
        try await settleComposer(window)
        let scroll = try #require(composerScroll(window.contentView!))
        let text = try #require(scroll.documentView as? NSTextView)
        #expect(scroll.contentSize.width > 300)
        #expect(abs(text.frame.width - scroll.contentSize.width) < 1)
        #expect(abs((text.textContainer?.containerSize.width ?? 0) - scroll.contentSize.width) < 1)
        #expect(!scroll.hasVerticalScroller)
        #expect(state.height == 20)
    }

    @Test func widthOnlyResizeRewrapsAndUpdatesBoundedHeight() async throws {
        let state = ComposerLayoutState()
        state.text = Array(repeating: "resize", count: 12).joined(separator: " ")
        let window = nativeComposer(state, width: 600)
        defer { window.orderOut(nil); window.close() }
        try await settleComposer(window)
        let wideHeight = state.height
        window.setContentSize(NSSize(width: 160, height: 220))
        try await settleComposer(window)
        let scroll = try #require(composerScroll(window.contentView!))
        let text = try #require(scroll.documentView as? NSTextView)
        #expect(state.height > wideHeight)
        #expect(state.height <= ComposerTextMetrics.maxTextHeight)
        #expect(abs(text.frame.width - scroll.contentSize.width) < 1)
        #expect(abs((text.textContainer?.containerSize.width ?? 0) - scroll.contentSize.width) < 1)
        let writes = state.heightWrites
        text.setSelectedRange(NSRange(location: 3, length: 2))
        try await settleComposer(window)
        #expect(state.heightWrites == writes)
        #expect(text.selectedRange() == NSRange(location: 3, length: 2))
    }

    @Test func resizingPreservesMarkedTextCaretAndResponder() async throws {
        let state = ComposerLayoutState()
        state.text = "prefix "
        let window = nativeComposer(state, width: 400)
        defer { window.orderOut(nil); window.close() }
        try await settleComposer(window)
        let scroll = try #require(composerScroll(window.contentView!))
        let text = try #require(scroll.documentView as? NSTextView)
        window.makeFirstResponder(text)
        text.setSelectedRange(NSRange(location: text.string.utf16.count, length: 0))
        text.setMarkedText("かな", selectedRange: NSRange(location: 2, length: 0),
                           replacementRange: NSRange(location: NSNotFound, length: 0))
        let marked = text.markedRange()
        let selected = text.selectedRange()
        let composing = text.string
        window.setContentSize(NSSize(width: 180, height: 220))
        try await settleComposer(window)
        #expect(text.hasMarkedText())
        #expect(text.markedRange() == marked)
        #expect(text.selectedRange() == selected)
        #expect(text.string == composing)
        #expect(window.firstResponder === text)
        text.unmarkText()
    }

    @Test func longTextClampsThenClearsWithoutResidualScroller() async throws {
        let state = ComposerLayoutState()
        state.text = Array(repeating: "a long line", count: 200).joined(separator: " ")
        let window = nativeComposer(state, width: 300)
        defer { window.orderOut(nil); window.close() }
        try await settleComposer(window)
        let scroll = try #require(composerScroll(window.contentView!))
        #expect(state.height == ComposerTextMetrics.maxTextHeight)
        #expect(scroll.hasVerticalScroller)
        state.text = ""
        try await settleComposer(window)
        #expect(state.height == ComposerTextMetrics.minTextHeight)
        #expect(!scroll.hasVerticalScroller)
    }
}
#endif
