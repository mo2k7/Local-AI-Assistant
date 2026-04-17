import XCTest
@testable import AIAgentCore

final class LLMProviderTests: XCTestCase {

    // MARK: - PromptConfigurationContract

    func test_promptConfig_init_assignsAllFields() {
        let id = UUID()
        let config = PromptConfigurationContract(
            text: "hello",
            model: "gemini-2.5-flash",
            executionMode: "direct",
            historyJSON: "[]",
            systemInstruction: "you are",
            toolsJSON: "[]",
            verbosity: "medium",
            browseProfile: "standard",
            deepThink: false,
            sessionID: id
        )
        XCTAssertEqual(config.text, "hello")
        XCTAssertEqual(config.model, "gemini-2.5-flash")
        XCTAssertEqual(config.sessionID, id)
    }

    func test_promptConfig_equatable() {
        let id = UUID()
        let c1 = PromptConfigurationContract(text: "a", model: "m", executionMode: "d", historyJSON: "[]", systemInstruction: "s", toolsJSON: "[]", verbosity: "v", browseProfile: "p", deepThink: false, sessionID: id)
        let c2 = PromptConfigurationContract(text: "a", model: "m", executionMode: "d", historyJSON: "[]", systemInstruction: "s", toolsJSON: "[]", verbosity: "v", browseProfile: "p", deepThink: false, sessionID: id)
        XCTAssertEqual(c1, c2)
    }

    // MARK: - LLMStreamEvent equatable

    func test_streamEvent_textEquality() {
        XCTAssertEqual(LLMStreamEvent.text(delta: "hi"), .text(delta: "hi"))
        XCTAssertNotEqual(LLMStreamEvent.text(delta: "hi"), .text(delta: "bye"))
    }

    func test_streamEvent_toolCallEquality() {
        let a = LLMStreamEvent.toolCall(name: "search_files", argsJSON: "{}", status: "running")
        let b = LLMStreamEvent.toolCall(name: "search_files", argsJSON: "{}", status: "running")
        XCTAssertEqual(a, b)
    }

    func test_streamEvent_completeEquality() {
        XCTAssertEqual(LLMStreamEvent.complete(finalContent: nil), .complete(finalContent: nil))
        XCTAssertEqual(LLMStreamEvent.complete(finalContent: "done"), .complete(finalContent: "done"))
    }

    // MARK: - MockLLMProvider — events canned stream

    func test_mock_eventsStream_yieldsInOrder() async throws {
        let mock = MockLLMProvider(.events([
            .text(delta: "hello "),
            .text(delta: "world"),
            .complete(finalContent: "hello world"),
        ]))
        let config = sampleConfig()
        var collected: [LLMStreamEvent] = []
        for try await event in mock.sendPrompt(config) {
            collected.append(event)
        }
        XCTAssertEqual(collected.count, 3)
        XCTAssertEqual(collected[0], .text(delta: "hello "))
        XCTAssertEqual(collected[2], .complete(finalContent: "hello world"))
    }

    // MARK: - MockLLMProvider — throwing stream

    func test_mock_throwingStream_throwsImmediately() async {
        struct Boom: Error {}
        let mock = MockLLMProvider(.throwing(Boom()))
        do {
            for try await _ in mock.sendPrompt(sampleConfig()) {
                XCTFail("should have thrown")
            }
            XCTFail("should have thrown")
        } catch {
            // expected
        }
    }

    // MARK: - MockLLMProvider — cancellation tracking

    func test_mock_cancelCurrentRequest_incrementsCounter() async {
        let mock = MockLLMProvider(.events([]))
        XCTAssertEqual(mock.cancelCalls, 0)
        await mock.cancelCurrentRequest()
        XCTAssertEqual(mock.cancelCalls, 1)
        await mock.cancelCurrentRequest()
        XCTAssertEqual(mock.cancelCalls, 2)
    }

    // MARK: - Helpers

    private func sampleConfig() -> PromptConfigurationContract {
        PromptConfigurationContract(
            text: "test",
            model: "test-model",
            executionMode: "direct",
            historyJSON: "[]",
            systemInstruction: "",
            toolsJSON: "[]",
            verbosity: "low",
            browseProfile: "standard",
            deepThink: false,
            sessionID: UUID()
        )
    }
}
