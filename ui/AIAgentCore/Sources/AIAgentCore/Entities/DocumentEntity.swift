//
//  DocumentEntity.swift
//  AIAgentCore — Entities module (Phase 2 P2.2)
//
//  An opened / read document, materialized from a `read_document`
//  tool call.  Consumed by `ViewDocumentIntent` (spec §2.2 row 8 —
//  `.files.openFile`) and by follow-up phrases like "summarize that
//  file" which Wave 5 Xcode wiring will route through an
//  `@Parameter var document: DocumentEntity?`.
//

import Foundation

#if canImport(AppIntents)
import AppIntents
#endif

// MARK: - DocumentEntity

/// A document the agent has opened or read during a session.
@available(iOS 16.0, macOS 13.0, *)
public struct DocumentEntity: AgentResultEntity {
    /// Stable identifier.
    public let id: UUID
    /// Absolute path of the document on disk.
    public let path: String
    /// File basename.
    public let filename: String
    /// Truncated preview of the document body as shown in the snippet.
    public let preview: String?
    /// Owning session.
    public let sessionID: UUID
    /// Materialization timestamp.
    public let capturedAt: Date

    public init(
        id: UUID = UUID(),
        path: String,
        filename: String,
        preview: String? = nil,
        sessionID: UUID,
        capturedAt: Date = Date()
    ) {
        self.id = id
        self.path = path
        self.filename = filename
        self.preview = preview
        self.sessionID = sessionID
        self.capturedAt = capturedAt
    }

    public var agentDisplay: AgentResultDisplay {
        AgentResultDisplay(
            title: filename,
            subtitle: path,
            iconName: "doc.text"
        )
    }

    // MARK: Hashable — identity-based

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    public static func == (lhs: DocumentEntity, rhs: DocumentEntity) -> Bool {
        lhs.id == rhs.id
    }
}

// MARK: - AppEntity conformance (conditional)

#if canImport(AppIntents)

@available(iOS 16.0, macOS 13.0, *)
extension DocumentEntity: AppEntity {
    public static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Document")
    }

    public var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(filename)",
            subtitle: "\(path)"
        )
    }

    public static var defaultQuery: DocumentQuery { DocumentQuery() }
}

/// `EntityQuery` that resolves `DocumentEntity` references from the
/// shared ``AgentResultStore``.
@available(iOS 16.0, macOS 13.0, *)
public struct DocumentQuery: EntityQuery {
    public init() {}

    public func entities(for identifiers: [UUID]) async throws -> [DocumentEntity] {
        identifiers.compactMap { id in
            AgentResultStore.shared.lookup(id: id) as? DocumentEntity
        }
    }

    public func suggestedEntities() async throws -> [DocumentEntity] {
        AgentResultStore.shared.recent(ofType: DocumentEntity.self, limit: 10)
    }
}

#endif
