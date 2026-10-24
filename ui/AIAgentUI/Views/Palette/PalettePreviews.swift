//
//  PalettePreviews.swift
//  AIAgentUI
//
//  Redesign T03: Preview fixtures and galleries for every prototype state of the
//  palette (reference/Palette.logic.md `demo`): Default, Typing a Command, Typing a
//  Sentence, Sub-list, Task Preview, File Preview, Closed, plus the toast and the
//  edge flip, idle and running, in light, dark and Reduce Motion.
//
//  DEBUG only. The fixture catalog is the prototype's demo data, verbatim; the
//  live palette (`PaletteLiveHost`) never reaches it.
//

#if DEBUG && os(macOS)
import SwiftUI

// MARK: - Fixture catalog (the prototype's `catalog()` and `menu()`)

@MainActor
enum PaletteFixtures {
    private static func toast(_ text: String) -> PaletteRun { { _ in .toast(text) } }
    private static func drillRun(_ key: String) -> PaletteRun { { _ in .drill(key) } }

    private static func fact(_ key: String, _ value: String, mono: Bool = false) -> PaletteFact {
        PaletteFact(key: key, value: value, isMono: mono)
    }

    private static func row(_ icon: IconKey, _ text: String, _ meta: String, _ tone: PaletteTone? = nil) -> PaletteListRow {
        PaletteListRow(icon: icon, text: text, meta: meta, tone: tone)
    }

    static func catalog(busy: Bool, mode: ExecutionMode = .direct, deep: Bool = false,
                        think: String = "Standard", model: String = "Gemini 2.5 Pro",
                        look: String = "System") -> PaletteCatalog {
        var items: [PaletteItem] = []
        let modeName = mode.displayName
        let style = PaletteLiveCatalog.modeStyle(mode)

        if busy {
            items.append(PaletteItem(
                id: "stop", group: .run, icon: .stop, tone: .ink, title: "Stop Task",
                subtitle: "Cancels du -sh · nothing on disk has changed", keywords: "cancel halt kill", shortcut: "⌘.",
                verb: "Stop",
                preview: PalettePreview(
                    subtitle: "Clean up Downloads · running for 7.2s",
                    desc: "Cancels the running command. It only reads sizes, so nothing on disk has changed. Finished steps stay on the timeline.",
                    facts: [fact("Step", "Running command"), fact("Elapsed", "7.2s"), fact("Changed so far", "Nothing")],
                    mono: "$ du -sh ~/Downloads/* | sort -rh | head -5\n3.2G  Xcode_26.0.1.xip\n1.1G  Docker.dmg"),
                run: toast("Stop sent · the current step is cancelled")))
            items.append(PaletteItem(
                id: "pause", group: .run, icon: .pause, title: "Pause After This Step",
                subtitle: "Lets du -sh finish, then waits for you", keywords: "hold wait", shortcut: "⌘⇧P", verb: "Pause",
                preview: PalettePreview(
                    desc: "The current command finishes. The agent then waits before its next step. Resume from the timeline or from here.",
                    facts: [fact("Next step", "Check which files are open"), fact("Resume", "⌘⇧P again")]),
                run: toast("Pauses after du -sh finishes")))
            items.append(PaletteItem(
                id: "correct", group: .run, icon: .pencil, tone: .accent, title: "Send a Correction…",
                subtitle: "Type in the field · applies from the next step", keywords: "steer change tell", verb: "Write",
                preview: PalettePreview(
                    quote: "Skip the installers and keep anything from this week.",
                    desc: "Your words land on the timeline as a You step. The agent reads them before its next step and says what it changed."),
                run: toast("Type your correction in the field below")))
        }

        items.append(PaletteItem(
            id: "sum", group: .screen, icon: .globe, tone: .accent, title: "Summarize This Page",
            subtitle: "Safari · Swift Concurrency | Apple Developer", keywords: "safari web read tldr", verb: "Ask",
            alt: PaletteAlt(label: "Ask in Teacher", run: toast("New task in Teacher: Summarize this page")),
            preview: PalettePreview(
                facts: [fact("Page", "Swift Concurrency | Apple Developer"),
                        fact("URL", "developer.apple.com/documentation/swift/concurrency", mono: true),
                        fact("Reads", "Page text only, no screenshot"),
                        fact("Mode", modeName + " · Deep Think " + (deep ? "on" : "off"))],
                note: PaletteNote(icon: .shield, text: "Starts a new task. Reading a page never needs approval.")),
            run: toast(busy ? "Queued after the current task" : "New task: Summarize this page")))
        items.append(PaletteItem(
            id: "sel", group: .screen, icon: .finder, tone: .accent, title: "Attach Finder Selection",
            subtitle: "3 files in ~/Documents/School/Physics", keywords: "files selected add", shortcut: "⌘⇧F",
            verb: "Attach",
            preview: PalettePreview(
                listTitle: "Selected in Finder",
                list: [row(.file, "Syllabus-PHYS210.pdf", "412 KB"), row(.file, "Week 6 – Thermodynamics.key", "18.4 MB"),
                       row(.file, "Lab notes.md", "6 KB")],
                note: PaletteNote(icon: .lock, text: "Attached files are read only when the agent needs them.")),
            run: toast("Attached 3 files to your next message")))
        items.append(PaletteItem(
            id: "scr", group: .screen, icon: .screen, title: "Read My Screen", subtitle: "Front window only · Safari",
            keywords: "screenshot ocr capture", shortcut: "⌘⇧S", verb: "Capture",
            preview: PalettePreview(
                facts: [fact("Captures", "Safari, front window"),
                        fact("How", "Screenshot and text recognition, on this Mac"),
                        fact("Permission", "Screen Recording · granted")],
                note: PaletteNote(icon: .lock, text: "The capture is attached to your next message. It is never sent on its own.")),
            run: toast("Screen attached to your next message")))

        items.append(PaletteItem(
            id: "mode", group: .pinned, icon: style.icon, tone: style.tone, title: "Switch Mode…",
            subtitle: modeName + " now" + (busy ? " · applies to your next message" : ""), keywords: "direct plan teacher",
            shortcut: "⌘1–3", drill: "mode", verb: "Choose", preview: PalettePreview(optionsMenu: "mode"),
            run: { _ in .drill("mode") }))
        items.append(PaletteItem(
            id: "deep", group: .pinned, icon: .brain, tone: .info, title: "Deep Think",
            subtitle: deep ? "On · stays on until you turn it off" : "Off", keywords: "reasoning slow careful think",
            shortcut: "⌘⇧D", chip: deep ? PaletteChip(text: "On", tone: .info) : nil, verb: deep ? "Turn Off" : "Turn On",
            preview: PalettePreview(
                desc: "Thinks longer before acting. Every message uses the High thinking level until you turn it off.",
                facts: [fact("Now", deep ? "On" : "Off"), fact("Applies to", "Every message"),
                        fact("Also", "/deep in the field", mono: true)]),
            run: toast("Deep Think " + (deep ? "off" : "on until you turn it off"))))
        items.append(PaletteItem(
            id: "note", group: .pinned, icon: .note, title: "New Note from Reply", subtitle: "Saves the last answer to Notes",
            keywords: "save summary", shortcut: "⌘⇧N", verb: "Save",
            preview: PalettePreview(
                quote: "Done. All 38 files are in Archive/2026-10, and Downloads went from 9.4 GB to 3.3 GB.",
                facts: [fact("Note title", "Downloads cleanup"), fact("Tags", "files, cleanup")]),
            run: toast("Saved to Notes · \"Downloads cleanup\"")))
        items.append(PaletteItem(
            id: "term", group: .pinned, icon: .terminal, title: "Open Terminal Panel",
            subtitle: busy ? "1 command running" : "12 commands today · last exit 0",
            keywords: "shell console commands history", shortcut: "⌘J", verb: "Open",
            preview: PalettePreview(
                desc: "Every command the agent runs, live, with exit status and duration. History is collapsed by default.",
                mono: busy ? "$ du -sh ~/Downloads/* | sort -rh | head -5\n3.2G  Xcode_26.0.1.xip"
                    : "$ du -sh ~/Downloads/* | sort -rh | head -5\n…5 lines · exit 0 · 2.4s"),
            run: toast("Terminal panel opened")))

        items.append(PaletteItem(
            id: "t1", group: .tasks, icon: .check, tone: .success, title: "Clean up Downloads",
            subtitle: "Direct · Today 9:41",
            keywords: "archive files",
            chip: busy ? PaletteChip(text: "Running", tone: .toolCall) : PaletteChip(text: "Done", tone: .success),
            verb: "Open", alt: PaletteAlt(label: "Run Again", run: toast("New task: Clean up Downloads")),
            preview: PalettePreview(
                facts: [fact("Mode", "Direct"), fact("Took", "13.8s · 6 steps"),
                        fact("Changed", "38 files moved to Archive/2026-10")],
                listTitle: "Steps",
                list: [row(.search, "Searched ~/Downloads", "1.6s"), row(.terminal, "Ran du -sh … | head -5", "2.4s"),
                       row(.lock, "Checked open files", "1.0s"), row(.check, "Approved once", "0:06", .success),
                       row(.move, "Moved 38 files", "2.4s")],
                note: PaletteNote(icon: .alert,
                                  text: "Not verified: Q3-Board-Deck.key was open in Keynote, so its checksum was not compared.",
                                  tone: .warning)),
            run: toast("Opened receipt · Clean up Downloads")))
        items.append(PaletteItem(
            id: "t2", group: .tasks, icon: .check, tone: .success, title: "Study guide from Week 6 slides",
            subtitle: "Teacher · Yesterday", keywords: "physics thermodynamics flashcards midterm",
            chip: PaletteChip(text: "Done", tone: .success), verb: "Open",
            alt: PaletteAlt(label: "Run Again", run: toast("New task: Study guide from Week 6 slides")),
            preview: PalettePreview(
                facts: [fact("Mode", "Teacher"), fact("Took", "1:12 · 9 steps"),
                        fact("Made", "Note: Thermodynamics study guide, 2 pages and 24 flashcards")],
                listTitle: "Steps",
                list: [row(.search, "Found 3 decks in School/Physics", "0.9s"),
                       row(.file, "Read Week 6 – Thermodynamics.key", "6.1s"),
                       row(.note, "Wrote the study guide", "38s"), row(.note, "Made 24 flashcards", "21s")]),
            run: toast("Opened receipt · Study guide")))
        items.append(PaletteItem(
            id: "t3", group: .tasks, icon: .x, tone: .danger, title: "Run tests in ~/Code/ledger",
            subtitle: "Direct · Monday", keywords: "swift test code", chip: PaletteChip(text: "Failed", tone: .danger),
            verb: "Open", alt: PaletteAlt(label: "Run Again", run: toast("New task: Run tests in ~/Code/ledger")),
            preview: PalettePreview(
                facts: [fact("Took", "41.0s · 4 steps"), fact("Result", "2 of 118 tests failed"), fact("Changed", "Nothing")],
                mono: "$ swift test\n✗ testCurrencyRounding\n✗ testImportCSVWithBOM\nExecuted 118 tests, with 2 failures"),
            run: toast("Opened receipt · Run tests")))

        func file(_ id: String, _ title: String, _ where_: String, _ thumb: String, _ facts: [PaletteFact],
                  _ desc: String? = nil) -> PaletteItem {
            PaletteItem(
                id: id, group: .files, icon: .file, tone: .accent, title: title, subtitle: where_, keywords: "document",
                verb: "Attach", alt: PaletteAlt(label: "Open in Viewer", run: toast("Opened " + title + " in the viewer")),
                preview: PalettePreview(thumb: thumb, desc: desc, facts: facts + [fact("Where", where_, mono: true)]),
                run: toast("Attached " + title))
        }
        items.append(file("f1", "Week 6 – Thermodynamics.key", "~/Documents/School/Physics", "KEY · 24 slides",
                          [fact("Kind", "Keynote presentation"), fact("Size", "18.4 MB"), fact("Modified", "Oct 15, 2026")]))
        items.append(file("f2", "Syllabus-PHYS210.pdf", "~/Documents/School/Physics", "PDF · 6 pages",
                          [fact("Kind", "PDF document"), fact("Size", "412 KB"), fact("Modified", "Sep 2, 2026")],
                          "PHYS 210 · Thermal Physics. Midterm on Nov 4 covers chapters 1 to 6."))
        items.append(file("f3", "tax-2025-final.pdf", "~/Documents/Taxes", "PDF · 14 pages",
                          [fact("Kind", "PDF document"), fact("Size", "2.1 MB"), fact("Modified", "Apr 9, 2026")]))

        func act(_ id: String, _ icon: IconKey, _ title: String, _ sub: String, _ kbd: String?, _ kw: String,
                 _ toastText: String, _ desc: String) -> PaletteItem {
            PaletteItem(id: id, group: .actions, icon: icon, title: title, subtitle: sub, keywords: kw, shortcut: kbd,
                        verb: "Run", preview: PalettePreview(desc: desc), run: toast(toastText))
        }
        items.append(act("new", .plus, "New Session", "Starts empty · this one is kept", "⌘N", "chat start fresh",
                         "New session started",
                         "Opens an empty timeline. This session stays in your history with its receipts."))
        items.append(act("sw", .history, "Switch Session…", "14 sessions", "⌘⇧O", "history open recent",
                         "Session list opened", "Every session with its title, mode and last activity."))
        items.append(act("notes", .note, "Open Notes Panel", "23 notes · 4 pinned", "⌘⌥N", "study flashcards guides",
                         "Notes panel opened",
                         "Summaries, study guides, tables, flashcards and cheat sheets the agent made."))
        items.append(act("audit", .eye, "Show Audit Log", "Every action, approval and change", "⌘⌥L",
                         "log history privacy record", "Audit log opened",
                         "A local record of every tool call, approval, denial and file change, with timestamps."))
        items.append(act("clear", .x, "Clear Messages", "Clears this timeline · receipts are kept", nil,
                         "reset delete chat", "Messages cleared · receipts kept",
                         "Removes the conversation from this session. Receipts and the audit log are not affected."))

        func tool(_ id: String, _ icon: IconKey, _ title: String, _ sub: String, _ facts: [PaletteFact],
                  _ kw: String) -> PaletteItem {
            PaletteItem(id: id, group: .tools, icon: icon, title: title, subtitle: sub, keywords: kw, verb: "Permissions",
                        preview: PalettePreview(
                            desc: "You don’t need to choose a tool. Describe the task and the agent picks one.", facts: facts),
                        run: toast("Opens Settings › Tool Permissions › " + title))
        }
        items.append(tool("tf", .folder, "Files", "Find, read, inspect, propose changes, apply",
                          [fact("Writes to", "4 granted folders"), fact("Asks before", "Move, rename, copy, delete"),
                           fact("Deletes", "To Trash only")], "find read move rename"))
        items.append(tool("ts", .terminal, "Shell", "Run terminal commands",
                          [fact("Asks", "Outside allowed folders"), fact("Network", "Asks first"),
                           fact("sudo", "Touch ID every time")], "terminal command bash zsh"))
        items.append(tool("tw", .globe, "Web", "Search and read pages",
                          [fact("Asks", "Never, for reading"), fact("Search", "Google")], "browse internet search"))
        items.append(tool("tr", .screen, "Read Screen", "Screenshot and text recognition",
                          [fact("Permission", "Screen Recording · granted"), fact("Scope", "Front window by default")],
                          "screenshot ocr"))
        items.append(tool("tn", .note, "Notes", "Summaries, guides, flashcards, tables",
                          [fact("Stored", "On this Mac"), fact("Notes", "23")], "study"))
        items.append(tool("tc", .pointer, "Computer Use", "Operates other apps with its own cursor",
                          [fact("Asks", "Before each new app"), fact("You take over", "Any key or mouse move"),
                           fact("Permission", "Accessibility · granted")], "click type automate cursor apps"))

        func set(_ id: String, _ icon: IconKey, _ title: String, _ sub: String, _ facts: [PaletteFact], _ kw: String,
                 drill: String? = nil) -> PaletteItem {
            PaletteItem(id: id, group: .settings, icon: icon, title: title, subtitle: sub, keywords: kw, drill: drill,
                        verb: drill == nil ? "Open" : "Choose",
                        preview: drill == nil ? PalettePreview(desc: "Opens in Settings.", facts: facts)
                            : PalettePreview(optionsMenu: drill),
                        run: drill.map(drillRun) ?? toast("Opens Settings › " + title))
        }
        items.append(set("sm", .cpu, "Model", model, [], "gemini llm ai", drill: "model"))
        items.append(set("st", .sliders, "Thinking Level", think, [], "reasoning effort", drill: "think"))
        items.append(set("sf", .folder, "Granted Folders", "4 folders · Downloads, Documents, Desktop, Code",
                         [fact("Folders", "~/Downloads, ~/Documents, ~/Desktop, ~/Code", mono: true),
                          fact("Read only", "~/Pictures")], "access permission write"))
        items.append(set("sp", .shield, "Tool Permissions", "6 Always Allow rules · revocable",
                         [fact("Rules", "6 Always Allow"), fact("Newest", "Move within ~/Downloads · Today")],
                         "always allow rules revoke"))
        items.append(set("ss", .terminal, "Shell Rules", "Allowed folders · network · sudo with Touch ID",
                         [fact("Allowed folders", "~/Code, ~/Downloads", mono: true), fact("Network", "Asks first"),
                          fact("sudo", "Touch ID")], "sudo terminal network"))
        items.append(set("sv", .eye, "Privacy and Audit Log", "Kept 90 days on this Mac",
                         [fact("Audit log", "Kept 90 days"), fact("Stored", "On this Mac only")], "data log retention"))
        items.append(set("sa", .sun, "Appearance", look, [], "dark light theme", drill: "look"))

        func menu(_ key: String, _ title: String, _ value: String,
                  _ options: [(String, IconKey, PaletteTone?, String, String?)]) -> PaletteMenu {
            PaletteMenu(key: key, title: title, items: options.map { label, icon, tone, sub, kbd in
                PaletteItem(
                    id: "o-" + label, group: .menu, icon: icon, tone: tone, title: label, subtitle: sub, shortcut: kbd,
                    isCurrent: value == label, verb: "Choose",
                    preview: PalettePreview(title: label, subtitle: title, desc: sub,
                                            facts: [fact("Current", value == label ? "Yes" : value)]),
                    run: toast("\(title): \(label)" + (key == "mode" && busy ? " · from your next message" : "")))
            })
        }
        let menus: [String: PaletteMenu] = [
            "mode": menu("mode", "Mode", modeName, [
                ("Direct", .bolt, .accent, "Just do it. Risky steps still ask you first.", "⌘1"),
                ("Plan", .list, .toolCall, "Clarify, look around, propose a plan, then apply it after you approve.", "⌘2"),
                ("Teacher", .book, .streaming, "Explains each step as it goes.", "⌘3"),
            ]),
            "think": menu("think", "Thinking Level", think, [
                ("Low", .sliders, nil, "Fastest replies. Fine for simple file tasks.", nil),
                ("Standard", .sliders, nil, "The default balance of speed and care.", nil),
                ("High", .sliders, nil, "Slower and more careful. Deep Think uses this level.", nil),
            ]),
            "model": menu("model", "Model", model, [
                ("Gemini 2.5 Pro", .cpu, nil, "Best for multi-step tasks and planning.", nil),
                ("Gemini 2.5 Flash", .cpu, nil, "Faster and cheaper. Weaker at long plans.", nil),
            ]),
            "look": menu("look", "Appearance", look, [
                ("System", .sun, nil, "Follows macOS.", nil),
                ("Light", .sun, nil, "Always light.", nil),
                ("Dark", .sun, nil, "Always dark.", nil),
            ]),
        ]

        var catalog = PaletteCatalog(items: items, menus: menus, isBusy: busy)
        catalog.runNote = "Clean up Downloads · 7.2s"
        catalog.screenNote = "Safari · Finder"
        catalog.makeAsk = { raw in
            guard !raw.isEmpty else { return nil }
            return PaletteItem(
                id: "ask", group: .ask, icon: .brain, tone: .accent, title: "“" + raw + "”",
                subtitle: busy ? "Send as a correction to the current task" : PaletteCopy.newTask(modeName, deepThink: deep),
                verb: busy ? "Send Correction" : "Ask",
                alt: PaletteAlt(label: busy ? "Queue as New Task" : "Ask in Plan",
                                run: toast(busy ? "Queued after the current task" : "New task in Plan: " + raw)),
                preview: PalettePreview(
                    title: "Ask the Agent",
                    subtitle: busy ? "Sends as a correction to: Clean up Downloads" : "Starts a new task",
                    quote: raw,
                    facts: busy ? [fact("Applies", "From the next step"), fact("Shows as", "A You step on the timeline")]
                        : [fact("Mode", modeName), fact("Deep Think", deep ? "On" : "Off"), fact("Context", "None attached")],
                    note: PaletteNote(icon: .shield, text: "Anything risky still stops and asks you first.")),
                run: toast(busy ? "Correction sent · applies from the next step" : "New task: " + raw))
        }
        return catalog
    }
}

// MARK: - States

/// The prototype's demo switcher, plus the toast.
enum PalettePreviewState: String, CaseIterable, Sendable {
    case `default`, command, sentence, drill, task, file, closed, toast

    var label: String {
        switch self {
        case .default: return "Default"
        case .command: return "Typing a Command"
        case .sentence: return "Typing a Sentence"
        case .drill: return "Sub-list"
        case .task: return "Task Preview"
        case .file: return "File Preview"
        case .closed: return "Closed (press ⌘K)"
        case .toast: return "Toast"
        }
    }

    /// `demo(n)`: the state each demo opens in.
    @MainActor
    func model(busy: Bool) -> PaletteModel {
        switch self {
        case .default: return PaletteModel(isOpen: true)
        case .command: return PaletteModel(isOpen: true, query: "deep")
        case .sentence: return PaletteModel(isOpen: true, query: "find my tax return from last year")
        case .drill: return PaletteModel(isOpen: true, selection: 1, stack: ["think"])
        case .task: return PaletteModel(isOpen: true, selection: busy ? 10 : 7)
        case .file: return PaletteModel(isOpen: true, query: "syll")
        case .closed: return PaletteModel(isOpen: false)
        case .toast:
            let model = PaletteModel(isOpen: false)
            model.flash("Deep Think on until you turn it off")
            return model
        }
    }
}

// MARK: - Panel stand-in

/// A 420 × 680 panel (the prototype's `$preview` size) with the palette over it and the
/// preview card drawn beside it on `side`.
struct PalettePreviewPanel: View {
    var state: PalettePreviewState = .default
    var busy = false
    var side: PalettePreviewSide = .right

    static let panelSize = CGSize(width: 420, height: 680)

    var body: some View {
        let model = state.model(busy: busy)
        let catalog = PaletteFixtures.catalog(busy: busy)
        let cardSpace = PaletteMetrics.cardGap + PaletteMetrics.cardWidth
        PaletteOverlay(model: model, catalog: catalog, previewPresentation: .inline(side))
            .frame(width: Self.panelSize.width, height: Self.panelSize.height)
            .background(PaletteStandInPanel(busy: busy))
            .padding(.leading, side == .left ? cardSpace : 0)
            .padding(.trailing, side == .right ? cardSpace : 0)
            .padding(24)
            .environment(\.staticSnapshotRendering, true)
    }
}

/// The panel behind the palette: glass shell, a 52 pt header and a few log lines.
private struct PaletteStandInPanel: View {
    let busy: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Circle().fill(busy ? Theme.statusToolCall : Theme.statusIdle).frame(width: 8, height: 8)
                Text(verbatim: "AI Agent").font(Theme.Fonts.panelTitle).foregroundStyle(Theme.fg1)
                Spacer()
            }
            .padding(.horizontal, 72)
            .frame(height: 52)
            Rectangle().fill(Theme.glassStroke).frame(height: Theme.Size.hairline)
            VStack(alignment: .leading, spacing: 10) {
                ForEach(0..<6, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 4).fill(Theme.fg1.tint(8))
                        .frame(width: CGFloat(140 + (index * 37) % 160), height: 10)
                }
            }
            .padding(22)
            Spacer()
        }
        .glassShell(radius: Theme.Radius.panel, depth: .base)
    }
}

// MARK: - Previews

private struct PaletteGallery: View {
    var busy = false
    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            LazyVGrid(columns: [GridItem(.fixed(820)), GridItem(.fixed(820))], spacing: 0) {
                ForEach(PalettePreviewState.allCases, id: \.self) { state in
                    PalettePreviewPanel(state: state, busy: busy)
                }
            }
        }
        .redesignPreviewCanvas()
    }
}

#Preview("Palette · Default · Light") { PalettePreviewPanel(state: .default).redesignPreviewCanvas().preferredColorScheme(.light) }
#Preview("Palette · Default · Dark") { PalettePreviewPanel(state: .default).redesignPreviewCanvas().preferredColorScheme(.dark) }
#Preview("Palette · Default · Reduce Motion") { PalettePreviewPanel(state: .default).redesignPreviewCanvas().forceReducedMotion() }
#Preview("Palette · Running · Light") { PalettePreviewPanel(state: .default, busy: true).redesignPreviewCanvas() }
#Preview("Palette · Running · Dark") {
    PalettePreviewPanel(state: .default, busy: true).redesignPreviewCanvas().preferredColorScheme(.dark)
}
#Preview("Palette · Command") { PalettePreviewPanel(state: .command).redesignPreviewCanvas() }
#Preview("Palette · Sentence") { PalettePreviewPanel(state: .sentence).redesignPreviewCanvas() }
#Preview("Palette · Sentence · Running") { PalettePreviewPanel(state: .sentence, busy: true).redesignPreviewCanvas() }
#Preview("Palette · Sub-list") { PalettePreviewPanel(state: .drill).redesignPreviewCanvas() }
#Preview("Palette · Task Preview") { PalettePreviewPanel(state: .task).redesignPreviewCanvas() }
#Preview("Palette · Task Preview · Running") { PalettePreviewPanel(state: .task, busy: true).redesignPreviewCanvas() }
#Preview("Palette · File Preview") { PalettePreviewPanel(state: .file).redesignPreviewCanvas() }
#Preview("Palette · Closed") { PalettePreviewPanel(state: .closed).redesignPreviewCanvas() }
#Preview("Palette · Toast") { PalettePreviewPanel(state: .toast).redesignPreviewCanvas() }
#Preview("Palette · Edge Flip (snapped right) · Light") {
    PalettePreviewPanel(state: .default, side: .left).redesignPreviewCanvas().preferredColorScheme(.light)
}
#Preview("Palette · Edge Flip (snapped right) · Dark") {
    PalettePreviewPanel(state: .task, side: .left).redesignPreviewCanvas().preferredColorScheme(.dark)
}
#Preview("Palette · Edge Flip · Reduce Motion") {
    PalettePreviewPanel(state: .drill, side: .left).redesignPreviewCanvas().forceReducedMotion()
}
#Preview("Palette · All States · Light") { PaletteGallery().preferredColorScheme(.light) }
#Preview("Palette · All States · Dark") { PaletteGallery().preferredColorScheme(.dark) }
#Preview("Palette · All States · Running · Reduce Motion") { PaletteGallery(busy: true).forceReducedMotion() }
#endif
