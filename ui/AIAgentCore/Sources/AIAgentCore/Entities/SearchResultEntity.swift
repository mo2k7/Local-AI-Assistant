//
//  SearchResultEntity.swift
//  AIAgentCore — Entities module (Phase 2 P2.2)
//
//  A single hit from a `search_files` tool call.  The primary consumer
//  is `ViewDocumentIntent` (spec §2.2 row 8 — `.files.openFile`) which
//  will, in Wave 5, expose an `@Parameter var target: SearchResultEntity?`
//  so Siri can resolve "show the third one" after a file search.
//
//  See `docs/superpowers/specs/2026-04-16-siri-intents-design.md`
//  §A.2 P2.2 and §2.2 row 8.
//

import Foundation

#if canImport(AppIntents)
import AppIntents
#endif

// MARK: - SearchResultEntity

/// A single hit returned by a `search_files` tool call.
///
/// - Note: Equality / hashing is identity-based (UUID only) — two
///   projections of the same hit from different sessions still
///   compare equal if they share a UUID, which is how Siri's pronoun
///   resolver threads references across invocations.
@available(iOS 16.0, macOS 13.0, *)
public struct SearchResultEntity: AgentResultEntity {
    /// Stable identifier assigned at materialization.
    public let id: UUID
    /// Absolute path to the matched file on disk.
    public let path: String
    /// File basename (`lastPathComponent` of `path`).
    public let filename: String
    /// Optional excerpt of the match context, if the tool emitted one.
    public let snippetPreview: String?
    /// Owning session.
    public let sessionID: UUID
    /// Materialization timestamp — newest-first ordering key.
    public let capturedAt: Date

    public init(
        id: UUID = UUID(),
        path: String,
        filename: String,
        snippetPreview: String? = nil,
        sessionID: UUID,
        capturedAt: Date = Date()
    ) {
        self.id = id
        self.path = path
        self.filename = filename
        self.snippetPreview = snippetPreview
        self.sessionID = sessionID
        self.capturedAt = capturedAt
    }

    /// Platform-neutral display projection.
    public var agentDisplay: AgentResultDisplay {
        AgentResultDisplay(
            title: filename,
            subtitle: path,
            iconName: "doc.text.magnifyingglass"
        )
    }

    // MARK: Hashable — identity-based

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    public static func == (lhs: SearchResultEntity, rhs: SearchResultEntity) -> Bool {
        lhs.id == rhs.id
    }
}

// MARK: - AppEntity conformance (conditional)

#if canImport(AppIntents)

@available(iOS 16.0, macOS 13.0, *)
extension SearchResultEntity: AppEntity {
    public static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Search Result")
    }

    public var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(filename)",
            subtitle: "\(path)"
        )
    }

    public static var defaultQuery: SearchResultQuery { SearchResultQuery() }
}

/// `EntityQuery` used by Siri to resolve `SearchResultEntity`
/// references to concrete records pulled from ``AgentResultStore``.
@available(iOS 16.0, macOS 13.0, *)
public struct SearchResultQuery: EntityQuery {
    public init() {}

    public func entities(for identifiers: [UUID]) async throws -> [SearchResultEntity] {
        identifiers.compactMap { id in
            AgentResultStore.shared.lookup(id: id) as? SearchResultEntity
        }
    }

    public func suggestedEntities() async throws -> [SearchResultEntity] {
        AgentResultStore.shared.recent(ofType: SearchResultEntity.self, limit: 10)
    }
}

#endif
