#if os(macOS)
import Foundation
import Testing
@testable import AIAgentApp

@Suite(.serialized)
struct ShellScopedNetworkTests {
    private let token = "aia-proxy-" + String(repeating: "a", count: 48)
    private let keys = ["HTTPS_PROXY", "HTTP_PROXY", "ALL_PROXY", "https_proxy", "http_proxy",
                        "npm_config_proxy", "npm_config_https_proxy", "PIP_PROXY"]

    private func payload(_ fx: ShellFixture, port: Int, command: String = "true") -> [String: Any] {
        let url = "http://shell:\(token)@127.0.0.1:\(port)"
        return ["run_id": UUID().uuidString, "session_id": "scoped", "command": command,
                "timeout_s": 10, "background": false, "allow_network": true, "allow_open": false,
                "privileged": false, "privileged_argv": [String](), "extra_write_paths": [String](),
                "allowed_roots": [fx.home.path], "home": fx.home.path, "base_path": ShellFixture.path,
                "hard_denied_writes": [fx.outside.appendingPathComponent("backend").path],
                "network_proxy_port": port, "env_overrides": Dictionary(uniqueKeysWithValues: keys.map { ($0, url) })]
    }

    @Test func approvedScopedRunCanConnectOnlyToItsProxyPort() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let proxy = try LoopbackListener(); defer { proxy.close() }
        let other = try LoopbackListener(); defer { other.close() }
        let s = fx.session()
        let allowed = try ShellRunPayload.parse(payload(fx, port: Int(proxy.port),
            command: "nc -z -w 1 127.0.0.1 \(proxy.port)")).get()
        let ok = await s.run(allowed.run) { _ in }
        #expect(ok.exitCode == 0)
        let denied = try ShellRunPayload.parse(payload(fx, port: Int(proxy.port),
            command: "nc -z -w 1 127.0.0.1 \(other.port)")).get()
        let blocked = await s.run(denied.run) { _ in }
        #expect(blocked.exitCode != 0)
        #expect((blocked.hint ?? "").contains("proxy"))
        await s.terminate()
    }

    @Test func scopedOverridesMustBeCompleteBoundToThePortAndNetworkApproved() throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let valid = payload(fx, port: 45678)
        _ = try ShellRunPayload.parse(valid).get()
        var cases: [[String: Any]] = []
        for port: Any in [0, -1, 65536, true, "45678", NSNull()] {
            var invalid = valid; invalid["network_proxy_port"] = port; cases.append(invalid)
        }
        var openApp = valid; openApp["allow_open"] = true; cases.append(openApp)
        var noNetwork = valid; noNetwork["allow_network"] = false; cases.append(noNetwork)
        var noPort = valid; noPort.removeValue(forKey: "network_proxy_port"); cases.append(noPort)
        var noEnv = valid; noEnv["env_overrides"] = [String: String](); cases.append(noEnv)
        for replacement in ["http://shell:\(token)@127.0.0.1:45679",
                            "http://shell:\(token)@localhost:45678",
                            "http://shell:\(token)@example.org:45678",
                            "http://shell:\(token)@127.0.0.1:45678/evil",
                            "http://shell:short@127.0.0.1:45678"] {
            var invalid = valid
            var env = valid["env_overrides"] as! [String: String]
            env["HTTP_PROXY"] = replacement; invalid["env_overrides"] = env; cases.append(invalid)
        }
        for invalid in cases {
            if case .success = ShellRunPayload.parse(invalid) { Issue.record("invalid proxy binding accepted") }
        }
    }

    @Test func executionAlsoRefusesUnboundProxyAndScopedAppOpening() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        var run = try ShellRunPayload.parse(payload(fx, port: 45678, command: "touch scoped-marker")).get().run
        run.allowOpen = true
        #expect((await s.run(run) { _ in }).refused != nil)
        run.allowOpen = false
        run.networkProxyPort = nil
        #expect((await s.run(run) { _ in }).refused != nil)
        #expect(!FileManager.default.fileExists(atPath: fx.home.appendingPathComponent("scoped-marker").path))
        await s.terminate()
    }

    @Test func splitProxyCredentialIsHiddenInDrawer() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let sink = OutputSink()
        let request = ShellRunRequest(runId: "split", command: "printf 'aia-proxy-'; sleep 0.08; printf '" + String(repeating: "a", count: 48)
                                      + "'; sleep 0.08; printf '\\n'", timeout: 5, extraWritePaths: [], allowNetwork: false, background: false)
        let result = await s.run(request, onOutput: sink.handler)
        #expect(result.exitCode == 0)
        #expect(!result.modelOutput.contains(token))
        #expect(!sink.text.contains(String(repeating: "a", count: 16)))
        await s.terminate()
    }

    @Test func proxyCredentialIsHiddenInModelAndDrawerAndDoesNotCarry() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let proxy = try LoopbackListener(); defer { proxy.close() }
        let s = fx.session()
        let parsed = try ShellRunPayload.parse(payload(fx, port: Int(proxy.port),
            command: "printf '%s\\n' \"$HTTPS_PROXY\"; v=${HTTPS_PROXY#http://shell:}; printf '%s\\n' \"${v%@*}\"")).get()
        let sink = OutputSink()
        let result = await s.run(parsed.run, onOutput: sink.handler)
        #expect(result.exitCode == 0)
        #expect(!result.modelOutput.contains(token))
        #expect(!sink.text.contains(token))
        #expect(result.modelOutput.contains("REDACTED"))
        let (next, text) = await s.exec("printf '%s' \"${HTTPS_PROXY:-unset}\"")
        #expect(next.exitCode == 0)
        #expect(text == "unset")
        await s.terminate()
    }
}
#endif
