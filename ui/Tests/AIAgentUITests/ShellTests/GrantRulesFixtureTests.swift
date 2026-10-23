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

private let fixtureHome = "/Users/fixture-home"
private let fixtureTemp = "/private/var/folders/zz/fixture/T"
private let fixtureRoot = "/Users/fixture-home/proj"

private func fill(_ text: String) -> String {
    text.replacingOccurrences(of: "{home}", with: fixtureHome).replacingOccurrences(of: "{tmp}", with: fixtureTemp)
        .replacingOccurrences(of: "{root}", with: fixtureRoot)
}

private func fixturePathDirs() throws -> [String] {
    let paths = try #require(try rules()["refused_grant_paths"] as? [String: Any])
    return try #require(paths["path"] as? [String]).map(fill)
}

@Test func appAppliesTheSharedBroadFolderRules() throws {
    let broad = try #require(try rules()["broad_folders"] as? [String: [String]])
    let dirs = try fixturePathDirs()
    for path in broad["refused"] ?? [] {
        #expect(ShellSession.isBroadGrant(fill(path), home: fixtureHome, pathDirs: dirs, userTemp: fixtureTemp), "\(path)")
    }
    for path in broad["allowed"] ?? [] {
        #expect(!ShellSession.isBroadGrant(fill(path), home: fixtureHome, pathDirs: dirs, userTemp: fixtureTemp), "\(path)")
    }
}

/// Ruling 77j (M2): no grant, file or folder, at or under a refused subtree or a base-PATH folder.
@Test func appAppliesTheSharedRefusedGrantPaths() throws {
    let paths = try #require(try rules()["refused_grant_paths"] as? [String: Any])
    let dirs = try fixturePathDirs()
    for path in try #require(paths["refused"] as? [String]) {
        #expect(ShellSession.refusedGrantRoot(fill(path), home: fixtureHome, pathDirs: dirs, userTemp: fixtureTemp) != nil,
                "\(path)")
    }
    for path in try #require(paths["allowed"] as? [String]) {
        #expect(ShellSession.refusedGrantRoot(fill(path), home: fixtureHome, pathDirs: dirs, userTemp: fixtureTemp) == nil,
                "\(path)")
    }
}

/// Ruling 77j: the .git allowlist, judged by the profile's own patterns.
@Test func appAppliesTheSharedGitInternalRules() throws {
    let cases = try #require(try rules()["git_internal_paths"] as? [String: Any])
    for base in try #require(cases["bases"] as? [String]) {        // Ruling 78b: *.git too
        for rel in try #require(cases["writable"] as? [String]) {
            #expect(SandboxProfile.gitDirWriteAllowed(base + rel), "\(base + rel)")
        }
        for rel in try #require(cases["protected"] as? [String]) {
            #expect(!SandboxProfile.gitDirWriteAllowed(base + rel), "\(base + rel)")
        }
    }
    for path in try #require(cases["outside"] as? [String]) { #expect(SandboxProfile.gitDirWriteAllowed(path), "\(path)") }
    for path in try #require(cases["entries"] as? [String]) { #expect(!SandboxProfile.gitDirWriteAllowed(path), "\(path)") }
}

/// Ruling 84a: no HEAD outside a git folder (backend twin: test_shell_final_wave_fix1.py).
@Test func appAppliesTheSharedHeadNameRule() throws {
    let cases = try #require(try rules()["head_name_paths"] as? [String: Any])
    for path in try #require(cases["denied"] as? [String]) { #expect(SandboxProfile.headWriteDenied(path), "\(path)") }
    for path in try #require(cases["allowed"] as? [String]) { #expect(!SandboxProfile.headWriteDenied(path), "\(path)") }
}

/// Rulings 83e/84c: the protected home paths, with iCloud Drive and CloudStorage carved out
/// of ~/Library (backend twin: test_shell_final_wave.py, the classifier's _is_protected_home).
@Test func appAppliesTheSharedHomeProtectedRule() throws {
    let cases = try #require(try rules()["home_protected"] as? [String: Any])
    let denied = SandboxProfile.defaultDeniedWrites(home: URL(fileURLWithPath: fixtureHome, isDirectory: true))
    for path in try #require(cases["protected"] as? [String]) {
        #expect(SandboxProfile.isProtected(URL(fileURLWithPath: fill(path)), deniedWrites: denied), "\(path)")
    }
    for path in try #require(cases["allowed"] as? [String]) {
        #expect(!SandboxProfile.isProtected(URL(fileURLWithPath: fill(path)), deniedWrites: denied), "\(path)")
    }
}

/// Rulings 77j (M1) and 78f (+ extension): recorded remotes are network URLs; a remote-name
/// slot takes only a configured remote.
@Test func appAppliesTheSharedRemoteURLRules() throws {
    let cases = try #require(try rules()["git_remote_argv"] as? [String: Any])
    let remotes = Set(try #require(cases["configured_remotes"] as? [String]))
    for argv in try #require(cases["accepted"] as? [[String]]) {
        #expect(ShellSession.gitRemoteProblem(argv.map(fill), remotes: remotes) == nil, "\(argv)")
    }
    for argv in try #require(cases["refused"] as? [[String]]) {
        #expect(ShellSession.gitRemoteProblem(argv.map(fill), remotes: remotes) != nil, "\(argv)")
    }
}

/// Rulings 81f/82a: the backend-generated differential corpus (paths with ASCII case and
/// APFS-folding letters; command texts with every refused and allowed invisible class).
@Test func appAgreesWithTheDifferentialCorpus() throws {
    let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("tests/fixtures/shell/differential_corpus.json")
    let corpus = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    var disagreements: [String] = []
    for case let pair as [Any] in try #require(corpus["git_dir_write_allowed"] as? [Any]) {
        guard let path = pair[0] as? String, let expected = pair[1] as? Bool else { continue }
        if SandboxProfile.gitDirWriteAllowed(path) != expected { disagreements.append(path) }
    }
    for case let pair as [Any] in try #require(corpus["command_text_ok"] as? [Any]) {
        guard let text = pair[0] as? String, let expected = pair[1] as? Bool else { continue }
        if (ShellCommandText.problem(text) == nil) != expected { disagreements.append(text.debugDescription) }
    }
    #expect(disagreements.isEmpty, "\(disagreements.count): \(disagreements.prefix(10))")
}

/// Ruling 78g: the shared .gitmodules rule (backend twin: test_shell_final_wave.py).
@Test func appAppliesTheSharedGitmodulesRule() throws {
    let section = try #require(try rules()["gitmodules"] as? [String: Any])
    for case let item as [String: Any] in try #require(section["cases"] as? [Any]) {
        let text = try #require(item["text"] as? String)
        let ok = try #require(item["ok"] as? Bool)
        #expect((ShellSession.gitmodulesProblem(text) == nil) == ok, "\(text.debugDescription)")
    }
}

/// Ruling 82a: the shared command-text rule (backend twin: test_shell_final_wave.py).
@Test func appAppliesTheSharedCommandTextRule() throws {
    let cases = try #require(try rules()["command_text"] as? [String: Any])
    for text in try #require(cases["accepted"] as? [String]) {
        #expect(ShellCommandText.problem(ShellCommandText.normaliseNewlines(text)) == nil, "\(text.debugDescription)")
    }
    for text in try #require(cases["refused"] as? [String]) {
        #expect(ShellCommandText.problem(ShellCommandText.normaliseNewlines(text)) != nil, "\(text.debugDescription)")
    }
    for pair in try #require(cases["normalised"] as? [[String]]) {
        #expect(ShellCommandText.normaliseNewlines(pair[0]) == pair[1])
    }
    let sudo = try #require(cases["sudo_elements"] as? [String: [String]])
    for element in sudo["accepted"] ?? [] {
        #expect(ShellRunPayload.privilegedProblem(["sudo", "-k", "/bin/echo", element]) == nil, "\(element.debugDescription)")
    }
    for element in sudo["refused"] ?? [] {
        #expect(ShellRunPayload.privilegedProblem(["sudo", "-k", "/bin/echo", element]) != nil, "\(element.debugDescription)")
    }
}

/// Ruling 78f extension: the bounded .git/config parse that finds configured remotes.
@Test func appParsesConfiguredRemotesLikeTheBackend() throws {
    let section = try #require(try rules()["git_config_remotes"] as? [String: Any])
    for case let item as [String: Any] in try #require(section["cases"] as? [Any]) {
        let config = try #require(item["config"] as? String)
        let remotes = Set(try #require(item["remotes"] as? [String]))
        #expect(ShellSession.configuredRemotes(config) == remotes, "\(config)")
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
