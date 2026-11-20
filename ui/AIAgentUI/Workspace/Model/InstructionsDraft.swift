//
//  InstructionsDraft.swift
//  AIAgentUI
//
//  Session 4 (Projects). Instructions the owner is editing, per project. A draft belongs to its
//  project: opening another project never shows (or saves) it there, and an unsaved draft waits
//  with its own project until the owner comes back, saves it or types it back to what's saved.
//

import Foundation

struct InstructionsDraftBook: Equatable {
    private struct Entry: Equatable {
        var text: String
        /// The saved version the draft was started on.
        var baseVersion: Int?
    }

    private var entries: [String: Entry] = [:]

    /// What the editor shows for `project`: its unsaved draft if it was started on the version
    /// saved now, else the saved text (a newer save from elsewhere replaces a stale draft).
    func text(for project: String, saved: ProjectInstructionsWire?) -> String {
        if let entry = entries[project], entry.baseVersion == saved?.version { return entry.text }
        return saved?.text ?? ""
    }

    mutating func edit(_ project: String, text: String, saved: ProjectInstructionsWire?) {
        entries[project] = text == (saved?.text ?? "") ? nil : Entry(text: text, baseVersion: saved?.version)
    }

    /// After a successful save.
    mutating func saved(_ project: String) {
        entries[project] = nil
    }

    func hasUnsaved(_ project: String) -> Bool { entries[project] != nil }
}
