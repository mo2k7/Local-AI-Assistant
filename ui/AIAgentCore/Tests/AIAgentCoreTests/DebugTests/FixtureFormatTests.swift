//
//  FixtureFormatTests.swift
//  AIAgentCore — Debug module tests (Wave 3b Agent L)
//
//  Covers the Codable wire format for `SiriFixture` / `AnyCodable`
//  plus the on-disk round-trip for the 12 canonical fixtures.
//

import XCTest
@testable import AIAgentCore

final class FixtureFormatTests: XCTestCase {

    // MARK: Fixture directory resolver

    /// Walk up from this file to locate `tests/fixtures/siri/`.
    /// Returns `nil` when the directory is not found.
    private func fixtureDirectory() -> URL? {
        let thisFile = URL(fileURLWithPath: #filePath)
        var dir = thisFile.deletingLastPathComponent()
        for _ in 0..<10 {
            let candidate = dir
                .appendingPathComponent("tests")
                .appendingPathComponent("fixtures")
                .appendingPathComponent("siri")
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
            dir = dir.deletingLastPathComponent()
        }
        return nil
    }

    // MARK: Codable round-trip

    func test_codableRoundTrip_preservesEvents() throws {
        let fixture = SiriFixture(
            name: "unit_test",
            query: "hello world",
            intent: "AskAgentIntent",
            expectedDurationS: 1.5,
            events: [
                SiriFixture.TimedEvent(t: 0.0, kind: "routed", payload: [
                    "schema": AnyCodable("custom"),
                    "original": AnyCodable("hello world")
                ]),
                SiriFixture.TimedEvent(t: 0.5, kind: "textDelta", payload: [
                    "delta": AnyCodable("Hi, ")
                ]),
                SiriFixture.TimedEvent(t: 1.2, kind: "complete", payload: [
                    "finalText": AnyCodable("Hi, how can I help?")
                ])
            ]
        )

        let data = try fixture.toJSON()
        let reloaded = try SiriFixture.load(fromJSON: data)

        XCTAssertEqual(reloaded, fixture)
        XCTAssertEqual(reloaded.events.count, 3)
        XCTAssertEqual(reloaded.events[0].kind, "routed")
        XCTAssertEqual(reloaded.events[2].payload["finalText"]?.value as? String,
                       "Hi, how can I help?")
    }

    // MARK: AnyCodable scalars

    func test_anyCodable_handlesAllScalarShapes() throws {
        let dict: [String: AnyCodable] = [
            "bool": AnyCodable(true),
            "int": AnyCodable(42),
            "double": AnyCodable(3.14),
            "string": AnyCodable("hello"),
            "null": AnyCodable(nil as String?),
            "array": AnyCodable([AnyCodable(1), AnyCodable("two"), AnyCodable(true)]),
            "nested": AnyCodable(["inner": AnyCodable("value")] as [String: AnyCodable])
        ]
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(dict)

        let decoder = JSONDecoder()
        let reloaded = try decoder.decode([String: AnyCodable].self, from: data)

        XCTAssertEqual(reloaded["bool"]?.value as? Bool, true)
        XCTAssertEqual(reloaded["int"]?.value as? Int, 42)
        XCTAssertEqual(reloaded["double"]?.value as? Double, 3.14)
        XCTAssertEqual(reloaded["string"]?.value as? String, "hello")
        XCTAssertNil(reloaded["null"]?.value ?? nil)

        if let arr = reloaded["array"]?.value as? [AnyCodable] {
            XCTAssertEqual(arr.count, 3)
            XCTAssertEqual(arr[0].value as? Int, 1)
            XCTAssertEqual(arr[1].value as? String, "two")
            XCTAssertEqual(arr[2].value as? Bool, true)
        } else {
            XCTFail("expected nested array")
        }

        if let nested = reloaded["nested"]?.value as? [String: AnyCodable] {
            XCTAssertEqual(nested["inner"]?.value as? String, "value")
        } else {
            XCTFail("expected nested dict")
        }
    }

    // MARK: Load from disk

    func test_load_readsJSONFromDisk() throws {
        guard let dir = fixtureDirectory() else {
            throw XCTSkip("fixture directory not reachable from test bundle")
        }
        let loader = FixtureLoader(rootDirectory: dir)
        let fixture = try loader.load(.directFileSearchPreGranted)
        XCTAssertEqual(fixture.name, "direct_file_search_pre_granted")
        XCTAssertEqual(fixture.intent, "QuickFileSearchIntent")
        XCTAssertFalse(fixture.events.isEmpty)
        // Every fixture should start at t=0.
        XCTAssertEqual(fixture.events.first?.t, 0.0)
    }

    func test_allFixturesLoadWithoutError() throws {
        guard let dir = fixtureDirectory() else {
            throw XCTSkip("fixture directory not reachable from test bundle")
        }
        let loader = FixtureLoader(rootDirectory: dir)
        let all = try loader.loadAll()
        XCTAssertEqual(all.count, FixtureName.allCases.count)
        // Every fixture should reference itself by name and have at
        // least one event.
        for (name, fixture) in all {
            XCTAssertEqual(fixture.name, name.rawValue,
                           "fixture name mismatch for \(name.rawValue)")
            XCTAssertFalse(fixture.events.isEmpty,
                           "fixture \(name.rawValue) has no events")
        }
    }

    func test_fixtureRoundTrip_viaToJSON_andLoadFromJSON() throws {
        guard let dir = fixtureDirectory() else {
            throw XCTSkip("fixture directory not reachable from test bundle")
        }
        let loader = FixtureLoader(rootDirectory: dir)
        for name in FixtureName.allCases {
            let fixture = try loader.load(name)
            let data = try fixture.toJSON()
            let reloaded = try SiriFixture.load(fromJSON: data)
            XCTAssertEqual(reloaded, fixture,
                           "round-trip mismatch for \(name.rawValue)")
        }
    }
}
