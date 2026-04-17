//
//  NoteEntity.swift
//  AIAgentCore — Entities module (Phase 2 P2.2)
//
//  A note the agent created or referenced through a
//  `manage_notes` tool call.  Wave 5 Xcode wiring will add a
//  `@Parameter var note: NoteEntity?` slot to follow-up intents so
//  users can say "append to that note".
//

import Foundation

#if canImport(AppIntents)
import AppIntents
#endif

// MARK: - NoteEntity

/// A note created or referenced during a session.
@available(iOS 16.0, macOS 13.0, *)
public struct NoteEntity: AgentResultEntity {
    /// Stable identifier.
    public let id: UUID
    /// Note title (or first-line synthesized title if the tool did not
    /// emit one).
    public let title: String
    /// Optional short body preview, truncated for display.
    public let bodyPreview: String?
    /// Optional stable provider-side identifier (e.g. the Apple Notes
    /// record ID) if known — kept distinct from ``id`` which is the
    /// entity-layer UUID that Siri resolves.
    public let externalID: String?
    /// Owning session.
    public let sessionID: UUID
    /// Materialization timestamp.
    public let capturedAt: Date

    public init(
        id: UUID = UUID(),
        title: String,
        bodyPreview: String? = nil,
        externalID: String? = nil,
        sessionID: UUID,
        capturedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.bodyPreview = bodyPreview
        self.externalID = externalID
        self.sessionID = sessionID
        self.capturedAt = capturedAt
    }

    public var agentDisplay: AgentResultDisplay {
        AgentResultDisplay(
            title: title,
            subtitle: bodyPreview,
            iconName: "note.text"
        )
    }

    // MARK: Hashable — identity-based

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    public static func == (lhs: NoteEntity, rhs: NoteEntity) -> Bool {
        lhs.id == rhs.id
    }
}

// MARK: - AppEntity conformance (conditional)

#if canImport(AppIntents)

@available(iOS 16.0, macOS 13.0, *)
extension NoteEntity: AppEntity {
    public static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Note")
    }

    public var displayRepresentation: DisplayRepresentation {
        if let preview = bodyPreview, !preview.isEmpty {
            return DisplayRepresentation(title: "\(title)", subtitle: "\(preview)")
        }
        return DisplayRepresentation(title: "\(title)")
    }

    public static var defaultQuery: NoteQuery { NoteQuery() }
}

/// `EntityQuery` that resolves `NoteEntity` references from the
/// shared ``AgentResultStore``.
@available(iOS 16.0, macOS 13.0, *)
public struct NoteQuery: EntityQuery {
    public init() {}

    public func entities(for identifiers: [UUID]) async throws -> [NoteEntity] {
        identifiers.compactMap { id in
            AgentResultStore.shared.lookup(id: id) as? NoteEntity
        }
    }

    public func suggestedEntities() async throws -> [NoteEntity] {
        AgentResultStore.shared.recent(ofType: NoteEntity.self, limit: 10)
    }
}

#endif
