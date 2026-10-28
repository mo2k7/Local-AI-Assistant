#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import AIAgentApp

/// Session 2's live smoke suite: Settings › Agent Environment aborted the process
/// (AttributeGraph precondition: a value set during a view update). The pane must render
/// and settle with nothing written mid-update.
@MainActor
@Suite("Agent Environment pane renders")
struct AgentEnvironmentPaneRenderTests {
    @Test func thePaneRendersAndSettlesWithoutWritingStateMidUpdate() async throws {
        let host = NSHostingView(rootView: AgentEnvironmentPane().frame(width: 720, height: 900))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 900), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.contentView = host
        HiddenTestWindow.orderIn(window)
        defer { window.orderOut(nil) }
        for _ in 0..<20 {
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        #expect(host.fittingSize.height > 0)
    }
}
#endif

/// The developer folder is read the way `xcode-select -p` reads it, never by running it (a
/// process wait spins the run loop inside SwiftUI's update: the Settings crash).
@Suite("Selected developer folder")
struct SelectedDeveloperDirTests {
    @Test func developerDirWinsThenTheSelectLinkThenTheCommandLineTools() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("xcsel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let link = folder.appendingPathComponent("xcode_select_link").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "/Applications/Xcode.app/Contents/Developer")
        let clt = folder.appendingPathComponent("CommandLineTools").path
        #expect(HiddenMac.selectedDeveloperDir(environment: ["DEVELOPER_DIR": "/opt/Xcode/Developer"], link: link,
                                               commandLineTools: clt) == "/opt/Xcode/Developer")
        #expect(HiddenMac.selectedDeveloperDir(environment: [:], link: link, commandLineTools: clt)
                    == "/Applications/Xcode.app/Contents/Developer")
        let none = folder.appendingPathComponent("missing").path
        #expect(HiddenMac.selectedDeveloperDir(environment: [:], link: none, commandLineTools: clt) == nil)
        try FileManager.default.createDirectory(atPath: clt, withIntermediateDirectories: true)
        #expect(HiddenMac.selectedDeveloperDir(environment: [:], link: none, commandLineTools: clt) == clt)
    }
}
