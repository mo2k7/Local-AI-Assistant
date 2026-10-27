import Foundation
import Security

/// Names shared by the app and the helper, and the code-signing requirements each side
/// demands of the other: same team, exact identifier, an Apple-issued certificate.
public enum HelperIdentity {
    public static let machServiceName = "com.aiagent.helper.xpc"
    public static let helperIdentifier = "com.aiagent.helper"
    public static let appIdentifier = "com.aiagent.AIAgentApp"
    public static let plistName = "com.aiagent.helper.plist"

    /// A team identifier as Apple issues them: ten uppercase letters or digits.
    public static func isTeamID(_ value: String) -> Bool {
        value.utf8.count == 10 && value.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) }
    }

    /// The requirement a peer must meet: nil (refuse everything) without a valid team.
    public static func requirement(identifier: String, teamID: String?) -> String? {
        guard let teamID, isTeamID(teamID),
              !identifier.isEmpty, identifier.utf8.allSatisfy({ $0 == 46 || $0 == 45 || isAlnum($0) }) else { return nil }
        return "identifier \"\(identifier)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(teamID)\""
    }

    private static func isAlnum(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
    }

    /// This process's own team (from its code signature); nil when ad-hoc or unsigned.
    public static func ownTeamID() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
                == errSecSuccess, let dict = info as? [String: Any] else { return nil }
        let team = dict[kSecCodeInfoTeamIdentifier as String] as? String
        return team.flatMap { isTeamID($0) ? $0 : nil }
    }
}

/// The helper's XPC interface. Requests and replies are JSON (`HostRunRequest`,
/// `HostRunReply`) so both sides validate one codec.
@objc public protocol AIAgentHelperXPC {
    /// `{"epoch": n, "enrolled": bool, "full": bool}` as JSON.
    func status(reply: @escaping (Data) -> Void)
    /// Pins the owner's Secure Enclave public key (SPKI DER), once; nil on success.
    func enroll(ownerKey: Data, reply: @escaping (String?) -> Void)
    /// Starts Full for this app process: a token signed by the pinned key; nil on success.
    func beginFull(token: Data, signature: Data, reply: @escaping (String?) -> Void)
    /// Ends Full (leaving Full, ⌘⌥Esc): the epoch moves on and every token is void.
    func revoke(reply: @escaping () -> Void)
    func runHost(_ request: Data, reply: @escaping (Data) -> Void)
    func stop(runId: String, reply: @escaping () -> Void)
    /// A local APFS snapshot of the startup disk before a risky change: its name, or why not.
    func createRestorePoint(reply: @escaping (String?, String?) -> Void)
}
