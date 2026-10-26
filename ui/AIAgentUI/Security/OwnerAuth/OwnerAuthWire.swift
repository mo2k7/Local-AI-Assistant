import Foundation

enum OwnerAuthMethods {
    // 00 A-22 and binding review M16/M17 extend the original phase list.
    static let all: Set<String> = ["tool.confirm", "folders.add", "folders.set_mode", "permissions.set",
        "permissions.reset", "rules.restore", "rules.update", "plan.approve", "owner_auth.register",
        "files.undo", "history.delete_all", "session.delete", "session.delete_many"]
    static let features: Set<String> = ["owner_auth.status", "owner_auth.challenge", "owner_auth.register"]
}
struct OwnerAuthRequest: Equatable, Sendable {
    let method: String
    let paramsSHA256: String
    init(method: String, params: [String: AnyCodable]) throws {
        guard OwnerAuthMethods.all.contains(method) else { throw OwnerAuthCanonical.Failure.unsupported("method") }
        self.method = method
        paramsSHA256 = try OwnerAuthCanonical.paramsSHA256(params)
    }
}
struct OwnerAuthEnvelope: Equatable, Sendable {
    let nonce: String
    let issuedAtMs: Int64
    let keyFP: String
    let signatureDER: Data
    var wireObject: [String: Any] {
        ["v": 1, "nonce": nonce, "issued_at_ms": issuedAtMs, "key_fp": keyFP,
         "sig": signatureDER.base64EncodedString()]
    }
}
struct OwnerAuthStatusPayload: Decodable, Equatable, Sendable {
    let mode: String; let state: String; let keyFP: String?; let keyKind: String?
    let registeredAtMs: Int64?; let via: String?; let generation: Int; let lastResetAtMs: Int64?
    let challengeTTLms: Int; let methods: [String]; let unchanged: Bool?
    enum CodingKeys: String, CodingKey {
        case mode, state, via, generation, methods, unchanged
        case keyFP = "key_fp", keyKind = "key_kind", registeredAtMs = "registered_at_ms"
        case lastResetAtMs = "last_reset_at_ms", challengeTTLms = "challenge_ttl_ms"
    }
}
struct OwnerAuthChallengePayload: Decodable, Equatable, Sendable {
    let nonce: String; let method: String; let issuedAtMs: Int64; let expiresAtMs: Int64
    let ttlMs: Int; let keyFP: String?
    enum CodingKeys: String, CodingKey {
        case nonce, method
        case issuedAtMs = "issued_at_ms", expiresAtMs = "expires_at_ms", ttlMs = "ttl_ms", keyFP = "key_fp"
    }
}
