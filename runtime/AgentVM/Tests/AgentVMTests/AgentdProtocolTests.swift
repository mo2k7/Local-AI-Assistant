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

@Test
func bridgeStampsMatchPython() throws {
    let vectors = try #require(try fixtures()["bridge"] as? [[String: Any]])
    #expect(vectors.count == 2)
    for vector in vectors {
        let secret = try #require(AgentdProtocol.data(hex: vector["secret"] as! String))
        let argv = vector["argv"] as! [String]
        #expect(AgentdProtocol.argvDigest(argv) == vector["digest"] as? String)
        #expect(AgentdProtocol.bridgeStamp(secret: secret, runId: vector["run_id"] as! String,
                                           digest: vector["digest"] as! String,
                                           ticketId: vector["ticket_id"] as! String) == vector["stamp"] as? String)
    }
}

@Test
func bridgeRequestsNeedAgentdsStamp() throws {
    let secret = AgentdProtocol.randomBytes(32)
    let ticket: [String: Any] = ["ticket_id": "t1", "argv_digest": AgentdProtocol.argvDigest(["notify", "hi"])]
    func frame(stamp: String, runId: String = "run-1", argv: [String] = ["notify", "hi"]) -> [String: Any] {
        ["type": "mac", "run_id": runId, "argv": argv, "ticket": ticket, "stdin": "", "mac": stamp]
    }
    let good = AgentdProtocol.bridgeStamp(secret: secret, runId: "run-1",
                                          digest: AgentdProtocol.argvDigest(["notify", "hi"]), ticketId: "t1")
    #expect(BridgeRelay.verify(frame(stamp: good), secret: secret)?.runId == "run-1")
    var withCwd = frame(stamp: good)
    withCwd["cwd"] = "/Users/o/proj"
    #expect(BridgeRelay.verify(withCwd, secret: secret)?.cwd == "/Users/o/proj")
    withCwd["cwd"] = "relative"
    #expect(BridgeRelay.verify(withCwd, secret: secret)?.cwd == nil)  // only an absolute path
    #expect(BridgeRelay.verify(frame(stamp: good, runId: "run-2"), secret: secret) == nil)  // another run
    #expect(BridgeRelay.verify(frame(stamp: good, argv: ["notify", "other"]), secret: secret) == nil)
    #expect(BridgeRelay.verify(frame(stamp: String(repeating: "0", count: 64)), secret: secret) == nil)
    #expect(BridgeRelay.verify(frame(stamp: good), secret: Data()) == nil)  // no secret yet
}

@Test
func bridgeRepliesPutTheForwardFirst() throws {
    let reply = BridgeReply(stderr: Data("note\n".utf8), code: 0, forwardPort: 5432)
    let frames = BridgeRelay.frames(for: reply)
    #expect(frames.map { $0["type"] as? String } == ["forward", "out", "exit"])
    #expect((frames[0]["port"] as? Int) == 5432)
    #expect(BridgeRelay.frames(for: .refused("no")).map { $0["type"] as? String } == ["out", "exit"])
}

@Test
func serviceTunnelsReachOnlyWhatTheirRunOpened() throws {
    // A real loopback service and a socketpair standing in for the vsock stream.
    let server = socket(AF_INET, SOCK_STREAM, 0)
    defer { close(server) }
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(server, $0, length) }
    }
    listen(server, 4)
    _ = withUnsafeMutablePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(server, $0, &length) }
    }
    let port = Int(UInt16(bigEndian: address.sin_port))
    let echo = Thread {
        let client = accept(server, nil, nil)
        var buffer = [UInt8](repeating: 0, count: 16)
        let n = read(client, &buffer, 16)
        if n > 0 { _ = write(client, Array("pong:".utf8) + buffer[0..<n], 5 + n) }
        close(client)
    }
    echo.start()

    let secret = AgentdProtocol.randomBytes(32)
    func tunnel(_ relay: ServiceRelay, runId: String, port: Int, stamp: String? = nil) throws -> String {
        var pair: [Int32] = [0, 0]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        let mac = stamp ?? AgentdProtocol.serviceStamp(secret: secret, runId: runId, port: port)
        let frame = try AgentdProtocol.encode(["type": "svc", "run_id": runId, "port": port, "mac": mac])
        _ = frame.withUnsafeBytes { write(pair[0], $0.baseAddress, $0.count) }
        _ = write(pair[0], "ping", 4)
        let worker = Thread { relay.serve(guest: pair[1]); close(pair[1]) }
        worker.start()
        var out = [UInt8]()
        var buffer = [UInt8](repeating: 0, count: 64)
        while true {
            let n = read(pair[0], &buffer, 64)
            guard n > 0 else { break }
            out += buffer[0..<n]
        }
        close(pair[0])
        return String(decoding: out, as: UTF8.self)
    }

    let relay = ServiceRelay()
    relay.setSecret(secret)
    #expect(try tunnel(relay, runId: "r1", port: port) == "")  // nothing opened yet
    #expect(!relay.allow(runId: "r1", port: port))  // the run hasn't started (or has ended)
    relay.begin(runId: "r1")
    #expect(relay.allow(runId: "r1", port: port))
    #expect(try tunnel(relay, runId: "r2", port: port) == "")  // another run
    #expect(try tunnel(relay, runId: "r1", port: port, stamp: String(repeating: "0", count: 64)) == "")  // forged
    #expect(try tunnel(relay, runId: "r1", port: port) == "pong:ping")
    relay.close(runId: "r1")
    #expect(!relay.isAllowed(runId: "r1", port: port))
    #expect(try tunnel(relay, runId: "r1", port: port) == "")
    #expect(!relay.allow(runId: "r1", port: port))  // a late grant after the run ended
}

@Test
func serviceStampsMatchPython() throws {
    let vectors = try #require(try fixtures()["service"] as? [[String: Any]])
    #expect(vectors.count == 2)
    for vector in vectors {
        let secret = try #require(AgentdProtocol.data(hex: vector["secret"] as! String))
        #expect(AgentdProtocol.serviceStamp(secret: secret, runId: vector["run_id"] as! String,
                                            port: (vector["port"] as! NSNumber).intValue) == vector["stamp"] as? String)
    }
}

@Test
func governorLimitSetsLanesAndMemory() {
    #expect(GovernorMapping.lanes(limit: 6, laneCount: 4) == 4)  // the baseline: every lane
    #expect(GovernorMapping.lanes(limit: 3, laneCount: 4) == 3)  // halved on memory pressure
    #expect(GovernorMapping.lanes(limit: 2.5, laneCount: 4) == 2)
    #expect(GovernorMapping.lanes(limit: 0.5, laneCount: 4) == 1)  // never none
    #expect(GovernorMapping.lanes(limit: .nan, laneCount: 4) == 1)
    let gib: UInt64 = 1 << 30
    #expect(GovernorMapping.memory(limit: 6, laneCount: 4, configured: 4 * gib) == 4 * gib)
    #expect(GovernorMapping.memory(limit: 2, laneCount: 4, configured: 4 * gib) == 2 * gib)
    #expect(GovernorMapping.memory(limit: 1, laneCount: 4, configured: 2 * gib) == gib)  // the floor
    #expect(GovernorMapping.memory(limit: 3, laneCount: 4, configured: 3 * gib) % (1 << 20) == 0)
}

@Test
func lanePoolHoldsBackPastTheLimit() async {
    let pool = LanePool()
    await pool.reset(count: 4)
    await pool.setLimit(2)
    let a = await pool.acquire(), b = await pool.acquire()
    var running = await pool.running
    #expect(a != b && running == 2)
    let third = Task { await pool.acquire() }
    try? await Task.sleep(nanoseconds: 50_000_000)
    running = await pool.running
    #expect(running == 2)  // waits: only two at once
    await pool.release(a)
    let c = await third.value
    running = await pool.running
    #expect(running == 2 && c != b)
    await pool.setLimit(4)
    let d = await pool.acquire()
    running = await pool.running
    #expect(running == 3 && ![b, c].contains(d))
}
