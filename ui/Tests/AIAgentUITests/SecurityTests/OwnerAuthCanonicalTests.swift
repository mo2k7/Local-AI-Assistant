import Foundation
import CryptoKit
import Testing
@testable import AIAgentApp

@Suite("Owner signature canonical bytes")
struct OwnerAuthCanonicalTests {
    private func fixture() throws -> [String: Any] {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let file = root.appendingPathComponent("tests/fixtures/owner_auth/vectors.json")
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    }
    private func parse(_ text: String) throws -> Any {
        try JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed)
    }
    @Test func vectorsMatch() throws {
        for c in try #require(fixture()["canonical"] as? [[String: String]]) {
            let data = try OwnerAuthCanonical.encode(OwnerAuthCanonical.value(parse(c["input_json"]!)))
            #expect(data.map { String(format: "%02x", $0) }.joined() == c["canonical_utf8_hex"])
            #expect(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == c["sha256"])
        }
    }
    @Test func rejectedVectorsFail() throws {
        for c in try #require(fixture()["rejected"] as? [[String: String]]) {
            var rejected = false
            do { _ = try OwnerAuthCanonical.encode(OwnerAuthCanonical.value(parse(c["input_json"]!))) }
            catch { rejected = true }
            #expect(rejected, "Rejected vector: \(c["name"]!)")
        }
    }
    @Test func paramsDigestDropsExcludedKeys() throws {
        #expect(OwnerAuthCanonical.excludedKeys == ["correlation_id", "owner_auth", "owner_authenticated", "previous_owner_auth"])
        for c in try #require(fixture()["params"] as? [[String: String]]) {
            let params = try #require(parse(c["params_json"]!) as? [String: Any]).mapValues { AnyCodable($0) }
            #expect(try OwnerAuthCanonical.paramsSHA256(params) == c["params_sha256"])
        }
    }
    @Test func nsNumberBoolStaysBool() throws {
        #expect(try OwnerAuthCanonical.value(parse("true")) == .bool(true))
        #expect(try OwnerAuthCanonical.value(parse("1")) == .int(1))
        #expect(throws: OwnerAuthCanonical.Failure.self) { try OwnerAuthCanonical.value(parse("1.0")) }
        #expect(throws: OwnerAuthCanonical.Failure.self) { try OwnerAuthCanonical.encode(.int(Int64.max)) }
        #expect(throws: OwnerAuthCanonical.Failure.self) { try OwnerAuthCanonical.encode(.string(String(repeating: "x", count: 65_537))) }
        #expect(try OwnerAuthCanonical.encode(.string("Café")) != OwnerAuthCanonical.encode(.string("Cafe\u{301}")))
    }
    @Test func payloadVectorsMatch() throws {
        for c in try #require(fixture()["payloads"] as? [[String: Any]]) {
            let params = try #require(parse(c["params_json"] as! String) as? [String: Any]).mapValues { AnyCodable($0) }
            let digest = try OwnerAuthCanonical.paramsSHA256(params)
            let result = try OwnerAuthCanonical.payload(method: c["method"] as! String, paramsSHA256: digest,
                nonce: c["nonce"] as! String, issuedAtMs: (c["issued_at_ms"] as! NSNumber).int64Value)
            #expect(String(decoding: result, as: UTF8.self) == c["payload_utf8"] as! String)
        }
    }
    @Test func signatureVectorsVerify() throws {
        let v = try fixture()
        let signatures = try #require(v["signatures"] as? [String: Any])
        let publicKey = try P256.Signing.PublicKey(derRepresentation: Data(base64Encoded: signatures["public_key_spki_b64"] as! String)!)
        #expect(OwnerAuthCanonical.keyFingerprint(spkiDER: publicKey.derRepresentation) == signatures["key_fp"] as! String)
        let payloads = try #require(v["payloads"] as? [[String: Any]])
        for c in signatures["cases"] as! [[String: Any]] {
            let payload = try #require(payloads.first { $0["name"] as! String == c["payload_name"] as! String })
            var data = Data((payload["payload_utf8"] as! String).utf8)
            if c["tamper_payload"] as? Bool == true { data.append(33) }
            let valid = (try? P256.Signing.ECDSASignature(derRepresentation: Data(base64Encoded: c["sig_der_b64"] as! String)!))
                .map { publicKey.isValidSignature($0, for: data) } ?? false
            #expect(valid == c["valid"] as! Bool)
        }
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["AIAGENT_UI_RECORD_OWNER_AUTH_VECTORS"] == "1"))
    func recordSwiftSignature() throws {
        let v = try fixture()
        let signatures = try #require(v["signatures"] as? [String: Any])
        let scalar = try #require(signatures["private_scalar_hex"] as? String)
        let bytes = stride(from: 0, to: scalar.count, by: 2).map { offset -> UInt8 in
            let start = scalar.index(scalar.startIndex, offsetBy: offset)
            return UInt8(scalar[start..<scalar.index(start, offsetBy: 2)], radix: 16)!
        }
        let key = try P256.Signing.PrivateKey(rawRepresentation: Data(bytes))
        let payloads = try #require(v["payloads"] as? [[String: Any]])
        let payload = try #require(payloads.first { $0["name"] as? String == "guard_once" })
        let data = Data((payload["payload_utf8"] as! String).utf8)
        print("SWIFT_TEST_SIGNATURE=" + (try key.signature(for: data)).derRepresentation.base64EncodedString())
    }

}
