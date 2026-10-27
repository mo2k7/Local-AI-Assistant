import CryptoKit
import Foundation

/// The agentd wire protocol; the Swift mirror of runtime/AgentVM/guest/agentd_protocol.py.
/// Both are checked against guest/fixtures/frames.json byte for byte.
///
/// Frame: a 4-byte big-endian length, then canonical JSON (compact, keys sorted by code
/// point, integral floats as integers, Python's string escapes). Handshake per lane:
/// hello → challenge → auth → ready, with HMAC-SHA256 proofs both ways.
public enum AgentdProtocol {
    public static let maxFrame = 1 << 20
    public static let maxOutChunk = 64 * 1024
    public static let nonceBytes = 16
    public static let secretBytes = 32
    public static let lanePortBase: UInt32 = 10_000

    public enum ProtocolError: Error, Equatable, CustomStringConvertible {
        case frameTooLarge(Int)
        case malformed(String)

        public var description: String {
            switch self {
            case .frameTooLarge(let n): return "agentd frame of \(n) bytes is too large"
            case .malformed(let why): return "malformed agentd frame: \(why)"
            }
        }
    }

    // MARK: Frames

    public static func encode(_ message: [String: Any]) throws -> Data {
        var body: [UInt8] = []
        try writeJSON(message, into: &body)
        guard body.count <= maxFrame else { throw ProtocolError.frameTooLarge(body.count) }
        var frame = Data(capacity: body.count + 4)
        let length = UInt32(body.count)
        frame.append(contentsOf: [UInt8(length >> 24), UInt8((length >> 16) & 0xFF),
                                  UInt8((length >> 8) & 0xFF), UInt8(length & 0xFF)])
        frame.append(contentsOf: body)
        return frame
    }

    /// Accumulates bytes and returns every complete frame; a partial frame waits.
    public struct FrameReader {
        private var buffer: [UInt8] = []
        private var start = 0

        public init() {}

        public mutating func feed(_ data: Data) throws -> [[String: Any]] {
            buffer.append(contentsOf: data)
            var frames: [[String: Any]] = []
            while buffer.count - start >= 4 {
                let length = Int(buffer[start]) << 24 | Int(buffer[start + 1]) << 16
                    | Int(buffer[start + 2]) << 8 | Int(buffer[start + 3])
                guard length <= maxFrame else { throw ProtocolError.frameTooLarge(length) }
                guard buffer.count - start >= 4 + length else { break }
                let body = Data(buffer[(start + 4)..<(start + 4 + length)])
                start += 4 + length
                frames.append(try decodeBody(body))
            }
            if start > 65_536 || start == buffer.count {
                buffer.removeFirst(start)
                start = 0
            }
            return frames
        }
    }

    public static func decodeBody(_ body: Data) throws -> [String: Any] {
        guard let object = try? JSONSerialization.jsonObject(with: body),
              let message = object as? [String: Any], message["type"] is String else {
            throw ProtocolError.malformed("a frame must be an object with a string type")
        }
        return message
    }

    // MARK: Canonical JSON (agentd_protocol.encode)

    public static func canonicalJSON(_ value: Any) throws -> Data {
        var out: [UInt8] = []
        try writeJSON(value, into: &out)
        return Data(out)
    }

    static func writeJSON(_ value: Any, into out: inout [UInt8]) throws {
        switch value {
        case is NSNull:
            out += Array("null".utf8)
        case let string as String:
            writeString(string, into: &out)
        case let number as NSNumber:
            out += Array(try numberText(number).utf8)
        case let array as [Any]:
            out.append(UInt8(ascii: "["))
            for (i, element) in array.enumerated() {
                if i > 0 { out.append(UInt8(ascii: ",")) }
                try writeJSON(element, into: &out)
            }
            out.append(UInt8(ascii: "]"))
        case let object as [String: Any]:
            out.append(UInt8(ascii: "{"))
            let keys = object.keys.sorted { $0.unicodeScalars.lexicographicallyPrecedes($1.unicodeScalars) }
            for (i, key) in keys.enumerated() {
                if i > 0 { out.append(UInt8(ascii: ",")) }
                writeString(key, into: &out)
                out.append(UInt8(ascii: ":"))
                try writeJSON(object[key]!, into: &out)
            }
            out.append(UInt8(ascii: "}"))
        default:
            throw ProtocolError.malformed("unsupported JSON value \(type(of: value))")
        }
    }

    private static func numberText(_ number: NSNumber) throws -> String {
        if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "true" : "false" }
        let kind = String(cString: number.objCType)
        guard kind == "d" || kind == "f" else { return number.stringValue }
        let value = number.doubleValue
        guard value.isFinite else { throw ProtocolError.malformed("non-finite number") }
        if value == value.rounded(), abs(value) < 9_007_199_254_740_992 { return String(Int64(value)) }
        return "\(value)"
    }

    private static func writeString(_ string: String, into out: inout [UInt8]) {
        out.append(UInt8(ascii: "\""))
        for scalar in string.unicodeScalars {
            switch scalar.value {
            case 0x22: out += [0x5C, 0x22]
            case 0x5C: out += [0x5C, 0x5C]
            case 0x0A: out += [0x5C, UInt8(ascii: "n")]
            case 0x0D: out += [0x5C, UInt8(ascii: "r")]
            case 0x09: out += [0x5C, UInt8(ascii: "t")]
            case 0x08: out += [0x5C, UInt8(ascii: "b")]
            case 0x0C: out += [0x5C, UInt8(ascii: "f")]
            case 0..<0x20: out += Array(String(format: "\\u%04x", scalar.value).utf8)
            default: out += Array(String(scalar).utf8)
            }
        }
        out.append(UInt8(ascii: "\""))
    }

    // MARK: Authentication

    public static func authMAC(secret: Data, serverNonce: Data, clientNonce: Data, lane: Int) -> String {
        mac(secret, Data("agentd-v1|".utf8) + serverNonce + clientNonce + laneBytes(lane))
    }

    public static func serverProof(secret: Data, serverNonce: Data, clientNonce: Data, lane: Int) -> String {
        mac(secret, Data("agentd-v1-server|".utf8) + clientNonce + serverNonce + laneBytes(lane))
    }

    /// core.mac_bridge.argv_digest / agentd_protocol.argv_digest: length-prefixed UTF-8.
    public static func argvDigest(_ argv: [String]) -> String {
        var hasher = SHA256()
        for token in argv {
            let data = Data(token.utf8)
            let count = UInt32(data.count)
            hasher.update(data: Data([UInt8(count >> 24), UInt8((count >> 16) & 0xFF),
                                      UInt8((count >> 8) & 0xFF), UInt8(count & 0xFF)]))
            hasher.update(data: data)
        }
        return hex(hasher.finalize())
    }

    /// agentd's signature over the run a `mac` call came from.
    public static func bridgeStamp(secret: Data, runId: String, digest: String, ticketId: String) -> String {
        mac(secret, Data("agentd-bridge|".utf8) + Data([runId, digest, ticketId].joined(separator: "|").utf8))
    }

    /// agentd's signature over a `mac port` tunnel: the run and the Mac port it may reach.
    public static func serviceStamp(secret: Data, runId: String, port: Int) -> String {
        mac(secret, Data("agentd-service|".utf8) + Data("\(runId)|\(port)".utf8))
    }

    static func laneBytes(_ lane: Int) -> Data {
        let value = UInt32(truncatingIfNeeded: lane)
        return Data([UInt8(value >> 24), UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF),
                     UInt8(value & 0xFF)])
    }

    static func mac(_ secret: Data, _ message: Data) -> String {
        hex(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: secret)))
    }

    public static func hex<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    public static func data(hex: String) -> Data? {
        guard hex.count % 2 == 0, hex.allSatisfy({ $0.isHexDigit && ($0.isNumber || $0.isLowercase) }) else {
            return nil
        }
        var data = Data(capacity: hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        return data
    }

    /// Equal-length comparison that doesn't stop at the first difference.
    public static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<x.count { diff |= x[i] ^ y[i] }
        return diff == 0
    }

    public static func randomBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed")
        return Data(bytes)
    }
}
