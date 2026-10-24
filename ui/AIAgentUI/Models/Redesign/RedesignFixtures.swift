//
//  RedesignFixtures.swift
//  AIAgentUI
//
//  Prototype data for SwiftUI Previews and tests ONLY (DEBUG builds). Production code
//  paths must never fall back to these: when the backend has no data, views show an
//  honest empty or unavailable state instead.
//
//  Sources: reference/Receipt.logic.md (Tidy Downloads, 48 files), reference/Settings.logic.md
//  (rules, folders), reference/ApprovalCard.logic.md (cards), design/components/notes-data.js
//  and doc-data.js (PHYS 210).
//

#if DEBUG
import Foundation

enum RedesignFixtures {

    // MARK: - Clock

    /// Fixed calendar so fixture times read the same everywhere ("10:40").
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Vancouver") ?? .gmt
        return calendar
    }()

    static let locale = Locale(identifier: "en_GB")

    /// 2026-10-23 at `hour:minute` in the fixture calendar ("today" in every prototype).
    static func today(_ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
        date(2026, 10, 23, hour, minute, second)
    }

    static func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 9, _ minute: Int = 0, _ second: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day,
                                           hour: hour, minute: minute, second: second)) ?? Date(timeIntervalSince1970: 0)
    }

    /// Deterministic ids so Previews and snapshots don't churn.
    static func id(_ n: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-4000-8000-%012X", n)) ?? UUID()
    }

    // MARK: - Tidy Downloads (Receipt.logic.md static G)

    static let tidyDownloadsTaskID = id(1)
    static let tidyDownloadsTitle = "Tidy Downloads"
    static let tidyDownloadsPlannedChanges = 48
    static let tidyDownloadsStartedAt = today(10, 40)
    static let tidyDownloadsUndoneAt = today(10, 51)
    /// "Now" for the receipt sentences ("at 10:51" when undone).
    static let tidyDownloadsNow = today(11, 0)

    private struct Group {
        let id: String
        let destination: String
        let kind: FileOperation.Kind
        let names: [String]
        let was: [String]
    }

    private static func pad(_ n: Int) -> String { String(format: "%02d", n) }

    private static let groups: [Group] = [
        Group(id: "inv", destination: "~/Documents/Invoices", kind: .move,
              names: (0..<12).map { "Invoice-09\(pad(10 + $0)).pdf" }, was: []),
        Group(id: "shots", destination: "~/Pictures/Screenshots/2026-10", kind: .move,
              names: (0..<17).map { i in "Screenshot 2026-10-\(pad(5 + i)) at \(pad(9 + i % 8)).\(pad((i * 7) % 60)).02.png" },
              was: []),
        Group(id: "course", destination: "~/Documents/PHYS 210", kind: .move,
              names: ["PHYS210-Syllabus.pdf", "Lab-1-Handout.pdf", "Lab-report-draft.pdf", "Problem-Set-3.pdf",
                      "Problem-Set-4.pdf", "Midterm-Review.pdf", "Lecture-07-Slides.pdf", "Lecture-08-Slides.pdf"],
              was: []),
        Group(id: "photos", destination: "~/Pictures/Imports", kind: .move,
              names: ["IMG_4402.HEIC", "IMG_4403.HEIC", "IMG_4417.HEIC", "IMG_4420.HEIC"], was: []),
        Group(id: "ren", destination: "~/Downloads", kind: .rename,
              names: ["Lease renewal 2026.pdf", "2026-10-19 Whiteboard.jpg", "Packing list.txt",
                      "Flight confirmation SFO-JFK.pdf", "Budget October.csv", "Passport scan.pdf"],
              was: ["document(3).pdf", "IMG_0021.jpg", "Untitled.txt", "download.pdf", "file_example.csv", "scan0001.pdf"]),
        Group(id: "trash", destination: "~/.Trash", kind: .trash, names: ["Zoom-installer.dmg"], was: []),
    ]

    /// `st(o, gid, i)` from the prototype; nil = not run.
    private static func fixtureStatus(_ outcome: TaskOutcome, _ group: String, _ i: Int) -> (FileOperation.Status, String?)? {
        if outcome == .failed && group != "inv" { return nil }
        if outcome == .stoppedByYou && group != "inv" && group != "shots" { return nil }
        if outcome == .partlySucceeded {
            if group == "shots" && (i == 3 || i == 4) { return (.skipped, "Skipped: open in Preview") }
            if group == "inv" && i == 7 { return (.locked, "Skipped: file is locked") }
            if group == "trash" { return (.kept, "Kept: you denied Move to Trash") }
        }
        if group == "course" && i == 2 { return (.cantUndo, "Can't undo: you moved it after this task") }
        return outcome == .undone ? (.undone, nil) : (.done, nil)
    }

    /// The journal for one prototype outcome (48 planned changes; not-run files are absent).
    static func tidyDownloadsOperations(_ outcome: TaskOutcome) -> [FileOperation] {
        var ops: [FileOperation] = []
        var seq = 0
        for group in groups {
            for (i, name) in group.names.enumerated() {
                seq += 1
                guard let result = fixtureStatus(outcome, group.id, i) else { continue }
                let (status, note) = result
                let source = group.kind == .rename ? "~/Downloads/\(group.was[i])" : "~/Downloads/\(name)"
                ops.append(FileOperation(id: id(1000 + seq), kind: group.kind, source: source,
                                         destination: "\(group.destination)/\(name)",
                                         inode: 8_400_000 + UInt64(seq), mtime: today(10, 41),
                                         status: status, note: note))
            }
        }
        return ops
    }

    static func tidyDownloadsFacts(_ outcome: TaskOutcome) -> ReceiptFacts {
        ReceiptFacts(
            operations: tidyDownloadsOperations(outcome),
            plannedChangeCount: tidyDownloadsPlannedChanges,
            failure: outcome == .failed ? .lostAccess(path: "~/Pictures", step: 4) : nil,
            stoppedAtStep: outcome == .stoppedByYou ? 4 : nil,
            undoneAt: outcome == .undone ? tidyDownloadsUndoneAt : nil,
            createdNoteCount: ReceiptBuilder.noteCount(in: tidyDownloadsCreated(outcome)),
            savedNoteSubject: "the sorting rules"
        )
    }

    static let tidyDownloadsBuilder = ReceiptBuilder(now: tidyDownloadsNow, calendar: calendar, locale: locale)

    static func tidyDownloadsReceipt(_ outcome: TaskOutcome) -> TaskReceipt {
        let usage = tidyDownloadsUsage(outcome)
        return tidyDownloadsBuilder.receipt(
            id: tidyDownloadsTaskID,
            title: tidyDownloadsTitle,
            facts: tidyDownloadsFacts(outcome),
            problems: tidyDownloadsProblems(outcome),
            commands: tidyDownloadsCommands(outcome),
            approvals: tidyDownloadsApprovals(outcome),
            created: tidyDownloadsCreated(outcome),
            usage: usage,
            startedAt: tidyDownloadsStartedAt,
            endedAt: tidyDownloadsStartedAt.addingTimeInterval(usage.duration)
        )
    }

    static func tidyDownloadsUsage(_ outcome: TaskOutcome) -> Usage {
        let (tokensIn, tokensOut, duration, steps): (Int, Int, TimeInterval, Int) = {
            switch outcome {
            case .succeeded, .undone: return (14_906, 3_514, 134, 6)
            case .partlySucceeded: return (16_012, 3_868, 151, 6)
            case .failed: return (7_815, 1_425, 62, 4)
            case .stoppedByYou: return (8_530, 1_585, 68, 4)
            }
        }()
        return Usage(model: "Gemini 2.5 Pro", tokensIn: tokensIn, tokensOut: tokensOut, duration: duration,
                     stepsRun: steps, stepsTotal: 6, mode: .plan, deepThink: false)
    }

    static func tidyDownloadsCommands(_ outcome: TaskOutcome) -> [CommandRecord] {
        var commands = [
            CommandRecord(id: id(2001), command: "find ~/Downloads -maxdepth 1 -type f", cwd: "~/Downloads",
                          exitCode: 0, duration: 0.3, status: .ok, note: "48 files"),
            CommandRecord(id: id(2002), command: "mdls -name kMDItemContentType -name kMDItemWhereFroms ~/Downloads/*",
                          cwd: "~/Downloads", exitCode: 0, duration: 1.1, status: .ok, note: ""),
        ]
        let mv = "mv -n -- \"$file\" \"$dest\"   ×47, 5 destinations"
        switch outcome {
        case .succeeded, .undone:
            commands.append(CommandRecord(id: id(2003), command: mv, cwd: "~/Downloads", exitCode: 0, duration: 4.2, status: .ok, note: ""))
        case .partlySucceeded:
            commands.append(CommandRecord(id: id(2003), command: mv, cwd: "~/Downloads", exitCode: 1, duration: 4.6, status: .warn, note: "3 files failed"))
        case .failed:
            commands.append(CommandRecord(id: id(2003), command: mv, cwd: "~/Downloads", exitCode: 1, duration: 1.9, status: .fail, note: "Operation not permitted"))
        case .stoppedByYou:
            commands.append(CommandRecord(id: id(2003), command: mv, cwd: "~/Downloads", exitCode: nil, duration: 2.4, status: .stopped, note: "Stopped by you"))
        }
        if outcome != .failed && outcome != .stoppedByYou {
            let osa = "osascript -e 'tell app \"Finder\" to delete POSIX file \"~/Downloads/Zoom-installer.dmg\"'"
            commands.append(outcome == .partlySucceeded
                ? CommandRecord(id: id(2004), command: osa, cwd: "~/Downloads", exitCode: nil, duration: 0, status: .denied, note: "Denied by you · not run")
                : CommandRecord(id: id(2004), command: osa, cwd: "~/Downloads", exitCode: 0, duration: 0.6, status: .ok, note: ""))
        }
        if outcome == .undone {
            commands.append(CommandRecord(id: id(2005), command: "mv -n -- \"$dest/$file\" ~/Downloads/   ×47, undo",
                                          cwd: "~/Downloads", exitCode: 0, duration: 3.8, status: .undone, note: "Undo"))
        }
        return commands
    }

    static func tidyDownloadsApprovals(_ outcome: TaskOutcome) -> [ApprovalRecord] {
        var approvals = [ApprovalRecord(id: id(3001), risk: .high, what: "Plan: 48 changes, includes Trash",
                                        decision: .allowOnce, viaTouchID: true, at: today(10, 41))]
        if outcome != .failed && outcome != .stoppedByYou {
            let denied = outcome == .partlySucceeded
            approvals.append(ApprovalRecord(id: id(3002), risk: .high, what: "Move to Trash: Zoom-installer.dmg",
                                            decision: denied ? .deny : .allowOnce, viaTouchID: !denied, at: today(10, 42)))
        }
        return approvals
    }

    static func tidyDownloadsProblems(_ outcome: TaskOutcome) -> [Problem] {
        switch outcome {
        case .succeeded:
            return []
        case .partlySucceeded:
            return [
                Problem(id: id(4001), kind: .warn, step: 4, title: "3 files skipped",
                        text: "2 screenshots are open in Preview and Invoice-0917.pdf is locked. Close or unlock them, then retry."),
                Problem(id: id(4002), kind: .warn, step: 5, title: "Zoom-installer.dmg kept",
                        text: "You denied Move to Trash, so it stayed in Downloads."),
            ]
        case .failed:
            return [Problem(id: id(4003), kind: .fail, step: 4, title: "Lost access to ~/Pictures",
                            text: "Full Disk Access for AI Agent was turned off during step 4. 12 invoices were moved before it stopped; the other 36 files weren’t touched.")]
        case .stoppedByYou:
            return [Problem(id: id(4004), kind: .stopped, step: 4, title: "You stopped at step 4 of 6",
                            text: "29 files were moved before you stopped. The other 19 weren’t touched, and no file is half-moved.")]
        case .undone:
            return [Problem(id: id(4005), kind: .undone, step: 4, title: "1 change can’t be undone",
                            text: "You moved Lab-report-draft.pdf after this task, so it stays where you put it.")]
        }
    }

    static func tidyDownloadsCreated(_ outcome: TaskOutcome) -> [CreatedItem] {
        switch outcome {
        case .succeeded, .partlySucceeded:
            return [CreatedItem(name: "Downloads sorting rules", location: "Notes › Personal", detail: "Checklist · 6 rules",
                                kind: .note)]
        case .undone:
            return [CreatedItem(name: "Downloads sorting rules", location: "Notes › Personal",
                                detail: "Kept when you undid the task", kind: .note)]
        case .failed, .stoppedByYou:
            return []
        }
    }

    /// The six timeline steps (Receipt.logic.md `ST`, `SS0`).
    static func tidyDownloadsSteps(_ outcome: TaskOutcome) -> [StepNode] {
        let statuses: [StepStatus] = {
            switch outcome {
            case .succeeded: return [.ok, .ok, .ok, .ok, .ok, .ok]
            case .undone: return [.ok, .ok, .ok, .undone, .undone, .ok]
            case .partlySucceeded: return [.ok, .ok, .ok, .warn, .denied, .ok]
            case .failed: return [.ok, .ok, .ok, .fail, .notRun, .notRun]
            case .stoppedByYou: return [.ok, .ok, .ok, .stopped, .notRun, .notRun]
            }
        }()
        let moveMeta: String = {
            switch outcome {
            case .succeeded: return "47 changes · 4.2s"
            case .partlySucceeded: return "44 changes · 3 skipped · 4.6s"
            case .failed: return "Failed after 12 moves · 1.9s"
            case .stoppedByYou: return "Stopped after 29 moves · 2.4s"
            case .undone: return "47 changes undone"
            }
        }()
        let trashMeta: String = {
            switch outcome {
            case .succeeded: return "Allowed with Touch ID · 0.6s"
            case .partlySucceeded: return "Denied by you"
            case .failed, .stoppedByYou: return "Not run"
            case .undone: return "Put back in ~/Downloads"
            }
        }()
        let rows: [(String, String)] = [
            ("Scan Downloads", "48 files · 0.3s"),
            ("Read file types and sources", "1.1s"),
            ("Plan approved by you", "Touch ID · 10:41"),
            ("Move and rename files", moveMeta),
            ("Move installer to Trash", trashMeta),
            ("Save sorting rules as a note", statuses[5] == .notRun ? "Not run" : "Downloads sorting rules"),
        ]
        return rows.enumerated().map { index, row in
            StepNode(id: "tidy-step-\(index + 1)", index: index + 1, title: row.0, meta: row.1,
                     status: statuses[index], startedAt: statuses[index] == .notRun ? nil : today(10, 40, index * 20),
                     duration: nil, toolCall: nil, isUserCorrection: false)
        }
    }

    // MARK: - Approval cards (ApprovalCard.logic.md)

    private static func card(_ key: String, _ risk: Risk, _ tool: String, _ icon: String, _ title: String,
                             _ sentence: String, _ block: [String], _ target: String, _ then: String,
                             _ undo: String, _ canUndo: Bool, _ permission: String, _ why: String,
                             _ step: String, offersAlways: Bool, requiresOwnerAuth: Bool) -> ApprovalRequest {
        ApprovalRequest(id: "approval-fixture-\(key)", risk: risk, tool: tool, icon: icon, title: title,
                        sentence: sentence, verbatim: block.joined(separator: "\n"), target: target,
                        whatHappens: then, undo: canUndo ? .canUndo(undo) : .cantUndo(undo),
                        permission: permission, why: why, askedBy: step, deadline: nil,
                        offersAlways: offersAlways, requiresOwnerAuth: requiresOwnerAuth)
    }

    /// Keyed by the prototype's card key. `deadline` is nil (the host sends none yet).
    static let approvals: [String: ApprovalRequest] = [
        "mkdir": card("mkdir", .low, "Files", "folderPlus", "Create folder “Fall 2026”",
                      "Create one empty folder, Fall 2026, inside ~/Documents/School.",
                      ["mkdir \"~/Documents/School/Fall 2026\""], "~/Documents/School",
                      "Adds one empty folder. Nothing else changes.", "Undo removes the folder while it is still empty.", true,
                      "granted folder access to ~/Documents", "The plan sorts each course into one folder per term.",
                      "Step 1 of 4 · Organize School folder", offersAlways: false, requiresOwnerAuth: false),
        "open": card("open", .low, "Computer Use", "app", "Open Keynote",
                     "Open Week 6 – Thermodynamics.key in Keynote to read the slide notes.",
                     ["open -a Keynote \"~/Documents/School/PHYS 210/Lectures/Week 6 – Thermodynamics.key\""], "Keynote",
                     "Keynote opens the file read-only. The agent reads the presenter notes.", "Closing Keynote leaves the file unchanged.", true,
                     "Accessibility, to read Keynote’s window", "The study guide needs the worked examples from the presenter notes.",
                     "Step 2 of 5 · Study guide from Week 6 slides", offersAlways: false, requiresOwnerAuth: false),
        "move": card("move", .medium, "Files", "move", "Move 38 files to Archive",
                     "Move 38 files (6.1 GB) from Downloads into a new folder, Documents/Archive/2026-10.",
                     ["mv ~/Downloads/{38 files} ~/Documents/Archive/2026-10/"], "~/Downloads → ~/Documents/Archive/2026-10 (new)",
                     "Files leave Downloads. Nothing is deleted or overwritten.", "Undo from the receipt moves every file back.", true,
                     "granted folder access to ~/Downloads and ~/Documents", "You asked to archive anything older than 30 days.",
                     "Step 5 of 6 · Clean up Downloads", offersAlways: false, requiresOwnerAuth: false),
        "form": card("form", .medium, "Computer Use", "pointer", "Submit Assignment 04 on Canvas",
                     "Click Submit in Safari to upload Assignment 04.pdf to PHYS 210 on Canvas.",
                     ["Safari › canvas.ubc.ca/courses/1182/assignments/04", "Click “Submit Assignment” · file: Assignment 04.pdf (412 KB)"],
                     "canvas.ubc.ca · PHYS 210", "Your instructor sees the submission with today’s timestamp.",
                     "Can be replaced by resubmitting until Oct 30, not withdrawn.", false,
                     "Accessibility, to click in Safari", "You asked me to hand in Assignment 04 once the PDF was ready.",
                     "Step 4 of 4 · Hand in Assignment 04", offersAlways: false, requiresOwnerAuth: false),
        "rm": card("rm", .high, "Shell", "terminal", "Delete build/ in ~/Code/ledger",
                   "Permanently delete the build folder in ~/Code/ledger: 1,284 files, 412 MB. It skips the Trash.",
                   ["rm -rf build/"], "~/Code/ledger/build (1,284 files, 412 MB)",
                   "Every file in build/ is deleted immediately, bypassing the Trash.",
                   "Can’t be undone. swift build recreates it in about 3 minutes.", false,
                   "Shell, inside the allowed folder ~/Code",
                   "The tests fail on stale build artifacts. A clean build should fix testImportCSVWithBOM.",
                   "Step 3 of 5 · Fix failing tests in ledger", offersAlways: true, requiresOwnerAuth: true),
        "sudo": card("sudo", .high, "Shell · sudo", "terminal", "Change the owner of /opt/homebrew",
                     "Run sudo to make your account the owner of /opt/homebrew, then install ffmpeg.",
                     ["sudo chown -R mo:admin /opt/homebrew", "brew install ffmpeg"], "/opt/homebrew (system folder)",
                     "Your account owns everything in /opt/homebrew, so brew can install ffmpeg.",
                     "Not undone automatically. 3 folders were owned by root before.", false,
                     "sudo, administrator rights for this command only",
                     "brew install ffmpeg failed: /opt/homebrew/Cellar is not writable.",
                     "Step 2 of 3 · Convert lecture recordings to MP3", offersAlways: false, requiresOwnerAuth: true),
        "keychain": card("keychain", .high, "Keychain", "key", "Read your GitHub token",
                         "Read the github.com token from your login keychain and use it for one git push.",
                         ["security find-generic-password -s \"github.com\" -a mo2k7 -w"], "Login keychain · github.com (mo2k7)",
                         "The token is passed to git for one push to mo2k7/Local-AI-Assistant. It is never shown in chat or sent to the model.",
                         "Can’t be taken back once used. Revoke the token on GitHub if needed.", false,
                         "Keychain access to one item", "git push asked for credentials and the push is the last step you requested.",
                         "Step 4 of 4 · Push the settings fix", offersAlways: false, requiresOwnerAuth: true),
        "buy": card("buy", .high, "Computer Use · App Store", "cart", "Buy Pixelmator Pro for $49.99 CAD",
                    "Click Buy in the App Store. Your Apple ID is charged $49.99 CAD.",
                    ["App Store › Pixelmator Pro › Buy", "Price: $49.99 CAD · Apple ID: mo@icloud.com · Visa •••• 4417"],
                    "App Store · Apple ID mo@icloud.com", "Charges $49.99 CAD and downloads the app.",
                    "Refunds go through reportaproblem.apple.com and aren’t guaranteed.", false,
                    "Accessibility, to click in the App Store", "You asked for an image editor that can batch-export HEIC to PNG.",
                    "Step 3 of 4 · Convert screenshots to PNG", offersAlways: false, requiresOwnerAuth: true),
        "trash": card("trash", .high, "Files", "trash", "Move 19 items to Trash",
                      "Move 19 leftovers from ~/Documents/School to the Trash: duplicates, lock files, partial downloads and empty documents.",
                      ["Lecture 03 – First Law (1).pdf", "Lecture 07 – Phase Changes (1).pdf", "Lecture 11 – Second Law (1).pdf",
                       "Lecture 02 – Matrices (1).pdf", "Lecture 06 – Orthogonality (1).pdf", "Lecture 10 – Linear Maps (1).pdf",
                       "Lecture 04 – Trees (1).pdf", "Lecture 08 – Search (1).pdf", "Lecture 05 – Costs (1).pdf",
                       "Lecture 09 – Externalities (1).pdf", "~$say 1 draft.docx", "~$say 2 draft.docx", "~$say 3 draft.docx",
                       "syllabus.pdf.crdownload", "PS4_solutions.pdf.crdownload", "reading_week6.pdf.crdownload",
                       "Untitled.rtf", "Untitled 2.rtf", "Untitled 3.rtf"],
                      "~/Documents/School → Trash", "The 19 items leave School. 10 are exact duplicates of files the plan keeps.",
                      "Recoverable from the Trash until it is emptied.", true,
                      "granted folder access to ~/Documents", "Duplicates and leftovers make the course folders hard to scan.",
                      "Step 4 of 4 · Organize School folder", offersAlways: false, requiresOwnerAuth: true),
        "fda": card("fda", .high, "System Settings", "gear", "Turn on Full Disk Access for AI Agent",
                    "Switch on Full Disk Access for AI Agent in System Settings.",
                    ["System Settings › Privacy & Security › Full Disk Access", "AI Agent: Off → On"],
                    "Privacy & Security · Full Disk Access",
                    "AI Agent can read every file on this Mac, including Mail, Messages and Safari data.",
                    "Turn it off in the same place at any time.", true,
                    "System Settings, administrator rights", "Your Mail attachments folder is protected and the task needs the PDFs from it.",
                    "Step 1 of 3 · Save invoice PDFs from Mail", offersAlways: false, requiresOwnerAuth: true),
        "curl": card("curl", .high, "Shell · Network", "globe", "Run a script from get.tooling-cdn.io",
                     "Download a script from get.tooling-cdn.io and run it right away. This Mac has never contacted this host.",
                     ["curl -fsSL https://get.tooling-cdn.io/install.sh | sh"], "get.tooling-cdn.io (first contact)",
                     "The downloaded script runs with your account’s permissions before anyone reads it.",
                     "Can’t be undone. The script can change anything your account can.", false,
                     "Shell with network access to a new host", "The linter’s README says to install it this way.",
                     "Step 2 of 4 · Set up the lint tool", offersAlways: false, requiresOwnerAuth: true),
    ]

    // MARK: - Settings (Settings.logic.md static R, F)

    static let alwaysAllowRules: [AlwaysAllowRule] = [
        AlwaysAllowRule(id: id(5001), tool: .files, verb: "Move PDFs into", target: "~/Documents/Invoices",
                        scope: "from ~/Downloads only", origin: "Approved Oct 12 · Tidy Downloads",
                        uses: 31, lastUsed: today(10, 41), removeIfUnused: .never),
        AlwaysAllowRule(id: id(5002), tool: .shell, verb: "Run", target: "git status --short",
                        scope: "in ~/Code/Local-AI-Assistant", origin: "Approved Oct 19 · Push the settings fix",
                        uses: 14, lastUsed: today(9, 2), removeIfUnused: .never),
        AlwaysAllowRule(id: id(5003), tool: .shell, verb: "Run", target: "swift test",
                        scope: "in ~/Code/ledger", origin: "Approved Sep 30 · Add CSV export",
                        uses: 22, lastUsed: date(2026, 10, 18, 16, 0), removeIfUnused: .never),
        AlwaysAllowRule(id: id(5004), tool: .computerUse, verb: "Click and type in", target: "Safari",
                        scope: "on canvas.ubc.ca only", origin: "Approved Oct 8 · Submit Lab 1",
                        uses: 6, lastUsed: date(2026, 10, 20, 14, 0), removeIfUnused: .never),
        AlwaysAllowRule(id: id(5005), tool: .web, verb: "Download from", target: "github.com",
                        scope: "into ~/Downloads", origin: "Approved Sep 21 · Install SwiftLint",
                        uses: 1, lastUsed: date(2026, 9, 22, 11, 0), removeIfUnused: .never),
    ]

    static let folders: [FolderAccess] = [
        FolderAccess(path: "~/Downloads", mode: .readWrite),
        FolderAccess(path: "~/Documents", mode: .readWrite),
        FolderAccess(path: "~/Desktop", mode: .readWrite),
        FolderAccess(path: "~/Code", mode: .readWrite),
        FolderAccess(path: "~/Pictures", mode: .readOnly),
    ]

    static var defaultLevels: [ToolAction.ID: PermissionLevel] {
        Dictionary(uniqueKeysWithValues: ToolActionCatalog.all.map { ($0.id, $0.defaultLevel) })
    }

    @MainActor
    static func permissionBackend() -> InMemoryPermissionBackend {
        InMemoryPermissionBackend(levels: defaultLevels, rules: alwaysAllowRules, folders: folders)
    }

    @MainActor
    static func permissionStore(home: URL = URL(fileURLWithPath: "/Users/mo")) -> PermissionStore {
        PermissionStore(backend: permissionBackend(), homeDirectory: home)
    }

    // MARK: - Notes (notes-data.js)

    static let noteGroups = ["PHYS 210", "MATH 221", "Mac Setup", "ledger", "Reading"]

    /// Source tasks the notes came from ("From: …" link), by deterministic id.
    static let noteSourceTasks: [UUID: String] = Dictionary(uniqueKeysWithValues: [
        (id(6001), "Study guide from Week 6 slides"),
        (id(6002), "Flashcards from Lecture 05 – Eigenvalues"),
        (id(6003), "Summarize Week 6 – Thermodynamics.key"),
        (id(6004), "Formula sheet from chapters 1–4"),
        (id(6005), "Timeline from Syllabus-PHYS210.pdf"),
        (id(6006), "Convert screenshots to PNG"),
        (id(6007), "Fix failing tests in ledger"),
        (id(6008), "Summarize this page · developer.apple.com"),
    ])

    /// Block mapping: `q` → quote (no source), `h` → heading, `p` → paragraph, `ul` → bullets,
    /// `cards` → flashcards, `table` → table (header row first), `kv` → keyValue,
    /// `fx` → keyValue [name, formula, note], `tl` → keyValue [date, event, state].
    static let notes: [NoteItem] = [
        NoteItem(id: "n1", title: "Thermodynamics midterm guide", kind: "study", group: "PHYS 210",
                 tags: ["midterm", "thermo"], pinned: true, fromTaskID: id(6001), blocks: [
                    .quote("On your last quiz you missed Carnot efficiency and entropy change in free expansion. Start with sections 3 and 4.", source: ""),
                    .heading("1 · What’s on it"),
                    .paragraph("Midterm 1 is Nov 4, 50 minutes, chapters 1 to 6. One formula sheet allowed, both sides."),
                    .heading("2 · Know cold"),
                    .bullets(["The first law as ΔU = Q − W, with the sign convention used in lecture",
                              "Work as the area under a P–V curve, and why a cycle’s net work is the enclosed area",
                              "Why no engine beats a Carnot engine between the same two temperatures",
                              "Entropy as a state function: compute ΔS along any reversible path"]),
                    .heading("3 · Carnot efficiency"),
                    .paragraph("η = 1 − Tc / Th, temperatures in kelvin. An engine between 500 K and 300 K tops out at 40%, whatever its working fluid."),
                    .heading("4 · Practice"),
                    .bullets(["A gas doubles its volume in free expansion. Find ΔS for 1 mol. (Answer: R ln 2 ≈ 5.76 J/K)",
                              "A fridge removes 300 J from 270 K and dumps heat at 300 K. Find the minimum work. (33 J)",
                              "Sketch the Carnot cycle on a T–S diagram and label each stroke."]),
                 ], updated: date(2026, 10, 22)),
        NoteItem(id: "n2", title: "Eigenvalues and eigenvectors", kind: "flash", group: "MATH 221",
                 tags: ["midterm", "linear algebra"], pinned: true, fromTaskID: id(6002), blocks: [
                    .flashcards([
                        NoteFlashcard(front: "What equation defines an eigenvalue λ of A?", back: "Av = λv for some nonzero vector v."),
                        NoteFlashcard(front: "How do you find the eigenvalues of A?", back: "Solve the characteristic equation det(A − λI) = 0."),
                        NoteFlashcard(front: "Eigenvalues of a triangular matrix?", back: "The entries on its main diagonal."),
                        NoteFlashcard(front: "When is an n×n matrix diagonalizable?", back: "When it has n linearly independent eigenvectors."),
                        NoteFlashcard(front: "What do the eigenvalues of A multiply to?", back: "det(A)."),
                        NoteFlashcard(front: "What do the eigenvalues of A add up to?", back: "The trace of A, the sum of its diagonal."),
                        NoteFlashcard(front: "Eigenvalues of a real symmetric matrix are always…", back: "Real, and eigenvectors for distinct eigenvalues are orthogonal."),
                        NoteFlashcard(front: "If λ is an eigenvalue of A, what is one of A²?", back: "λ², with the same eigenvector."),
                    ]),
                 ], updated: date(2026, 10, 20)),
        NoteItem(id: "n3", title: "Week 6 · Heat engines", kind: "summary", group: "PHYS 210",
                 tags: ["thermo", "lecture"], pinned: false, fromTaskID: id(6003), blocks: [
                    .paragraph("A heat engine takes heat Qh from a hot reservoir, turns part of it into work W, and dumps the rest, Qc, into a cold reservoir. Its efficiency is W / Qh, and the second law keeps it below 1."),
                    .paragraph("The lecture built the Carnot cycle from two isotherms and two adiabats and showed it is reversible, so its efficiency depends only on the two temperatures. Real engines lose more to friction and finite-speed heat flow."),
                    .paragraph("Refrigerators run the cycle backwards. Their figure of merit is the coefficient of performance, Qc / W, which can be larger than 1."),
                 ], updated: date(2026, 10, 15)),
        NoteItem(id: "n4", title: "First and second law", kind: "formula", group: "PHYS 210",
                 tags: ["thermo", "formula sheet"], pinned: false, fromTaskID: id(6004), blocks: [
                    .keyValue([
                        ["First law", "ΔU = Q − W", "W is work done by the system"],
                        ["Work, quasistatic", "W = ∫ P dV", "Area under the P–V curve"],
                        ["Ideal gas", "PV = NkT = nRT", "k = 1.381 × 10⁻²³ J/K"],
                        ["Equipartition", "U = (f/2) NkT", "f = 3 monatomic, 5 diatomic"],
                        ["Engine efficiency", "η = W / Qh = 1 − Qc / Qh", ""],
                        ["Carnot limit", "η = 1 − Tc / Th", "Kelvin only"],
                        ["Entropy", "ΔS = ∫ dQrev / T", "Along any reversible path"],
                        ["Boltzmann", "S = k ln Ω", "Ω = number of microstates"],
                    ]),
                 ], updated: date(2026, 10, 16)),
        NoteItem(id: "n5", title: "PHYS 210 term dates", kind: "timeline", group: "PHYS 210",
                 tags: ["deadlines"], pinned: false, fromTaskID: id(6005), blocks: [
                    .keyValue([
                        ["Sep 2", "First lecture", "past"], ["Sep 23", "Assignment 01 due", "past"],
                        ["Oct 7", "Lab 02 report due", "past"], ["Oct 21", "Assignment 04 due · submitted", "past"],
                        ["Oct 30", "Last day to resubmit Assignment 04", "next"], ["Nov 4", "Midterm 1 · chapters 1–6", "key"],
                        ["Nov 18", "Lab 04 report due", ""], ["Dec 9", "Final exam · all chapters", "key"],
                    ]),
                 ], updated: date(2026, 9, 3)),
        NoteItem(id: "n6", title: "Apps for HEIC to PNG", kind: "table", group: "Mac Setup",
                 tags: ["apps", "images"], pinned: false, fromTaskID: id(6006), blocks: [
                    .table([
                        ["", "Batch export", "Price", "Keeps metadata"],
                        ["Preview", "Yes, select all and Export", "Built in", "Yes"],
                        ["sips (Terminal)", "Yes, one command", "Built in", "Yes"],
                        ["Pixelmator Pro", "Yes, via Shortcuts", "$49.99 CAD", "Yes"],
                        ["Affinity Photo 2", "Yes, Batch Job", "$94.99 CAD", "Optional"],
                    ]),
                    .paragraph("You don’t need to buy anything: Preview or one sips command handles the 214 screenshots in Downloads."),
                 ], updated: date(2026, 10, 12)),
        NoteItem(id: "n7", title: "git for ledger", kind: "cheat", group: "ledger",
                 tags: ["git", "code"], pinned: false, fromTaskID: id(6007), blocks: [
                    .heading("Every day"),
                    .keyValue([["git status -s", "Short status"], ["git switch -c fix/bom", "New branch and switch to it"],
                               ["git add -p", "Stage changes hunk by hunk"], ["git log --oneline -10", "Last 10 commits"],
                               ["git push -u origin HEAD", "Push a new branch"]]),
                    .heading("Fixing mistakes"),
                    .keyValue([["git commit --amend --no-edit", "Add staged changes to the last commit"],
                               ["git restore --staged <file>", "Unstage a file"],
                               ["git stash push -m \"wip\"", "Park changes for later"],
                               ["git revert <sha>", "Undo a pushed commit safely"]]),
                 ], updated: date(2026, 10, 19)),
        NoteItem(id: "n8", title: "Swift Concurrency", kind: "points", group: "Reading",
                 tags: ["swift", "code"], pinned: false, fromTaskID: id(6008), blocks: [
                    .bullets([
                        "async functions can suspend; await marks every place where that can happen.",
                        "Tasks run concurrent work. A child task created with async let or a task group is cancelled with its parent.",
                        "Actors protect mutable state: only one task touches an actor’s state at a time.",
                        "@MainActor puts UI code on the main thread, checked by the compiler.",
                        "Sendable marks values that are safe to pass between tasks and actors.",
                        "Strict concurrency checking in Swift 6 turns data races into compile errors.",
                    ]),
                 ], updated: date(2026, 10, 23)),
    ]

    // MARK: - PHYS 210 syllabus (doc-data.js)

    struct DocPassage: Identifiable, Hashable, Sendable {
        let id: String
        /// title · sub · kv · h · p · ul · table · row
        let kind: String
        var text: String = ""
        var rows: [[String]] = []     // kv rows, or table rows with the header first
        var items: [String] = []      // ul items
        var when: String = ""         // row
    }

    enum DocAnswerPart: Hashable, Sendable {
        case text(String)
        case citation(DocCitation)
    }

    struct DocQuestion: Hashable, Sendable {
        let key: String
        let question: String
        let pagesRead: [Int]
        let answer: [DocAnswerPart]
        let proposesEdit: Bool
    }

    struct DocFixture: Hashable, Sendable {
        let name: String
        let folder: String
        let size: String
        let pages: [[DocPassage]]
        let explanations: [String: String]
        let questions: [DocQuestion]
        let editPassageIDs: [String]
        let stickyNote: String
        var pageCount: Int { pages.count }
    }

    private static func cite(_ passage: String, _ page: Int) -> DocAnswerPart {
        .citation(DocCitation(page: page, passageID: passage))
    }

    private static func row(_ id: String, _ when: String, _ what: String) -> DocPassage {
        DocPassage(id: id, kind: "row", text: what, when: when)
    }

    static let phys210Syllabus = DocFixture(
        name: "Syllabus-PHYS210.pdf",
        folder: "~/Documents/School/PHYS 210",
        size: "412 KB",
        pages: [
            [
                DocPassage(id: "p1-t", kind: "title", text: "PHYS 210 · Thermal Physics"),
                DocPassage(id: "p1-s", kind: "sub", text: "Fall 2026 · Department of Physics and Astronomy"),
                DocPassage(id: "p1-i", kind: "kv", rows: [
                    ["Instructor", "Dr. Ana Ruiz · aruiz@phas.ubc.ca"],
                    ["Lectures", "Mon, Wed, Fri 10:00–10:50 · Hennings 201"],
                    ["Office hours", "Tue 14:00–15:30 · Hennings 318"],
                    ["Labs", "Thu 14:00–16:50 · Hebb 12, from Sep 18"],
                    ["Textbook", "Schroeder, An Introduction to Thermal Physics"],
                ]),
                DocPassage(id: "p1-c", kind: "h", text: "Contacting the teaching team"),
                DocPassage(id: "p1-c2", kind: "p", text: "Post questions about course material on Piazza so everyone benefits. Email the instructor only for personal matters, with “PHYS 210” in the subject line. Expect a reply within two working days."),
            ],
            [
                DocPassage(id: "p2-h", kind: "h", text: "Course description"),
                DocPassage(id: "p2-d", kind: "p", text: "Temperature, heat and work; the first and second laws of thermodynamics; entropy; heat engines and refrigerators; free energy and chemical equilibrium; an introduction to statistical mechanics through the Boltzmann factor."),
                DocPassage(id: "p2-g", kind: "h", text: "Learning goals"),
                DocPassage(id: "p2-l", kind: "ul", items: [
                    "Apply the first law to quasistatic and irreversible processes.",
                    "Compute entropy changes along any reversible path.",
                    "Derive the efficiency limit of heat engines and refrigerators.",
                    "Use the Boltzmann factor to find average energies and heat capacities.",
                    "Estimate quantities to an order of magnitude and check units.",
                ]),
                DocPassage(id: "p2-p", kind: "h", text: "Prerequisites"),
                DocPassage(id: "p2-p2", kind: "p", text: "PHYS 157 or PHYS 170, and MATH 101. MATH 221 may be taken at the same time."),
            ],
            [
                DocPassage(id: "p3-h", kind: "h", text: "Assessment"),
                DocPassage(id: "p3-a", kind: "table", rows: [
                    ["Component", "Weight", "Notes"],
                    ["Assignments (8)", "20%", "2.5% each, lowest one dropped"],
                    ["Lab reports (4)", "15%", "Submitted on Canvas"],
                    ["Midterm 1", "20%", "Nov 4, in class"],
                    ["Final exam", "40%", "Cumulative, December exam period"],
                    ["Participation", "5%", "In-class questions"],
                ]),
                DocPassage(id: "p3-pass", kind: "p", text: "To pass the course you must pass the final exam (50% or higher) and have an overall grade of at least 50%."),
                DocPassage(id: "p3-g", kind: "h", text: "Grade scale"),
                DocPassage(id: "p3-s", kind: "p", text: "A+ 90–100 · A 85–89 · A− 80–84 · B+ 76–79 · B 72–75 · B− 68–71 · C+ 64–67 · C 60–63 · C− 55–59 · D 50–54 · F below 50"),
            ],
            [
                DocPassage(id: "p4-h", kind: "h", text: "Schedule"),
                row("p4-w1", "Sep 2–5", "Temperature, ideal gases · Ch. 1"),
                row("p4-w3", "Sep 15–19", "First law, heat capacity · Ch. 1 · Labs begin Sep 18"),
                row("p4-a1", "Sep 23", "Assignment 01 due, 23:59"),
                row("p4-w5", "Sep 29–Oct 3", "Entropy and the second law · Ch. 2–3"),
                row("p4-l2", "Oct 7", "Lab 02 report due, 23:59"),
                row("p4-w7", "Oct 13–17", "Heat engines, Carnot cycle · Ch. 4"),
                row("p4-a4", "Oct 21", "Assignment 04 due, 23:59 · resubmit until Oct 30"),
                row("p4-w9", "Oct 27–31", "Free energy · Ch. 5"),
                row("p4-mt", "Nov 4", "Midterm 1, in class, 50 minutes · Ch. 1–6"),
                row("p4-w11", "Nov 10–14", "Boltzmann factor · Ch. 6"),
                row("p4-l4", "Nov 18", "Lab 04 report due, 23:59"),
                row("p4-w13", "Nov 24–Dec 3", "Quantum statistics, review · Ch. 7"),
                row("p4-fx", "Dec 9", "Final exam, 08:30, Osborne Centre · all chapters"),
            ],
            [
                DocPassage(id: "p5-h", kind: "h", text: "Course policies"),
                DocPassage(id: "p5-late", kind: "p", text: "Late assignments lose 10% of their mark for each day late, up to three days. After three days they receive zero. Lab reports are not accepted late."),
                DocPassage(id: "p5-drop", kind: "p", text: "Your lowest assignment mark is dropped automatically, so one missed assignment does not need an excuse."),
                DocPassage(id: "p5-sheet", kind: "p", text: "For Midterm 1 and the final you may bring one letter-size formula sheet, handwritten or typed, both sides. Calculators without text storage are allowed."),
                DocPassage(id: "p5-miss", kind: "p", text: "If you miss Midterm 1 for an illness or emergency, tell the instructor within 48 hours. Its weight moves to the final exam. There is no make-up midterm."),
                DocPassage(id: "p5-regrade", kind: "p", text: "Regrade requests must be made in writing within 7 days of the work being returned. The whole submission may be regraded."),
            ],
            [
                DocPassage(id: "p6-h", kind: "h", text: "Academic integrity"),
                DocPassage(id: "p6-i", kind: "p", text: "You may discuss assignments with classmates, but each submission must be written in your own words. List anyone you worked with at the top of the first page. Using AI tools to generate answers you submit counts as misconduct; using them to study and check your understanding does not."),
                DocPassage(id: "p6-acc", kind: "h", text: "Accommodations"),
                DocPassage(id: "p6-a", kind: "p", text: "Students registered with the Centre for Accessibility receive their accommodations automatically. Send the instructor your letter in the first two weeks."),
                DocPassage(id: "p6-r", kind: "h", text: "Resources"),
                DocPassage(id: "p6-rl", kind: "ul", items: [
                    "Physics Help Centre, Hennings 200, Mon–Thu 12:00–17:00",
                    "Recorded lectures on Canvas within 24 hours",
                    "Past midterms with solutions under Canvas › Files › Exams",
                ]),
            ],
        ],
        explanations: [
            "p5-late": "Each day late costs 10% of that assignment’s mark, for up to three days; on day four it becomes a zero. A 90% assignment handed in one day late counts as 80%. Lab reports get no grace period.",
            "p5-sheet": "One letter-size sheet, both sides, handwritten or typed, for both the midterm and the final. Your “First and second law” note is a good start for it.",
            "p5-miss": "Miss the midterm with a documented reason and tell Dr. Ruiz within 48 hours: the 20% moves onto the final, which would then be worth 60%. There is no make-up exam.",
            "p3-pass": "Two conditions: at least 50% on the final itself, and at least 50% overall. A strong term grade can’t carry a failed final.",
            "p6-i": "Talking problems through with classmates is fine if you write your own answers and list who you worked with. Using AI to write submitted answers is misconduct; using it to study, like this, is allowed.",
            "p4-mt": "Tuesday, November 4, during the normal lecture slot, 50 minutes, chapters 1 to 6. That’s in 12 days.",
            "p3-a": "Assignments 20%, labs 15%, Midterm 1 20%, final 40%, participation 5%. The final is the largest single piece.",
        ],
        questions: [
            DocQuestion(key: "mid", question: "When is the midterm and what does it cover?", pagesRead: [3, 4, 5], answer: [
                .text("Midterm 1 is on Tuesday, November 4, in class, for 50 minutes. It covers chapters 1 to 6."), cite("p4-mt", 4),
                .text(" It’s worth 20% of your grade"), cite("p3-a", 3),
                .text(", and you can bring one formula sheet, both sides."), cite("p5-sheet", 5),
                .text(" If you miss it with a documented reason, its weight moves to the final."), cite("p5-miss", 5),
            ], proposesEdit: false),
            DocQuestion(key: "grade", question: "How is the grade calculated?", pagesRead: [3, 5], answer: [
                .text("Assignments are 20% (8 of them, lowest dropped), lab reports 15%, Midterm 1 20%, the final 40% and participation 5%."), cite("p3-a", 3),
                .text(" One catch: you have to score at least 50% on the final itself to pass."), cite("p3-pass", 3),
            ], proposesEdit: false),
            DocQuestion(key: "late", question: "What’s the late policy?", pagesRead: [5], answer: [
                .text("Assignments lose 10% per day late for up to three days, then get zero. Lab reports aren’t accepted late at all."), cite("p5-late", 5),
                .text(" Your lowest assignment is dropped, so one missed assignment won’t cost you anything."), cite("p5-drop", 5),
            ], proposesEdit: false),
            DocQuestion(key: "annotate", question: "Highlight the graded deadlines", pagesRead: [4], answer: [
                .text("I found 6 graded deadlines on page 4: two assignments, two lab reports, the midterm and the final."), cite("p4-mt", 4),
                .text(" I can highlight them and add a note listing them on page 1. Your original stays as it is; the highlights go into a copy saved next to it."),
            ], proposesEdit: true),
        ],
        editPassageIDs: ["p4-a1", "p4-l2", "p4-a4", "p4-mt", "p4-l4", "p4-fx"],
        stickyNote: "Graded deadlines · Sep 23 A01 · Oct 7 Lab 02 · Oct 21 A04 · Nov 4 Midterm · Nov 18 Lab 04 · Dec 9 Final"
    )
}
#endif
