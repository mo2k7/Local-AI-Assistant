#if os(macOS)
import Foundation
import Testing
@testable import AIAgentApp

// Ruling 77g (M5): the app applies exactly the grant rules the backend does
// (tests/fixtures/shell/grant_rules.json; the backend's twin is
// tests/unit/test_shell_computer_use.py::test_backend_applies_the_shared_grant_rules).

private func rules() throws -> [String: Any] {
    let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("tests/fixtures/shell/grant_rules.json")
    return try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
}

@Test func appAppliesTheSharedBroadFolderRules() throws {
    let broad = try #require(try rules()["broad_folders"] as? [String: [String]])
    let home = "/Users/fixture-home"
    for path in broad["refused"] ?? [] {
        #expect(ShellSession.isBroadGrant(path.replacingOccurrences(of: "{home}", with: home), home: home), "\(path)")
    }
    for path in broad["allowed"] ?? [] {
        #expect(!ShellSession.isBroadGrant(path.replacingOccurrences(of: "{home}", with: home), home: home), "\(path)")
    }
}

@Test func appAppliesTheSharedGitConfigKeyRules() throws {
    let keys = try #require(try rules()["git_config_keys"] as? [String: [String]])
    for key in keys["safe"] ?? [] { #expect(ShellSession.gitConfigKeySafe(key), "\(key)") }
    for key in keys["unsafe"] ?? [] { #expect(!ShellSession.gitConfigKeySafe(key), "\(key)") }
}
#endif
