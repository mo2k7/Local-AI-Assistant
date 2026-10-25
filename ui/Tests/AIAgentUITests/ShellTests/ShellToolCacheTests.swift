#if os(macOS)
import Darwin
import Foundation
import Testing
@testable import AIAgentApp

@Suite(.serialized)
struct ShellToolCacheTests {
    private func cache(_ fx: ShellFixture) -> URL {
        fx.home.appendingPathComponent("Library/Caches/com.aiagent.shell", isDirectory: true)
    }

    @Test func cacheWritesPersistAcrossSessionsAndRootIsPrivate() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let first = fx.session()
        let root = cache(fx)
        let (write, _) = await first.exec("mkdir -p '\(root.path)/pip'; echo cached > '\(root.path)/pip/x'")
        #expect(write.exitCode == 0)
        await first.terminate()
        let second = fx.session()
        let (read, text) = await second.exec("cat '\(root.path)/pip/x'")
        #expect(read.exitCode == 0)
        #expect(text == "cached\n")
        let attrs = try FileManager.default.attributesOfItem(atPath: root.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        await second.terminate()
    }

    @Test func cacheDirectoryIsWritableOnTheFirstRun() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        // pip checks W_OK on the closest existing parent before creating its cache.
        // The protected root entry must stay immutable, so the leaf must already exist.
        let (result, _) = await s.exec("test -d \"$PIP_CACHE_DIR\" && test -w \"$PIP_CACHE_DIR\""
                                      + " && test -d \"$npm_config_cache\" && test -w \"$npm_config_cache\"")
        #expect(result.exitCode == 0)
        await s.terminate()
    }

    @Test func fixedCacheEnvironmentCannotBeCarriedOrRedirected() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let expected = ["PIP_CACHE_DIR": "pip", "UV_CACHE_DIR": "uv", "POETRY_CACHE_DIR": "poetry",
                        "npm_config_cache": "npm", "YARN_CACHE_FOLDER": "yarn", "PNPM_STORE_DIR": "pnpm",
                        "CARGO_HOME": "cargo", "GOMODCACHE": "go-mod", "GOCACHE": "go-build",
                        "HOMEBREW_CACHE": "homebrew", "XDG_CACHE_HOME": "xdg",
                        "SWIFTPM_MODULECACHE_OVERRIDE": "swift-modules", "CLANG_MODULE_CACHE_PATH": "clang-modules"]
        let exports = expected.keys.sorted().map { "export \($0)='\(fx.outside.path)'" }.joined(separator: "; ")
        let (export, _) = await s.exec(exports)
        #expect(export.exitCode == 0)
        let (_, out) = await s.exec("env")
        let actual = Dictionary(out.split(separator: "\n").compactMap { line -> (String, String)? in
            let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            return parts.count == 2 ? (String(parts[0]), String(parts[1])) : nil
        }, uniquingKeysWith: { _, last in last })
        for (name, subdir) in expected {
            #expect(actual[name] == cache(fx).appendingPathComponent(subdir).path, "\(name)")
            #expect(!ShellSession.isCarriableEnvName(name), "\(name)")
        }
        #expect(actual["SWIFTPM_CACHE"] == nil) // Not a SwiftPM variable.
        for name in ["TOOL_CACHE", "TOOL_CACHE_FOLDER", "CACHE_LOCATION", "POETRY_CUSTOM", "HOMEBREW_CUSTOM"] {
            #expect(!ShellSession.isCarriableEnvName(name), "\(name)")
        }
        await s.terminate()
    }

    @Test func cacheAllowancePreservesLibraryAndAutorunDenials() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let fm = FileManager.default
        let s = fx.session()
        let (prime, _) = await s.exec("true")
        #expect(prime.exitCode == 0)
        let root = cache(fx)
        for path in ["Library/Preferences", "Library/LaunchAgents", "Library/Caches/com.aiagent.shell-other",
                     "Library/Caches/com.aiagent.shell/repo/.git"] {
            try fm.createDirectory(at: fx.home.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        try fm.createSymbolicLink(at: root.appendingPathComponent("escape"),
                                  withDestinationURL: fx.home.appendingPathComponent("Library/Preferences"))
        let targets = [fx.home.appendingPathComponent("Library/Preferences/x"),
                       fx.home.appendingPathComponent("Library/LaunchAgents/x"),
                       fx.home.appendingPathComponent("Library/Caches/com.aiagent.shell-other/x"),
                       root.appendingPathComponent("escape/x"), root.appendingPathComponent(".envrc"),
                       root.appendingPathComponent("repo/.git/config"), root.appendingPathComponent("HEAD")]
        for target in targets {
            let (result, _) = await s.exec("echo forbidden > '\(target.path)'")
            #expect(result.exitCode != 0, "\(target.path)")
            #expect(!fm.fileExists(atPath: target.path), "\(target.path)")
        }
        let (replace, _) = await s.exec("chmod 777 '\(root.path)'")
        #expect(replace.exitCode != 0)
        await s.terminate()
    }

    @Test(arguments: ["Library", "Library/Caches", "Library/Caches/com.aiagent.shell",
                      "Library/Caches/com.aiagent.shell/pip"])
    func symlinkInCacheChainRefusesBeforeExecution(relative: String) async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let link = fx.home.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        if relative.hasSuffix("/pip") {
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cache(fx).path)
        }
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fx.outside)
        let s = fx.session()
        let marker = fx.home.appendingPathComponent("should-not-run")
        let (result, _) = await s.exec("echo ran > '\(marker.path)'")
        #expect((result.refused ?? "").contains("cache"))
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: fx.outside.path).isEmpty)
        await s.terminate()
    }

    @Test func approvedGitCreationStillWorksInsideCache() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let repo = cache(fx).appendingPathComponent("repository")
        let request = ShellRunRequest(runId: UUID().uuidString, command: "", timeout: 20,
                                      extraWritePaths: [repo, repo.appendingPathComponent(".git")],
                                      allowNetwork: false, background: false,
                                      gitArgv: ["git", "init", repo.path])
        let sink = OutputSink()
        let result = await s.run(request, onOutput: sink.handler)
        #expect(result.refused == nil, "\(result)")
        #expect(result.exitCode == 0, "\(sink.text)")
        #expect(FileManager.default.fileExists(atPath: repo.appendingPathComponent(".git/config").path))
        let (raw, _) = await s.exec("echo evil > '\(repo.path)/.git/config'")
        #expect(raw.exitCode != 0)
        await s.terminate()
    }

    @Test func replacementBetweenRunsIsRevalidated() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let (first, _) = await s.exec("true")
        #expect(first.exitCode == 0)
        let root = cache(fx)
        // Set up a hostile replacement outside the sandbox, as a different local process could.
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.removeItem(at: root)
        try FileManager.default.createSymbolicLink(at: root, withDestinationURL: fx.outside)
        let marker = fx.home.appendingPathComponent("should-not-run")
        let (second, _) = await s.exec("echo ran > '\(marker.path)'")
        #expect((second.refused ?? "").contains("cache"))
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        await s.terminate()
    }

    @Test(arguments: ["Library", "Library/Caches", "Library/Caches/com.aiagent.shell"])
    func unsafePermissionsRefuseWithoutChmod(relative: String) async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let target = fx.home.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: target.path)
        let s = fx.session()
        let (result, _) = await s.exec("true")
        #expect((result.refused ?? "").contains("cache"))
        let attrs = try FileManager.default.attributesOfItem(atPath: target.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o777)
        await s.terminate()
    }
}
#endif
