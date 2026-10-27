//
//  DocPDFPane.swift
//  AIAgentUI
//
//  Redesign (T09): the PDF in the centre of the document viewer. PDFKit `PDFView` in an
//  `NSViewRepresentable`, driven by `DocPDFController`:
//  - page links: `reveal(_:)` finds the passage (`PDFSelection` from the host's quote on the
//    host's page), scrolls there, flashes a 2 pt blue ring that settles over 600 ms
//    (Reduce Motion: instant scroll, no flash) and keeps a soft highlight
//    (`PDFAnnotation(.highlight)` per line plus a 2 pt ring);
//  - the owner's text selection (for Ask About This / Make a Note);
//  - proposed edits, drawn as annotations on the IN-MEMORY document only.
//
//  The viewer never saves the document or its data (CONFLICTS C12): annotations live on
//  the in-memory PDFDocument only. Saving a copy is the host's job after the owner answers
//  its card.
//

#if os(macOS)
import AppKit
import PDFKit
import SwiftUI

/// How proposed edits are drawn.
enum DocProposalRender: Equatable {
    case hidden
    case pending
    case saved
}

@MainActor
final class DocPDFController: ObservableObject {
    /// 1-based page shown at the top of the pane.
    @Published private(set) var currentPage = 1
    /// The owner's live selection (≥ 4 characters), nil otherwise.
    @Published private(set) var selection: DocSelection?
    /// Bumped whenever annotations change, so thumbnails redraw.
    @Published private(set) var thumbnailsVersion = 0
    /// The page link currently highlighted.
    @Published private(set) var activePassageID: String?
    /// Last reveal target, for the static (snapshot) renderer.
    @Published private(set) var scrollTarget: (page: Int, rect: CGRect)?

    let document: PDFDocument
    var pageCount: Int { document.pageCount }

    /// Known passage rectangles (page space), keyed by passage id. Fixture documents fill
    /// this; live documents find passages by searching the host's quote.
    var passageRects: [String: (page: Int, rect: CGRect)] = [:]
    /// A fixed zoom (fixtures use 1 to match the prototype's 490 pt pages); nil = fit width.
    var fixedScale: CGFloat?

    private weak var pdfView: PDFView?
    private var observers: [NSObjectProtocol] = []
    private var citationAnnotations: [(PDFPage, PDFAnnotation)] = []
    private var proposalAnnotations: [(PDFPage, PDFAnnotation)] = []
    private var thumbnailCache: [Int: NSImage] = [:]
    private var pendingActions: [@MainActor (PDFView) -> Void] = []
    private weak var flashView: NSView?

    init(document: PDFDocument) {
        self.document = document
    }

    // MARK: Attach

    func attach(_ view: PDFView) {
        detach()
        pdfView = view
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleSync() }
        })
        observers.append(center.addObserver(forName: .PDFViewSelectionChanged, object: view, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleSync() }
        })
        if let clip = Self.scrollView(in: view)?.contentView {
            clip.postsBoundsChangedNotifications = true
            observers.append(center.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleSync() }
            })
        }
        let actions = pendingActions
        pendingActions = []
        // Let PDFView lay out its pages before scrolling or selecting.
        DispatchQueue.main.async { [weak view] in
            MainActor.assumeIsolated {
                guard let view else { return }
                actions.forEach { $0(view) }
            }
        }
    }

    /// PDFView posts these notifications from inside its own layout (fit-width rescaling
    /// scrolls the clip view). Publishing there re-renders SwiftUI mid layout pass, and a
    /// page or selection-anchor change each pass loops until AppKit aborts the app ("more
    /// Update Constraints in Window passes than there are views"). So a notification only
    /// schedules one sync, on the next main-loop turn, outside layout.
    private var syncScheduled = false

    private func scheduleSync() {
        guard !syncScheduled else { return }
        syncScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.syncScheduled = false
                self.pageChanged()
                self.selectionChanged()
            }
        }
    }

    func detach() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        pdfView = nil
    }

    private func perform(_ action: @escaping @MainActor (PDFView) -> Void) {
        if let pdfView {
            action(pdfView)
        } else {
            pendingActions.append(action)
        }
    }

    // MARK: Pages

    func page(_ number: Int) -> PDFPage? {
        guard number >= 1, number <= document.pageCount else { return nil }
        return document.page(at: number - 1)
    }

    func go(toPage number: Int) {
        guard let page = page(number) else { return }
        currentPage = number
        perform { $0.go(to: page) }
    }

    private func pageChanged() {
        guard let pdfView, let page = pdfView.currentPage else { return }
        let number = document.index(for: page) + 1
        if number != currentPage { currentPage = number }
    }

    /// A small rendering of `number` with its annotations, cached until they change.
    func thumbnail(for number: Int, size: CGSize) -> NSImage? {
        if let cached = thumbnailCache[number] { return cached }
        guard let page = page(number) else { return nil }
        let image = page.thumbnail(of: CGSize(width: size.width * 2, height: size.height * 2), for: .mediaBox)
        thumbnailCache[number] = image
        return image
    }

    private func annotationsChanged() {
        thumbnailCache = [:]
        thumbnailsVersion &+= 1
    }

    // MARK: Passages

    /// The passage's line rectangles (page space) on `page`, or nil when it can't be found.
    /// A host citation is found ONLY on its own page: never elsewhere in the document.
    func passageLines(passageID: String, page number: Int, quote: String?) -> (PDFPage, [CGRect])? {
        guard let page = page(number) else { return nil }
        if let known = passageRects[passageID], known.page == number {
            return (page, [known.rect])
        }
        guard let quote, let selection = Self.find(quote, on: page) else { return nil }
        let lines = selection.selectionsByLine().map { $0.bounds(for: page) }.filter { !$0.isEmpty }
        return lines.isEmpty ? nil : (page, lines)
    }

    /// Where the "Proposed" tag goes, never over the passage's text (anatomy:160).
    /// - A typeset row (`reservedColumn`) keeps the tag's column free at its right end, so the
    ///   tag sits there, on the first line.
    /// - On a live page the line runs as the PDF set it: the tag goes just after the line end,
    ///   or, with no room before the page edge, just above the passage at its right end.
    static func proposedTagBounds(passage: CGRect, firstLine: CGRect, page: CGRect, reservedColumn: Bool) -> CGRect {
        let size = DocViewerMetrics.proposedTagSize
        if reservedColumn {
            return CGRect(x: passage.maxX - 4 - size.width, y: firstLine.maxY - 3 - size.height,
                          width: size.width, height: size.height)
        }
        let after = CGRect(x: passage.maxX + 6, y: firstLine.midY - size.height / 2,
                           width: size.width, height: size.height)
        if after.maxX <= page.maxX - 4 { return after }
        return CGRect(x: max(page.minX + 4, passage.maxX - size.width), y: passage.maxY + 2,
                      width: size.width, height: size.height)
    }

    /// Finds `quote` in `page`'s text: exact first, then with whitespace collapsed.
    static func find(_ quote: String, on page: PDFPage) -> PDFSelection? {
        let trimmed = quote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let text = page.string else { return nil }
        let ns = text as NSString
        var range = ns.range(of: trimmed)
        if range.location == NSNotFound {
            let words = trimmed.split(whereSeparator: \.isWhitespace).map { NSRegularExpression.escapedPattern(for: String($0)) }
            guard !words.isEmpty,
                  let regex = try? NSRegularExpression(pattern: words.joined(separator: "\\s+")),
                  let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
            range = match.range
        }
        return page.selection(for: range)
    }

    // MARK: Page links

    /// Scrolls to the cited passage and highlights it. Returns false when the passage
    /// isn't on the cited page; then the pane only goes to the page (nothing is faked).
    @discardableResult
    func reveal(_ link: DocCitationLink, reduceMotion: Bool) -> Bool {
        clearCitation()
        activePassageID = link.id
        guard let (page, lines) = passageLines(passageID: link.id, page: link.page, quote: link.quote) else {
            go(toPage: link.page)
            return false
        }
        let union = lines.dropFirst().reduce(lines[0]) { $0.union($1) }
        for line in lines {
            let mark = PDFAnnotation(bounds: line.insetBy(dx: -4, dy: -2), forType: .highlight, withProperties: nil)
            mark.color = DocViewerMetrics.DocInk.activeFill.platformColor
            page.addAnnotation(mark)
            citationAnnotations.append((page, mark))
        }
        let ring = PDFAnnotation(bounds: union.insetBy(dx: -5, dy: -3), forType: .square, withProperties: nil)
        ring.color = DocViewerMetrics.DocInk.activeRing.platformColor
        let border = PDFBorder()
        border.lineWidth = 2
        ring.border = border
        page.addAnnotation(ring)
        citationAnnotations.append((page, ring))
        annotationsChanged()
        let number = document.index(for: page) + 1
        currentPage = number
        scrollTarget = (number, union)
        perform { [weak self] view in
            self?.scroll(view, to: union, on: page, animated: !reduceMotion) { [weak self] in
                if !reduceMotion { self?.flash(view, rect: union, on: page) }
            }
        }
        return true
    }

    /// Scrolls a passage into view without highlighting it (instant).
    func scrollTo(passageID: String, page number: Int, quote: String?) {
        guard let (page, lines) = passageLines(passageID: passageID, page: number, quote: quote) else {
            go(toPage: number)
            return
        }
        let union = lines.dropFirst().reduce(lines[0]) { $0.union($1) }
        currentPage = number
        scrollTarget = (number, union)
        perform { [weak self] view in self?.scroll(view, to: union, on: page, animated: false) {} }
    }

    func clearCitation() {
        for (page, annotation) in citationAnnotations { page.removeAnnotation(annotation) }
        if !citationAnnotations.isEmpty { annotationsChanged() }
        citationAnnotations = []
        activePassageID = nil
        flashView?.removeFromSuperview()
    }

    /// Scrolls so `rect` sits `scrollTopInset` below the pane's top edge.
    private func scroll(_ view: PDFView, to rect: CGRect, on page: PDFPage, animated: Bool,
                        completion: @escaping @MainActor () -> Void) {
        guard let scrollView = Self.scrollView(in: view), let documentView = scrollView.documentView else {
            view.go(to: rect, on: page)
            completion()
            return
        }
        let inView = view.convert(rect, from: page)
        let inDocument = documentView.convert(inView, from: view)
        let clip = scrollView.contentView
        var origin = clip.bounds.origin
        if documentView.isFlipped {
            origin.y = inDocument.minY - DocViewerMetrics.scrollTopInset
        } else {
            origin.y = inDocument.maxY + DocViewerMetrics.scrollTopInset - clip.bounds.height
        }
        origin = clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size)).origin
        guard animated else {
            clip.setBoundsOrigin(origin)
            scrollView.reflectScrolledClipView(clip)
            completion()
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = DocViewerMetrics.scrollDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            clip.animator().setBoundsOrigin(origin)
        } completionHandler: {
            MainActor.assumeIsolated {
                scrollView.reflectScrolledClipView(clip)
                completion()
            }
        }
    }

    /// 4 pt rgba(0,122,255,.45) ring settling to the 2 pt .35 ring over 600 ms (dvFlash).
    private func flash(_ view: PDFView, rect: CGRect, on page: PDFPage) {
        guard let documentView = Self.scrollView(in: view)?.documentView else { return }
        flashView?.removeFromSuperview()
        let frame = documentView.convert(view.convert(rect.insetBy(dx: -5, dy: -3), from: page), from: view)
        let ring = NSView(frame: frame)
        ring.wantsLayer = true
        ring.layer?.cornerRadius = 3
        ring.layer?.borderWidth = 2
        ring.layer?.borderColor = DocViewerMetrics.DocInk.activeRing.platformColor.cgColor
        documentView.addSubview(ring)
        flashView = ring
        let width = CABasicAnimation(keyPath: "borderWidth")
        width.fromValue = 4
        width.toValue = 2
        let color = CABasicAnimation(keyPath: "borderColor")
        color.fromValue = DocViewerMetrics.DocInk.flashRing.platformColor.cgColor
        color.toValue = DocViewerMetrics.DocInk.activeRing.platformColor.cgColor
        let group = CAAnimationGroup()
        group.animations = [width, color]
        group.duration = DocViewerMetrics.flashDuration
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        ring.layer?.add(group, forKey: "dvFlash")
        DispatchQueue.main.asyncAfter(deadline: .now() + DocViewerMetrics.flashDuration) { [weak ring] in
            MainActor.assumeIsolated { ring?.removeFromSuperview() }
        }
    }

    // MARK: Selection

    private func selectionChanged() {
        guard let pdfView, let current = pdfView.currentSelection,
              let text = current.string?.trimmingCharacters(in: .whitespacesAndNewlines), text.count >= 4,
              let page = current.pages.first else {
            if selection != nil { selection = nil }
            return
        }
        let first = current.selectionsByLine().first?.bounds(for: page) ?? current.bounds(for: page)
        let inView = pdfView.convert(first, from: page)
        let top = pdfView.isFlipped ? inView.minY : pdfView.bounds.height - inView.maxY
        let next = DocSelection(page: document.index(for: page) + 1, text: text,
                                anchor: CGPoint(x: inView.minX, y: top))
        if next != selection { selection = next }
    }

    #if DEBUG
    /// Previews/snapshots: a selection without a live `PDFView` (ImageRenderer can't draw one).
    func simulateSelection(_ selection: DocSelection) {
        self.selection = selection
    }
    #endif

    func clearSelection() {
        perform { $0.clearSelection() }
        selection = nil
    }

    /// Selects `text` on `page` as if the owner had dragged over it (Previews' "Text
    /// Selected" state).
    func select(_ text: String, onPage number: Int) {
        guard let page = page(number), let found = Self.find(text, on: page) else { return }
        perform { [weak self] view in
            view.go(to: found)
            view.setCurrentSelection(found, animate: false)
            self?.selectionChanged()
        }
    }

    // MARK: Proposed edits (in-memory annotations only)

    func showProposal(_ marks: [DocEditMark], as render: DocProposalRender) {
        for (page, annotation) in proposalAnnotations { page.removeAnnotation(annotation) }
        proposalAnnotations = []
        defer { annotationsChanged() }
        guard render != .hidden else { return }
        let ink = DocViewerMetrics.DocInk.self
        for mark in marks {
            switch mark {
            case .highlight(let number, let passageID, let quote):
                guard let (page, lines) = passageLines(passageID: passageID, page: number, quote: quote) else { continue }
                let union = lines.dropFirst().reduce(lines[0]) { $0.union($1) }
                // Fill as a highlight (multiplied under the text, so the text stays dark).
                let fill = PDFAnnotation(bounds: union, forType: .highlight, withProperties: nil)
                fill.color = (render == .saved ? ink.savedFill : ink.proposedFill).platformColor
                page.addAnnotation(fill)
                proposalAnnotations.append((page, fill))
                if render == .pending {
                    // Dashed outline: proposed, not saved.
                    let box = PDFAnnotation(bounds: union, forType: .square, withProperties: nil)
                    let border = PDFBorder()
                    border.lineWidth = 1.5
                    border.style = .dashed
                    border.dashPattern = [4, 3]
                    box.border = border
                    box.color = ink.proposedStroke.platformColor
                    page.addAnnotation(box)
                    proposalAnnotations.append((page, box))
                }
                if render == .pending {
                    let tagBounds = Self.proposedTagBounds(
                        passage: union, firstLine: lines[0], page: page.bounds(for: .mediaBox),
                        reservedColumn: passageRects[passageID]?.page == number)
                    let tag = PDFAnnotation(bounds: tagBounds, forType: .freeText, withProperties: nil)
                    tag.contents = DocViewerCopy.proposedTag
                    tag.font = NSFont.systemFont(ofSize: 9.5, weight: .semibold)
                    tag.fontColor = ink.tagInk.platformColor
                    tag.color = ink.tagFill.platformColor
                    tag.alignment = .center
                    let none = PDFBorder()
                    none.lineWidth = 0
                    tag.border = none
                    page.addAnnotation(tag)
                    proposalAnnotations.append((page, tag))
                }
            case .note(let number, let text):
                guard let page = page(number) else { continue }
                let bounds = page.bounds(for: .mediaBox)
                let font = NSFont.systemFont(ofSize: 10, weight: .medium)
                let height = Self.noteHeight(text, font: font, width: 150 - 18) + 16
                let rect = CGRect(x: bounds.maxX - 18 - 150, y: bounds.maxY - 16 - height, width: 150, height: height)
                let note = PDFAnnotation(bounds: rect, forType: .freeText, withProperties: nil)
                note.contents = text
                note.font = font
                note.fontColor = ink.stickyInk.platformColor
                note.color = (render == .saved ? ink.stickySaved : ink.stickyPending).platformColor
                let border = PDFBorder()
                if render == .pending {
                    border.lineWidth = 1.5
                    border.style = .dashed
                    border.dashPattern = [4, 3]
                } else {
                    border.lineWidth = 0
                }
                note.border = border
                page.addAnnotation(note)
                proposalAnnotations.append((page, note))
            }
        }
    }

    private static func noteHeight(_ text: String, font: NSFont, width: CGFloat) -> CGFloat {
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = 1.2
        let rect = (text as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font, .paragraphStyle: style])
        return ceil(rect.height)
    }

    // MARK: Helpers

    static func scrollView(in view: NSView) -> NSScrollView? {
        for subview in view.subviews {
            if let scroll = subview as? NSScrollView { return scroll }
            if let nested = scrollView(in: subview) { return nested }
        }
        return nil
    }
}

/// `PDFView` in an `NSViewRepresentable`. The controller owns the document.
struct DocPDFView: NSViewRepresentable {
    let controller: DocPDFController

    func makeCoordinator() -> Coordinator { Coordinator(controller: controller) }

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = true
        view.pageBreakMargins = NSEdgeInsets(top: 18, left: 18, bottom: 12, right: 18)
        if let scale = controller.fixedScale {
            view.autoScales = false
            view.scaleFactor = scale
        } else {
            view.autoScales = true
        }
        view.backgroundColor = .clear
        view.document = controller.document
        view.setAccessibilityLabel(controller.document.documentURL?.lastPathComponent ?? "Document")
        controller.attach(view)
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        if view.document !== controller.document {
            view.document = controller.document
            controller.attach(view)
        }
    }

    static func dismantleNSView(_ view: PDFView, coordinator: Coordinator) {
        coordinator.controller.detach()
    }

    final class Coordinator {
        let controller: DocPDFController
        init(controller: DocPDFController) { self.controller = controller }
    }
}
#endif
