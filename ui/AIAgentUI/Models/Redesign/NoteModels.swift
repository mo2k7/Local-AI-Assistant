//
//  NoteModels.swift
//  AIAgentUI
//
//  Redesign contract (contracts/models.md § Notes, documents). Renamed from the package's
//  `Note` / `Flashcard` to avoid the app's existing `Note` and `Flashcard` types.
//

import Foundation

enum NoteBlock: Hashable, Codable, Sendable {
    case heading(String)
    case paragraph(String)
    case bullets([String])
    case checklist([NoteChecklistItem])
    case table([[String]])
    case keyValue([[String]])
    case flashcards([NoteFlashcard])
    case quote(String, source: String)
}

struct NoteFlashcard: Hashable, Codable, Sendable {
    let front: String
    let back: String
}

/// Ordered; a dictionary would lose order.
struct NoteChecklistItem: Hashable, Codable, Sendable {
    let text: String
    var done: Bool
}

struct NoteItem: Identifiable, Hashable, Codable, Sendable {
    let id: String
    var title: String
    var kind: String
    var group: String
    var tags: [String]
    var pinned: Bool
    var fromTaskID: UUID?
    var blocks: [NoteBlock]
    var updated: Date
}

struct DocCitation: Hashable, Codable, Sendable {
    let page: Int
    let passageID: String
}
