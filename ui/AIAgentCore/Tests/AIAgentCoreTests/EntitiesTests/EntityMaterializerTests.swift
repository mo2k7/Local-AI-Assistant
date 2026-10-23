//
//  EntityMaterializerTests.swift
//  AIAgentCore — Entities module tests (Phase 2 P2.2)
//
//  Covers the tool-name switch in ``EntityMaterializer.materialize``
//  and its defensive handling of unknown tools / malformed payloads.
//

import XCTest
@testable import AIAgentCore

@available(iOS 16.0, macOS 13.0, *)
final class EntityMaterializerTests: XCTestCase {

    // MARK: Helpers

    private let sessionID = UUID()
    private let capturedAt = Date(timeIntervalSince1970: 1_700_000_000)

    private func toolRecord(tool: String, summary: String) -> ToolCallRecord {
        ToolCallRecord(
            tool: tool,
            summary: summary,
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            endedAt: Date(timeIntervalSince1970: 1_700_000_001)
        )
    }

    private func materialize(
        tool: String,
        summary: String
    ) -> [any AgentResultEntity] {
        EntityMaterializer.materialize(
            toolResults: [toolRecord(tool: tool, summary: summary)],
            sessionID: sessionID,
            capturedAt: capturedAt
        )
    }

    // MARK: files (find)

    func test_filesFind_materialisesPerResult() {
        let json = """
        {
          "results": [
            { "path": "/Users/me/a.pdf", "kind": "pdf", "size": 10, "snippet": "snip a" },
            { "path": "/Users/me/b.pdf", "kind": "pdf", "size": 12 },
            { "kind": "pdf" }
          ],
          "notes": []
        }
        """

        let out = materialize(tool: "files", summary: json)
        let searches = out.compactMap { $0 as? SearchResultEntity }
        XCTAssertEqual(searches.count, 2)
        XCTAssertEqual(searches[0].path, "/Users/me/a.pdf")
        XCTAssertEqual(searches[0].filename, "a.pdf")
        XCTAssertEqual(searches[0].snippetPreview, "snip a")
        XCTAssertEqual(searches[0].sessionID, sessionID)
        XCTAssertEqual(searches[0].capturedAt, capturedAt)
        XCTAssertNil(searches[1].snippetPreview)
    }

    func test_filesOtherActions_returnEmpty() {
        XCTAssertTrue(materialize(tool: "files", summary: "{\"other\": 1}").isEmpty)
        let renamed = "{ \"ok\": true, \"path\": \"/a.txt\", \"undo_token\": \"t\" }"
        XCTAssertTrue(materialize(tool: "files", summary: renamed).isEmpty)
    }

    func test_retiredToolNames_produceNoEntities() {
        let json = "{ \"candidates\": [ { \"path\": \"/a.pdf\" } ] }"
        XCTAssertTrue(materialize(tool: "search_files", summary: json).isEmpty)
    }

    // MARK: files (read)

    func test_filesRead_materialisesSingleDocument() {
        let json = """
        { "path": "/Users/me/report.md", "kind": "md", "text": "Hello", "truncated": false }
        """
        let out = materialize(tool: "files", summary: json)
        XCTAssertEqual(out.count, 1)
        let doc = out.first as? DocumentEntity
        XCTAssertEqual(doc?.path, "/Users/me/report.md")
        XCTAssertEqual(doc?.filename, "report.md")
        XCTAssertEqual(doc?.preview, "Hello")
        XCTAssertEqual(doc?.sessionID, sessionID)
    }

    // MARK: manage_notes

    func test_manageNotes_create_materialisesNote() {
        let json = """
        { "action": "create", "title": "Groceries",
          "bodyPreview": "apples, bread",
          "externalID": "note-42" }
        """
        let out = materialize(tool: "manage_notes", summary: json)
        XCTAssertEqual(out.count, 1)
        let note = out.first as? NoteEntity
        XCTAssertEqual(note?.title, "Groceries")
        XCTAssertEqual(note?.bodyPreview, "apples, bread")
        XCTAssertEqual(note?.externalID, "note-42")
    }

    func test_manageNotes_update_materialisesNote() {
        let json = """
        { "action": "update", "title": "Meeting notes" }
        """
        let out = materialize(tool: "manage_notes", summary: json)
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual((out.first as? NoteEntity)?.title, "Meeting notes")
    }

    func test_manageNotes_listAction_returnsEmpty() {
        let json = """
        { "action": "list", "title": "ignored" }
        """
        let out = materialize(tool: "manage_notes", summary: json)
        XCTAssertTrue(out.isEmpty)
    }

    // MARK: browse_web

    func test_browseWeb_materialisesWebResult() {
        let json = """
        {
          "results": [
            { "title": "Swift docs", "url": "https://swift.org", "snippet": "Official site" },
            { "title": "Apple", "url": "https://apple.com" }
          ]
        }
        """
        let out = materialize(tool: "browse_web", summary: json)
        XCTAssertEqual(out.count, 2)

        let hits = out.compactMap { $0 as? WebResultEntity }
        XCTAssertEqual(hits[0].title, "Swift docs")
        XCTAssertEqual(hits[0].url, "https://swift.org")
        XCTAssertEqual(hits[0].snippet, "Official site")
        XCTAssertEqual(hits[1].title, "Apple")
        XCTAssertNil(hits[1].snippet)
    }

    func test_browseWeb_acceptsBareArrayShape() {
        let json = """
        [
          { "title": "A", "url": "https://a.com" }
        ]
        """
        let out = materialize(tool: "browse_web", summary: json)
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual((out.first as? WebResultEntity)?.url, "https://a.com")
    }

    // MARK: Unknown + malformed

    func test_unknownTool_returnsEmpty() {
        let out = materialize(tool: "telepathy", summary: "{\"ok\": 1}")
        XCTAssertTrue(out.isEmpty)
    }

    func test_malformedJSON_returnsEmpty() {
        let out = materialize(tool: "files", summary: "this-is-not-json")
        XCTAssertTrue(out.isEmpty)
    }

    // MARK: Multi-record ordering

    func test_multiRecord_preservesOrderAcrossTools() {
        let searchJSON = """
        { "results": [ { "path": "/a.pdf" }, { "path": "/b.pdf" } ] }
        """
        let webJSON = """
        { "results": [ { "title": "W", "url": "https://w.com" } ] }
        """
        let records = [
            toolRecord(tool: "files", summary: searchJSON),
            toolRecord(tool: "browse_web",   summary: webJSON)
        ]
        let out = EntityMaterializer.materialize(
            toolResults: records,
            sessionID: sessionID,
            capturedAt: capturedAt
        )
        XCTAssertEqual(out.count, 3)
        XCTAssertTrue(out[0] is SearchResultEntity)
        XCTAssertTrue(out[1] is SearchResultEntity)
        XCTAssertTrue(out[2] is WebResultEntity)
    }

    // MARK: Payload override via payloadsByRecordID

    func test_payloadsByRecordID_overridesSummary() {
        let record = toolRecord(tool: "files", summary: "stale-summary")
        let override = """
        { "results": [ { "path": "/override.pdf" } ] }
        """
        let out = EntityMaterializer.materialize(
            toolResults: [record],
            sessionID: sessionID,
            capturedAt: capturedAt,
            payloadsByRecordID: [record.id: override]
        )
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual((out.first as? SearchResultEntity)?.path, "/override.pdf")
    }
}
