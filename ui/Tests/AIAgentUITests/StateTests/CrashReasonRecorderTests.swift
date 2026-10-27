import AppKit
import SwiftUI
import Testing
@testable import AIAgentApp

@MainActor
@Suite struct CrashReasonRecorderTests {
    @Test func theReportNamesTheExceptionAndEachWindowsViewButNeverItsTitle() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
                              styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.title = "Private Lecture Notes.pdf"
        window.contentView = NSHostingView(rootView: Text("x"))
        let exception = NSException(
            name: .internalInconsistencyException,
            reason: "The window has been marked as needing another Update Constraints in Window pass",
            userInfo: nil)

        let report = CrashReasonRecorder.report(for: exception, windows: [window])

        #expect(report.contains("NSInternalInconsistencyException"))
        #expect(report.contains("needing another Update Constraints in Window pass"))
        #expect(report.contains("NSHostingView<Text>"))
        #expect(report.contains("640x480"))
        #expect(!report.contains("Private Lecture Notes"))
    }

    @Test func theReportWritesToTheLogFolder() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("crash-reason-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let exception = NSException(name: .genericException, reason: "loop", userInfo: nil)

        let url = try #require(CrashReasonRecorder.write(for: exception, windows: [], to: folder))

        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.contains("NSGenericException"))
        #expect(text.contains("loop"))
    }
}
