import Foundation
import Testing
@testable import AgentVM

/// The hidden Mac's one-time setup and host side (agent environment H2): its secret, the
/// kit the guest installs from, and how the owner's folders appear in the guest.
@Suite(.serialized)
final class MacSetupTests {
    private let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("mac-setup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    private func mode(_ url: URL) throws -> Int {
        (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) ?? -1
    }

    // MARK: Secret

    @Test func theSecretIsMadeOncePrivateAndReusedAfter() throws {
        let path = folder.appendingPathComponent("agent-secret").path
        let first = try SecretFile.loadOrCreate(path: path)
        #expect(first.count == 32)
        #expect(try mode(URL(fileURLWithPath: path)) == 0o600)
        #expect(try String(contentsOfFile: path, encoding: .utf8) == AgentdProtocol.hex(first) + "\n")
        #expect(try SecretFile.loadOrCreate(path: path) == first)
        #expect(try SecretFile.load(path: path, owner: getuid()) == first)
    }

    @Test func anExistingSecretOthersCanReadIsRefusedNotReplaced() throws {
        let path = folder.appendingPathComponent("agent-secret").path
        let secret = try SecretFile.loadOrCreate(path: path)
        chmod(path, 0o640)
        #expect(throws: SecretFile.Failure.notPrivate("mode 640")) { try SecretFile.loadOrCreate(path: path) }
        chmod(path, 0o600)
        #expect(try SecretFile.loadOrCreate(path: path) == secret)
    }

    @Test func aSecretPathThatIsALinkIsNeverFollowed() throws {
        let real = folder.appendingPathComponent("real").path
        _ = try SecretFile.loadOrCreate(path: real)
        let link = folder.appendingPathComponent("link").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: real)
        #expect(throws: SecretFile.Failure.self) { try SecretFile.loadOrCreate(path: link) }
    }

    // MARK: Kit

    private func writeKit() throws -> (URL, Data) {
        let binary = folder.appendingPathComponent("agentd-mac-build")
        try Data("#!/bin/sh\necho agent\n".utf8).write(to: binary)
        let secret = Data((0..<32).map { UInt8($0) })
        let kit = folder.appendingPathComponent("setup-kit")
        try MacSetupKit.write(to: kit, agentBinary: binary, secret: secret)
        return (kit, secret)
    }

    @Test func theKitHoldsExactlyWhatTheGuestInstallsWithTheRightModes() throws {
        let (kit, secret) = try writeKit()
        let names = try FileManager.default.contentsOfDirectory(atPath: kit.path).sorted()
        #expect(names == ["README.txt", "agentd-mac", "com.aiagent.agentd-mac.plist", "install.sh", "secret"])
        #expect(try mode(kit) == 0o700)
        #expect(try mode(kit.appendingPathComponent("agentd-mac")) == 0o755)
        #expect(try mode(kit.appendingPathComponent("install.sh")) == 0o755)
        #expect(try mode(kit.appendingPathComponent("secret")) == 0o600)
        #expect(try mode(kit.appendingPathComponent("com.aiagent.agentd-mac.plist")) == 0o644)
        #expect(try String(contentsOf: kit.appendingPathComponent("secret"), encoding: .utf8)
                == "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f\n")
        #expect(try SecretFile.load(path: kit.appendingPathComponent("secret").path, owner: getuid()) == secret)
        #expect(try String(contentsOf: kit.appendingPathComponent("agentd-mac"), encoding: .utf8)
                == "#!/bin/sh\necho agent\n")
    }

    @Test func theLaunchDaemonRunsTheAgentAsRootWithItsSecretAndUser() throws {
        let (kit, _) = try writeKit()
        let data = try Data(contentsOf: kit.appendingPathComponent("com.aiagent.agentd-mac.plist"))
        let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(plist["Label"] as? String == "com.aiagent.agentd-mac")
        #expect(plist["ProgramArguments"] as? [String] == [
            "/usr/local/libexec/aiagent/agentd-mac", "--secret-file", "/var/db/aiagent/agentd-mac.secret",
            "--user", "aiagent", "--lanes", "2",
        ])
        #expect(plist["RunAtLoad"] as? Bool == true)
        #expect(plist["KeepAlive"] as? Bool == true)
        #expect(plist["UserName"] == nil)  // root: it drops each command to aiagent itself
    }

    @Test func theInstallerIsValidShellAndInstallsEachFileOwnedByRoot() throws {
        let (kit, _) = try writeKit()
        let check = Process()
        check.executableURL = URL(fileURLWithPath: "/bin/sh")
        check.arguments = ["-n", kit.appendingPathComponent("install.sh").path]
        try check.run()
        check.waitUntilExit()
        #expect(check.terminationStatus == 0)
        let script = MacSetupKit.installScript
        for line in [
            "install -o root -g wheel -m 755 \"$KIT/agentd-mac\" /usr/local/libexec/aiagent/agentd-mac",
            "install -d -o root -g wheel -m 700 /var/db/aiagent",
            "install -o root -g wheel -m 600 \"$KIT/secret\" /var/db/aiagent/agentd-mac.secret",
            "install -o root -g wheel -m 644 \"$KIT/com.aiagent.agentd-mac.plist\" /Library/LaunchDaemons/com.aiagent.agentd-mac.plist",
            "launchctl bootstrap system /Library/LaunchDaemons/com.aiagent.agentd-mac.plist",
            "dscl . create /Users/aiagent IsHidden 1",
            // Nothing a run schedules outlives it: no cron or at jobs for the guest user.
            "grep -qx aiagent /usr/lib/cron/cron.deny 2>/dev/null || echo aiagent >> /usr/lib/cron/cron.deny",
            "grep -qx aiagent /usr/lib/cron/at.deny 2>/dev/null || echo aiagent >> /usr/lib/cron/at.deny",
            "crontab -u aiagent -r 2>/dev/null || true",
        ] {
            #expect(script.contains(line + "\n"), "\(line)")
        }
        // The user is a standard one: the installer never makes it an admin.
        #expect(!script.contains("-admin"))
    }

    @Test func theInstallerRefusesWithoutRootAndChangesNothing() throws {
        let (kit, _) = try writeKit()
        let run = Process()
        run.executableURL = URL(fileURLWithPath: "/bin/sh")
        run.arguments = [kit.appendingPathComponent("install.sh").path]
        let errors = Pipe()
        run.standardError = errors
        run.standardOutput = Pipe()
        try run.run()
        run.waitUntilExit()
        #expect(run.terminationStatus == 1)
        let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(message == "Run it with sudo: sudo sh '/Volumes/My Shared Files/aiagent-setup/install.sh'\n")
    }

    @Test func aMissingAgentBinaryIsReported() {
        #expect(throws: MacSetupKit.KitError.self) {
            try MacSetupKit.write(to: self.folder.appendingPathComponent("kit"),
                                  agentBinary: self.folder.appendingPathComponent("nope"), secret: Data(count: 32))
        }
    }

    // MARK: Folders in the guest

    @Test func grantedFoldersGetSafeStableNamesThatNeverCollide() throws {
        let roots = ["/Users/o/Projects/site", "/Users/o/Work/site", "/Users/o/My Notes", "/Users/o/.hidden"]
        let shares = MacMachine.readOnlyShares(forRoots: roots)
        let names = shares.map(\.name)
        let pattern = try Regex("^(site|My-Notes|folder\\.hidden)-[0-9a-f]{8}$")
        #expect(names.allSatisfy { $0.wholeMatch(of: pattern) != nil }, "\(names)")
        #expect(names[0].hasPrefix("site-") && names[1].hasPrefix("site-") && names[0] != names[1])
        #expect(names[2].hasPrefix("My-Notes-") && names[3].hasPrefix("folder.hidden-"))
        #expect(MacMachine.readOnlyShares(forRoots: roots.reversed()).map(\.name) == names.reversed())  // stable
        let readOnly = shares.map(\.readOnly)
        #expect(readOnly == [true, true, true, true])
        #expect(shares[2].hostURL.path == "/Users/o/My Notes" && shares[2].path == "/Users/o/My Notes")
        #expect(MacMachine.readOnlyShares(forRoots: [roots[0], roots[0]]).count == 1)
    }

    @Test func anEditRunsCloneIsSharedWritableUnderItsOwnName() {
        let clone = "/Users/o/Library/Caches/com.aiagent.AIAgentApp/workspaces/req-1/0"
        let shares = MacMachine.shares(forRoots: ["/Users/o/Projects/site", "/Users/o/Docs"],
                                       clones: ["/Users/o/Projects/site": clone])
        #expect(shares[0].hostURL.path == clone && !shares[0].readOnly && shares[0].path == "/Users/o/Projects/site")
        #expect(shares[0].name.hasPrefix("site-edit-"))
        #expect(shares[0].name != MacMachine.readOnlyShares(forRoots: ["/Users/o/Projects/site"])[0].name)
        #expect(shares[1].readOnly && shares[1].hostURL.path == "/Users/o/Docs")
        // Paths in the owner's folder map into the clone's share.
        #expect(MacMachine.guestPath(forHostPath: "/Users/o/Projects/site/src", shares: shares)
                == "/Volumes/My Shared Files/\(shares[0].name)/src")
    }

    @Test func hostPathsMapIntoTheGuestsSharedFolders() {
        let shares = MacMachine.readOnlyShares(forRoots: ["/Users/o/Projects/site", "/Users/o/Work/site"])
        #expect(MacMachine.guestPath(forHostPath: "/Users/o/Projects/site", shares: shares)
                == "/Volumes/My Shared Files/\(shares[0].name)")
        #expect(MacMachine.guestPath(forHostPath: "/Users/o/Work/site/src/app", shares: shares)
                == "/Volumes/My Shared Files/\(shares[1].name)/src/app")
        #expect(MacMachine.guestPath(forHostPath: "/Users/o/Projects/site/../secret", shares: shares) == nil)
        #expect(MacMachine.guestPath(forHostPath: "/Users/o/Projects/site2", shares: shares) == nil)
        #expect(MacMachine.guestPath(forHostPath: "/etc", shares: shares) == nil)
    }

    @Test func theMachinesFilesLiveInItsFolder() {
        let f = MacMachine.Folder(URL(fileURLWithPath: "/x/base"))
        #expect(f.agentSecret.path == "/x/base/agent-secret")
        #expect(f.agentReadyMarker.path == "/x/base/agent-ready")
        #expect(f.setupKit.path == "/x/base/setup-kit")
        #expect(!f.isAgentReady)
        #expect(MacMachine.Folder.standard.url.path.hasSuffix("/Library/Application Support/AIAgent/macvm/base"))
    }
}

/// The host's Xcode, shared read-only with the hidden Mac (owner: keep its disk small).
@Suite struct DeveloperShareTests {
    @Test func xcodeIsSharedWholeAndItsDeveloperFolderMapped() throws {
        let (share, developerDir) = try #require(MacMachine.developerShare(
            developerDir: "/Applications/Xcode-beta.app/Contents/Developer"))
        #expect(share == MacMachine.Share(name: "xcode", hostURL: URL(fileURLWithPath: "/Applications/Xcode-beta.app"),
                                          readOnly: true))
        #expect(developerDir == "/Volumes/My Shared Files/xcode/Contents/Developer")
    }

    @Test func commandLineToolsAreSharedAsTheirOwnFolder() throws {
        let (share, developerDir) = try #require(MacMachine.developerShare(
            developerDir: "/Library/Developer/CommandLineTools"))
        #expect(share.hostURL.path == "/Library/Developer/CommandLineTools" && share.readOnly)
        #expect(developerDir == "/Volumes/My Shared Files/xcode")
    }

    @Test func nothingOutsideAToolchainIsShared() {
        for path in ["", "relative/Xcode.app/Contents/Developer", "/", "/Users/o/Library/Keys",
                     "/Users/o/Developer/../.ssh"] {
            #expect(MacMachine.developerShare(developerDir: path) == nil, "\(path)")
        }
    }

    @Test func theKitsInstallerPreparesTheSharedXcodeOnce() throws {
        let script = MacSetupKit.installScript(developerDir: "/Volumes/My Shared Files/xcode/Contents/Developer")
        #expect(script.contains("""
        export DEVELOPER_DIR='/Volumes/My Shared Files/xcode/Contents/Developer'
        xcodebuild -license accept
        xcodebuild -runFirstLaunch
        """))
        #expect(!MacSetupKit.installScript(developerDir: nil).contains("xcodebuild"))
    }
}
