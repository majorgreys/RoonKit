import XCTest
@testable import RoonKit

final class WebSocketMOOSocketTests: XCTestCase {

    // MARK: - Local-server unit tests

    func test_connect_send_receive_roundtripsBinaryFrame() async throws {
        let server = try LocalWebSocketEchoServer.start()
        defer { try? server.shutdown() }

        guard let url = URL(string: "ws://127.0.0.1:\(server.port)/api") else {
            XCTFail("couldn't build URL"); return
        }
        let sock = WebSocketMOOSocket(url: url)
        try await sock.connect()

        // A real MOO REQUEST encoded to its wire bytes — keeps the test honest
        // that the encoder + the WebSocket binary frame plumbing co-exist.
        let probe = MOOMessage.request(
            path: "com.roonlabs.registry:1/info",
            requestId: 1,
            contentType: "application/json",
            body: Data("{}".utf8)
        )
        let outgoing = probe.encode()
        try await sock.send(outgoing)

        var iter = sock.inbound.makeAsyncIterator()
        let echoed = try await iter.next()
        XCTAssertEqual(echoed, outgoing, "echo server should return identical bytes")
        await sock.close()
    }

    func test_close_endsInboundStreamCleanly() async throws {
        let server = try LocalWebSocketEchoServer.start()
        defer { try? server.shutdown() }

        guard let url = URL(string: "ws://127.0.0.1:\(server.port)/api") else {
            XCTFail("couldn't build URL"); return
        }
        let sock = WebSocketMOOSocket(url: url)
        try await sock.connect()

        // Spawn a reader; closing the socket should cause the inbound stream
        // to end without throwing.
        let readerDone = Task {
            for try await _ in sock.inbound { /* consume */ }
            return true
        }
        // Give the reader a tick to subscribe before we close.
        try await Task.sleep(nanoseconds: 50_000_000)
        await sock.close()
        let finished = try await readerDone.value
        XCTAssertTrue(finished, "inbound stream should terminate after close()")
    }

    func test_connect_failsAgainstUnreachableHost() async throws {
        // Port 1 with a fake URL — connect should not hang the test.
        // URLSessionWebSocketTask doesn't surface connect failures synchronously,
        // but a send to a bad URL eventually throws.
        guard let url = URL(string: "ws://127.0.0.1:1/never") else {
            XCTFail("couldn't build URL"); return
        }
        let sock = WebSocketMOOSocket(url: url)
        try await sock.connect()  // initiates async; no immediate throw

        // Sending should fail because the connection won't establish.
        // Set a short overall budget so the test can't hang.
        let didFail = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                do {
                    try await sock.send(Data([0x01]))
                    // Even if send queues, the inbound stream will throw soon.
                    var iter = sock.inbound.makeAsyncIterator()
                    _ = try await iter.next()
                    return false
                } catch {
                    return true
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        await sock.close()
        XCTAssertTrue(didFail, "expected the bad-URL connection to surface an error within 3s")
    }

    // MARK: - Integration (gated)

    /// Real Roon Core round-trip. Skipped unless ROON_CORE_HOST is set —
    /// preserved from the original test so coverage isn't lost on dev
    /// machines that have a Core on the LAN.
    func test_connectsToCore_whenHostProvided_integration() async throws {
        guard let host = ProcessInfo.processInfo.environment["ROON_CORE_HOST"] else {
            throw XCTSkip("Set ROON_CORE_HOST=<core-ip>:9330 to run this integration test")
        }
        guard let url = URL(string: "ws://\(host)/api") else {
            XCTFail("invalid ROON_CORE_HOST"); return
        }
        let sock = WebSocketMOOSocket(url: url)
        try await sock.connect()

        let probe = MOOMessage.request(
            path: "com.roonlabs.registry:1/info",
            requestId: 1,
            contentType: "application/json",
            body: Data("{}".utf8)
        )
        try await sock.send(probe.encode())
        var iterator = sock.inbound.makeAsyncIterator()
        let first = try await iterator.next()
        XCTAssertNotNil(first)
        await sock.close()
    }
}
