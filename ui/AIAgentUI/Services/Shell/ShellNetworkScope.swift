#if os(macOS)
import Foundation

/// A proxy credential and the kernel egress rule are an inseparable per-run capability.
/// Parsing accepts only the exact backend URL format, never an arbitrary proxy endpoint.
enum ShellNetworkScope {
    static let keys: Set<String> = ["HTTPS_PROXY", "HTTP_PROXY", "ALL_PROXY", "https_proxy", "http_proxy",
                                    "npm_config_proxy", "npm_config_https_proxy", "PIP_PROXY"]
    static let refusal = "Invalid scoped network capability; nothing was run."
    static let hint = "This run can connect only through its approved host-scoped proxy. The tool must honor "
        + "the proxy environment; direct connections, unapproved hosts and private addresses are blocked. "
        + "There is no automatic whole-network retry."

    static func valid(port: Int?, environment: [String: String], network: Bool, privileged: Bool, allowOpen: Bool) -> Bool {
        let present = keys.intersection(environment.keys)
        guard let port else { return present.isEmpty }
        guard network, !privileged, !allowOpen, (1...65535).contains(port), present == keys,
              let url = environment["HTTPS_PROXY"], keys.allSatisfy({ environment[$0] == url }) else { return false }
        let prefix = "http://shell:aia-proxy-"
        let suffix = "@127.0.0.1:\(port)"
        guard url.hasPrefix(prefix), url.hasSuffix(suffix) else { return false }
        let token = url.dropFirst(prefix.count).dropLast(suffix.count)
        return token.utf8.count == 48 && token.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}
#endif
