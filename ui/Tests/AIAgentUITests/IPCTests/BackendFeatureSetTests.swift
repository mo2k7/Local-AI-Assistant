#if os(macOS)
import CryptoKit
import Foundation
import Testing
@testable import AIAgentApp

/// Real IPCClient/JSON parser/continuations over loopback, with no app, Keychain
/// or shell session. Features are authority only after a successful hello.
@Suite(.serialized) @MainActor
struct BackendFeatureSetTests {
    private static var uiRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    /// Tests that drive the fake backend wait longer (FakeShellBackend.rpcTimeout); the app
    /// itself keeps its 3 s reply wait.
    @Test func theAppKeepsItsThreeSecondReplyWait() {
        let client = IPCClient()
        defer { client.disconnect() }
        #expect(client.defaultRPCTimeout == .seconds(3))
        #expect(FakeShellBackend.rpcTimeout == .seconds(20))
    }

    @Test func supportsIsFalseBeforeHello() {
        let client = IPCClient(rpcTimeout: FakeShellBackend.rpcTimeout)
        #expect(client.backendFeatures.isEmpty)
        #expect(!client.supports("permissions.list"))
        #expect(!client.supports("shell.install_protection.v1"))
        client.disconnect()
    }

    @Test func featuresStoredAfterHelloAndClearedOnDisconnect() async throws {
        let features = FakeShellBackend.features + ["permissions.list", "permissions.list"]
        let backend = try FakeShellBackend(features: features)
        let client = IPCClient(rpcTimeout: FakeShellBackend.rpcTimeout)
        defer { client.disconnect(); backend.stop() }
        client.configureAuthToken("test-token")
        try await client.connect(toWebSocketURL: backend.start())
        #expect(client.isConnected)
        #expect(client.backendFeatures == Set(features))
        #expect(client.supports("permissions.list"))
        #expect(!client.supports("permissions.set"))
        client.disconnect()
        #expect(client.backendFeatures.isEmpty)
        #expect(!client.supports("permissions.list"))
    }

    @Test func featuresClearedWhenTransportFails() async throws {
        let backend = try FakeShellBackend(features: FakeShellBackend.features + ["task.list"])
        let client = IPCClient(rpcTimeout: FakeShellBackend.rpcTimeout)
        defer { client.disconnect(); backend.stop() }
        client.configureAuthToken("test-token")
        try await client.connect(toWebSocketURL: backend.start())
        #expect(client.supports("task.list"))
        backend.dropConnections()
        #expect(await eventually(20) { !client.isConnected && client.backendFeatures.isEmpty })
        #expect(!client.supports("task.list"))
    }

    @Test func rejectedHelloNeverPublishesFeatures() async throws {
        let features = FakeShellBackend.features.filter { $0 != "prompt" } + ["permissions.list"]
        let backend = try FakeShellBackend(features: features)
        let client = IPCClient(rpcTimeout: FakeShellBackend.rpcTimeout)
        defer { client.disconnect(); backend.stop() }
        client.configureAuthToken("test-token")
        do {
            try await client.connect(toWebSocketURL: backend.start())
            Issue.record("A hello missing a required feature succeeded")
        } catch let error as IPCRequestError {
            guard case .missingFeatures(let missing) = error else {
                Issue.record("Expected missingFeatures, got \(error)")
                return
            }
            #expect(missing == ["prompt"])
        }
        #expect(!client.isConnected)
        #expect(client.backendFeatures.isEmpty)
        #expect(!client.supports("permissions.list"))
    }

    @Test func reconnectReplacesOptionalFeatures() async throws {
        let first = try FakeShellBackend(features: FakeShellBackend.features + ["permissions.list"])
        let second = try FakeShellBackend()
        let client = IPCClient(rpcTimeout: FakeShellBackend.rpcTimeout)
        defer { client.disconnect(); first.stop(); second.stop() }
        client.configureAuthToken("test-token")
        try await client.connect(toWebSocketURL: first.start())
        #expect(client.supports("permissions.list"))
        client.disconnect()
        #expect(client.backendFeatures.isEmpty)
        try await client.connect(toWebSocketURL: second.start())
        #expect(client.isConnected)
        #expect(client.backendFeatures == Set(FakeShellBackend.features))
        #expect(!client.supports("permissions.list"))
    }

    @Test func requiredBackendFeaturesUnchanged() throws {
        let source = try String(contentsOf: Self.uiRoot.appendingPathComponent("AIAgentUI/IPC/IPCClient.swift"),
                                encoding: .utf8)
        let start = try #require(source.range(of: "    private let requiredBackendFeatures: Set<String> = ["))
        let end = try #require(source.range(of: "\n    ]", range: start.upperBound..<source.endIndex))
        let bytes = Data(source[start.lowerBound..<end.upperBound].utf8)
        // Byte-for-byte baseline from f3d1904; optional features must never enter this set (D-11).
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        #expect(digest == "cb4158166173b17400db42ce294f9a98628a828a2d233423dc5c6b8c54bfe26e")
    }

    @Test func launchCredentialChangeDropsTheOldRotationToken() async throws {
        try await checkRotationAfterConfiguration(["second-token"], expected: nil,
                                                  bootstrap: "second-token")
    }

    @Test func unchangedNormalizedCredentialKeepsItsReconnectToken() async throws {
        try await checkRotationAfterConfiguration(["  first-token\n"], expected: "fixture-rotation")
    }

    @Test func clearingAndRestoringCredentialsCannotRestoreOldRotationAuthority() async throws {
        try await checkRotationAfterConfiguration([nil, "first-token"], expected: nil)
    }

    @Test func changingCredentialsImmediatelyInvalidatesTheAuthenticatedTransport() async throws {
        let backend = try FakeShellBackend(features: FakeShellBackend.features + ["permissions.list"])
        let client = IPCClient(rpcTimeout: FakeShellBackend.rpcTimeout)
        defer { client.disconnect(); backend.stop() }
        client.configureAuthToken("first-token")
        try await client.connect(toWebSocketURL: backend.start())
        #expect(client.supports("permissions.list"))
        client.configureAuthToken("second-token")
        #expect(!client.isConnected)
        #expect(client.backendFeatures.isEmpty)
        #expect(client.negotiatedProtocolVersion == nil)
    }

    @Test func invalidReconnectURLPreservesTheAuthenticatedConnection() async throws {
        let features = FakeShellBackend.features + ["permissions.list"]
        let backend = try FakeShellBackend(features: features)
        let client = IPCClient(rpcTimeout: FakeShellBackend.rpcTimeout)
        defer { client.disconnect(); backend.stop() }
        client.configureAuthToken("test-token")
        try await client.connect(toWebSocketURL: backend.start())
        do {
            try await client.connect(toWebSocketURL: "http://127.0.0.1:1")
            Issue.record("An HTTP URL must be rejected")
        } catch is SocketError {
            // Validation must leave the existing transport untouched.
        }
        #expect(client.isConnected)
        #expect(client.backendFeatures == Set(features))
        #expect(client.supports("permissions.list"))
        try await client.deleteSession(sessionId: "fixture-session")
        #expect(backend.requests("session.delete").last?.params["session_id"] as? String == "fixture-session")
    }

    @Test func staleConnectionWaitFailureCannotDisconnectNewAuthenticatedConnection() async throws {
        let first = try GatedLoopbackListener()
        let second = try FakeShellBackend(features: FakeShellBackend.features + ["permissions.list"])
        let gate = ConnectionFailureGate()
        var attempt = 0
        let manager = SocketManager(connectionWaitWrapper: { proceed in
            attempt += 1
            let isFirst = attempt == 1
            do {
                try await proceed()
            } catch {
                if isFirst { await gate.hold() }
                throw error
            }
        })
        let client = IPCClient(socketManager: manager)
        defer { gate.release(); client.disconnect(); first.stop(); second.stop() }
        let firstURL = try await first.start()
        let secondURL = try await second.start()
        client.configureAuthToken("first-token")
        let oldAttempt = Task { try await client.connect(toWebSocketURL: firstURL) }
        defer { oldAttempt.cancel() }
        try #require(await eventually(20) { first.accepted && manager.state == .connecting })
        client.configureAuthToken("second-token")
        try #require(await eventually(20) { gate.isHolding })
        try await client.connect(toWebSocketURL: secondURL)
        #expect(client.isConnected)
        #expect(client.supports("permissions.list"))
        gate.release()
        do {
            try await oldAttempt.value
            Issue.record("The invalidated connection attempt unexpectedly succeeded")
        } catch {
            // The old waiter must fail without touching the new transport.
        }
        #expect(!gate.timedOut)
        #expect(client.isConnected)
        #expect(client.supports("permissions.list"))
        try await client.deleteSession(sessionId: "new-connection")
        #expect(second.requests("session.delete").last?.params["session_id"] as? String == "new-connection")
    }

    @Test func changingCredentialsCancelsAnUnfinishedHello() async throws {
        let backend = try FakeShellBackend(ignoredMethods: ["auth.hello"])
        let client = IPCClient(rpcTimeout: FakeShellBackend.rpcTimeout)
        defer { client.disconnect(); backend.stop() }
        client.configureAuthToken("first-token")
        let url = try await backend.start()
        let connecting = Task { try await client.connect(toWebSocketURL: url) }
        #expect(await eventually(20) { backend.requests("auth.hello").count == 1 })
        client.configureAuthToken("second-token")
        do {
            try await connecting.value
            Issue.record("The old hello must be cancelled when its credential changes")
        } catch let error as IPCRequestError {
            guard case .disconnected = error else {
                Issue.record("Expected immediate disconnection, got \(error)")
                return
            }
        }
        #expect(!client.isConnected)
        #expect(client.backendFeatures.isEmpty)
    }

    private func checkRotationAfterConfiguration(_ tokens: [String?], expected: String?,
                                                 bootstrap: String = "first-token") async throws {
        let payload: [String: Any] = ["authenticated": true, "protocol_version": "2.0.0",
                                     "features": FakeShellBackend.features,
                                     "rotation_token": "fixture-rotation"]
        let content = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
        let first = try FakeShellBackend(rpcResponses: [
            "auth.hello": ["type": "result", "result": ["content": content]],
        ])
        let second = try FakeShellBackend()
        let client = IPCClient(rpcTimeout: FakeShellBackend.rpcTimeout)
        defer { client.disconnect(); first.stop(); second.stop() }
        client.configureAuthToken("first-token")
        try await client.connect(toWebSocketURL: first.start())
        client.disconnect()
        for token in tokens { client.configureAuthToken(token) }
        try await client.connect(toWebSocketURL: second.start())
        let hello = try #require(second.requests("auth.hello").first)
        #expect(hello.params["auth_token"] as? String == bootstrap)
        #expect(hello.params["rotation_token"] as? String == expected)
        #expect(client.isConnected)
    }

    @Test func appStateForwardsFeatureAccessors() throws {
        // AppState's singleton starts product services. Inspect these two pure
        // forwarding accessors instead of initializing it in an isolated test.
        let source = try String(contentsOf: Self.uiRoot.appendingPathComponent("AIAgentUI/State/AppState.swift"),
                                encoding: .utf8)
        let forwardsFeatures = source.contains("var backendFeatures: Set<String> { ipcClient.backendFeatures }")
        let forwardsSupport = source.contains("func supportsBackendFeature(_ name: String) -> Bool { ipcClient.supports(name) }")
        #expect(forwardsFeatures)
        #expect(forwardsSupport)
    }

    @Test(arguments: ["error", "result"])
    func errorWithStringReasonThrowsRefused(envelope: String) async throws {
        let message = "This change needs owner authentication."
        let payload: [String: Any] = ["reason": "owner_auth_required", "index": 0,
                                      "blocked": "~/.ssh", "version": 7,
                                      "nested": ["enabled": true, "values": [1, "two", NSNull()]]]
        let error = try await requestError(type: envelope, message: message, data: payload)
        guard case .refused(let reason, let returnedMessage, let data) = error else {
            Issue.record("A reason-bearing refusal was collapsed into a legacy backend error")
            return
        }
        #expect(reason == "owner_auth_required")
        #expect(returnedMessage == message)
        #expect(error.reason == reason)
        #expect(error.localizedDescription == message)
        for value in [data, error.refusalData] {
            let actual = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? NSDictionary
            #expect(actual == payload as NSDictionary)
        }
    }

    @Test func errorWithoutReasonStaysBackend() async throws {
        let cases: [[String: Any]?] = [nil, [:], ["reason": NSNull()], ["reason": 7],
                                      ["reason": true], ["reason": ["busy"]],
                                      ["reason": ["value": "busy"]]]
        for data in cases {
            let error = try await requestError(message: "Legacy failure", data: data)
            guard case .backend(let message, let code) = error else {
                Issue.record("Expected the legacy backend error, got \(error)")
                continue
            }
            #expect(message == "Legacy failure")
            #expect(code == -32600)
            #expect(error.reason == nil)
            #expect(error.refusalData.isEmpty)
            #expect(error.localizedDescription == "Backend error (-32600): Legacy failure")
        }
    }

    @Test func unknownStringReasonsRemainStructuredAndMessageIsPreserved() async throws {
        for reason in ["future_reason", ""] {
            let message = "  A future refusal.  \n"
            let error = try await requestError(message: message, data: ["reason": reason])
            #expect(error.reason == reason)
            #expect(error.localizedDescription == message)
            #expect(error.refusalData["reason"]?.value as? String == reason)
        }
    }

    @Test func nonRefusalErrorsHaveNoReasonOrRefusalData() {
        let errors: [IPCRequestError] = [
            .notConnected, .disconnected, .timeout(method: "test"), .backend(message: "failed", code: nil),
            .invalidPayload("bad"), .authConfigMissing, .protocolMismatch(expected: "2", actual: "1"),
            .missingFeatures(["prompt"]),
        ]
        for error in errors {
            #expect(error.reason == nil)
            #expect(error.refusalData.isEmpty)
        }
        let refusal = IPCRequestError.refused(reason: "busy", message: "Try again.")
        #expect(refusal.reason == "busy")
        #expect(refusal.refusalData.isEmpty)
        #expect(refusal.localizedDescription == "Try again.")
    }

    private func requestError(type: String = "error", message: String,
                              data: [String: Any]?) async throws -> IPCRequestError {
        var error: [String: Any] = ["code": -32600, "message": message]
        if let data { error["data"] = data }
        let backend = try FakeShellBackend(rpcResponses: ["session.list": ["type": type, "error": error]])
        let client = IPCClient(rpcTimeout: FakeShellBackend.rpcTimeout)
        defer { client.disconnect(); backend.stop() }
        client.configureAuthToken("test-token")
        try await client.connect(toWebSocketURL: backend.start())
        do {
            _ = try await client.listSessions()
        } catch let error as IPCRequestError {
            return error
        }
        throw BackendFeatureTestError.missingRefusal
    }
}

private enum BackendFeatureTestError: Error { case missingRefusal }

/// A latched gate, with a deadline so a failing test cannot strand its task.
@MainActor
private final class ConnectionFailureGate {
    private(set) var isHolding = false
    private(set) var timedOut = false
    private var released = false
    private var continuation: CheckedContinuation<Void, Never>?
    private var deadline: Task<Void, Never>?

    func hold() async {
        isHolding = true
        guard !released else { return }
        deadline = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 15_000_000_000) } catch { return }
            timedOut = true
            release()
        }
        await withCheckedContinuation { continuation in
            if released { continuation.resume() } else { self.continuation = continuation }
        }
    }

    func release() {
        released = true
        deadline?.cancel()
        deadline = nil
        continuation?.resume()
        continuation = nil
    }
}
#endif
