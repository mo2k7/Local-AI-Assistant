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
    private var saving: [String: String] = [:]

    func isSaving(_ project: String) -> Bool { saving[project] != nil }

    mutating func beginSave(_ project: String, text: String) -> Bool {
        guard !isSaving(project) else { return false }
        saving[project] = text
        return true
    }

    /// Edits made during the request belong to the next version, even if the owner
    /// typed back to the previous saved text before the acknowledgement arrived.
    mutating func finishSave(_ project: String, saved: ProjectInstructionsWire?, succeeded: Bool) {
        guard let submitted = saving.removeValue(forKey: project),
              let entry = entries[project] else { return }
        if succeeded, saved?.text == submitted {
            edit(project, text: entry.text, saved: saved)
        } else if entry.text == saved?.text {
            entries[project] = nil
        }
    }

    /// What the editor shows for `project`: its unsaved draft if it was started on the version
    /// saved now, else the saved text (a newer save from elsewhere replaces a stale draft).
    func text(for project: String, saved: ProjectInstructionsWire?) -> String {
        if let entry = entries[project], (entry.baseVersion == saved?.version || isSaving(project)) { return entry.text }
        return saved?.text ?? ""
    }

    mutating func edit(_ project: String, text: String, saved: ProjectInstructionsWire?) {
        if !isSaving(project) && text == (saved?.text ?? "") {
            entries[project] = nil
        } else {
            entries[project] = Entry(text: text, baseVersion: saved?.version)
        }
    }

    func hasUnsaved(_ project: String) -> Bool { entries[project] != nil }
}
