//
//  FixtureFiles.swift
//  AIAgentCore — Debug module (Wave 3b Agent L)
//
//  Enum of known fixture names + `FixtureLoader` that resolves them
//  from a filesystem directory.  The simulator view resolves the
//  directory from `Bundle.main.resourceURL`; tests resolve it from a
//  relative path below the repo root.
//
//  See `docs/superpowers/specs/2026-04-16-siri-intents-design.md` §9.5.
//

import Foundation

// MARK: - FixtureName

/// The 12 canonical Siri fixtures — every entry MUST have a matching
/// `<rawValue>.json` file on disk under `tests/fixtures/siri/`.
public enum FixtureName: String, CaseIterable, Sendable {
    case directFileSearchPreGranted = "direct_file_search_pre_granted"
    case fileSearchNeedsGrant = "file_search_needs_grant"
    case webSearchBasic = "web_search_basic"
    case webSearchSensitiveDomain = "web_search_sensitive_domain"
    case createNoteFirstTime = "create_note_first_time"
    case deleteNotesBulk = "delete_notes_bulk"
    case timeoutEscalation = "timeout_escalation"
    case userCancelledViaActivity = "user_cancelled_via_activity"
    case permissionDeniedAdapt = "permission_denied_adapt"
    case handoffFailedResume = "handoff_failed_resume"
    case sessionSuspendedResume = "session_suspended_resume"
    case applyOpsViaPlanMode = "apply_ops_via_plan_mode"

    /// Filename (with extension) inside the fixture directory.
    public var fileName: String { "\(rawValue).json" }
}

// MARK: - FixtureLoader

/// Loads fixtures from a filesystem directory.
///
/// * The simulator view resolves ``rootDirectory`` from
///   `Bundle.main.resourceURL` at runtime.
/// * Unit tests resolve it from a hard-coded relative path
///   (`<repo>/tests/fixtures/siri`).
public struct FixtureLoader: Sendable {
    /// Directory containing `*.json` fixture files.
    public let rootDirectory: URL

    public init(rootDirectory: URL) {
        self.rootDirectory = rootDirectory
    }

    /// Load the fixture for a specific name.  Throws on missing file
    /// or decode failure.
    public func load(_ name: FixtureName) throws -> SiriFixture {
        let url = rootDirectory.appendingPathComponent(name.fileName)
        let data = try Data(contentsOf: url)
        return try SiriFixture.load(fromJSON: data)
    }

    /// Load every known fixture.  Fails on the first missing/invalid
    /// file — callers that want partial results should iterate over
    /// ``FixtureName/allCases`` and call ``load(_:)`` directly.
    public func loadAll() throws -> [FixtureName: SiriFixture] {
        var out: [FixtureName: SiriFixture] = [:]
        for name in FixtureName.allCases {
            out[name] = try load(name)
        }
        return out
    }
}
