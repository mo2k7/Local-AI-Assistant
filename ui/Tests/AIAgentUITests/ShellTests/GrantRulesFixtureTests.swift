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

@Test func appAppliesTheSharedGitConfigArgvTables() throws {
    let cases = try #require(try rules()["git_config_argv"] as? [String: [[String]]])
    for argv in cases["accepted"] ?? [] { #expect(ShellSession.gitConfigArgvProblem(argv) == nil, "\(argv)") }
    for argv in cases["refused"] ?? [] { #expect(ShellSession.gitConfigArgvProblem(argv) != nil, "\(argv)") }
}

/// Ruling 77h: a fuzz over option permutations: an accepted argv never carries an
/// option outside its subcommand's table.
@Test func fuzzedGitConfigArgvNeverGrantsAnOptionOutsideTheTable() {
    var generator = SystemRandomNumberGenerator()
    let hostile = ["--upload-pack", "--upload-pack=x", "--receive-pack=x", "--exec=x", "-c", "--config", "--template=x",
                   "--recurse-submodules", "--upload-archive", "-u", "--file=x", "-f", "--global", "foreach", "update",
                   "-x", "--", "-ufoo", "--unknown", "ext::x"]
    for _ in 0..<4000 {
        let sub = ShellSession.gitConfigTables.keys.sorted().randomElement(using: &generator)!
        let table = ShellSession.gitConfigTables[sub]!
        var pool = Array(table.flags.union(table.valued)) + table.valued.union(table.eqOnly).map { $0 + "=v" }
        pool += hostile + ["user.name", "origin", "main", "x", "https://e.com/r.git"] + Array(table.verbs ?? [])
        let argv = ["git", sub] + (0..<Int.random(in: 0...6, using: &generator)).map { _ in
            pool.randomElement(using: &generator)! }
        guard ShellSession.gitConfigArgvProblem(argv) == nil else { continue }
        var i = 2
        while i < argv.count {
            let word = argv[i]
            let name = String(word.split(separator: "=", maxSplits: 1).first ?? "")
            if word.hasPrefix("-") {
                #expect(table.flags.contains(word) || table.valued.contains(name) || table.eqOnly.contains(name), "\(argv)")
                if table.valued.contains(word) { i += 1 }
            }
            i += 1
        }
        #expect(!argv.contains { $0.contains("::") }, "\(argv)")
    }
}
#endif
