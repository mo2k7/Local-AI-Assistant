import Foundation

/// A validated `run` frame (agentd's `parse_run`, the same limits and words). The hidden Mac
/// runs plain commands only: no privileged user, binds, network proxy or `mac` tickets.
struct MacRunRequest: Equatable {
    let runId: String
    let command: String
    let cwd: String
    let env: [String: String]
    let timeout: Double

    static let maxTimeout: Double = 24 * 3600
    static let maxCommand = 256 * 1024
    static let maxEnv = 256

    struct Refusal: Error, Equatable {
        let message: String
        init(_ message: String) { self.message = message }
    }

    static func parse(_ message: [String: Any]) throws -> MacRunRequest {
        guard let runId = message["run_id"] as? String, matches(runId, runIdPattern) else {
            throw Refusal("run_id must be 1-128 of [A-Za-z0-9._:-]")
        }
        guard let command = message["command"] as? String, !command.isEmpty,
              command.utf8.count <= maxCommand, !command.contains("\0") else {
            throw Refusal("command must be a non-empty string without NUL")
        }
        guard let cwd = message["cwd"] as? String, cwd.hasPrefix("/"), !cwd.contains("\0"),
              cwd.utf8.count <= 4096 else {
            throw Refusal("cwd must be an absolute path")
        }
        let user = message["user"] ?? "lane"
        guard let userName = user as? String, ["lane", "privileged"].contains(userName) else {
            throw Refusal("user must be lane or privileged")
        }
        guard userName == "lane" else {
            throw Refusal("privileged runs aren't available on the hidden Mac")
        }
        guard let number = message["timeout_s"] as? NSNumber, !isBool(number),
              number.doubleValue > 0, number.doubleValue <= maxTimeout else {
            throw Refusal("timeout_s must be a number in (0, 86400]")
        }
        let rawEnv = message["env"] ?? [String: Any]()
        guard let envObject = rawEnv as? [String: Any], envObject.count <= maxEnv else {
            throw Refusal("env must be an object")
        }
        var env: [String: String] = [:]
        for (key, value) in envObject {
            guard matches(key, envKeyPattern), let text = value as? String, !text.contains("\0") else {
                throw Refusal("invalid env entry \(key.debugDescription)")
            }
            env[key] = text
        }
        if let binds = message["binds"], !isEmptyList(binds) {
            throw Refusal("binds aren't available on the hidden Mac")
        }
        if let proxy = message["proxy"], !(proxy is NSNull) {
            throw Refusal("the hidden Mac has no network")
        }
        if let tickets = message["tickets"], !isEmptyList(tickets) {
            throw Refusal("`mac` isn't available inside the hidden Mac")
        }
        return MacRunRequest(runId: runId, command: command, cwd: cwd, env: env,
                             timeout: number.doubleValue)
    }

    private static let runIdPattern = try! NSRegularExpression(pattern: "^[A-Za-z0-9._:-]{1,128}$")
    private static let envKeyPattern = try! NSRegularExpression(pattern: "^[A-Za-z_][A-Za-z0-9_]{0,127}$")

    private static func matches(_ text: String, _ pattern: NSRegularExpression) -> Bool {
        pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    static func isBool(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    private static func isEmptyList(_ value: Any) -> Bool {
        value is NSNull || (value as? [Any])?.isEmpty == true
    }
}
