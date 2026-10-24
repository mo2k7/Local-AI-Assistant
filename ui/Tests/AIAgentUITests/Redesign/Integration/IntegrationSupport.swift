import Foundation
@testable import AIAgentApp

/// Shared helpers for the T13 wiring tests.
enum IntegrationSource {
    static let uiRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()   // Integration
        .deletingLastPathComponent()   // Redesign
        .deletingLastPathComponent()   // AIAgentUITests
        .deletingLastPathComponent()   // Tests
        .deletingLastPathComponent()   // ui
        .appendingPathComponent("AIAgentUI")

    static func read(_ path: String) throws -> String {
        try String(contentsOf: uiRoot.appendingPathComponent(path), encoding: .utf8)
    }

    /// Every Swift file under `AIAgentUI/`, relative paths.
    static func allSwiftFiles() -> [String] {
        guard let walker = FileManager.default.enumerator(at: uiRoot, includingPropertiesForKeys: nil) else { return [] }
        var paths: [String] = []
        for case let url as URL in walker where url.pathExtension == "swift" {
            paths.append(String(url.path.dropFirst(uiRoot.path.count + 1)))
        }
        return paths.sorted()
    }
}

/// Records every `tool.confirm`.
@MainActor
final class RecordingResponder: ApprovalResponding {
    struct Call: Equatable {
        let approvalId: String
        let decision: String
        let ownerAuthenticated: Bool
    }

    private(set) var calls: [Call] = []
    var failure: Error?

    func confirmApproval(approvalId: String, decision: String, ownerAuthenticated: Bool) async throws {
        if let failure { throw failure }
        calls.append(Call(approvalId: approvalId, decision: decision, ownerAuthenticated: ownerAuthenticated))
    }
}

/// Owner auth that never runs in these tests (low-risk cards need none). Fails closed.
@MainActor
final class NoPromptAuthenticator: ApprovalOwnerAuthenticating {
    private(set) var prompts = 0
    func authenticate(reason: String, completion: @escaping @MainActor (Bool) -> Void) {
        prompts += 1
        completion(false)
    }
    func cancel() {}
}

enum IntegrationFixtures {
    static func request(_ id: String, risk: ApprovalRisk = .low, offersAlways: Bool = false,
                        title: String = "Run a command", detail: String = "ls") -> ApprovalCardModel.Request {
        ApprovalCardModel.Request(approvalId: id, title: title, detail: detail, reasons: [],
                                  risk: risk, offersAlways: offersAlways, requiresOwnerAuth: false)
    }

    @MainActor
    static func registry() -> ApprovalCardRegistry {
        ApprovalCardRegistry(makeAuthenticator: { NoPromptAuthenticator() })
    }
}
