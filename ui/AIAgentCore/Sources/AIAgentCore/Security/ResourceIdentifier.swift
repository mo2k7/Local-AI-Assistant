// ResourceIdentifier.swift
// Part of AIAgentCore — Phase 1 of the Siri App Intents redesign.
// See docs/superpowers/specs/2026-04-16-siri-intents-design.md §5.3.

import Foundation

/// Typed union identifying the thing a tool wants to act upon. The broker uses
/// `ResourceIdentifier` (rather than a free-form string) to make grant lookup,
/// scope matching, and audit logging reliable.
///
/// ### Codable format
///
/// Each case serializes as `{ "type": "<case>", "value": ... }` where the
/// shape of `value` depends on the case. The `composite` case carries an
/// array of nested `ResourceIdentifier`s — this supports multi-resource
/// operations like Plan Mode approvals.
public enum ResourceIdentifier: Codable, Sendable, Equatable, Hashable {
    /// A specific file — e.g. `~/Documents/resume.pdf`.
    case filePath(String)
    /// A folder — the broker treats folder grants as covering all files within.
    case folder(String)
    /// A web domain — e.g. `"example.com"`.
    case domain(String)
    /// A note identified by its stable identifier.
    case note(id: String)
    /// A calendar event identified by its stable identifier.
    case calendarEvent(id: String)
    /// A contact identified by its stable identifier.
    case contact(id: String)
    /// A Plan Mode plan identifier — used when the grant is bound to a specific plan.
    case planID(UUID)
    /// A composite of multiple resources — used for compound operations
    /// (e.g. Plan Mode approves a plan that touches several folders).
    indirect case composite([ResourceIdentifier])

    // MARK: - Codable

    private enum Kind: String, Codable {
        case filePath, folder, domain, note, calendarEvent, contact, planID, composite
    }

    private enum CodingKeys: String, CodingKey {
        case type
        case value
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(Kind.self, forKey: .type)
        switch kind {
        case .filePath:
            self = .filePath(try container.decode(String.self, forKey: .value))
        case .folder:
            self = .folder(try container.decode(String.self, forKey: .value))
        case .domain:
            self = .domain(try container.decode(String.self, forKey: .value))
        case .note:
            self = .note(id: try container.decode(String.self, forKey: .value))
        case .calendarEvent:
            self = .calendarEvent(id: try container.decode(String.self, forKey: .value))
        case .contact:
            self = .contact(id: try container.decode(String.self, forKey: .value))
        case .planID:
            self = .planID(try container.decode(UUID.self, forKey: .value))
        case .composite:
            self = .composite(try container.decode([ResourceIdentifier].self, forKey: .value))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .filePath(let path):
            try container.encode(Kind.filePath, forKey: .type)
            try container.encode(path, forKey: .value)
        case .folder(let path):
            try container.encode(Kind.folder, forKey: .type)
            try container.encode(path, forKey: .value)
        case .domain(let d):
            try container.encode(Kind.domain, forKey: .type)
            try container.encode(d, forKey: .value)
        case .note(let id):
            try container.encode(Kind.note, forKey: .type)
            try container.encode(id, forKey: .value)
        case .calendarEvent(let id):
            try container.encode(Kind.calendarEvent, forKey: .type)
            try container.encode(id, forKey: .value)
        case .contact(let id):
            try container.encode(Kind.contact, forKey: .type)
            try container.encode(id, forKey: .value)
        case .planID(let uuid):
            try container.encode(Kind.planID, forKey: .type)
            try container.encode(uuid, forKey: .value)
        case .composite(let children):
            try container.encode(Kind.composite, forKey: .type)
            try container.encode(children, forKey: .value)
        }
    }

    // MARK: - Presentation

    /// User-friendly representation suitable for permission cards and audit logs.
    ///
    /// Examples:
    /// - `.folder("/Users/me/Documents")` → `"folder Documents"`
    /// - `.filePath("/tmp/resume.pdf")` → `"resume.pdf"`
    /// - `.domain("example.com")` → `"example.com"`
    /// - `.composite([...])` → `"3 resources"`
    public var displayString: String {
        switch self {
        case .filePath(let path):
            let last = (path as NSString).lastPathComponent
            return last.isEmpty ? path : last
        case .folder(let path):
            let last = (path as NSString).lastPathComponent
            let pretty = last.isEmpty ? path : last
            return "folder \(pretty)"
        case .domain(let d):
            return d
        case .note(let id):
            return "note \(id)"
        case .calendarEvent(let id):
            return "calendar event \(id)"
        case .contact(let id):
            return "contact \(id)"
        case .planID(let uuid):
            return "plan \(uuid.uuidString.prefix(8))"
        case .composite(let children):
            return "\(children.count) resources"
        }
    }

    /// Canonical key used for grant lookup. For folders/files this is the raw path
    /// (so two grants on the same folder collapse), for identifier-based resources
    /// this is the id, and for composites it is a stable concatenation of child keys.
    public var lookupKey: String {
        switch self {
        case .filePath(let p): return "filePath:\(p)"
        case .folder(let p): return "folder:\(p)"
        case .domain(let d): return "domain:\(d)"
        case .note(let id): return "note:\(id)"
        case .calendarEvent(let id): return "calendarEvent:\(id)"
        case .contact(let id): return "contact:\(id)"
        case .planID(let u): return "planID:\(u.uuidString)"
        case .composite(let children):
            return "composite:[" + children.map { $0.lookupKey }.sorted().joined(separator: ",") + "]"
        }
    }
}
