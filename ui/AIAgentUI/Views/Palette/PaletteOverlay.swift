//
//  PaletteOverlay.swift
//  AIAgentUI
//
//  Redesign T03 · Command palette 1b (reference/Palette.anatomy.md, variant b).
//
//  ⌘K inside the panel: a scrim over the panel, the full-width list (search
//  field, grouped rows, footer) 52 pt from the top and 10 pt in, and the toast
//  that confirms what ran. The preview card is its own child window beside the
//  panel (`PalettePreviewWindow.swift`); Previews and snapshots draw it in place.
//
//  Keys (in the search field): ↑↓ select · ⏎ run · ⌘⏎ the second action ·
//  → drill in · Esc back, then clear, then close · ⌫ on an empty field goes back.
//

#if os(macOS)
import SwiftUI

/// Where the preview card is drawn.
enum PalettePreviewPresentation: Equatable, Sendable {
    /// Its own child window beside the panel (the app).
    case childWindow
    /// Drawn in place beside the panel, on `side` (Previews and snapshots).
    case inline(PalettePreviewSide)
    /// Not drawn.
    case hidden
}

struct PaletteOverlay: View {
    let model: PaletteModel
    let catalog: PaletteCatalog
    /// The panel's snapped edge (`PanelPositionManager.shared.currentEdge`); the card
    /// flips to the left when the panel is snapped right.
    var snappedEdge: EdgeSnapping.Edge = .none
    var previewPresentation: PalettePreviewPresentation = .childWindow

    @ReducedMotion private var reduceMotion
    @State private var needsCompactPreview = false

    var body: some View {
        let groups = model.groups(in: catalog)
        let flat = groups.flatMap(\.items)
        let selection = model.clampedSelection(count: flat.count)
        let current = flat.isEmpty ? nil : flat[selection]

        ZStack(alignment: .top) {
            if model.isOpen {
                PaletteScrim { model.close() }
                    .transition(.opacity)

                PaletteListPanel(model: model, catalog: catalog, groups: groups, selection: selection,
                                 current: current, offersCompactPreview: needsCompactPreview
                                    && previewPresentation == .childWindow)
                    .padding(.top, PaletteMetrics.listTop)
                    .padding(.horizontal, PaletteMetrics.listInset)
                    .padding(.bottom, PaletteMetrics.listInset)
                    .transition(PaletteDropTransition())
            }

            if let toast = model.toast {
                PaletteToastView(text: toast.text, isFailure: toast.isFailure)
                    .id(toast.id)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, PaletteMetrics.toastBottom)
                    .transition(.asymmetric(insertion: AnyTransition(RiseInTransition()), removal: .opacity))
                    .task(id: toast.id) {
                        try? await Task.sleep(for: PaletteCopy.toastDuration)
                        guard !Task.isCancelled else { return }
                        withAnimation(Motion.resolved(.easeOut(duration: 0.345), reduceMotion: reduceMotion)) {
                            model.dismissToast(toast.id)
                        }
                    }
                    .allowsHitTesting(false)
            }
        }
        .animation(Motion.resolved(Motion.snappyCurve(duration: 0.2), reduceMotion: reduceMotion),
                   value: model.isOpen)
        .overlay(alignment: .topLeading) { inlinePreview(current) }
        .background {
            if previewPresentation == .childWindow {
                PalettePreviewWindowHost(
                    content: model.isOpen ? current.map(windowContent) : nil,
                    snappedEdge: snappedEdge,
                    reduceMotion: reduceMotion,
                    onCompactLayoutChange: { needsCompactPreview = $0 })
            }
        }
    }

    private func windowContent(_ item: PaletteItem) -> PalettePreviewWindowContent {
        PalettePreviewWindowContent(
            item: item,
            options: item.preview.optionsMenu.flatMap { catalog.menu($0) },
            onRun: { alt in
                guard model.isOpen, model.currentItem(in: catalog)?.id == item.id else { return }
                model.run(item, alt: alt, in: catalog)
            })
    }

    @ViewBuilder
    private func inlinePreview(_ current: PaletteItem?) -> some View {
        if case .inline(let side) = previewPresentation, model.isOpen, let current {
            GeometryReader { proxy in
                PalettePreviewCard(
                    item: current,
                    options: current.preview.optionsMenu.flatMap { catalog.menu($0) },
                    onRun: { alt in model.run(current, alt: alt, in: catalog) })
                    .frame(maxHeight: PaletteMetrics.cardMaxHeight, alignment: .top)
                    .offset(x: side == .right
                                ? proxy.size.width + PaletteMetrics.cardGap
                                : -PaletteMetrics.cardGap - PaletteMetrics.cardWidth,
                            y: PaletteMetrics.listTop)
            }
        }
    }
}

// MARK: - Scrim

/// `panel-bg` at 55% over the panel, radius 20. A click outside the list closes.
private struct PaletteScrim: View {
    let close: @MainActor () -> Void

    var body: some View {
        RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
            .fill(Theme.panelBackground.opacity(PaletteMetrics.scrimShare))
            .contentShape(Rectangle())
            .onTapGesture { close() }
            .accessibilityHidden(true)
    }
}

/// Opens with a fade and a 6 pt drop (200 ms); Reduce Motion: a 150 ms fade.
private struct PaletteDropTransition: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content.modifier(PaletteDropEffect(hidden: !phase.isIdentity))
    }
}

private struct PaletteDropEffect: ViewModifier {
    let hidden: Bool
    @ReducedMotion private var reduceMotion

    func body(content: Content) -> some View {
        let moves = hidden && !reduceMotion
        content
            .opacity(hidden ? 0 : 1)
            .offset(y: moves ? -6 : 0)
            .scaleEffect(moves ? 0.985 : 1)
    }
}

// MARK: - List panel

private struct PaletteListPanel: View {
    let model: PaletteModel
    let catalog: PaletteCatalog
    let groups: [PaletteGroup]
    let selection: Int
    let current: PaletteItem?
    let offersCompactPreview: Bool
    @State private var showingPreview = false

    var body: some View {
        VStack(spacing: 0) {
            PaletteSearchBar(model: model, catalog: catalog) { key in
                if showingPreview && key == .escape {
                    showingPreview = false
                    return true
                }
                return model.handle(key, in: catalog)
            }
            if offersCompactPreview, showingPreview, let current {
                ScrollView {
                    PalettePreviewCardBody(
                        item: current, options: current.preview.optionsMenu.flatMap(catalog.menu),
                        onRun: { model.run(current, alt: $0, in: catalog) })
                }
                .id(current.id)
                .frame(maxHeight: .infinity)
            } else if current == nil {
                VStack(spacing: 8) {
                    Text(model.query.isEmpty ? "No options available" : "No matching results")
                        .foregroundStyle(Theme.fg1)
                    if !model.query.isEmpty {
                        Button("Clear search") { model.clearQuery() }
                    } else if model.crumb(in: catalog) != nil {
                        Button("Back to results") { model.back(in: catalog) }
                    }
                }
                .font(Theme.Fonts.body)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                PaletteRowList(model: model, catalog: catalog, groups: groups, selection: selection,
                               onPreview: offersCompactPreview ? { showingPreview = true } : nil)
            }
            PaletteFooter(current: current, offersPreview: offersCompactPreview,
                          showingPreview: $showingPreview, sendingAsk: model.isAwaitingAsk)
        }
        .onChange(of: model.query) { showingPreview = false }
        .onChange(of: model.stack) { showingPreview = false }
        .onChange(of: offersCompactPreview) { showingPreview = false }
        .frame(maxWidth: .infinity)
        .frame(maxHeight: PaletteMetrics.listMaxHeight, alignment: .top)
        .clipShape(RoundedRectangle(cornerRadius: PaletteMetrics.listRadius, style: .continuous))
        .background(PaletteCardBackground(radius: PaletteMetrics.listRadius))
        .accessibilityElement(children: .contain)
    }
}

// MARK: Search bar

private struct PaletteSearchBar: View {
    let model: PaletteModel
    let catalog: PaletteCatalog
    let onKey: @MainActor (PaletteKey) -> Bool
    @Environment(\.staticSnapshotRendering) private var staticRendering

    var body: some View {
        HStack(spacing: 8) {
            Icon(.search, size: 16, weight: .medium)
                .foregroundStyle(Theme.fg2)
            if let crumb = model.crumb(in: catalog) {
                Button { model.back(in: catalog) } label: {
                    HStack(spacing: 4) {
                        Icon(.chevLeft, size: 10, weight: .bold)
                            .foregroundStyle(Theme.fg2)
                        Text(crumb)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.fg1)
                            .lineLimit(1)
                    }
                    .padding(.leading, 6)
                    .padding(.trailing, 8)
                    .frame(height: 24)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.neutralFill))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help(PaletteCopy.backHelp)
                .accessibilityLabel(crumb)
                .accessibilityHint(PaletteCopy.backHelp)
                .fixedSize()
            }
            field
                .frame(maxWidth: .infinity)
            if !model.query.isEmpty {
                Button { model.clearQuery() } label: {
                    Icon(.x, size: 11, weight: .semibold)
                        .frame(width: 22, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.fg2)
                .help("Clear search")
                .accessibilityLabel("Clear search")
            }
            Text(model.escapeLabel(in: catalog))
                .font(.system(size: 11, weight: .medium).monospaced())
                .foregroundStyle(Theme.fg2)
                .padding(.horizontal, 6)
                .frame(height: PaletteText.box(11, padding: 4))
                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
                .fixedSize()
                .accessibilityHidden(true)
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .frame(height: 48)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.glassStroke).frame(height: Theme.Size.hairline)
        }
    }

    @ViewBuilder
    private var field: some View {
        let placeholder = model.placeholder(in: catalog)
        if staticRendering {
            Text(model.query.isEmpty ? placeholder : model.query)
                .font(.system(size: PaletteSearchField.fontSize))
                .foregroundStyle(model.query.isEmpty ? Theme.fg3 : Theme.fg1)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            PaletteSearchField(
                text: Binding(get: { model.query }, set: { model.setQuery($0) }),
                placeholder: placeholder,
                focusRequest: model.focusRequest,
                onKey: { key in
                    let handled = onKey(key)
                    if handled, key == .up || key == .down, NSWorkspace.shared.isVoiceOverEnabled,
                       let item = model.currentItem(in: catalog) {
                        AccessibilityNotification.Announcement(PaletteRow.accessibilityLabel(item)).post()
                    }
                    return handled
                })
        }
    }
}

// MARK: Rows

private struct PaletteRowList: View {
    let model: PaletteModel
    let catalog: PaletteCatalog
    let groups: [PaletteGroup]
    let selection: Int
    var onPreview: (() -> Void)?

    @Environment(\.staticSnapshotRendering) private var staticRendering

    var body: some View {
        if staticRendering {
            // ImageRenderer can't draw scroll views: the rows as they sit at the top.
            rows
                .frame(maxHeight: .infinity, alignment: .top)
                .clipped()
        } else {
            scrolling
        }
    }

    private var scrolling: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                rows
            }
            .onChange(of: model.scrollRequest, initial: true) {
                // When returning from a preview or sub-list, keep the selection in sight.
                if selection != 0 { proxy.scrollTo(selection) }
                else { proxy.scrollTo("palette-results-start", anchor: .top) }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: 0).id("palette-results-start").accessibilityHidden(true)
            let indexed = Self.index(groups)
            ForEach(indexed, id: \.group.id) { entry in
                PaletteGroupHeader(label: entry.group.label, note: entry.group.note)
                ForEach(entry.rows, id: \.index) { row in
                    HStack(spacing: 2) {
                        PaletteRow(item: row.item, isSelected: row.index == selection)
                            .onTapGesture { activate(row) }
                            .accessibilityAction { activate(row) }
                            .disabled(!row.item.isEnabled)
                        if let onPreview {
                            Button {
                                model.select(row.index)
                                onPreview()
                            } label: {
                                Icon(.info, size: 14, weight: .medium)
                                    .foregroundStyle(Theme.fg2)
                                    .frame(width: 26, height: 32)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .focusable(false)
                            .help("Preview " + row.item.title)
                            .accessibilityLabel("Preview " + row.item.title)
                        }
                    }
                    .id(row.index)
                    .onContinuousHover { phase in
                        if case .active = phase { model.select(row.index) }
                    }
                }
            }
        }
        .padding(.top, 4)
        .padding(.horizontal, 6)
        .padding(.bottom, 8)
    }

    private func activate(_ row: Row) {
        model.select(row.index)
        model.run(row.item, alt: false, in: catalog)
    }

    private struct Row { let index: Int; let item: PaletteItem }
    private struct Entry { let group: PaletteGroup; let rows: [Row] }

    private static func index(_ groups: [PaletteGroup]) -> [Entry] {
        var next = 0
        return groups.map { group in
            let rows = group.items.map { item -> Row in
                defer { next += 1 }
                return Row(index: next, item: item)
            }
            return Entry(group: group, rows: rows)
        }
    }
}

private struct PaletteGroupHeader: View {
    let label: String
    let note: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.5)
                .lineLimit(1)
            Spacer(minLength: 0)
            if !note.isEmpty {
                Text(note)
                    .font(.system(size: 10.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .foregroundStyle(Theme.fg2)
        // `line-height:1`: the line box is the font size (10, or 10.5 with the note), not the
        // taller natural line, so the header is 24 / 24.5 pt like the anatomy.
        .frame(height: note.isEmpty ? 10 : 10.5)
        .padding(EdgeInsets(top: 10, leading: 8, bottom: 4, trailing: 8))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// One row: tile, title + subtitle, then check / chip / shortcut / drill chevron.
struct PaletteRow: View {
    let item: PaletteItem
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 9) {
            PaletteTile(icon: item.icon, tone: item.tone)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.fg1)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let sub = item.subtitle, !sub.isEmpty {
                    Text(sub)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.fg2)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if item.isCurrent {
                Icon(.check, size: 12, weight: .semibold)
                    .foregroundStyle(Theme.accent)
            }
            if let chip = item.chip {
                Text(chip.text)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(chip.tone.color.ink)
                    .padding(.horizontal, 6)
                    .frame(height: PaletteText.box(10.5, padding: 3))
                    .background(Capsule().fill(chip.tone.color.tint(14)))
                    .fixedSize()
            } else if let key = item.shortcut {
                Text(key)
                    .font(.system(size: 11, weight: .medium).monospaced())
                    .foregroundStyle(Theme.fg2)
                    .fixedSize()
            }
            if item.drill != nil {
                Icon(.chevRight, size: 10, weight: .bold)
                    .foregroundStyle(Theme.fg3)
            }
        }
        .opacity(item.isEnabled ? 1 : 0.5)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(minHeight: 42)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(isSelected ? Theme.accent.tint(14) : Theme.clear))
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.accessibilityLabel(item))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    /// The whole row as one VoiceOver element.
    static func accessibilityLabel(_ item: PaletteItem) -> String {
        var parts = [item.title]
        if let sub = item.subtitle, !sub.isEmpty { parts.append(sub) }
        if let chip = item.chip { parts.append(chip.text) }
        if item.isCurrent { parts.append(PaletteCopy.current) }
        if let reason = item.unavailableReason, !item.isEnabled, reason != item.subtitle { parts.append(reason) }
        return parts.joined(separator: ", ")
    }
}

// MARK: Footer

private struct PaletteFooter: View {
    let current: PaletteItem?
    let offersPreview: Bool
    @Binding var showingPreview: Bool
    let sendingAsk: Bool

    var body: some View {
        HStack(spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    Text(PaletteCopy.navigate)
                    actionHints
                }
                .fixedSize()
                actionHints
            }
            Spacer(minLength: 0)
            if offersPreview, current != nil {
                Button {
                    showingPreview.toggle()
                } label: {
                    Label(showingPreview ? "Results" : "Preview",
                          systemImage: showingPreview ? IconKey.list.systemName : IconKey.eye.systemName)
                }
                .fixedSize()
                .buttonStyle(.borderless)
                .keyboardShortcut("i", modifiers: .command)
                .help(showingPreview ? "Show results (⌘I)" : "Show selected result preview (⌘I)")
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(Theme.fg2)
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(height: 32)
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.glassStroke).frame(height: Theme.Size.hairline)
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var actionHints: some View {
        if sendingAsk, current?.group == .ask {
            Text("Sending…")
                .accessibilityAddTraits(.updatesFrequently)
        } else if let current, current.isEnabled {
            HStack(spacing: 12) {
                keyHint(PaletteCopy.returnKey, current.verb)
                if let alt = current.alt {
                    keyHint(PaletteCopy.commandReturnKey, alt.label)
                }
            }
        }
    }

    private func keyHint(_ key: String, _ verb: String) -> some View {
        HStack(spacing: 4) {
            Text(key)
                .fontWeight(.semibold)
                .foregroundStyle(Theme.fg1)
            Text(verb)
        }
    }
}

// MARK: - Toast

/// `plToast`: a capsule 118 pt above the panel's bottom (height 30, padding 0 13 0 10,
/// gap 7, input-bg, floating stroke and shadow, 500 12.5 pt) with a green check.
struct PaletteToastView: View {
    let text: String
    let isFailure: Bool

    var body: some View {
        HStack(spacing: 7) {
            Icon(isFailure ? .warn : .check, size: 12, weight: .semibold)
                .foregroundStyle(isFailure ? Theme.warning : Theme.success)
            Text(text)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Theme.fg1)
                .lineLimit(1)
        }
        .padding(.leading, 10)
        .padding(.trailing, 13)
        .frame(height: 30)
        .background(Capsule().fill(Theme.inputBackground))
        .overlay(Capsule().strokeBorder(Theme.depthFloatingStroke, lineWidth: Theme.Size.hairline))
        .themeShadow(.floating)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, PaletteMetrics.listInset)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
        .onAppear {
            if NSWorkspace.shared.isVoiceOverEnabled {
                AccessibilityNotification.Announcement(text).post()
            }
        }
    }
}
#endif
