import Foundation
import CoreFoundation
import CryptoKit

/// Canonical signature bytes only. This does not enroll keys or grant authority.
/// Python twin: contracts/types/owner_auth_canonical.py; shared vectors are the contract.
enum OwnerAuthCanonical {
    static let excludedKeys: Set<String> = ["correlation_id", "owner_auth", "owner_authenticated", "previous_owner_auth"]
    static let maxBytes = 65_536, maxDepth = 8, maxArrayItems = 1_000, maxObjectKeys = 64
    static let maxSafeInteger: Int64 = 9_007_199_254_740_991

    indirect enum Value: Equatable, Sendable {
        case null, bool(Bool), int(Int64), string(String), array([Value]), object([String: Value])
    }
    enum Failure: Error, Equatable {
        case unsupported(String), badKey, intOutOfRange, tooDeep, tooLarge, tooMany
    }

    private static func validKey(_ key: String) -> Bool {
        let bytes = Array(key.utf8)
        guard (1...64).contains(bytes.count), let first = bytes.first,
              (97...122).contains(first) else { return false }
        return bytes.dropFirst().allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 95 }
    }

    static func value(_ any: Any, depth: Int = 0) throws -> Value {
        guard depth <= maxDepth else { throw Failure.tooDeep }
        if let boxed = any as? AnyCodable { return try value(boxed.value, depth: depth) }
        if any is NSNull { return .null }
        if type(of: any) == Bool.self, let boolean = any as? Bool { return .bool(boolean) }
        if let number = any as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return .bool(number.boolValue) }
            guard ["c", "s", "i", "l", "q", "C", "S", "I", "L", "Q"].contains(String(cString: number.objCType)) else {
                throw Failure.unsupported("number")
            }
            guard number.compare(NSNumber(value: maxSafeInteger)) != .orderedDescending,
                  number.compare(NSNumber(value: -maxSafeInteger)) != .orderedAscending else {
                throw Failure.intOutOfRange
            }
            return .int(number.int64Value)
        }
        if let string = any as? String { return .string(string) }
        if let array = any as? [Any] {
            guard array.count <= maxArrayItems else { throw Failure.tooMany }
            return .array(try array.map { try value($0, depth: depth + 1) })
        }
        if let object = any as? [String: Any] {
            guard object.count <= maxObjectKeys else { throw Failure.tooMany }
            var result: [String: Value] = [:]
            for (key, item) in object {
                guard validKey(key) else { throw Failure.badKey }
                result[key] = try value(item, depth: depth + 1)
            }
            return .object(result)
        }
        throw Failure.unsupported("value")
    }

    static func encode(_ value: Value) throws -> Data {
        var bytes: [UInt8] = []
        func put(_ text: String) throws {
            let size = text.utf8.count
            guard size <= maxBytes - bytes.count else { throw Failure.tooLarge }
            bytes.append(contentsOf: text.utf8)
        }
        func string(_ text: String) throws {
            try put("\"")
            for scalar in text.unicodeScalars {
                switch scalar.value {
                case 0x22: try put("\\\"")
                case 0x5c: try put("\\\\")
                case 8: try put("\\b")
                case 12: try put("\\f")
                case 10: try put("\\n")
                case 13: try put("\\r")
                case 9: try put("\\t")
                case 0...31: try put(String(format: "\\u%04x", scalar.value))
                default: try put(String(scalar))
                }
            }
            try put("\"")
        }
        func append(_ item: Value, depth: Int) throws {
            guard depth <= maxDepth else { throw Failure.tooDeep }
            switch item {
            case .null: try put("null")
            case .bool(let flag): try put(flag ? "true" : "false")
            case .int(let number):
                guard number >= -maxSafeInteger, number <= maxSafeInteger else { throw Failure.intOutOfRange }
                try put(String(number))
            case .string(let text): try string(text)
            case .array(let array):
                guard array.count <= maxArrayItems else { throw Failure.tooMany }
                try put("[")
                for (index, child) in array.enumerated() {
                    if index > 0 { try put(",") }
                    try append(child, depth: depth + 1)
                }
                try put("]")
            case .object(let object):
                guard object.count <= maxObjectKeys else { throw Failure.tooMany }
                let keys = object.keys.sorted { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }
                try put("{")
                for (index, key) in keys.enumerated() {
                    guard validKey(key) else { throw Failure.badKey }
                    if index > 0 { try put(",") }
                    try string(key); try put(":")
                    if let child = object[key] { try append(child, depth: depth + 1) }
                }
                try put("}")
            }
        }
        try append(value, depth: 0)
        return Data(bytes)
    }

    static func signedParams(_ params: [String: AnyCodable]) throws -> Value {
        try value(params.filter { !excludedKeys.contains($0.key) })
    }
    static func paramsSHA256(_ params: [String: AnyCodable]) throws -> String {
        SHA256.hash(data: try encode(signedParams(params))).map { String(format: "%02x", $0) }.joined()
    }
    static func payload(method: String, paramsSHA256: String, nonce: String, issuedAtMs: Int64) throws -> Data {
        try encode(.object(["v": .int(1), "method": .string(method), "params_sha256": .string(paramsSHA256),
                            "nonce": .string(nonce), "issued_at_ms": .int(issuedAtMs)]))
    }
    static func keyFingerprint(spkiDER: Data) -> String {
        SHA256.hash(data: spkiDER).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}
