#if os(macOS)
import Foundation
import Testing
@testable import AIAgentApp

// SandboxProfile text and ShellRedactor patterns (no processes).

@Test func sandboxProfileOrdersDenyAfterAllow() {
    let home = URL(fileURLWithPath: "/Users/someone")
    let profile = SandboxProfile.make(writeRoots: [home], deniedWrites: SandboxProfile.defaultDeniedWrites(home: home),
                                      extraWritePaths: [], allowNetwork: false)
    let lines = profile.split(separator: "\n").map(String.init)
    let base = try! #require(lines.firstIndex(of: "(deny file-write*)"))
    let allowRoots = try! #require(lines.firstIndex { $0.hasPrefix("(allow file-write* ") && $0.contains("/Users/someone\"") })
    let denySensitive = try! #require(lines.firstIndex { $0.hasPrefix("(deny file-write* ") && $0.contains("Library") })
    #expect(base < allowRoots)
    #expect(allowRoots < denySensitive)                              // later rules win in SBPL
    #expect(lines.contains("(deny network*)"))
    #expect(profile.contains("(regex \"^/Users/someone/\\\\.\")"))   // top-level dotfiles
    #expect(profile.contains("(literal \"/dev/null\")"))
    #expect(profile.contains("(literal \"/dev/tty\")"))
    #expect(lines.first == "(version 1)")
    #expect(lines[1] == "(allow default)")
}

@Test func sandboxProfileNetworkOnlyWhenAllowed() {
    let root = URL(fileURLWithPath: "/tmp")
    let open = SandboxProfile.make(writeRoots: [root], deniedWrites: [], extraWritePaths: [], allowNetwork: true)
    #expect(!open.contains("network"))
    #expect(open.contains("com.apple.dnssd.service"))                   // DNS re-allowed for network
    #expect(open.contains("com.apple.trustd"))
}

@Test func sandboxProfileDeniesMachLookupByDefault() {
    let root = URL(fileURLWithPath: "/tmp")
    let profile = SandboxProfile.make(writeRoots: [root], deniedWrites: [], extraWritePaths: [], allowNetwork: false)
    let lines = profile.split(separator: "\n").map(String.init)
    let deny = try! #require(lines.firstIndex(of: "(deny mach-lookup)"))
    let allow = try! #require(lines.firstIndex { $0.hasPrefix("(allow mach-lookup ") })
    #expect(deny < allow)                                               // allowlist wins over the blanket deny
    #expect(profile.contains("com.apple.system.opendirectoryd.libinfo"))
    // Denied by default: not in the allowlist, so the blanket deny stands.
    for service in ["com.apple.cfprefsd", "com.apple.coreservices.launchservicesd", "com.apple.lsd",
                    "com.apple.securityd", "com.apple.SecurityServer", "com.apple.nsurlsessiond",
                    "com.apple.pasteboard", "com.apple.dnssd"] {
        #expect(!profile.contains(service), "\(service) should not be allowed by default")
    }
}

@Test func sandboxProfileAllowsLaunchServicesOnlyWhenOpenApproved() {
    let root = URL(fileURLWithPath: "/tmp")
    let off = SandboxProfile.make(writeRoots: [root], deniedWrites: [], extraWritePaths: [], allowNetwork: false)
    #expect(!off.contains("launchservicesd"))
    let on = SandboxProfile.make(writeRoots: [root], deniedWrites: [], extraWritePaths: [], allowNetwork: false,
                                 allowOpen: true)
    #expect(on.contains("com.apple.coreservices.launchservicesd"))
    #expect(on.contains(#"(global-name-regex "^com\\.apple\\.lsd\\.")"#))
}

@Test func sandboxProfileExtraPathsComeAfterDenies() {
    let home = URL(fileURLWithPath: "/Users/someone")
    let extra = home.appendingPathComponent(".zshrc")
    let profile = SandboxProfile.make(writeRoots: [home], deniedWrites: SandboxProfile.defaultDeniedWrites(home: home),
                                      extraWritePaths: [extra], allowNetwork: false,
                                      hardDeniedWrites: [URL(fileURLWithPath: "/private/tmp/ctrl")])
    let lines = profile.split(separator: "\n").map(String.init)
    let deny = try! #require(lines.firstIndex { $0.hasPrefix("(deny file-write* ") && $0.contains("Library") })
    // A path that doesn't exist yet is granted as a subtree (Ruling 77) …
    let reallow = try! #require(lines.firstIndex { $0.contains("(subpath \"/Users/someone/.zshrc\")") })
    // … the protected denies are emitted again after it (step 5b) …
    let redeny = try! #require(lines.lastIndex { $0.hasPrefix("(deny file-write* ") && $0.contains("Library") })
    // … and the exactly named protected path is re-allowed alone and EXACTLY
    // (a literal, never a subtree: Ruling 77b), after that.
    let exact = try! #require(lines.lastIndex { $0.contains("(literal \"/Users/someone/.zshrc\")") })
    let hard = try! #require(lines.firstIndex { $0.contains("/private/tmp/ctrl") })
    #expect(deny < reallow && reallow < redeny && redeny < exact)
    #expect(exact < hard)                                            // the control folder can't be re-allowed
}

@Test func sandboxQuoteEscapesQuotesAndBackslashes() {
    #expect(SandboxProfile.quote("a\"b\\c") == "\"a\\\"b\\\\c\"")
    #expect(SandboxProfile.quote("x\")(allow file-write*)(\"") == "\"x\\\")(allow file-write*)(\\\"\"")
    #expect(SandboxProfile.regexEscape("/a.b(c)") == "/a\\.b\\(c\\)")
}

@Test func sandboxCanonicalPathResolvesPrivateVar() {
    #expect(SandboxProfile.canonicalPath("/var/tmp-not-there/x") == "/private/var/tmp-not-there/x")
    #expect(SandboxProfile.canonicalPath("relative/path") == nil)
    #expect(SandboxProfile.canonicalPath("/var/nope/../etc") == nil)
}

@Test func bundledSecretPatternsLoad() throws {
    let url = try #require(ShellRedactor.bundledPatternsURL)
    let redactor = try ShellRedactor.load(from: url)
    #expect(redactor.rules.count >= 10)
    #expect(!redactor.samples.isEmpty)
    #expect(ShellRedactor.shared.rules.count == redactor.rules.count)   // the shared one is the bundled one
    #expect(redactor.rules.map(\.name) == ShellRedactor.shared.rules.map(\.name))
}

@Test func everyFixtureSecretIsMasked() throws {
    let redactor = try ShellRedactor.load(from: ShellRedactor.bundledPatternsURL)
    for sample in redactor.samples {
        let masked = redactor.redact(sample.text)
        #expect(!masked.contains(sample.secret), "\(sample.secret) survived: \(masked)")
        #expect(masked.contains("[\(ShellRedactor.tag):"))                     // [REDACTED:<name>]
    }
    #expect(redactor.redact("nothing secret here") == "nothing secret here")
    #expect(redactor.redact("PWD=/Users/me") == "PWD=/Users/me")
    // The mask names the pattern (S1 format).
    #expect(redactor.redact("export API_KEY=abc123def456").contains("[REDACTED:generic_secret_assignment]"))
    #expect(redactor.redact("ghp_FaKe0123456789abcdefXYZFaKe012345678")
        == "[REDACTED:github_token]")
}

/// Loading a malformed file is FATAL (I9): never a silent fallback that would
/// let secrets through. Verified via the throwing parse (the `shared` fatalError
/// path can't be exercised in-process).
@Test func malformedPatternsThrow() {
    #expect(throws: ShellRedactor.LoadError.self) {
        _ = try ShellRedactor.parse(Data("[{\"name\": \"x\", \"regex\": \"(\"}]".utf8))
    }
    #expect(throws: ShellRedactor.LoadError.self) {
        _ = try ShellRedactor.parse(Data("{}".utf8))               // not an array
    }
    #expect(throws: ShellRedactor.LoadError.self) {
        _ = try ShellRedactor.parse(Data("[]".utf8))               // empty
    }
}

/// ANSI colour inside a value must not hide a secret (S1 strips escapes first).
@Test func ansiEscapesStrippedBeforeRedaction() throws {
    let r = try ShellRedactor.load(from: ShellRedactor.bundledPatternsURL)
    let coloured = "ghp_FaKe0123456789\u{1B}[0mabcdefXYZFaKe012345678"
    #expect(!r.redact(coloured).contains("ghp_FaKe"))
}

/// The app bundles a copy of the backend's shared fixture; they must not drift.
@Test func bundledSecretsMatchSharedFixture() throws {
    var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    while dir.path != "/" && !FileManager.default.fileExists(atPath: dir.appendingPathComponent("ui/Package.swift").path) {
        dir = dir.deletingLastPathComponent()
    }
    let shared = dir.appendingPathComponent("tests/fixtures/shell/secrets.json")
    guard FileManager.default.fileExists(atPath: shared.path) else { return }   // backend fixture not on this branch yet
    let bundled = try Data(contentsOf: try #require(ShellRedactor.bundledPatternsURL))
    #expect(try Data(contentsOf: shared) == bundled, "ui bundle copy differs from tests/fixtures/shell/secrets.json")
}
#endif
