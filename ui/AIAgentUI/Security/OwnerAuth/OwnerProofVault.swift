import Foundation

/// An ephemeral proof is consumed only by the identical canonical request.
@MainActor final class OwnerProofVault {
    static let capacity = 16
    private struct Entry {
        let method: String; let digest: String; let envelope: OwnerAuthEnvelope; let expiresAt: Date
    }
    private var entries: [Entry] = []
    func deposit(method: String, paramsSHA256: String, envelope: OwnerAuthEnvelope, expiresAt: Date) {
        entries.removeAll { $0.method == method && $0.digest == paramsSHA256 }
        entries.append(Entry(method: method, digest: paramsSHA256, envelope: envelope, expiresAt: expiresAt))
        if entries.count > Self.capacity { entries.removeFirst(entries.count - Self.capacity) }
    }
    func take(method: String, params: [String: AnyCodable], now: Date = Date()) -> OwnerAuthEnvelope? {
        entries.removeAll { $0.expiresAt <= now }
        guard let digest = try? OwnerAuthCanonical.paramsSHA256(params),
              let index = entries.firstIndex(where: { $0.method == method && $0.digest == digest }) else { return nil }
        return entries.remove(at: index).envelope
    }
    func discardAll() { entries.removeAll() }
}
