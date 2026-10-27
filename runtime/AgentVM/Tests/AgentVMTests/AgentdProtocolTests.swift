import Foundation
import Testing
@testable import AgentVM

private let fixtureURL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("guest/fixtures/frames.json")

private func fixtures() throws -> [String: Any] {
    try #require(JSONSerialization.jsonObject(with: Data(contentsOf: fixtureURL)) as? [String: Any])
}

@Test
func framesMatchPythonFixtures() throws {
    let frames = try #require(try fixtures()["frames"] as? [[String: Any]])
    #expect(frames.count >= 10)
    for case_ in frames {
        let message = try #require(case_["message"] as? [String: Any])
        let expected = try #require(case_["frame_hex"] as? String)
        let encoded = try AgentdProtocol.encode(message)
        #expect(AgentdProtocol.hex(encoded) == expected, "\(message["type"] ?? "?")")
        var reader = AgentdProtocol.FrameReader()
        let decoded = try reader.feed(try #require(AgentdProtocol.data(hex: expected)))
        #expect(decoded.count == 1)
        #expect(try AgentdProtocol.encode(decoded[0]) == encoded)  // decode → encode is stable
    }
}

@Test
func authMacMatchesPython() throws {
    let vectors = try #require(try fixtures()["auth"] as? [[String: Any]])
    for vector in vectors {
        let secret = try #require(AgentdProtocol.data(hex: vector["secret"] as! String))
        let server = try #require(AgentdProtocol.data(hex: vector["server_nonce"] as! String))
        let client = try #require(AgentdProtocol.data(hex: vector["client_nonce"] as! String))
        let lane = (vector["lane"] as! NSNumber).intValue
        #expect(AgentdProtocol.authMAC(secret: secret, serverNonce: server, clientNonce: client, lane: lane)
                == vector["mac"] as? String)
        #expect(AgentdProtocol.serverProof(secret: secret, serverNonce: server, clientNonce: client, lane: lane)
                == vector["proof"] as? String)
    }
}

@Test
func partialFramesWaitAndOversizedFramesThrow() throws {
    let frame = try AgentdProtocol.encode(["type": "hello", "lane": 1, "client_nonce": "00"])
    var reader = AgentdProtocol.FrameReader()
    #expect(try reader.feed(frame.prefix(3)).isEmpty)
    #expect(try reader.feed(frame.dropFirst(3).prefix(5)).isEmpty)
    #expect(try reader.feed(frame.dropFirst(8)).count == 1)
    var big = AgentdProtocol.FrameReader()
    #expect(throws: AgentdProtocol.ProtocolError.self) {
        _ = try big.feed(Data([0x00, 0x10, 0x00, 0x01]))  // 1 MiB + 1
    }
    #expect(throws: AgentdProtocol.ProtocolError.self) {
        _ = try AgentdProtocol.encode(["type": "out", "data": String(repeating: "x", count: AgentdProtocol.maxFrame)])
    }
}

@Test
func manyFramesInOneReadAllDecode() throws {
    var stream = Data()
    for i in 0..<200 { stream += try AgentdProtocol.encode(["type": "out", "n": i]) }
    var reader = AgentdProtocol.FrameReader()
    let frames = try reader.feed(stream)
    #expect(frames.count == 200)
    #expect((frames[199]["n"] as? NSNumber)?.intValue == 199)
}

@Test
func malformedFramesThrow() {
    for body in ["not json", "[1]", "{\"lane\":1}", "{\"type\":3}"] {
        var reader = AgentdProtocol.FrameReader()
        let bytes = Data(body.utf8)
        let length = UInt32(bytes.count)
        let frame = Data([0, 0, UInt8(length >> 8), UInt8(length & 0xFF)]) + bytes
        #expect(throws: AgentdProtocol.ProtocolError.self) { _ = try reader.feed(frame) }
    }
}

@Test
func integralDoublesEncodeAsIntegers() throws {
    #expect(try AgentdProtocol.encode(["type": "x", "t": 30.0]) == AgentdProtocol.encode(["type": "x", "t": 30]))
    #expect(String(decoding: try AgentdProtocol.canonicalJSON(["b": true, "a": 2.5, "n": NSNull()]), as: UTF8.self)
            == "{\"a\":2.5,\"b\":true,\"n\":null}")
}

@Test
func hexAndConstantTimeHelpers() {
    #expect(AgentdProtocol.data(hex: "00ff10") == Data([0, 255, 16]))
    #expect(AgentdProtocol.data(hex: "0g") == nil && AgentdProtocol.data(hex: "abc") == nil)
    #expect(AgentdProtocol.data(hex: "AB") == nil)  // lowercase only, like agentd
    #expect(AgentdProtocol.constantTimeEquals("abcd", "abcd"))
    #expect(!AgentdProtocol.constantTimeEquals("abcd", "abce") && !AgentdProtocol.constantTimeEquals("ab", "abc"))
    #expect(AgentdProtocol.randomBytes(32).count == 32 && AgentdProtocol.randomBytes(16) != AgentdProtocol.randomBytes(16))
}
