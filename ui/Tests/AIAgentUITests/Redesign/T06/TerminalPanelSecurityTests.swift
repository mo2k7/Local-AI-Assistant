#if os(macOS)
import AppKit
#endif
import Foundation
import Testing
@testable import AIAgentApp

/// C8 and the shared rules for the Terminal panel: it runs nothing, has one decision path,
/// copies only sanitized text, opens only a folder, and never reaches preview fixtures.
@Suite("T06 terminal panel security")
struct TerminalPanelSecurityTests {
    static let shellViews = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()   // T06
        .deletingLastPathComponent()   // Redesign
        .deletingLastPathComponent()   // AIAgentUITests
        .deletingLastPathComponent()   // Tests
        .deletingLastPathComponent()   // ui
        .appendingPathComponent("AIAgentUI/Views/Shell")

    static let liveFiles = [
        "TerminalPanelModel.swift", "TerminalPanelView.swift", "TerminalCommandBlock.swift",
        "TerminalPanelActions.swift", "TerminalDrawerView.swift",
    ]

    static func source(_ name: String) throws -> String {
        try String(contentsOf: shellViews.appendingPathComponent(name), encoding: .utf8)
    }

    /// Code only: `//` comments removed.
    static func code(_ name: String) throws -> String {
        try source(name).components(separatedBy: "\n").map { line -> String in
            guard let range = line.range(of: "//") else { return line }
            // Keep URLs inside string literals ("https://…").
            if line[..<range.lowerBound].filter({ $0 == "\"" }).count % 2 == 1 { return line }
            return String(line[..<range.lowerBound])
        }.joined(separator: "\n")
    }

    static var allFiles: [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: shellViews.path))?
            .filter { $0.hasSuffix(".swift") }.sorted() ?? []
    }

    @Test func nothingInTheTerminalViewsCanRunACommand() throws {
        #expect(Self.allFiles.count >= 6)
        for file in Self.allFiles {
            let code = try Self.code(file)
            for banned in ["Process(", "NSTask", "posix_spawn", "ShellSession", "ShellApprovalLatch",
                           "NSAppleScript", "osascript", "do script", "sendRPC(",
                           "\"shell.rerun\"", "\"shell.run\""] {
                #expect(!code.contains(banned), "\(file) contains \(banned)")
            }
        }
    }

    @Test func reRunShipsDisabledAndMarked() throws {
        let block = try Self.source("TerminalCommandBlock.swift")
        let rerun = try #require(block.range(of: "title: TerminalPanelCopy.rerun"))
        let call = block[rerun.lowerBound...].prefix(300)
        #expect(call.contains("isEnabled: false"))
        #expect(call.contains("action: {})"))
        #expect(block.contains("STUB(T06): no re-run IPC — BACKEND.md R8"))
        let actions = try Self.source("TerminalPanelActions.swift")
        #expect(actions.contains("STUB(T06): Re-run needs `shell.rerun` — BACKEND.md R8"))
    }

    @Test func theWaitingCommandUsesTheExistingCardAndNoSecondDecisionPath() throws {
        let block = try Self.code("TerminalCommandBlock.swift")
        // T13: the one shared model per approval_id (the timeline and this tab answer once).
        #expect(block.contains("ApprovalCardHost(\n                    model: ApprovalCardRegistry.shared.model(for: approval, responder: approvalResponder),\n                    style: .bare,"))
        #expect(block.contains("escapeTriggersDeny: ApprovalCardRegistry.shared.escapeTriggersDeny(for: approval.approvalId)"))
        #expect(block.contains(".id(approval.approvalId)"))
        for file in Self.allFiles {
            let code = try Self.code(file)
            #expect(!code.contains("confirmApproval("), "\(file)")
            #expect(!code.contains("tool.confirm"), "\(file)")
            #expect(!code.contains("ApprovalCardModel("), "\(file)")
            #expect(!code.contains(".defaultAction"), "\(file)")
        }
        // The drawer shares a window with the timeline's card: it hosts no card, so only one
        // card in that window binds Esc (C19).
        #expect(!(try Self.code("TerminalDrawerView.swift")).contains("ApprovalCardHost"))
    }

    @Test func theOnlyKeyBindingIsStop() throws {
        var bindings: [String] = []
        for file in Self.allFiles {
            for line in try Self.code(file).components(separatedBy: "\n") where line.contains(".keyboardShortcut(") {
                bindings.append(line.trimmingCharacters(in: .whitespaces))
            }
        }
        #expect(bindings == [".keyboardShortcut(\"c\", modifiers: .control)"])
        let block = try Self.code("TerminalCommandBlock.swift")
        let stop = try #require(block.range(of: "struct TerminalPanelStopButton"))
        let action = try #require(block.range(of: "struct TerminalActionButton"))
        #expect(block[stop.lowerBound..<action.lowerBound].contains(".keyboardShortcut(\"c\", modifiers: .control)"))
    }

    @Test func copyPutsOnlySanitizedTextOnThePasteboard() throws {
        let actions = try Self.code("TerminalPanelActions.swift")
        #expect(actions.contains("write(ShellCopyText.sanitized(command))"))
        #expect(actions.contains("await ShellCopyText.sanitizedOffMain(output)"))
        #expect(actions.components(separatedBy: "setString(").count == 2)        // one pasteboard write
        #expect(actions.contains("NSPasteboard.general.setString(text, forType: .string)"))
        let view = try Self.code("TerminalPanelView.swift")
        #expect(view.contains("TerminalPanelActions.copyCommand(run.command)"))
        #expect(!view.contains("setString("))
        #expect(!(try Self.code("TerminalCommandBlock.swift")).contains("setString("))
    }

    @Test func thePanelDrawsOnlyTheDisplayPath() throws {
        for file in ["TerminalPanelModel.swift", "TerminalPanelView.swift", "TerminalCommandBlock.swift"] {
            let code = try Self.code(file)
            // `run.output` (raw) but not `run.outputBytes` (a count).
            #expect(code.range(of: #"\brun\.output(?![A-Za-z])"#, options: .regularExpression) == nil,
                    "\(file) reads raw output")
            #expect(!code.contains("ShellRun.output"), "\(file)")
            #expect(!code.contains(".command,"), "\(file) draws a raw command")
        }
        let model = try Self.code("TerminalPanelModel.swift")
        #expect(model.contains("output: run.displayOutput"))
        #expect(model.contains("displayCommand: run.displayCommand"))
    }

    /// C23: "Open in Terminal" never hands an agent-derived path to Terminal or any app.
    @Test func openInTerminalPassesNoPathToAnyApp() throws {
        let actions = try Self.code("TerminalPanelActions.swift")
        #expect(actions.contains("NSWorkspace.shared.openApplication(at: applicationURL, configuration: configuration)"))
        for banned in ["NSWorkspace.shared.open(", "withApplicationAt", ".open([", "resolvingSymlinks",
                       "configuration.arguments", "configuration.environment", "URL(fileURLWithPath"] {
            #expect(!actions.contains(banned), "TerminalPanelActions contains \(banned)")
        }
        for file in Self.allFiles where file != "TerminalPanelActions.swift" {
            #expect(!(try Self.code(file)).contains("NSWorkspace"), "\(file) talks to LaunchServices")
        }
    }

    @Test func theLivePanelNeverReachesFixtures() throws {
        for file in Self.liveFiles {
            let code = try Self.code(file)
            for fixture in ["TerminalPanelFixtures", "RedesignFixtures", "PreviewApprovalResponder", "InMemory"] {
                #expect(!code.contains(fixture), "\(file) uses \(fixture)")
            }
        }
        let previews = try Self.source("TerminalPanelPreviews.swift")
        let firstCode = previews.components(separatedBy: "\n").first { !$0.hasPrefix("//") && !$0.isEmpty }
        #expect(firstCode == "#if DEBUG")
        #expect(previews.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("#endif"))
    }
}
