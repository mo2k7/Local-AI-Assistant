import CryptoKit
import Foundation

/// The owner's Full Access for one app process: signed with the Secure Enclave owner key
/// (each signature needs Touch ID or the login password), bound to the helper's current
/// epoch and the app's pid, and void once the epoch moves on (leaving Full, ⌘⌥Esc, the
/// app quitting).
public struct FullToken: Codable, Equatable, Sendable {
    public var v: Int = 1
    public var mode: String = "full"
    public var issuedAtMs: Int64
    public var epoch: Int64
    public var appPID: Int32
    public var nonce: String

    public init(issuedAtMs: Int64, epoch: Int64, appPID: Int32, nonce: String) {
        self.issuedAtMs = issuedAtMs
        self.epoch = epoch
        self.appPID = appPID
        self.nonce = nonce
    }

    /// The exact bytes that are signed (sorted keys, no whitespace).
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    public enum Refusal: Error, Equatable, CustomStringConvertible {
        case notEnrolled, badKey, badSignature, malformed, wrongEpoch, wrongProcess, stale

        public var description: String {
            switch self {
            case .notEnrolled: return "the owner's key isn't set up with the helper yet"
            case .badKey: return "the owner's key on file is damaged"
            case .badSignature: return "the Full Access token isn't signed by the owner's key"
            case .malformed: return "the Full Access token is malformed"
            case .wrongEpoch: return "Full Access was turned off since this token was made"
            case .wrongProcess: return "the Full Access token belongs to another app process"
            case .stale: return "the Full Access token is too old or from the future"
            }
        }
    }

    /// Accepts the token only if the pinned key signed these bytes, for this epoch and peer.
    public static func verify(token: Data, signature: Data, ownerKeySPKI: Data?, epoch: Int64, peerPID: Int32,
                              nowMs: Int64, maxAgeMs: Int64 = 5 * 60 * 1000) -> Result<FullToken, Refusal> {
        guard let ownerKeySPKI else { return .failure(.notEnrolled) }
        guard let key = try? P256.Signing.PublicKey(derRepresentation: ownerKeySPKI) else { return .failure(.badKey) }
        guard let ecdsa = try? P256.Signing.ECDSASignature(derRepresentation: signature),
              key.isValidSignature(ecdsa, for: token) else { return .failure(.badSignature) }
        guard let decoded = try? JSONDecoder().decode(FullToken.self, from: token), decoded.v == 1,
              decoded.mode == "full", (try? decoded.encoded()) == token,
              decoded.nonce.utf8.count >= 16, decoded.nonce.utf8.count <= 64 else { return .failure(.malformed) }
        guard decoded.epoch == epoch else { return .failure(.wrongEpoch) }
        guard decoded.appPID == peerPID else { return .failure(.wrongProcess) }
        // Freshly signed: a token is presented right after the owner's Touch ID.
        guard decoded.issuedAtMs <= nowMs + 60_000, nowMs - decoded.issuedAtMs <= maxAgeMs else {
            return .failure(.stale)
        }
        return .success(decoded)
    }
}
