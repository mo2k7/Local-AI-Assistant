//
//  AgentResultStoreTests.swift
//  AIAgentCore — Entities module tests (Phase 2 P2.2)
//
//  Exercises ingest / lookup / recent / purge on ``AgentResultStore``
//  using an ``InMemoryAppGroupStorage`` so the tests do not touch the
//  real App Group UserDefaults.
//

import XCTest
@testable import AIAgentCore

@available(iOS 16.0, macOS 13.0, *)
final class AgentResultStoreTests: XCTestCase {

    // MARK: Helpers

    private func makeStore() -> AgentResultStore {
        AgentResultStore(storage: InMemoryAppGroupStorage())
    }

    private func makeSearch(
        id: UUID = UUID(),
        filename: String = "a.pdf",
        capturedAt: Date = Date(timeIntervalSince1970: 1_700_000_000)
    ) -> SearchResultEntity {
        SearchResultEntity(
            id: id,
            path: "/Users/test/\(filename)",
            filename: filename,
            snippetPreview: nil,
            sessionID: UUID(),
            capturedAt: capturedAt
        )
    }

    private func makeDocument(
        id: UUID = UUID(),
        filename: String = "d.pdf",
        capturedAt: Date = Date(timeIntervalSince1970: 1_700_000_000)
    ) -> DocumentEntity {
        DocumentEntity(
            id: id,
            path: "/Users/test/\(filename)",
            filename: filename,
            preview: nil,
            sessionID: UUID(),
            capturedAt: capturedAt
        )
    }

    private func makeNote(
        id: UUID = UUID(),
        title: String = "Shopping",
        capturedAt: Date = Date(timeIntervalSince1970: 1_700_000_000)
    ) -> NoteEntity {
        NoteEntity(
            id: id,
            title: title,
            bodyPreview: nil,
            externalID: nil,
            sessionID: UUID(),
            capturedAt: capturedAt
        )
    }

    private func makeWeb(
        id: UUID = UUID(),
        title: String = "Example",
        capturedAt: Date = Date(timeIntervalSince1970: 1_700_000_000)
    ) -> WebResultEntity {
        WebResultEntity(
            id: id,
            title: title,
            url: "https://example.com",
            snippet: nil,
            sessionID: UUID(),
            capturedAt: capturedAt
        )
    }

    // MARK: ingest + lookup

    func test_ingestAndLookup_roundTrip() async {
        let store = makeStore()
        let search = makeSearch()
        let doc = makeDocument()
        let note = makeNote()
        let web = makeWeb()

        await store.ingest([search, doc, note, web])

        XCTAssertEqual((store.lookup(id: search.id) as? SearchResultEntity)?.filename, "a.pdf")
        XCTAssertEqual((store.lookup(id: doc.id) as? DocumentEntity)?.filename, "d.pdf")
        XCTAssertEqual((store.lookup(id: note.id) as? NoteEntity)?.title, "Shopping")
        XCTAssertEqual((store.lookup(id: web.id) as? WebResultEntity)?.title, "Example")

        XCTAssertNil(store.lookup(id: UUID()))
    }

    func test_ingest_isIdempotentOnSameID() async {
        let store = makeStore()
        let id = UUID()
        let first = makeSearch(id: id, filename: "first.pdf")
        let second = makeSearch(id: id, filename: "second.pdf")

        await store.ingest([first])
        await store.ingest([second])

        let result = store.lookup(id: id) as? SearchResultEntity
        XCTAssertEqual(result?.filename, "second.pdf")
    }

    // MARK: recent — ordering

    func test_recent_returnsNewestFirst() async {
        let store = makeStore()
        let oldest = makeSearch(filename: "old", capturedAt: Date(timeIntervalSince1970: 1_000))
        let middle = makeSearch(filename: "mid", capturedAt: Date(timeIntervalSince1970: 2_000))
        let newest = makeSearch(filename: "new", capturedAt: Date(timeIntervalSince1970: 3_000))

        await store.ingest([middle, oldest, newest])

        let ordered = store.recent(ofType: SearchResultEntity.self, limit: 10)
        XCTAssertEqual(ordered.map(\.filename), ["new", "mid", "old"])
    }

    // MARK: recent — limit

    func test_recent_respectsLimit() async {
        let store = makeStore()
        var entities: [SearchResultEntity] = []
        for i in 0..<5 {
            entities.append(makeSearch(
                filename: "f\(i)",
                capturedAt: Date(timeIntervalSince1970: TimeInterval(i))
            ))
        }
        await store.ingest(entities)

        let top = store.recent(ofType: SearchResultEntity.self, limit: 2)
        XCTAssertEqual(top.count, 2)
        // Newest first.
        XCTAssertEqual(top.map(\.filename), ["f4", "f3"])
    }

    func test_recent_limitZero_returnsEmpty() async {
        let store = makeStore()
        await store.ingest([makeSearch()])
        XCTAssertTrue(store.recent(ofType: SearchResultEntity.self, limit: 0).isEmpty)
    }

    // MARK: recent — filters by type

    func test_recent_filtersByType() async {
        let store = makeStore()
        let search = makeSearch(filename: "s")
        let doc = makeDocument(filename: "d")
        let note = makeNote(title: "n")
        let web = makeWeb(title: "w")

        await store.ingest([search, doc, note, web])

        let searches = store.recent(ofType: SearchResultEntity.self, limit: 10)
        XCTAssertEqual(searches.count, 1)
        XCTAssertEqual(searches.first?.filename, "s")

        let docs = store.recent(ofType: DocumentEntity.self, limit: 10)
        XCTAssertEqual(docs.count, 1)
        XCTAssertEqual(docs.first?.filename, "d")

        let notes = store.recent(ofType: NoteEntity.self, limit: 10)
        XCTAssertEqual(notes.count, 1)
        XCTAssertEqual(notes.first?.title, "n")

        let webs = store.recent(ofType: WebResultEntity.self, limit: 10)
        XCTAssertEqual(webs.count, 1)
        XCTAssertEqual(webs.first?.title, "w")
    }

    // MARK: purge

    func test_purge_removesOlder() async {
        let store = makeStore()
        let now = Date(timeIntervalSince1970: 10_000_000)
        let oneDay: TimeInterval = 24 * 60 * 60

        let stale = makeSearch(
            filename: "stale",
            capturedAt: now.addingTimeInterval(-10 * oneDay)
        )
        let fresh = makeSearch(
            filename: "fresh",
            capturedAt: now.addingTimeInterval(-1 * oneDay)
        )
        await store.ingest([stale, fresh])

        await store.purge(olderThan: 7 * oneDay, now: now)

        XCTAssertNil(store.lookup(id: stale.id))
        XCTAssertNotNil(store.lookup(id: fresh.id))

        // `recent` also no longer returns the purged record.
        let remaining = store.recent(ofType: SearchResultEntity.self, limit: 10)
        XCTAssertEqual(remaining.map(\.filename), ["fresh"])
    }

    // MARK: Hydration — persisted data survives new store instances

    func test_hydration_loadsExistingRecords() async {
        let backing = InMemoryAppGroupStorage()
        let writer = AgentResultStore(storage: backing)
        let entity = makeSearch(filename: "persisted.pdf")
        await writer.ingest([entity])

        // New store instance sharing backing storage should see the
        // record after hydration.
        let reader = AgentResultStore(storage: backing)
        let loaded = reader.lookup(id: entity.id) as? SearchResultEntity
        XCTAssertEqual(loaded?.filename, "persisted.pdf")
    }
}
