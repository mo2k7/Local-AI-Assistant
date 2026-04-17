//
//  WebResultEntity.swift
//  AIAgentCore — Entities module (Phase 2 P2.2)
//
//  A single web-search hit, materialized from a `browse_web` tool
//  call.  Primary consumer is `WebSearchIntent` (spec §2.2 row 6 —
//  `.browser.search`) which will, in Wave 5, expose an
//  `@Parameter var target: WebResultEntity?` so Siri can follow up
//  with "open the third link".
//

import Foundation

#if canImport(AppIntents)
import AppIntents
#endif

// MARK: - WebResultEntity

/// A web-search hit surfaced by the agent's `browse_web` tool.
@available(iOS 16.0, macOS 13.0, *)
public struct WebResultEntity: AgentResultEntity {
    /// Stable identifier.
    public let id: UUID
    /// Page / result title.
    public let title: String
    /// URL as a string.  Kept as `String` (not `URL`) so malformed
    /// values round-trip without throwing during Codable decoding.
    public let url: String
    /// Optional result snippet, mirrored from the search API response.
    public let snippet: String?
    /// Owning session.
    public let sessionID: UUID
    /// Materialization timestamp.
    public let capturedAt: Date

    public init(
        id: UUID = UUID(),
        title: String,
        url: String,
        snippet: String? = nil,
        sessionID: UUID,
        capturedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.url = url
        self.snippet = snippet
        self.sessionID = sessionID
        self.capturedAt = capturedAt
    }

    public var agentDisplay: AgentResultDisplay {
        AgentResultDisplay(
            title: title,
            subtitle: url,
            iconName: "globe"
        )
    }

    // MARK: Hashable — identity-based

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    public static func == (lhs: WebResultEntity, rhs: WebResultEntity) -> Bool {
        lhs.id == rhs.id
    }
}

// MARK: - AppEntity conformance (conditional)

#if canImport(AppIntents)

@available(iOS 16.0, macOS 13.0, *)
extension WebResultEntity: AppEntity {
    public static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Web Result")
    }

    public var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(title)",
            subtitle: "\(url)"
        )
    }

    public static var defaultQuery: WebResultQuery { WebResultQuery() }
}

/// `EntityQuery` that resolves `WebResultEntity` references from the
/// shared ``AgentResultStore``.
@available(iOS 16.0, macOS 13.0, *)
public struct WebResultQuery: EntityQuery {
    public init() {}

    public func entities(for identifiers: [UUID]) async throws -> [WebResultEntity] {
        identifiers.compactMap { id in
            AgentResultStore.shared.lookup(id: id) as? WebResultEntity
        }
    }

    public func suggestedEntities() async throws -> [WebResultEntity] {
        AgentResultStore.shared.recent(ofType: WebResultEntity.self, limit: 10)
    }
}

#endif
