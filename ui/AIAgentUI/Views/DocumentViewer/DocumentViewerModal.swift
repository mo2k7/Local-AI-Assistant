//
//  DocumentViewerModal.swift
//  AIAgentUI
//
//  Redesign (T09): Document viewer 1a "Page links" (reference/DocViewer.anatomy.md,
//  variant a). Full window: page thumbnails left, the PDF centre (PDFKit), chat right.
//  Non-PDF files keep the QuickLook preview and web pages the WebKit preview (with the
//  page search), with the same chat beside them.
//
//  Data is real only:
//  - chat goes through the existing prompt path (`DocumentChatSession`);
//  - page links and "Read pages …" appear only for host-verified citations (R9);
//  - Make a Note uses the existing `notes.create` IPC, on the owner's click;
//  - proposed edits appear only when the host raises one with its card (R9). Swift never
//    writes the document or a copy (CONFLICTS C12).
//

import SwiftUI
#if os(macOS)
import AppKit
import PDFKit
#endif

extension Notification.Name {
    static let documentSearchRequested = Notification.Name("documentSearchRequested")
}

// MARK: - Live entry point

/// Main modal for viewing a document and engaging in a scoped, persistent chat about it.
/// `MainContentAreaView` presents it with `DocumentViewerModal(url:) { … }`.
struct DocumentViewerModal: View {
    let url: URL
    let onDismiss: () -> Void

    @ObservedObject var appState: AppState = .shared
    @StateObject private var session: DocumentChatSession
    @StateObject private var document: DocViewerDocument
    /// STUB(T09): the host doesn't raise `doc.edit_proposed` yet — BACKEND.md R9. Nothing
    /// sets this in production, so the proposed-edit bar and card never show.
    @State private var proposal: DocEditProposal?

    init(url: URL, onDismiss: @escaping () -> Void) {
        self.url = url
        self.onDismiss = onDismiss
        _session = StateObject(wrappedValue: DocumentChatSession.session(for: url))
        _document = StateObject(wrappedValue: DocViewerDocument(url: url))
    }

    var body: some View {
        DocViewerLayout(
            document: document,
            entries: session.entries,
            scope: session.scope,
            isBusy: session.isBusy,
            suggestions: DocViewerCopy.liveSuggestions,
            proposal: $proposal,
            actions: DocViewerActions(
                ask: { question, quote in
                    Task { await session.ask(question, quote: quote) }
                },
                notePassage: { quote, done in
                    let note = DocNoteContent.passage(quote, documentURL: url)
                    appState.createNote(content: note.content, title: note.title, workspaceKind: "tab") { _ in
                        done(DocViewerCopy.passageSaved)
                    }
                },
                noteDocument: { done in
                    let note = DocNoteContent.document(url: url, entries: session.entries)
                    appState.createNote(content: note.content, title: note.title, workspaceKind: "tab") { _ in
                        done(DocViewerCopy.documentNoteSaved)
                    }
                },
                openInPreview: DocViewerDocument.canOpenInPreview(url) ? { done in
                    DocViewerDocument.openInPreview(url) { done(DocViewerCopy.openedInPreview) }
                } : nil,
                dismiss: onDismiss
            )
        )
    }
}

// MARK: - Document

/// The open file: name, subtitle facts read from disk, and the PDF (if it is one).
@MainActor
final class DocViewerDocument: ObservableObject {
    let url: URL
    let name: String
    let subtitle: String
    let badge: String
    #if os(macOS)
    let pdf: DocPDFController?
    #endif

    var isPDF: Bool {
        #if os(macOS)
        return pdf != nil
        #else
        return false
        #endif
    }

    init(url: URL) {
        self.url = url
        self.name = url.isFileURL ? url.lastPathComponent : (url.host ?? url.absoluteString)
        #if os(macOS)
        let pdfDocument = url.isFileURL && url.pathExtension.lowercased() == "pdf" ? PDFDocument(url: url) : nil
        self.pdf = pdfDocument.map(DocPDFController.init(document:))
        #endif
        if url.isFileURL {
            let folder = (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
            let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
            #if os(macOS)
            let pages = pdfDocument?.pageCount
            #else
            let pages: Int? = nil
            #endif
            self.subtitle = DocViewerCopy.fileSubtitle(
                folder: folder, pages: pages,
                size: bytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) })
            self.badge = String(url.pathExtension.uppercased().prefix(4))
        } else {
            self.subtitle = url.absoluteString
            self.badge = "WEB"
        }
    }

    #if os(macOS) && DEBUG
    /// Fixture document for Previews and tests.
    init(fixtureURL: URL, name: String, subtitle: String, pdf: DocPDFController) {
        self.url = fixtureURL
        self.name = name
        self.subtitle = subtitle
        self.badge = "PDF"
        self.pdf = pdf
    }
    #endif

    static func canOpenInPreview(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        return ["pdf", "png", "jpg", "jpeg", "heic", "tiff", "gif"].contains(url.pathExtension.lowercased())
    }

    /// Opens the file in Preview on the owner's click. Read-only for the app: Preview, not
    /// this app, is then in charge of the file.
    static func openInPreview(_ url: URL, completion: @escaping @MainActor () -> Void) {
        #if os(macOS)
        guard let preview = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Preview") else { return }
        NSWorkspace.shared.open([url], withApplicationAt: preview, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            guard error == nil else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { completion() } }
        }
        #endif
    }
}

/// Note text for Make a Note. Pure; tested.
enum DocNoteContent {
    struct Note: Equatable {
        let title: String
        let content: String
    }

    static func passage(_ quote: DocQuote, documentURL: URL) -> Note {
        let name = documentURL.lastPathComponent
        return Note(title: "\(name) · p. \(quote.page)",
                    content: "“\(quote.text)”\n\nPage \(quote.page) of \(name)\n\(location(documentURL))")
    }

    /// The file reference plus the questions and finished answers from this viewer.
    static func document(url: URL, entries: [DocChatEntry]) -> Note {
        let name = url.isFileURL ? url.lastPathComponent : (url.host ?? url.absoluteString)
        var lines = [name, location(url)]
        for entry in entries {
            switch entry.kind {
            case .user(let text, let quote):
                lines.append("")
                if let quote { lines.append("> p. \(quote.page): “\(quote.text)”") }
                lines.append("Q: \(text)")
            case .agent(.done(let body), _, _):
                lines.append("A: \(body.plainText)")
            case .agent:
                continue
            }
        }
        return Note(title: name, content: lines.joined(separator: "\n"))
    }

    private static func location(_ url: URL) -> String {
        url.isFileURL ? (url.path as NSString).abbreviatingWithTildeInPath : url.absoluteString
    }
}

// MARK: - Layout

/// What the owner can do from the viewer. Each completion takes the toast text and runs
/// only after the action really happened.
struct DocViewerActions {
    var ask: (String, DocQuote?) -> Void
    var notePassage: (DocQuote, @escaping @MainActor (String) -> Void) -> Void
    var noteDocument: (@escaping @MainActor (String) -> Void) -> Void
    /// nil hides Open in Preview (web pages, files Preview can't open).
    var openInPreview: ((@escaping @MainActor (String) -> Void) -> Void)?
    var dismiss: () -> Void
}

struct DocViewerLayout: View {
    @ObservedObject var document: DocViewerDocument
    let entries: [DocChatEntry]
    let scope: DocChatScope
    let isBusy: Bool
    let suggestions: [DocViewerCopy.Suggestion]
    @Binding var proposal: DocEditProposal?
    let actions: DocViewerActions
    /// Previews: the passage to highlight on appear (the prototype's `active`).
    var initialCitation: DocCitationLink?
    /// Previews: a passage already attached with Ask About This (nothing is sent).
    var initialQuote: DocQuote?

    @State private var composer = DocComposer()
    @State private var toast: DocToastItem?
    @State private var compare: DocEditCompare = .after
    @State private var focusRequest = 0
    @State private var activePassageID: String?
    @ReducedMotion private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            DocTitleBar(document: document, actions: actions, onNoteDocument: noteDocument,
                        onOpenInPreview: openInPreview)
            HStack(spacing: 0) {
                #if os(macOS)
                if let pdf = document.pdf {
                    DocThumbnailRail(controller: pdf)
                }
                #endif
                centerPane
                DocumentChatOverlay(
                    entries: entries, scope: scope, isPDF: document.isPDF, documentName: document.name,
                    isBusy: isBusy, suggestions: suggestions, composer: $composer,
                    focusRequest: focusRequest, activePassageID: activePassageID ?? initialCitation?.id,
                    proposal: proposal,
                    onAsk: ask, onCite: cite, onDecideEdit: decideEdit)
            }
            .frame(maxHeight: .infinity)
        }
        .background(windowBackground)
        .overlay(alignment: .bottom) {
            ZStack {
                if let toast {
                    DocToast(text: toast.text)
                        .id(toast.id)
                        .transition(.riseIn())
                        .task(id: toast.id) {
                            try? await Task.sleep(for: DocViewerMetrics.toastHide)
                            guard !Task.isCancelled, self.toast?.id == toast.id else { return }
                            withAnimation(Motion.resolved(Motion.rise, reduceMotion: reduceMotion)) { self.toast = nil }
                        }
                }
            }
            .padding(.bottom, DocViewerMetrics.toastBottom)
        }
        .onAppear(perform: applyInitialState)
        .onChange(of: proposalRender) { _, render in showProposal(render) }
    }

    private var windowBackground: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
            Rectangle().fill(Theme.panelBackground)
            LinearGradient(stops: [.init(color: Theme.glassHighlight, location: 0),
                                   .init(color: Theme.clear, location: 0.5)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    // MARK: Centre

    @ViewBuilder
    private var centerPane: some View {
        VStack(spacing: 0) {
            if let proposal, showsEditBar(proposal) {
                DocEditBar(proposal: proposal, compare: $compare)
                    .transition(.riseIn())
            }
            #if os(macOS)
            if let pdf = document.pdf {
                DocPDFArea(controller: pdf, onAsk: askAboutSelection, onNote: noteSelection)
            } else {
                EnhancedDocumentPreviewer(url: document.url)
            }
            #else
            EnhancedDocumentPreviewer(url: document.url)
            #endif
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.fg1.opacity(0.04))
    }

    private func showsEditBar(_ proposal: DocEditProposal) -> Bool {
        switch proposal.status {
        case .pending, .saved: return true
        case .discarded, .failed: return false
        }
    }

    private var proposalRender: DocProposalRender {
        guard let proposal else { return .hidden }
        switch proposal.status {
        case .pending: return compare == .after ? .pending : .hidden
        case .saved: return .saved
        case .discarded, .failed: return .hidden
        }
    }

    private func showProposal(_ render: DocProposalRender) {
        #if os(macOS)
        document.pdf?.showProposal(proposal?.marks ?? [], as: render)
        #endif
    }

    private func applyInitialState() {
        if let initialQuote { composer.quote = initialQuote }
        showProposal(proposalRender)
        #if os(macOS)
        // Like the prototype: open on the first proposed passage.
        if let proposal, proposalRender != .hidden, let pdf = document.pdf {
            for case .highlight(let page, let passageID, let quote) in proposal.marks {
                pdf.scrollTo(passageID: passageID, page: page, quote: quote)
                break
            }
        }
        #endif
        if let initialCitation { cite(initialCitation) }
    }

    // MARK: Actions

    /// Sends only the owner's typed question (or a fixed suggestion), plus the passage
    /// as a delimited reference block (C30).
    private func ask(_ question: String, _ quote: DocQuote?) {
        guard !isBusy, !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        actions.ask(question, quote)
        composer.clear()
    }

    private func cite(_ link: DocCitationLink) {
        activePassageID = link.id
        #if os(macOS)
        document.pdf?.reveal(link, reduceMotion: reduceMotion)
        #endif
    }

    /// Ask About This: the passage goes into the field as a reference block and the cursor
    /// waits on the empty question line. It never sends (C30): the owner types and sends.
    private func askAboutSelection(_ selection: DocSelection) {
        composer.attach(selection)
        #if os(macOS)
        document.pdf?.clearSelection()
        #endif
        focusRequest &+= 1
    }

    private func noteSelection(_ selection: DocSelection) {
        #if os(macOS)
        document.pdf?.clearSelection()
        #endif
        actions.notePassage(DocQuote(page: selection.page, text: selection.text), show)
    }

    private func noteDocument() { actions.noteDocument(show) }

    private var openInPreview: (() -> Void)? {
        guard let open = actions.openInPreview else { return nil }
        return { open(show) }
    }

    private func decideEdit(_ decision: ApprovalDecision, _ ownerAuthenticated: Bool) {
        compare = .after
        proposal?.respond(decision, ownerAuthenticated)
    }

    private func show(_ text: String) {
        withAnimation(Motion.resolved(Motion.rise, reduceMotion: reduceMotion)) {
            toast = DocToastItem(text: text)
        }
    }
}

struct DocToastItem: Equatable {
    let id = UUID()
    let text: String
}

// MARK: - Title bar

private struct DocTitleBar: View {
    @ObservedObject var document: DocViewerDocument
    let actions: DocViewerActions
    let onNoteDocument: () -> Void
    let onOpenInPreview: (() -> Void)?

    @State private var searchQuery = ""
    @State private var searchTask: Task<Void, Never>?

    var body: some View {
        HStack(spacing: 12) {
            badge
            VStack(alignment: .leading, spacing: 2) {
                Text(document.name)
                    .font(DocViewerMetrics.Fonts.title)
                    .foregroundStyle(Theme.fg1)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(document.subtitle)
                    .font(DocViewerMetrics.Fonts.subtitle)
                    .foregroundStyle(Theme.fg2)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            if !document.url.isFileURL {
                searchField
            }
            Button(action: onNoteDocument) {
                Label { Text(DocViewerCopy.makeNote) } icon: { Icon(.note, size: 12, weight: .semibold) }
                    .labelStyle(DocIconLabelStyle())
            }
            .buttonStyle(NeutralButtonStyle())
            if let onOpenInPreview {
                Button(action: onOpenInPreview) {
                    Label { Text(DocViewerCopy.openInPreview) } icon: { Icon(.open, size: 12, weight: .semibold) }
                        .labelStyle(DocIconLabelStyle())
                }
                .buttonStyle(NeutralButtonStyle())
            }
            Button(DocViewerCopy.done, action: actions.dismiss)
                .buttonStyle(NeutralButtonStyle())
        }
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .frame(height: DocViewerMetrics.titleBarHeight)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.glassStroke).frame(height: Theme.Size.hairline)
        }
    }

    private var badge: some View {
        Text(document.badge)
            .font(DocViewerMetrics.Fonts.badge)
            .foregroundStyle(Theme.onFill)
            .frame(width: 26, height: 30)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(document.isPDF ? DocViewerMetrics.DocInk.pdfBadge.color : Theme.accent))
            .accessibilityHidden(true)
    }

    /// Kept from the old viewer: find in a web page (`WebViewPreview` observes this).
    private var searchField: some View {
        HStack(spacing: 6) {
            Icon(.search, size: 12, weight: .semibold)
                .foregroundStyle(Theme.fg2)
            TextField("", text: $searchQuery, prompt: Text("Search page").foregroundStyle(Theme.fg3))
                .textFieldStyle(.plain)
                .font(DocViewerMetrics.Fonts.subtitle)
                .onSubmit { post(searchQuery) }
                .onChange(of: searchQuery) { _, value in
                    searchTask?.cancel()
                    searchTask = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(300))
                        guard !Task.isCancelled else { return }
                        post(value)
                    }
                }
        }
        .padding(.horizontal, 8)
        .frame(width: 200, height: Theme.Size.button)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous).fill(Theme.inputBackground))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
            .strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
    }

    private func post(_ query: String) {
        NotificationCenter.default.post(name: .documentSearchRequested, object: nil, userInfo: ["query": query])
    }
}

/// Icon + title, gap 6 (the title-bar buttons).
struct DocIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon
            configuration.title
        }
        .lineLimit(1)
    }
}

// MARK: - Edit bar

private struct DocEditBar: View {
    let proposal: DocEditProposal
    @Binding var compare: DocEditCompare

    var body: some View {
        let pending = proposal.status == .pending
        let tone: Color = pending ? Theme.ink(\.warning, share: 0.62) : Theme.success
        HStack(spacing: 10) {
            Icon(pending ? .hl : .check, size: 13, weight: pending ? .medium : .semibold)
                .foregroundStyle(tone)
            Text(pending ? proposal.summary : DocViewerCopy.showingCopy)
                .font(DocViewerMetrics.Fonts.editBar)
                .foregroundStyle(Theme.fg1)
                .lineSpacing(12 * 0.3 - 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            if pending {
                SegmentedPill(selection: $compare, segments: [
                    .init(.before, title: DocViewerCopy.before),
                    .init(.after, title: DocViewerCopy.after),
                ])
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .frame(minHeight: DocViewerMetrics.editBarMinHeight)
        .background((pending ? Theme.warning.opacity(0.09) : Theme.success.opacity(0.08)))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.glassStroke).frame(height: Theme.Size.hairline)
        }
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Toast

/// Pill toast, 24 pt above the bottom edge (anatomy `toast`).
private struct DocToast: View {
    let text: String

    var body: some View {
        HStack(spacing: 7) {
            Icon(.check, size: 12, weight: .semibold)
                .foregroundStyle(Theme.success)
            Text(text)
                .font(DocViewerMetrics.Fonts.toast)
                .foregroundStyle(Theme.fg1)
                .lineLimit(1)
        }
        .padding(.leading, 10)
        .padding(.trailing, 13)
        .frame(height: 30)
        .background(Capsule().fill(Theme.inputBackground))
        .overlay(Capsule().strokeBorder(Theme.depthFloatingStroke, lineWidth: Theme.Size.hairline))
        .themeShadow(.floating)
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }
}

#if os(macOS)
// MARK: - Thumbnails

private struct DocThumbnailRail: View {
    @ObservedObject var controller: DocPDFController
    @Environment(\.docViewerStaticRender) private var staticRender

    var body: some View {
        Group {
            if staticRender {
                Color.clear.overlay(alignment: .top) { thumbs }.clipped()
            } else {
                ScrollView(.vertical, showsIndicators: false) { thumbs }
            }
        }
        .frame(width: DocViewerMetrics.railWidth)
        .frame(maxHeight: .infinity)
        .overlay(alignment: .trailing) {
            Rectangle().fill(Theme.glassStroke).frame(width: Theme.Size.hairline)
        }
    }

    private var thumbs: some View {
        LazyVStack(spacing: 12) {
            ForEach(1...max(controller.pageCount, 1), id: \.self) { number in
                DocThumbnail(controller: controller, number: number,
                             isCurrent: controller.currentPage == number,
                             version: controller.thumbnailsVersion)
            }
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
    }
}

private struct DocThumbnail: View {
    let controller: DocPDFController
    let number: Int
    let isCurrent: Bool
    let version: Int

    var body: some View {
        let size = DocViewerMetrics.thumbSize
        let shape = RoundedRectangle(cornerRadius: 3, style: .continuous)
        Button {
            controller.go(toPage: number)
        } label: {
            VStack(spacing: 5) {
                ZStack {
                    shape.fill(DocViewerMetrics.DocInk.paper.color)
                    if let image = controller.thumbnail(for: number, size: size) {
                        Image(nsImage: image)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                    }
                }
                .frame(width: size.width, height: size.height)
                .clipShape(shape)
                .themeShadow(DocViewerMetrics.DocInk.thumbLift)
                .overlay(
                    shape.inset(by: -(isCurrent ? 1 : 0.25))
                        .stroke(isCurrent ? Theme.accent : DocViewerMetrics.DocInk.thumbRing.color,
                                lineWidth: isCurrent ? 2 : 0.5)
                )
                Text("\(number)")
                    .font(DocViewerMetrics.Fonts.thumbNumber)
                    .foregroundStyle(isCurrent ? Theme.fg1 : Theme.fg2)
                    .lineLimit(1)
                    .frame(height: 10.5)   // `500 10.5px/1` (anatomy:60): a 10.5 pt line box
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Page \(number)")
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

// MARK: - PDF area

private struct DocPDFArea: View {
    @ObservedObject var controller: DocPDFController
    let onAsk: (DocSelection) -> Void
    let onNote: (DocSelection) -> Void
    @Environment(\.docViewerStaticRender) private var staticRender

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                if staticRender {
                    DocStaticPages(controller: controller, paneSize: proxy.size)
                } else {
                    DocPDFView(controller: controller)
                }
                if let selection = controller.selection {
                    DocSelectionBar(onAsk: { onAsk(selection) }, onNote: { onNote(selection) })
                        .offset(x: min(max(selection.anchor.x, 8), max(proxy.size.width - 250, 8)),
                                y: max(selection.anchor.y - DocViewerMetrics.selectionBarOffset, 4))
                        .transition(.riseIn())
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .clipped()
        }
    }
}

/// Ask About This · Make a Note, above the owner's selection.
private struct DocSelectionBar: View {
    let onAsk: () -> Void
    let onNote: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            DocSelectionButton(title: DocViewerCopy.askAboutThis, icon: .brain, iconSize: 12, action: onAsk)
            DocSelectionButton(title: DocViewerCopy.makeNote, icon: .note, iconSize: 11, action: onNote)
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.inputBackground))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
            .strokeBorder(Theme.depthFloatingStroke, lineWidth: Theme.Size.hairline))
        .themeShadow(.floating)
        .fixedSize()
    }
}

private struct DocSelectionButton: View {
    let title: String
    let icon: IconKey
    let iconSize: CGFloat
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Icon(icon, size: iconSize, weight: .semibold)
                Text(title)
            }
            .font(DocViewerMetrics.Fonts.selectionButton)
            .foregroundStyle(Theme.fg1)
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(hovering ? Theme.hoverBackground : Theme.clear))
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// Snapshot stand-in for `PDFView` (ImageRenderer can't draw AppKit views): the pages as
/// images at scale 1, scrolled the way `reveal` scrolls.
struct DocStaticPages: View {
    @ObservedObject var controller: DocPDFController
    let paneSize: CGSize

    var body: some View {
        let geometry = DocStaticGeometry(controller: controller, paneWidth: paneSize.width)
        ZStack(alignment: .topLeading) {
            ForEach(1...max(controller.pageCount, 1), id: \.self) { number in
                if let page = controller.page(number) {
                    let bounds = page.bounds(for: .mediaBox)
                    let origin = geometry.pageOrigin(number)
                    Image(nsImage: page.thumbnail(of: CGSize(width: bounds.width * 2, height: bounds.height * 2),
                                                  for: .mediaBox))
                        .resizable()
                        .frame(width: bounds.width, height: bounds.height)
                        .themeShadow(DocViewerMetrics.DocInk.pageShadowNear)
                        .themeShadow(DocViewerMetrics.DocInk.pageShadowFar)
                        .offset(x: origin.x, y: origin.y)
                        .id("\(number)-\(controller.thumbnailsVersion)")
                }
            }
        }
        .frame(width: paneSize.width, height: paneSize.height, alignment: .topLeading)
    }
}

/// Page positions for `DocStaticPages` (and fixture selection anchors).
struct DocStaticGeometry {
    static let topPadding: CGFloat = 18
    static let pageGap: CGFloat = 18

    let controller: DocPDFController
    let paneWidth: CGFloat

    /// Top-left of page `number` in the pane, after the reveal scroll.
    @MainActor
    func pageOrigin(_ number: Int) -> CGPoint {
        CGPoint(x: x(number), y: unscrolledTop(number) - scrollOffset)
    }

    /// A page-space rect's top-left in the pane.
    @MainActor
    func point(for rect: CGRect, onPage number: Int) -> CGPoint {
        guard let page = controller.page(number) else { return .zero }
        let height = page.bounds(for: .mediaBox).height
        let origin = pageOrigin(number)
        return CGPoint(x: origin.x + rect.minX, y: origin.y + (height - rect.maxY))
    }

    @MainActor
    private func x(_ number: Int) -> CGFloat {
        let width = controller.page(number)?.bounds(for: .mediaBox).width ?? 0
        return max((paneWidth - width) / 2, 0)
    }

    @MainActor
    private func unscrolledTop(_ number: Int) -> CGFloat {
        var y = Self.topPadding
        if number > 1 {
            for index in 1..<number {
                y += (controller.page(index)?.bounds(for: .mediaBox).height ?? 0) + Self.pageGap
            }
        }
        return y
    }

    @MainActor
    private var scrollOffset: CGFloat {
        guard let target = controller.scrollTarget, let page = controller.page(target.page) else { return 0 }
        let height = page.bounds(for: .mediaBox).height
        let top = unscrolledTop(target.page) + (height - target.rect.maxY)
        return max(top - DocViewerMetrics.scrollTopInset, 0)
    }
}
#endif
