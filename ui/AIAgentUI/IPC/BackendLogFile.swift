//
//  BackendLogFile.swift
//  AIAgentUI
//
//  Persists the app-managed backend's output so failures can be diagnosed
//  after the fact (previously it lived only in memory and was lost).
//  Input is the launcher's already-redacted text: the API key and the IPC
//  token are replaced with [REDACTED] by ProcessRef before any callback.
//

#if os(macOS)

import Foundation

final class BackendLogFile: @unchecked Sendable {
    static let shared = BackendLogFile()

    static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/AIAgent/backend.log")
    }

    private let url: URL
    private let maxBytes: UInt64
    private let queue = DispatchQueue(label: "com.aiagent.backend-log", qos: .utility)

    init(url: URL = BackendLogFile.defaultURL, maxBytes: UInt64 = 5 * 1024 * 1024) {
        self.url = url
        self.maxBytes = maxBytes
    }

    /// stdout and stderr share one timeline; `isError` is kept for callers.
    func append(_ text: String, isError: Bool) {
        guard !text.isEmpty else { return }
        let line = text
        queue.async { [url, maxBytes] in
            let fm = FileManager.default
            let dir = url.deletingLastPathComponent()
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
            if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? UInt64,
               size > maxBytes {
                let rotated = url.appendingPathExtension("1")
                try? fm.removeItem(at: rotated)
                try? fm.moveItem(at: url, to: rotated)
            }
            if !fm.fileExists(atPath: url.path) {
                fm.createFile(atPath: url.path, contents: nil,
                              attributes: [.posixPermissions: 0o600])
            }
            guard let handle = try? FileHandle(forWritingTo: url) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            let terminated = line.hasSuffix("\n") ? line : line + "\n"
            try? handle.write(contentsOf: Data(terminated.utf8))
        }
    }

    /// Blocks until queued writes are on disk (tests).
    func flush() { queue.sync {} }
}

#endif
