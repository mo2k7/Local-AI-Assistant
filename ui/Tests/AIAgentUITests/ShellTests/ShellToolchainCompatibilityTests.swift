#if os(macOS)
import Foundation
import Testing
@testable import AIAgentApp

@Suite(.serialized) struct ShellToolchainCompatibilityTests {
    private let homeCommand = "printf '%s\\n%s\\n%s\\n' \"$HOME\" \"$CFFIXED_USER_HOME\" \"$__CFPREFERENCES_AVOID_DAEMON\""

    @Test func nativeHomeIsBoundToTheSessionHome() async throws {
        let fixture = try ShellFixture()
        defer { fixture.cleanup() }
        let session = fixture.session()
        let (result, _) = await session.exec(homeCommand)
        await session.terminate()
        #expect(result.exitCode == 0)
        #expect(result.modelOutput == "\(fixture.home.path)\n\(fixture.home.path)\n1\n")
    }

    @Test func exportsCannotReplaceTheNativeHomeOrPreferenceIsolation() async throws {
        let fixture = try ShellFixture()
        defer { fixture.cleanup() }
        let session = fixture.session()
        let (exported, _) = await session.exec(
            "export CFFIXED_USER_HOME=/not-the-session-home __CFPREFERENCES_AVOID_DAEMON=0")
        #expect(exported.exitCode == 0)
        let (result, _) = await session.exec(homeCommand)
        await session.terminate()
        #expect(result.modelOutput == "\(fixture.home.path)\n\(fixture.home.path)\n1\n")
    }
    @Test func nativeTemporaryOverrideCannotBeReplacedByExports() async throws {
        let fixture = try ShellFixture()
        defer { fixture.cleanup() }
        let session = fixture.session()
        for command in ["getconf DARWIN_USER_TEMP_DIR; printf '%s\\n%s\\n' \"$DIRHELPER_USER_DIR_SUFFIX\" \"$TMPDIR\"",
                        "export DIRHELPER_USER_DIR_SUFFIX=outside-session",
                        "getconf DARWIN_USER_TEMP_DIR; printf '%s\\n%s\\n' \"$DIRHELPER_USER_DIR_SUFFIX\" \"$TMPDIR\""] {
            let (result, _) = await session.exec(command)
            #expect(result.exitCode == 0)
            if command.hasPrefix("getconf") {
                let paths = result.modelOutput.split(separator: "\n").map(String.init)
                #expect(paths.count == 3)
                if paths.count == 3 {
                    #expect(URL(fileURLWithPath: paths[0] + paths[1]).resolvingSymlinksInPath()
                            == URL(fileURLWithPath: paths[2]).resolvingSymlinksInPath())
                }
            }
        }
        await session.terminate()
    }

    @Test func nativeDirectoryOverridesNeverCarry() {
        #expect(!ShellSession.isCarriableEnvName("DIRHELPER_USER_DIR_SUFFIX"))
    }

    @Test func nestedSwiftPMSandboxFailureHasSpecificGuidance() throws {
        let output = "error: Invalid manifest\nsandbox-exec: sandbox_apply: Operation not permitted"
        let hint = try #require(ShellSession.commandHint(output: output, command: "swift build --package-path tiny",
                                             cwd: "/project", home: URL(fileURLWithPath: "/home"), exitCode: 1))
        #expect(hint.contains("--disable-sandbox"))
        #expect(hint.contains("terminal sandbox remains enabled"))
        for command in ["printf swift", "python3 build.py", "swiftc source.swift"] {
            #expect(ShellSession.commandHint(output: output, command: command, cwd: "/project",
                                              home: URL(fileURLWithPath: "/home"), exitCode: 1) == nil)
        }
        #expect(ShellSession.commandHint(output: output, command: "swift test", cwd: "/project",
                                          home: URL(fileURLWithPath: "/home"), exitCode: 0) == nil)
    }
    @Test func selectedXcodeToolchainUsesItsSDKAndIgnoresCarriedSDK() async throws {
        let fixture = try ShellFixture()
        defer { fixture.cleanup() }
        let developer = fixture.outside.appendingPathComponent("Xcode.app/Contents/Developer")
        let bin = developer.appendingPathComponent("Toolchains/XcodeDefault.xctoolchain/usr/bin")
        let sdk = developer.appendingPathComponent("Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk")
        for dir in [bin, sdk] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        let session = ShellSession(sessionId: "sdk", allowedRoots: [fixture.home], home: fixture.home,
                                   path: bin.path + ":" + ShellFixture.path, tempRoot: fixture.tempRoot)
        for _ in 0..<2 {
            let (result, _) = await session.exec("printf '%s\\n' \"$SDKROOT\"")
            #expect(result.exitCode == 0)
            #expect(result.modelOutput == sdk.path + "\n")
            _ = await session.exec("export SDKROOT=/not-the-selected-sdk")
        }
        await session.terminate()
    }

    @Test func swiftBuildLinkerEnvironmentFailureIsExplicit() throws {
        let output = "error: permissionDenied\nerror: Ld /project/build/Tiny failed with a nonzero exit code. "
            + "Command line: /Xcode/usr/bin/swiftc -emit-executable -o /project/build/Tiny"
        let hint = try #require(ShellSession.commandHint(output: output, command: "swift build --disable-sandbox",
                                  cwd: "/project", home: URL(fileURLWithPath: "/home"), exitCode: 1))
        #expect(hint.contains("temporary-directory"))
        #expect(hint.contains("explicitly"))
        #expect(hint.contains("not retried"))
        #expect(ShellSession.commandHint(output: "error: permissionDenied", command: "swift build",
                    cwd: "/project", home: URL(fileURLWithPath: "/home"), exitCode: 1) == nil)
    }
    @Test func aTempRootOutsideTheNativeRootRefusesBeforeExecution() async throws {
        let fixture = try ShellFixture()
        defer { fixture.cleanup() }
        let temp = URL(fileURLWithPath: "/private/tmp/ShellNonNative-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        let session = ShellSession(sessionId: "non-native-temp", allowedRoots: [fixture.home],
                                   home: fixture.home, path: ShellFixture.path, tempRoot: temp)
        let (result, _) = await session.exec("touch must-not-run")
        await session.terminate()
        let refusal = try #require(result.refused)
        #expect(refusal.contains("native macOS temporary root"))
        #expect(result.exitCode == nil)
        #expect(!FileManager.default.fileExists(atPath: fixture.home.appendingPathComponent("must-not-run").path))
    }
}
#endif
