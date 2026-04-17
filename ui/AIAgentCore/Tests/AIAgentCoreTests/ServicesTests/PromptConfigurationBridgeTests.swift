//
//  PromptConfigurationBridgeTests.swift
//  AIAgentCoreTests — Services (Wave 5 Agent)
//
//  Exercises the pure JSON helpers that back the iOS
//  `PromptConfigurationBridge`.  The iOS-side bridge (which touches
//  the main-app types `ChatMessage` / `ToolDeclaration`) is wired on
//  top of these helpers so the end-to-end conversion is covered here
//  without needing to stand up UIKit in `swift test`.
//
//  Spec refs: `docs/superpowers/specs/2026-04-16-siri-intents-design.md`
//  §5.10 (data hygiene — history must round-trip), §10 (error mapping
//  — a malformed payload must not crash the prompt path).
//

import XCTest
@testable import AIAgentCore

final class PromptConfigurationBridgeTests: XCTestCase {

    // MARK: - History round-trip

    func test_encodeHistoryJSON_roundTrip() throws {
        let messages: [[String: Any]] = [
            [
                "id": "m1",
                "role": "user",
                "content": "find my resume",
                "timestamp": "2026-04-16T10:00:00Z",
            ],
            [
                "id": "m2",
                "role": "model",
                "content": "Sure — searching now.",
                "timestamp": "2026-04-16T10:00:01Z",
            ],
        ]
        let json = PromptConfigurationJSONHelpers.encodeHistoryJSON(messages)
        let decoded = PromptConfigurationJSONHelpers.decodeHistoryJSON(json)

        XCTAssertEqual(decoded.count, 2)
        XCTAssertEqual(decoded[0]["id"] as? String, "m1")
        XCTAssertEqual(decoded[0]["role"] as? String, "user")
        XCTAssertEqual(decoded[0]["content"] as? String, "find my resume")
        XCTAssertEqual(decoded[1]["role"] as? String, "model")
    }

    func test_decodeHistoryJSON_handlesEmpty() {
        XCTAssertTrue(PromptConfigurationJSONHelpers.decodeHistoryJSON("").isEmpty)
        XCTAssertTrue(PromptConfigurationJSONHelpers.decodeHistoryJSON("[]").isEmpty)
        XCTAssertTrue(PromptConfigurationJSONHelpers.decodeHistoryJSON("   ").isEmpty)
    }

    func test_decodeHistoryJSON_handlesMalformed_returnsEmpty() {
        // Not a JSON array (single object at the root)
        XCTAssertTrue(PromptConfigurationJSONHelpers.decodeHistoryJSON("{}").isEmpty)
        // Pure garbage
        XCTAssertTrue(PromptConfigurationJSONHelpers.decodeHistoryJSON("not json").isEmpty)
        // Truncated
        XCTAssertTrue(PromptConfigurationJSONHelpers.decodeHistoryJSON("[{").isEmpty)
        // Array of scalars (not dictionaries)
        XCTAssertTrue(PromptConfigurationJSONHelpers.decodeHistoryJSON("[1, 2, 3]").isEmpty)
    }

    func test_encodeHistoryJSON_emptyList_returnsEmptyArrayLiteral() {
        XCTAssertEqual(PromptConfigurationJSONHelpers.encodeHistoryJSON([]), "[]")
    }

    func test_encodeHistoryJSON_preservesUnknownKeys() throws {
        // Forward-compatibility: if the bridge ever adds an extra field
        // like "toolCallId", the helpers must not drop it.
        let messages: [[String: Any]] = [[
            "id": "m1",
            "role": "user",
            "content": "hi",
            "timestamp": "2026-04-16T10:00:00Z",
            "toolCallId": "abc-123",
        ]]
        let json = PromptConfigurationJSONHelpers.encodeHistoryJSON(messages)
        let decoded = PromptConfigurationJSONHelpers.decodeHistoryJSON(json)
        XCTAssertEqual(decoded.first?["toolCallId"] as? String, "abc-123")
    }

    // MARK: - Tools round-trip

    func test_encodeToolsJSON_roundTrip() throws {
        let tools: [[String: Any]] = [
            [
                "name": "search_files",
                "description": "Search local + iCloud files",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "query": ["type": "string", "description": "Search term"],
                    ],
                    "required": ["query"],
                ],
            ],
        ]
        let json = PromptConfigurationJSONHelpers.encodeToolsJSON(tools)
        let decoded = PromptConfigurationJSONHelpers.decodeToolsJSON(json)

        XCTAssertEqual(decoded.count, 1)
        XCTAssertEqual(decoded[0]["name"] as? String, "search_files")
        XCTAssertEqual(decoded[0]["description"] as? String, "Search local + iCloud files")

        let params = decoded[0]["parameters"] as? [String: Any]
        XCTAssertEqual(params?["type"] as? String, "object")
        XCTAssertEqual(params?["required"] as? [String], ["query"])
    }

    func test_encodeToolsJSON_stableOrder() throws {
        // Keys are sorted in the emitted JSON — deterministic output
        // is a prerequisite for LLM prompt-cache hits in some providers.
        let tools: [[String: Any]] = [[
            "name": "alpha",
            "description": "a",
            "parameters": ["type": "object", "properties": [:], "required": []],
        ]]
        let first = PromptConfigurationJSONHelpers.encodeToolsJSON(tools)
        let second = PromptConfigurationJSONHelpers.encodeToolsJSON(tools)
        XCTAssertEqual(first, second)

        // Re-run with a semantically identical but differently-authored
        // dictionary literal — encoding still matches because
        // JSONSerialization sorts keys.
        let alt: [[String: Any]] = [[
            "parameters": ["required": [], "properties": [:], "type": "object"],
            "description": "a",
            "name": "alpha",
        ]]
        let altEncoded = PromptConfigurationJSONHelpers.encodeToolsJSON(alt)
        XCTAssertEqual(altEncoded, first)
    }

    func test_decodeToolsJSON_handlesEmptyAndMalformed() {
        XCTAssertTrue(PromptConfigurationJSONHelpers.decodeToolsJSON("").isEmpty)
        XCTAssertTrue(PromptConfigurationJSONHelpers.decodeToolsJSON("[]").isEmpty)
        XCTAssertTrue(PromptConfigurationJSONHelpers.decodeToolsJSON("{}").isEmpty)
        XCTAssertTrue(PromptConfigurationJSONHelpers.decodeToolsJSON("garbage").isEmpty)
    }

    func test_encodeToolsJSON_emptyList_returnsEmptyArrayLiteral() {
        XCTAssertEqual(PromptConfigurationJSONHelpers.encodeToolsJSON([]), "[]")
    }
}
