//
//  CrashReasonRecorder.swift
//  AIAgentUI
//
//  AppKit raises some exceptions (a layout loop: "…more Update Constraints in Window passes
//  than there are views") from display-cycle observers. They reach the terminate handler
//  through a rethrow, so the crash report says only "abort() called". This records the
//  exception's name and reason, and the windows on screen (window and root view type, size,
//  visible/key: never a title or any content), to ~/Library/Logs/AIAgent/last-exception.log
//  just before the abort.
//

import AppKit

enum CrashReasonRecorder {
    static var logFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/AIAgent", isDirectory: true)
    }

    /// Installs the uncaught-exception handler; call once at launch.
    static func install() {
        NSSetUncaughtExceptionHandler { exception in
            guard Thread.isMainThread else { return }
            // Already on the main thread, about to abort: nothing else touches it.
            nonisolated(unsafe) let exception = exception
            MainActor.assumeIsolated {
                _ = CrashReasonRecorder.write(for: exception, windows: NSApp?.windows ?? [],
                                              to: CrashReasonRecorder.logFolder)
            }
        }
    }

    @MainActor
    static func report(for exception: NSException, windows: [NSWindow]) -> String {
        var lines = [
            "\(ISO8601DateFormatter().string(from: Date())) \(exception.name.rawValue)",
            "reason: \(String((exception.reason ?? "").prefix(2_000)))",
            "windows:",
        ]
        for window in windows {
            let view = window.contentView.map { String(describing: type(of: $0)) } ?? "none"
            let content = window.contentRect(forFrameRect: window.frame).size   // what layout sees
            lines.append("  \(String(describing: type(of: window))) view=\(String(view.prefix(400))) "
                         + "\(Int(content.width))x\(Int(content.height)) "
                         + "visible=\(window.isVisible) key=\(window.isKeyWindow)")
        }
        lines.append("stack:")
        lines.append(contentsOf: exception.callStackSymbols.prefix(80).map { "  " + $0 })
        return lines.joined(separator: "\n") + "\n"
    }

    /// Writes the report (owner-only file); nil if it couldn't be written.
    @MainActor @discardableResult
    static func write(for exception: NSException, windows: [NSWindow], to folder: URL) -> URL? {
        let url = folder.appendingPathComponent("last-exception.log")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: url)
            let data = Data(report(for: exception, windows: windows).utf8)
            guard FileManager.default.createFile(atPath: url.path, contents: data,
                                                 attributes: [.posixPermissions: 0o600]) else { return nil }
            return url
        } catch {
            return nil
        }
    }
}
