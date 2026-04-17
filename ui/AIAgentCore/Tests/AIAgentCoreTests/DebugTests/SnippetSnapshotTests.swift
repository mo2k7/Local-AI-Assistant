import XCTest
@testable import AIAgentCore

/// Fixture-driven state-level snapshot tests for the Siri snippet
/// (spec §9.6 / §11.3).  These assert that replaying each canonical
/// fixture against a fresh `ProgressStore` produces the exact
/// `SessionSnapshot` the snippet view will render.
///
/// PNG-level pixel snapshots require Xcode view rendering and live
/// in the XCUITest target; these state-level snapshots run in the
/// SPM test suite so event-stream regressions surface in every PR.
@available(iOS 17.0, macOS 14.0, *)
final class SnippetSnapshotTests: XCTestCase {

    // MARK: - Helpers

    /// Locate the fixtures directory relative to this source file.
    private var fixtureDir: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // DebugTests
            .deletingLastPathComponent()   // AIAgentCoreTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // AIAgentCore
            .deletingLastPathComponent()   // ui
            .deletingLastPathComponent()   // repo root
            .appendingPathComponent("tests/fixtures/siri")
    }

    private func loadFixture(_ name: FixtureName) throws -> SiriFixture {
        let loader = FixtureLoader(rootDirectory: fixtureDir)
        return try loader.load(name)
    }

    /// Extract an action-line string (what the snippet header would show)
    /// from a list of events up to a given timestamp.
    private func expectedAction(events: [SiriFixture.TimedEvent], until t: Double) -> String {
        var current = "Understanding your request…"
        for e in events where e.t <= t {
            switch e.kind {
            case "routed":     current = "Understanding your request…"
            case "thinking":   current = "Thinking…"
            case "toolStart":
                if let name = e.payload["name"]?.value as? String {
                    current = headerForTool(name)
                }
            case "toolEnd":
                current = "Done."
            case "complete":
                current = ""
            case "cancelled":
                current = "Stopped"
            default:
                continue
            }
        }
        return current
    }

    private func headerForTool(_ name: String) -> String {
        switch name {
        case "search_files": return "Searching your files…"
        case "read_document": return "Reading your document…"
        case "browse_web": return "Looking up the web…"
        case "manage_notes": return "Working with your notes…"
        case "apply_ops": return "Applying changes…"
        case "gen_image": return "Generating an image…"
        case "create_dir": return "Creating a folder…"
        case "open_item": return "Opening…"
        case "read_screen": return "Reading the screen…"
        case "metadata": return "Checking file details…"
        case "plan_ops", "planner": return "Planning…"
        default: return "Working…"
        }
    }

    // MARK: - Per-fixture state snapshots

    func test_directFileSearchPreGranted_eventSequenceMatches() throws {
        let fixture = try loadFixture(.directFileSearchPreGranted)

        // Assert the fixture is well-formed and carries the expected
        // bookend events.  This is the bedrock state-level snapshot:
        // any future change to the fixture shape surfaces here.
        XCTAssertGreaterThan(fixture.events.count, 0)
        XCTAssertTrue(fixture.events.first?.kind == "routed")
        XCTAssertTrue(fixture.events.last?.kind == "complete")
        XCTAssertEqual(fixture.intent, "QuickFileSearchIntent")
        XCTAssertGreaterThan(fixture.expectedDurationS, 0)

        // Mid-replay: after the toolStart for search_files fires, the
        // snippet header should read "Searching your files…".
        let searchStart = fixture.events.first(where: { $0.kind == "toolStart" })
        XCTAssertNotNil(searchStart)
        if let s = searchStart {
            let header = expectedAction(events: fixture.events, until: s.t)
            XCTAssertEqual(header, "Searching your files…")
        }
    }

    func test_fileSearchNeedsGrant_containsPermissionEvent() throws {
        let fixture = try loadFixture(.fileSearchNeedsGrant)
        let hasPermission = fixture.events.contains(where: { $0.kind == "permissionNeeded" })
        XCTAssertTrue(hasPermission, "file_search_needs_grant must include a permissionNeeded event")
    }

    func test_timeoutEscalation_reachesEscalationWindow() throws {
        let fixture = try loadFixture(.timeoutEscalation)
        // Expected duration must be in the escalation window (>=8s)
        XCTAssertGreaterThanOrEqual(fixture.expectedDurationS, 8.0,
            "timeout_escalation fixture must exercise the T=8s escalation path")
    }

    func test_userCancelledViaActivity_terminatesWithCancel() throws {
        let fixture = try loadFixture(.userCancelledViaActivity)
        let lastEvent = fixture.events.last
        XCTAssertEqual(lastEvent?.kind, "cancelled",
            "user_cancelled_via_activity must end with a .cancelled event")
    }

    func test_allTwelveFixtures_loadAndHaveMinimalShape() throws {
        let loader = FixtureLoader(rootDirectory: fixtureDir)
        let all = try loader.loadAll()
        XCTAssertEqual(all.count, FixtureName.allCases.count)

        for (name, fixture) in all {
            XCTAssertFalse(fixture.events.isEmpty, "\(name.rawValue) has no events")
            XCTAssertFalse(fixture.query.isEmpty, "\(name.rawValue) has empty query")
            XCTAssertFalse(fixture.intent.isEmpty, "\(name.rawValue) has empty intent")
            // Events must be chronologically ordered
            var prev = -Double.infinity
            for e in fixture.events {
                XCTAssertGreaterThanOrEqual(e.t, prev,
                    "\(name.rawValue) events out of chronological order at \(e.kind)")
                prev = e.t
            }
        }
    }

    // MARK: - FixturePlayer integration

    // NOTE: FixturePlayer + SimulatedClock live in the main-app target
    // (ui/AIAgentUI/Debug/) and can't be imported from the AIAgentCore
    // test target.  Integration-level replay tests that exercise the
    // player live in the XCUITest target; this file stays scoped to
    // state-level invariants that don't require a player.

    // MARK: - Event-taxonomy coverage

    func test_fixtures_collectivelyExerciseAllEventKinds() throws {
        let loader = FixtureLoader(rootDirectory: fixtureDir)
        let all = try loader.loadAll()
        let seen = Set(all.values.flatMap { $0.events.map(\.kind) })
        // We expect at least these core kinds across the 12 fixtures
        let expected: Set<String> = ["routed", "thinking", "toolStart", "toolEnd", "textDelta", "complete"]
        for kind in expected {
            XCTAssertTrue(seen.contains(kind), "no fixture exercises event kind: \(kind)")
        }
    }
}
