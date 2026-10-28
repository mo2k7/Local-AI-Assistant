//
//  WireID.swift
//  AIAgentUI
//
//  Backend ids ↔ the app's UUIDs (Phase 2 receipts). The backend mints every id; the app
//  only maps it, so `TaskReceipt.id` alone names the task on the wire.
//

import Foundation

enum WireID {
    /// `task-<32 hex>`, `op-<32 hex>`, `problem-<32 hex>`, `shell-<uuid>`, `approval-<uuid>`.
    static func uuid(_ wire: String, prefix: String) -> UUID? {
        guard wire.hasPrefix(prefix) else { return nil }
        let body = String(wire.dropFirst(prefix.count))
        if body.count == 36 { return UUID(uuidString: body) }
        guard body.count == 32, body.allSatisfy(\.isHexDigit) else { return nil }
        let c = Array(body)
        let dashed = String(c[0..<8]) + "-" + String(c[8..<12]) + "-" + String(c[12..<16]) + "-"
            + String(c[16..<20]) + "-" + String(c[20..<32])
        return UUID(uuidString: dashed)
    }

    /// The 32-hex wire form back from a UUID (`task-`, `op-`, `problem-`): lower-case, no dashes.
    static func hex(_ uuid: UUID, prefix: String) -> String {
        prefix + uuid.uuidString.lowercased().replacingOccurrences(of: "-", with: "")
    }
}
