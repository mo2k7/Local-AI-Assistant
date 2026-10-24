//
//  PlanReviewPanes.swift
//  AIAgentUI
//
//  Plan review 1b (redesign T04): the three panes. Destinations sidebar, the two-line change
//  list (or the Before/After trees) and the inspector. Drag to another folder, rename and
//  include/exclude have no IPC (BACKEND.md R4): their controls are drawn disabled with the
//  reason as help, and nothing in the plan changes locally.
//

import SwiftUI

// MARK: - Sidebar

struct PlanReviewSidebar: View {
    @ObservedObject var model: PlanReviewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                PlanReviewCapsLabel(text: PlanReviewCopy.destinations)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            PlanReviewScroll {
                VStack(spacing: 1) {
                    row(key: PlanReviewModel.allGroupsKey, label: PlanReviewCopy.allChanges, sub: nil,
                        count: model.plan.count, icon: .list, tone: Theme.fg2, checkbox: false)
                    ForEach(model.plan.groups) { group in
                        row(key: group.id, label: group.label,
                            sub: group.isTrash ? PlanReviewCopy.needsTouchID : PlanReviewCopy.allIncluded,
                            count: group.count, icon: group.isTrash ? .trash : .folder,
                            tone: group.isTrash ? PlanReviewColors.dangerInk : Theme.accent, checkbox: true)
                    }
                }
            }
            // STUB(T04): drag changes onto a folder / rename a folder — BACKEND.md R4.
            Text(PlanReviewCopy.sidebarFoot)
                .font(PlanReviewMetrics.Fonts.foot)
                .foregroundStyle(Theme.fg2)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 14)
                .padding(.horizontal, 8)
        }
        .padding(.top, 8)
        .padding(.horizontal, 8)
        .padding(.bottom, 12)
    }

    private func row(key: String, label: String, sub: String?, count: Int, icon: IconKey, tone: Color,
                     checkbox: Bool) -> some View {
        let selected = model.selectedGroup == key
        return Button {
            model.selectedGroup = key
        } label: {
            HStack(spacing: 8) {
                if checkbox { PlanReviewCheckbox() }
                Icon(icon, size: 13)
                    .foregroundStyle(tone)
                VStack(alignment: .leading, spacing: 2) {
                    Text(label)
                        .font(PlanReviewMetrics.Fonts.sideLabel)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let sub {
                        Text(sub)
                            .font(PlanReviewMetrics.Fonts.sideSub)
                            .foregroundStyle(Theme.fg2)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text("\(count)")
                    .font(PlanReviewMetrics.Fonts.count)
                    .foregroundStyle(Theme.fg2)
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 8)
            .frame(minHeight: 32)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(selected ? Theme.accent.tint(12) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label), \(count) \(count == 1 ? "change" : "changes")\(sub.map { ", \($0)" } ?? "")")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - Middle (list or trees)

struct PlanReviewMiddle: View {
    @ObservedObject var model: PlanReviewModel
    @ReducedMotion private var reduceMotion

    var body: some View {
        let changes = model.visibleChanges
        VStack(spacing: 0) {
            switch model.viewMode {
            case .list:
                if changes.isEmpty {
                    empty
                } else {
                    PlanReviewListHeader(model: model, shown: changes.count)
                    PlanReviewHairline()
                    PlanReviewList(model: model, changes: changes)
                        .id(model.filter)
                        .transition(.opacity)
                }
            case .tree:
                PlanReviewTrees(model: model)
            }
        }
        // Chips crossfade the list over 150 ms; none under Reduce Motion.
        .animation(reduceMotion ? nil : .easeOut(duration: Motion.fastDuration), value: model.filter)
    }

    private var empty: some View {
        let query = model.query.trimmingCharacters(in: .whitespacesAndNewlines)
        return Text(query.isEmpty ? PlanReviewCopy.noneOfType : PlanReviewCopy.noMatch(model.query))
            .font(PlanReviewMetrics.Fonts.emptyList)
            .foregroundStyle(Theme.fg2)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct PlanReviewListHeader: View {
    @ObservedObject var model: PlanReviewModel
    var shown: Int

    var body: some View {
        HStack(spacing: 10) {
            PlanReviewCheckbox()
            PlanReviewCapsLabel(text: model.plan.group(model.selectedGroup)?.label ?? PlanReviewCopy.allChanges)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(PlanReviewCopy.shown(shown))
                .font(PlanReviewMetrics.Fonts.capsNote)
                .foregroundStyle(Theme.fg2)
        }
        .padding(.leading, 12)
        .padding(.trailing, 14)
        .frame(height: PlanReviewMetrics.columnHeaderHeight)
    }
}

private struct PlanReviewList: View {
    @ObservedObject var model: PlanReviewModel
    var changes: [PlanReviewChange]
    @FocusState private var focused: Bool

    var body: some View {
        ScrollViewReader { proxy in
            PlanReviewScroll {
                LazyVStack(spacing: 0) {
                    ForEach(changes) { change in
                        PlanReviewChangeRow(
                            change: change, selected: model.selection == change.id,
                            destination: model.shortDestinationLabel(change), size: model.sizeText(change),
                            rootName: model.plan.sourceRootName
                        ) {
                            model.select(change.id)
                            focused = true
                        }
                        .id(change.id)
                    }
                }
                .padding(.top, 4)
                .padding(.horizontal, 6)
                .padding(.bottom, 12)
            }
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .onKeyPress(.downArrow) {
                model.moveSelection(by: 1)
                if let id = model.selection { proxy.scrollTo(id) }
                return .handled
            }
            .onKeyPress(.upArrow) {
                model.moveSelection(by: -1)
                if let id = model.selection { proxy.scrollTo(id) }
                return .handled
            }
        }
    }
}

struct PlanReviewChangeRow: View {
    let change: PlanReviewChange
    let selected: Bool
    let destination: String
    let size: String
    let rootName: String
    let onSelect: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            PlanReviewCheckbox()
                .frame(width: 20)
            Icon(PlanReviewColors.icon(change.category), size: 12, weight: .semibold)
                .foregroundStyle(PlanReviewColors.tone(change.category))
                .frame(width: 20)
                .help(PlanReviewCopy.opLabel(change.category))
            VStack(alignment: .leading, spacing: 3) {
                Text(PlanReviewCopy.afterName(change))
                    .font(PlanReviewMetrics.Fonts.rowName)
                    .foregroundStyle(change.category == .trash ? PlanReviewColors.dangerInk : Theme.fg1)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(PlanReviewCopy.secondLine(change, rootName: rootName))
                    .font(PlanReviewMetrics.Fonts.rowLine2)
                    .foregroundStyle(Theme.fg2)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if change.category != .trash {
                // STUB(T04): retarget a change to another folder — BACKEND.md R4.
                HStack(spacing: 4) {
                    Text(destination).lineLimit(1).truncationMode(.middle)
                    Icon(.chevDown, size: 10, weight: .semibold)
                }
                .font(PlanReviewMetrics.Fonts.destButton)
                .foregroundStyle(Theme.fg2)
                .padding(.leading, 7)
                .padding(.trailing, 6)
                .frame(height: 22)
                .frame(maxWidth: 170)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.insetFill))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
                .fixedSize(horizontal: true, vertical: false)
                .help(PlanReviewCopy.retargetUnavailable)
            }
            Text(size)
                .font(PlanReviewMetrics.Fonts.size)
                .foregroundStyle(Theme.fg2)
                .lineLimit(1)
                .frame(width: 60, alignment: .trailing)
        }
        .padding(.vertical, 3)
        .padding(.leading, 6)
        .padding(.trailing, 8)
        .frame(minHeight: 42)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(selected ? Theme.accent.tint(12) : .clear))
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, onSelect)
    }

    private var accessibilityText: String {
        var parts = [PlanReviewCopy.opLabel(change.category) + ": " + PlanReviewCopy.afterName(change),
                     PlanReviewCopy.secondLine(change, rootName: rootName)]
        if change.category != .trash { parts.append("to " + destination) }
        if !size.isEmpty { parts.append(size) }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Trees

private struct PlanReviewTrees: View {
    @ObservedObject var model: PlanReviewModel

    var body: some View {
        HStack(spacing: 0) {
            column(.before, title: PlanReviewCopy.before,
                   sub: "\(model.plan.sourceRootDisplay) · \(Set(model.visibleChanges.map(\.sourcePath)).count) files")
            PlanReviewHairline(vertical: true)
            column(.after, title: PlanReviewCopy.after,
                   sub: "\(model.visibleChanges.count) of \(model.visibleChanges.count) changes included")
        }
    }

    private func column(_ side: PlanReviewTree.Side, title: String, sub: String) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                PlanReviewCapsLabel(text: title)
                Text(sub)
                    .font(PlanReviewMetrics.Fonts.treeSub)
                    .foregroundStyle(Theme.fg2)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 14)
            .frame(height: PlanReviewMetrics.columnHeaderHeight)
            PlanReviewHairline()
            PlanReviewScroll {
                LazyVStack(spacing: 0) {
                    ForEach(model.tree(side)) { row in
                        PlanReviewTreeRow(row: row, selected: row.changeID != nil && row.changeID == model.selection) {
                            if row.moreCount != nil {
                                model.showAllRows(side)
                            } else if let id = row.changeID {
                                model.select(id)
                            } else if row.isFolder, !row.isRoot {
                                model.toggleFolder(String(row.id.dropFirst(side.rawValue.count + 1)), side: side)
                            }
                        }
                    }
                }
                .padding(.top, 4)
                .padding(.horizontal, 6)
                .padding(.bottom, 12)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

private struct PlanReviewTreeRow: View {
    let row: PlanReviewTree.Row
    let selected: Bool
    let onTap: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Group {
                if row.isFolder && !row.isRoot {
                    Icon(row.isOpen ? .chevDown : .chevRight, size: 9, weight: .semibold)
                } else {
                    Color.clear
                }
            }
            .frame(width: 12)
            .foregroundStyle(Theme.fg2)
            if row.hasCheckbox { PlanReviewCheckbox() }
            if row.moreCount == nil {
                Icon(icon, size: row.isFolder ? 13 : 12)
                    .foregroundStyle(iconTone)
            }
            Text(row.name)
                .font(row.isFolder ? PlanReviewMetrics.Fonts.treeFolder
                      : row.moreCount != nil ? Font.system(size: 12.5, weight: .medium)
                      : PlanReviewMetrics.Fonts.treeFile)
                .foregroundStyle(nameColor)
                .strikethrough(row.struck)
                .lineLimit(1)
                .truncationMode(row.isFolder ? .tail : .middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let badge = row.badge {
                PlanReviewTag(text: badge.text, background: badgeColor(badge).tint(badge == .renamed ? 10 : 12),
                              foreground: badgeColor(badge).ink)
            }
            if let trailing = row.trailing {
                Text(trailing)
                    .font(PlanReviewMetrics.Fonts.treeSub)
                    .foregroundStyle(Theme.fg2)
                    .lineLimit(1)
            } else if let count = row.count, row.isFolder {
                Text("\(count)")
                    .font(PlanReviewMetrics.Fonts.treeSub)
                    .foregroundStyle(Theme.fg2)
            }
        }
        .padding(.leading, 8 + CGFloat(row.depth) * PlanReviewMetrics.treeIndent)
        .padding(.trailing, 8)
        .frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(selected ? Theme.accent.tint(13) : .clear))
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, onTap)
    }

    private var icon: IconKey {
        if row.isFolder { return row.isTrash ? .trash : .folder }
        let ext = (row.name as NSString).pathExtension.lowercased()
        return ["m4a", "mp3", "wav", "aac", "aiff", "flac"].contains(ext) ? .music : .file
    }

    private var iconTone: Color {
        if row.isFolder { return row.isTrash ? PlanReviewColors.dangerInk : Theme.accent }
        return Theme.fg2
    }

    private var nameColor: Color {
        if row.moreCount != nil { return PlanReviewColors.accentInk }
        if row.isTrash && !row.isFolder { return PlanReviewColors.dangerInk }
        if row.stays { return Theme.fg2 }
        return Theme.fg1
    }

    private func badgeColor(_ badge: PlanReviewTree.Badge) -> Color {
        switch badge {
        case .new, .renamed: return Theme.accent
        case .toTrash: return Theme.danger
        case .copied, .copy: return PlanReviewColors.info
        }
    }

    private var accessibilityText: String {
        var parts = [row.name]
        if row.isFolder, !row.isRoot { parts.append(row.isOpen ? "expanded" : "collapsed") }
        if let badge = row.badge { parts.append(badge.text) }
        if let trailing = row.trailing { parts.append(trailing) }
        if let count = row.count, row.isFolder { parts.append("\(count) \(count == 1 ? "file" : "files")") }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Inspector

struct PlanReviewInspector: View {
    @ObservedObject var model: PlanReviewModel

    var body: some View {
        if let change = model.selectedChange {
            PlanReviewScroll {
                content(change)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Change details")
        } else {
            Text(PlanReviewCopy.inspectorEmpty)
                .font(PlanReviewMetrics.Fonts.empty)
                .foregroundStyle(Theme.fg2)
                .multilineTextAlignment(.center)
                .padding(.vertical, 40)
                .padding(.horizontal, 20)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    @ViewBuilder
    private func content(_ change: PlanReviewChange) -> some View {
        let info = model.fileInfo[change.sourcePath]
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                opPill(change)
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    PlanReviewCheckbox()
                    Text(PlanReviewCopy.include)
                        .font(PlanReviewMetrics.Fonts.include)
                        .foregroundStyle(Theme.fg2)
                }
                .help(PlanReviewCopy.includeUnavailable)
            }
            preview(change, info: info)
            VStack(alignment: .leading, spacing: 6) {
                PlanReviewCapsLabel(text: PlanReviewCopy.name)
                // STUB(T04): rename a change — BACKEND.md R4.
                fieldBox {
                    Text(PlanReviewCopy.afterName(change))
                        .font(PlanReviewMetrics.Fonts.inspField)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .help(PlanReviewCopy.renameUnavailable)
                if change.renamed {
                    (Text(PlanReviewCopy.was + " ").font(PlanReviewMetrics.Fonts.was)
                     + Text(change.beforeName).font(PlanReviewMetrics.Fonts.wasMono))
                        .foregroundStyle(Theme.fg2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                PlanReviewCapsLabel(text: PlanReviewCopy.folder)
                // STUB(T04): pick another folder — BACKEND.md R4.
                fieldBox {
                    HStack(spacing: 6) {
                        Icon(change.category == .trash ? .trash : .folder, size: 12, weight: .semibold)
                            .foregroundStyle(change.category == .trash ? PlanReviewColors.dangerInk : Theme.accent)
                        Text(model.destinationLabel(change))
                            .font(PlanReviewMetrics.Fonts.inspField)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Icon(.chevDown, size: 10, weight: .semibold)
                            .foregroundStyle(Theme.fg2)
                    }
                }
                .help(PlanReviewCopy.retargetUnavailable)
            }
            paths(change)
            if let why = change.why {
                VStack(alignment: .leading, spacing: 6) {
                    PlanReviewCapsLabel(text: PlanReviewCopy.why)
                    Text(ApprovalDisplayText.visible(why))
                        .font(PlanReviewMetrics.Fonts.why)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            facts(change, info: info)
        }
    }

    private func opPill(_ change: PlanReviewChange) -> some View {
        let tone = PlanReviewColors.tone(change.category)
        let neutral = change.category == .move
        return PlanReviewPill(
            icon: PlanReviewColors.icon(change.category), text: PlanReviewCopy.opLabel(change.category),
            background: neutral ? Theme.fg1.opacity(0.07) : tone.tint(13),
            foreground: neutral ? Theme.fg1 : tone.ink)
    }

    private func preview(_ change: PlanReviewChange, info: PlanReviewFileInfo?) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return ZStack(alignment: .bottomLeading) {
            if let image = model.thumbnailImage(for: change) {
                Image(decorative: image, scale: 2)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(8)
            } else {
                PlanReviewStripes()
            }
            Text(PlanReviewFormat.thumbLabel(name: change.beforeName, info: info))
                .font(PlanReviewMetrics.Fonts.thumb)
                .foregroundStyle(Theme.fg2)
                .lineLimit(1)
                .planReviewLineBox(10.5)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Theme.inputBackground))
                .padding(8)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 120)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(PlanReviewFormat.thumbLabel(name: change.beforeName, info: info))
    }

    private func paths(_ change: PlanReviewChange) -> some View {
        let before = model.displayPath(change.sourcePath)
        let after: String
        switch change.category {
        case .trash: after = "~/.Trash/" + change.beforeName
        case .copy: after = PlanReviewCopy.copyAt + model.displayPath(change.destinationPath ?? "")
        case .move, .rename: after = model.displayPath(change.destinationPath ?? "")
        }
        return Grid(alignment: .topLeading, horizontalSpacing: 10, verticalSpacing: 6) {
            GridRow {
                Text(PlanReviewCopy.before).font(PlanReviewMetrics.Fonts.pathLabel).foregroundStyle(Theme.fg2)
                    .frame(width: 52, alignment: .leading)
                    .planReviewLineHeight(1.45, size: 11.5)
                Text(before).font(PlanReviewMetrics.Fonts.path)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .planReviewLineHeight(1.45, size: 11.5)
            }
            GridRow {
                Text(PlanReviewCopy.after).font(PlanReviewMetrics.Fonts.pathLabel).foregroundStyle(Theme.fg2)
                    .frame(width: 52, alignment: .leading)
                    .planReviewLineHeight(1.45, size: 11.5)
                Text(after).font(PlanReviewMetrics.Fonts.path)
                    .foregroundStyle(change.category == .trash ? PlanReviewColors.dangerInk : Theme.fg1)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .planReviewLineHeight(1.45, size: 11.5)
            }
        }
    }

    private func facts(_ change: PlanReviewChange, info: PlanReviewFileInfo?) -> some View {
        var rows: [(String, String)] = [
            (PlanReviewCopy.kind, PlanReviewFormat.kind(name: change.beforeName, isFolder: info?.isFolder ?? false)),
        ]
        if let size = info?.size { rows.append((PlanReviewCopy.size, PlanReviewFormat.size(bytes: size))) }
        if let date = info?.modified { rows.append((PlanReviewCopy.modified, PlanReviewFormat.modified(date))) }
        if let conflict = PlanReviewCopy.conflict(change.op.overwritePolicy) {
            rows.append((PlanReviewCopy.ifTaken, conflict))
        }
        return Grid(alignment: .topLeading, horizontalSpacing: 10, verticalSpacing: 5) {
            ForEach(rows, id: \.0) { key, value in
                GridRow {
                    Text(key).foregroundStyle(Theme.fg2).frame(width: 70, alignment: .leading)
                        .planReviewLineHeight(1.35, size: 12)
                    Text(value).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .planReviewLineHeight(1.35, size: 12)
                }
            }
        }
        .font(PlanReviewMetrics.Fonts.fact)
    }

    private func fieldBox<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(.horizontal, 8)
            .frame(height: 28)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.inputBackground))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Theme.glassStroke, lineWidth: 1))
    }
}
