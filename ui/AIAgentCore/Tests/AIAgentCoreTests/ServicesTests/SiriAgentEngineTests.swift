import XCTest
@testable import AIAgentCore

@available(iOS 17.0, macOS 14.0, *)
final class SiriAgentEngineTests: XCTestCase {

    // MARK: - Fakes

    final class NoopExecutor: ToolExecutorProtocol, @unchecked Sendable {
        func execute(tool: String, args: [String: Any], sessionID: UUID) async throws -> String {
            "{}"
        }
    }

    // MARK: - Happy path

    func test_submitQuery_simpleTextStream_completesWithFinalText() async {
        let mock = MockLLMProvider(.events([
            .text(delta: "Hello "),
            .text(delta: "world."),
            .complete(finalContent: "Hello world."),
        ]))
        let engine = SiriAgentEngine(
            hostContext: .extensionProcess,
            session: SessionContext(originalQuery: "say hi"),
            llmProvider: mock,
            toolExecutor: NoopExecutor()
        )
        let outcome = await engine.submitQuery("say hi")
        switch outcome {
        case .completed(let dialog, let finalText):
            XCTAssertEqual(dialog, "Hello world.")
            XCTAssertEqual(finalText, "Hello world.")
        default:
            XCTFail("Expected .completed, got \(outcome)")
        }
    }

    // MARK: - Stream ends without .complete

    func test_submitQuery_streamEndsWithoutComplete_stillCompletes() async {
        let mock = MockLLMProvider(.events([
            .text(delta: "partial answer"),
        ]))
        let engine = SiriAgentEngine(
            hostContext: .extensionProcess,
            session: SessionContext(originalQuery: "x"),
            llmProvider: mock,
            toolExecutor: NoopExecutor()
        )
        let outcome = await engine.submitQuery("x")
        if case .completed(let dialog, _) = outcome {
            XCTAssertTrue(dialog.contains("partial answer") || dialog.contains("no text was returned"))
        } else {
            XCTFail("Expected .completed, got \(outcome)")
        }
    }

    // MARK: - Error propagation

    func test_submitQuery_llmErrorEvent_producesErrorOutcome() async {
        let mock = MockLLMProvider(.events([
            .error(message: "network down"),
        ]))
        let engine = SiriAgentEngine(
            hostContext: .extensionProcess,
            session: SessionContext(originalQuery: "x"),
            llmProvider: mock,
            toolExecutor: NoopExecutor()
        )
        let outcome = await engine.submitQuery("x")
        switch outcome {
        case .suspended, .error:
            break   // both are acceptable for an error event; DispositionRouter decides
        default:
            XCTFail("Expected .suspended or .error, got \(outcome)")
        }
    }

    // MARK: - User cancellation

    func test_submitQuery_cancelledEvent_returnsErrorOutcome() async {
        let mock = MockLLMProvider(.events([
            .text(delta: "starting..."),
            .cancelled,
        ]))
        let engine = SiriAgentEngine(
            hostContext: .extensionProcess,
            session: SessionContext(originalQuery: "x"),
            llmProvider: mock,
            toolExecutor: NoopExecutor()
        )
        let outcome = await engine.submitQuery("x")
        if case .error(_, let category) = outcome {
            XCTAssertEqual(category, "userAction")
        } else {
            XCTFail("Expected .error with userAction, got \(outcome)")
        }
    }
}
