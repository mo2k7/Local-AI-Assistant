//
//  PaletteModel.swift
//  AIAgentUI
//
//  Redesign T03 · Command palette 1b "Preview beside the panel"
//  (reference/Palette.logic.md, variant b).
//
//  The data the palette lists (`PaletteItem`, `PaletteCatalog`), the search and
//  grouping rules (`PaletteSearch`, the prototype's `score` / `groups`), and the
//  palette's own UI state (`PaletteModel`: open, query, selection, drill-in stack,
//  toast). One model drives both windows: the list inside the panel and the
//  preview card beside it.
//
//  Nothing here decides anything for the agent. Every item runs a closure the
//  host injected (see `PaletteLiveCatalog.swift`); items with no real path are
//  listed as unavailable and never run.
//

import Foundation
import Observation

// MARK: - Copy (reference/Palette.copy.md, verbatim)

enum PaletteCopy {
    // Group labels (`static GL`).
    static let groupRun = "Current Task"
    static let groupAgents = "Agents"
    static let groupSkills = "Skills"
    static let groupScreen = "For What's on Screen"
    static let groupPinned = "Pinned"
    static let groupTasks = "Recent Tasks"
    static let groupFiles = "Recent Files"
    static let groupActions = "Actions"
    static let groupTools = "Tools"
    static let groupSettings = "Settings"
    static let groupAsk = "Ask the Agent"
    /// Not in the deck: search results for the session's notes (`notes.list`).
    static let groupNotes = "Notes"

    // Search field.
    static let placeholderIdle = "Search actions, tasks and files, or ask…"
    static let placeholderBusy = "Search, or type a correction…"
    static func placeholderFilter(_ menuTitle: String) -> String { "Filter " + menuTitle.lowercased() + "…" }
    static let escape = "esc"
    static let escapeBack = "esc Back"
    static let backHelp = "Back (Esc)"

    // Footer.
    static let navigate = "↑↓ Navigate"
    static let returnKey = "⏎"
    static let commandReturnKey = "⌘⏎"

    // Ask the Agent.
    static let noCommandsMatch = "No commands match"
    static func newTask(_ modeName: String, deepThink: Bool) -> String {
        "New task · " + modeName + (deepThink ? " · Deep Think" : "")
    }
    static let ask = "Ask"
    static let askInPlan = "Ask in Plan"
    static let startsNewTask = "Starts a new task"
    static let anythingRisky = "Anything risky still stops and asks you first."
    static let noneAttached = "None attached"
    static func toastNewTask(_ raw: String) -> String { "New task: " + raw }
    static func toastNewTaskInPlan(_ raw: String) -> String { "New task in Plan: " + raw }

    // Menus (`mk`).
    static func menuToast(_ title: String, _ label: String, busy: Bool) -> String {
        "\(title): \(label)" + (busy ? " · from your next message" : "")
    }
    static let choose = "Choose"
    static let current = "Current"
    static let yes = "Yes"

    // Not in the deck. Honest copy for paths that don't exist yet (BACKEND.md R7)
    // and for the owner's reply to a plan; the wording follows T02's composer.
    static let notAvailableYet = "Not available yet"
    static let correctionsUnavailable = "Corrections while it runs aren't available yet"
    static let correctionsUnavailableDetail =
        "Stop the task, or wait for it to finish, then ask again. Nothing was sent."
    static let pauseUnavailableDetail =
        "Pausing a running task isn't available yet. Stop is always available."
    static let replyToPlan = "Sends as your reply to the plan"

    /// Toast timing (`plToast 2.3s ease forwards`).
    static let toastDuration: Duration = .milliseconds(2300)
}

// MARK: - Items

/// A result group (`static GL` keys). Order is decided by `PaletteSearch`.
enum PaletteGroupKind: String, CaseIterable, Sendable {
    case run, screen, pinned, tasks, files, actions, tools, settings, notes, ask, menu
    /// Session 4: live agent runs (⌘1–9) and skills.
    case agents, skills

    var label: String {
        switch self {
        case .run: return PaletteCopy.groupRun
        case .screen: return PaletteCopy.groupScreen
        case .pinned: return PaletteCopy.groupPinned
        case .tasks: return PaletteCopy.groupTasks
        case .files: return PaletteCopy.groupFiles
        case .actions: return PaletteCopy.groupActions
        case .tools: return PaletteCopy.groupTools
        case .settings: return PaletteCopy.groupSettings
        case .notes: return PaletteCopy.groupNotes
        case .ask: return PaletteCopy.groupAsk
        case .menu: return ""
        case .agents: return PaletteCopy.groupAgents
        case .skills: return PaletteCopy.groupSkills
        }
    }
}

/// The colour behind an item's tile, chip or list icon. Resolved to `Theme` in the views.
enum PaletteTone: Equatable, Sendable {
    /// `--primary-blue`
    case accent
    /// `--status-tool-call`
    case toolCall
    /// `--status-streaming`
    case streaming
    /// `--info`
    case info
    case success
    case warning
    case danger
    /// `--fg-1` (Stop Task's tile).
    case ink
}

struct PaletteChip: Equatable, Sendable {
    let text: String
    let tone: PaletteTone
}

struct PaletteFact: Equatable, Sendable {
    let key: String
    let value: String
    /// `f[2]`: drawn in SF Mono 11.5 (paths, URLs).
    var isMono: Bool = false
}

struct PaletteListRow: Equatable, Sendable {
    let icon: IconKey
    let text: String
    var meta: String = ""
    /// `x[3]`; `nil` = `--fg-2`.
    var tone: PaletteTone?
}

struct PaletteNote: Equatable, Sendable {
    let icon: IconKey
    let text: String
    /// `note[2]`; `nil` = `--fg-2`.
    var tone: PaletteTone?
}

/// What the preview card shows for an item (`pv` in the logic).
struct PalettePreview: Equatable, Sendable {
    /// Overrides the item's title / subtitle in the card header.
    var title: String?
    var subtitle: String?
    /// `thumb`: striped placeholder with a mono label (files only).
    var thumb: String?
    var quote: String?
    var desc: String?
    /// `opts`: the drill-in menu whose options are listed (Mode, Model, …).
    var optionsMenu: String?
    var facts: [PaletteFact] = []
    var listTitle: String?
    var list: [PaletteListRow] = []
    var mono: String?
    var note: PaletteNote?

    init(title: String? = nil, subtitle: String? = nil, thumb: String? = nil, quote: String? = nil,
         desc: String? = nil, optionsMenu: String? = nil, facts: [PaletteFact] = [],
         listTitle: String? = nil, list: [PaletteListRow] = [], mono: String? = nil, note: PaletteNote? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.thumb = thumb
        self.quote = quote
        self.desc = desc
        self.optionsMenu = optionsMenu
        self.facts = facts
        self.listTitle = listTitle
        self.list = list
        self.mono = mono
        self.note = note
    }
}

/// What running an item asks the palette to do next (the prototype's `run()` return).
enum PaletteOutcome: Equatable, Sendable {
    /// Close the palette without a toast.
    case close
    /// Close and show a toast (`flash`).
    case toast(String)
    /// Keep the typed request until its delivery callback finishes.
    case stayOpen
    /// Open a sub-list in place.
    case drill(String)
}

/// Lets an action show a toast later (e.g. once a note has been saved).
struct PaletteActionContext {
    let showToast: @MainActor (String) -> Void
    let finishAsk: @MainActor (_ sent: Bool, _ message: String?) -> Void
}

typealias PaletteRun = @MainActor (PaletteActionContext) -> PaletteOutcome

/// The ⌘⏎ action (`alt`).
struct PaletteAlt {
    let label: String
    let run: PaletteRun
}

/// One row in the palette.
struct PaletteItem: Identifiable {
    let id: String
    var group: PaletteGroupKind
    var icon: IconKey
    var tone: PaletteTone?
    var title: String
    var subtitle: String?
    /// `kw`: extra search words.
    var keywords: String = ""
    /// `kbd`: shown only for shortcuts the app really binds.
    var shortcut: String?
    var chip: PaletteChip?
    /// `cur`: the checked option in a sub-list.
    var isCurrent: Bool = false
    /// `drill`: the sub-list this item opens (also opened by →).
    var drill: String?
    /// `verb`: the ⏎ label in the footer and on the card's primary button.
    var verb: String = "Open"
    var alt: PaletteAlt?
    var preview = PalettePreview()
    /// `nil` = listed but can't run (no app path yet). `unavailableReason` says why.
    var run: PaletteRun?
    var unavailableReason: String?

    var isEnabled: Bool { run != nil }
}

/// A drill-in sub-list (`menu(key)`).
struct PaletteMenu {
    let key: String
    let title: String
    var items: [PaletteItem]
}

/// Everything the palette can list right now. Rebuilt by the host from live state.
struct PaletteCatalog {
    var items: [PaletteItem] = []
    var menus: [String: PaletteMenu] = [:]
    /// A task is running (or waiting on an approval).
    var isBusy: Bool = false
    /// Group notes before you type (`'Clean up Downloads · 7.2s'`, `'Safari · Finder'`).
    var runNote: String = ""
    var screenNote: String = ""
    /// Rows a group shows before you type (all of them while searching).
    var defaultLimits: [PaletteGroupKind: Int] = [:]
    /// Builds the "Ask the Agent" row for the typed text (`nil`: no Ask row).
    var makeAsk: (_ raw: String) -> PaletteItem? = { _ in nil }

    func menu(_ key: String) -> PaletteMenu? { menus[key] }
}

/// One rendered group.
struct PaletteGroup: Identifiable {
    var id: String { kind.rawValue + ":" + label }
    let kind: PaletteGroupKind
    let label: String
    let note: String
    let items: [PaletteItem]
}

// MARK: - Search (the prototype's `score` and `groups`)

enum PaletteSearch {
    /// Default order before typing (`order` in `groups`).
    static func defaultOrder(busy: Bool) -> [PaletteGroupKind] {
        [.agents] + (busy ? [.run, .screen, .pinned, .tasks, .files] : [.screen, .pinned, .tasks, .files])
    }

    /// Order of matches while searching (best group first, this order breaks ties).
    static let searchOrder: [PaletteGroupKind] = [.run, .agents, .actions, .pinned, .screen, .settings, .tools,
                                                  .skills, .tasks, .notes, .files]

    /// Words a sentence search ignores.
    static let stopWords: Set<String> = ["the", "and", "for", "from", "with", "my", "last", "this", "that",
                                         "find", "make", "all", "into", "out", "year", "week", "what", "how",
                                         "can", "you", "please"]

    /// Matches per group while searching.
    static let perGroupLimit = 4

    /// `score(it, w)`: 100 title prefix, 80 word prefix, 60 contains, 45 keyword prefix,
    /// 25 subtitle contains, 0 no match.
    static func score(_ item: PaletteItem, word: String) -> Double {
        let title = item.title.lowercased()
        if title.hasPrefix(word) { return 100 }
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "–-/.…"))
        if title.components(separatedBy: separators).contains(where: { !$0.isEmpty && $0.hasPrefix(word) }) {
            return 80
        }
        if title.contains(word) { return 60 }
        if item.keywords.lowercased().split(separator: " ").contains(where: { $0.hasPrefix(word) }) { return 45 }
        if (item.subtitle ?? "").lowercased().contains(word) { return 25 }
        return 0
    }

    /// A complete command label takes precedence over word-prefix matches. Recent task
    /// titles can themselves be prompts, so they keep the ordinary sentence behavior.
    private static let exactCommandScore: Double = 110
    private static let commandGroups: Set<PaletteGroupKind> = [.run, .screen, .pinned, .actions, .tools, .settings, .skills]

    /// The words of a query.
    static func words(_ query: String) -> [String] {
        query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    /// True when the query reads as a sentence for the agent rather than a command search.
    static func isSentence(words: [String], best: Double) -> Bool {
        best < exactCommandScore && (words.count >= 3 || (words.count >= 2 && best < 80))
    }

    /// The groups to show for `query`, or the open sub-list's items.
    static func groups(catalog: PaletteCatalog, query: String, stack: [String]) -> [PaletteGroup] {
        if let key = stack.last {
            // A live menu may disappear before its owner presses Return.
            guard let menu = catalog.menu(key) else { return [] }
            let words = words(query)
            let items = words.isEmpty ? menu.items : menu.items.filter { item in
                words.allSatisfy { score(item, word: $0) > 0 }
            }
            return [PaletteGroup(kind: .menu, label: menu.title, note: "", items: items)]
        }

        let all = catalog.items
        let words = words(query)
        if words.isEmpty {
            return defaultOrder(busy: catalog.isBusy).compactMap { kind in
                let matching = all.filter { $0.group == kind }
                let items = catalog.defaultLimits[kind].map { Array(matching.prefix($0)) } ?? matching
                guard !items.isEmpty else { return nil }
                let note = kind == .run ? catalog.runNote : kind == .screen ? catalog.screenNote : ""
                return PaletteGroup(kind: kind, label: kind.label, note: note, items: items)
            }
        }

        let labelPunctuation = CharacterSet(charactersIn: "….")
        let commandLabel = words.joined(separator: " ").trimmingCharacters(in: labelPunctuation)
        var scored: [(item: PaletteItem, score: Double, index: Int)] = all.enumerated().compactMap { index, item in
            if commandGroups.contains(item.group),
               Self.words(item.title).joined(separator: " ").trimmingCharacters(in: labelPunctuation) == commandLabel {
                return (item, exactCommandScore, index)
            }
            let value = words.map { score(item, word: $0) }.min() ?? 0
            return value > 0 ? (item, value, index) : nil
        }
        let best = scored.map(\.score).max() ?? 0
        let sentence = isSentence(words: words, best: best)
        if sentence {
            let keys = words.filter { $0.count >= 3 && !stopWords.contains($0) }
            scored = all.enumerated().compactMap { index, item in
                let value = keys.isEmpty ? 0 : (keys.map { score(item, word: $0) }.max() ?? 0) * 0.5
                return value >= 20 ? (item, value, index) : nil
            }
        }

        let grouped: [(group: PaletteGroup, best: Double, order: Int)] = searchOrder.enumerated().compactMap { order, kind in
            let matches = scored.filter { $0.item.group == kind }
                .sorted { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
            guard let top = matches.first else { return nil }
            let group = PaletteGroup(kind: kind, label: kind.label, note: "",
                                     items: matches.prefix(perGroupLimit).map(\.item))
            return (group, top.score, order)
        }
        let ordered = grouped.sorted { $0.best != $1.best ? $0.best > $1.best : $0.order < $1.order }.map(\.group)

        let raw = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let askItem = catalog.makeAsk(raw) else { return ordered }
        let ask = PaletteGroup(kind: .ask, label: PaletteGroupKind.ask.label,
                               note: scored.isEmpty ? PaletteCopy.noCommandsMatch : "", items: [askItem])
        return sentence ? [ask] + ordered : ordered + [ask]
    }
}

// MARK: - Model

/// A toast shown after the palette closes (`flash`).
struct PaletteToast: Equatable, Identifiable {
    let id = UUID()
    let text: String
    var isFailure = false
}

/// The keys the search field forwards (KEYS row of the task spec).
enum PaletteKey: Equatable, Sendable {
    case up, down, enter, commandEnter, escape, backspaceOnEmpty, rightAtEnd
}

/// The palette's state, shared by the list in the panel and the preview card.
@MainActor
@Observable
final class PaletteModel {
    /// A reply belongs only to the action and interaction that requested it.
    private var interaction = 0
    private var pendingAsk: Int?
    var isAwaitingAsk: Bool { pendingAsk != nil }

    private(set) var isOpen: Bool
    private(set) var query: String = ""
    private(set) var selection: Int = 0
    private struct DrillLevel {
        let key: String
        var title: String?
        var parentQuery = ""
        var sourceID: String?
    }

    private var levels: [DrillLevel]
    /// Open sub-lists, innermost last.
    var stack: [String] { levels.map(\.key) }
    private(set) var toast: PaletteToast?
    /// Bumped to put the caret in the search field.
    private(set) var focusRequest = 0
    /// Selection changes from typing or navigating should scroll immediately.
    /// Mouse hover selects a row without scrolling.
    private(set) var scrollRequest = 0

    init(isOpen: Bool = false, query: String = "", selection: Int = 0, stack: [String] = []) {
        self.isOpen = isOpen
        self.query = query
        self.selection = selection
        self.levels = stack.map { DrillLevel(key: $0) }
    }

    // MARK: Open and close

    /// Opens fresh (empty query, top item, no sub-list) and focuses the field.
    func open() {
        interaction += 1
        pendingAsk = nil
        toast = nil
        query = ""
        selection = 0
        levels = []
        isOpen = true
        focusRequest += 1
    }

    func close() {
        interaction += 1
        pendingAsk = nil
        isOpen = false
    }

    /// ⌘K: opens or closes.
    func toggle() {
        if isOpen { close() } else { open() }
    }

    // MARK: Query and selection

    func setQuery(_ text: String) {
        guard text != query else { return }
        interaction += 1
        pendingAsk = nil
        if toast?.isFailure == true { toast = nil }
        query = text
        selection = 0
        scrollRequest += 1
    }

    func clearQuery() {
        setQuery("")
        focusRequest += 1
    }

    func select(_ index: Int) {
        guard index != selection else { return }
        interaction += 1
        selection = index
    }

    func groups(in catalog: PaletteCatalog) -> [PaletteGroup] {
        PaletteSearch.groups(catalog: catalog, query: query, stack: stack)
    }

    func flatItems(in catalog: PaletteCatalog) -> [PaletteItem] {
        groups(in: catalog).flatMap(\.items)
    }

    /// The selection clamped to the visible rows (`sel = min(v.sel, flat.length - 1)`).
    func clampedSelection(count: Int) -> Int {
        max(0, min(selection, count - 1))
    }

    func currentItem(in catalog: PaletteCatalog) -> PaletteItem? {
        let flat = flatItems(in: catalog)
        guard !flat.isEmpty else { return nil }
        return flat[clampedSelection(count: flat.count)]
    }

    /// The open sub-list's title (the back chip), if any.
    func crumb(in catalog: PaletteCatalog) -> String? {
        guard let level = levels.last else { return nil }
        return catalog.menu(level.key)?.title ?? level.title ?? level.key
    }

    func placeholder(in catalog: PaletteCatalog) -> String {
        if let crumb = crumb(in: catalog) { return PaletteCopy.placeholderFilter(crumb) }
        return catalog.isBusy ? PaletteCopy.placeholderBusy : PaletteCopy.placeholderIdle
    }

    func escapeLabel(in catalog: PaletteCatalog) -> String {
        crumb(in: catalog) == nil ? PaletteCopy.escape : PaletteCopy.escapeBack
    }

    // MARK: Keys

    /// Handles one key from the search field. Returns false when the key isn't the
    /// palette's (the field then handles it, e.g. a normal → or ⌫).
    @discardableResult
    func handle(_ key: PaletteKey, in catalog: PaletteCatalog) -> Bool {
        let flat = flatItems(in: catalog)
        let count = flat.count
        let current = clampedSelection(count: count)
        switch key {
        case .down:
            select((current + 1) % max(1, count))
            scrollRequest += 1
            return true
        case .up:
            select((current - 1 + max(1, count)) % max(1, count))
            scrollRequest += 1
            return true
        case .enter, .commandEnter:
            if count > 0 { run(flat[current], alt: key == .commandEnter, in: catalog) }
            return true
        case .escape:
            if !stack.isEmpty {
                back(in: catalog)
            } else if !query.isEmpty {
                clearQuery()
            } else {
                close()
            }
            return true
        case .backspaceOnEmpty:
            guard query.isEmpty, !stack.isEmpty else { return false }
            back(in: catalog)
            return true
        case .rightAtEnd:
            guard count > 0, flat[current].drill != nil else { return false }
            run(flat[current], alt: false, in: catalog)
            return true
        }
    }

    /// The back chip and Esc / ⌫ inside a sub-list.
    func back(in catalog: PaletteCatalog) {
        guard let level = levels.popLast() else { return }
        interaction += 1
        pendingAsk = nil
        query = level.parentQuery
        selection = level.sourceID.flatMap { sourceID in
            flatItems(in: catalog).firstIndex { $0.id == sourceID }
        } ?? 0
        focusRequest += 1
        scrollRequest += 1
    }

    // MARK: Running

    /// `exec(it, alt)`: runs the item (or its ⌘⏎ action), then drills, toasts or closes.
    func run(_ item: PaletteItem, alt: Bool, in catalog: PaletteCatalog) {
        guard isOpen, item.group != .ask || !isAwaitingAsk else { return }
        let action: PaletteRun?
        if alt {
            action = item.isEnabled ? item.alt?.run : nil
        } else {
            action = item.run
        }
        guard let action else { return }
        interaction += 1
        let request = interaction
        let context = PaletteActionContext(
            showToast: { [weak self] text in
                guard let self, self.interaction == request else { return }
                self.flash(text)
            },
            finishAsk: { [weak self] sent, message in
                self?.finishAsk(request, sent: sent, message: message)
            })
        switch action(context) {
        case .stayOpen:
            // An injected client may have already completed synchronously.
            if interaction == request { pendingAsk = request }
        case .drill(let key):
            guard let menu = catalog.menu(key) else { return }
            levels.append(DrillLevel(key: key, title: menu.title, parentQuery: query, sourceID: item.id))
            query = ""
            selection = menu.items.firstIndex(where: \.isCurrent) ?? 0
            scrollRequest += 1
            focusRequest += 1
        case .toast(let text):
            flash(text)
        case .close:
            resetAndClose()
        }
    }

    private func finishAsk(_ request: Int, sent: Bool, message: String?) {
        if pendingAsk == request { pendingAsk = nil }
        guard isOpen, interaction == request else { return }
        interaction += 1
        if sent { resetAndClose() } else { focusRequest += 1 }
        if let message { toast = PaletteToast(text: message, isFailure: !sent) }
    }

    /// Closes the palette and shows `text` for 2.3 s (`flash`).
    func flash(_ text: String) {
        resetAndClose()
        toast = PaletteToast(text: text)
    }

    /// Hides `toast` if it is still the one shown.
    func dismissToast(_ id: PaletteToast.ID) {
        guard toast?.id == id else { return }
        toast = nil
    }

    private func resetAndClose() {
        pendingAsk = nil
        isOpen = false
        query = ""
        levels = []
        selection = 0
    }
}
