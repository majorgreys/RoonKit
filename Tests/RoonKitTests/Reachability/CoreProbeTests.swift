import XCTest
@testable import RoonKit

/// Socket whose `send` parks until `close()` (like URLSession's WebSocket send
/// to a black-holed address) and ignores task cancellation while parked.
private actor BlockedSendSocket: MOOSocket {
    nonisolated let inbound: AsyncThrowingStream<Data, Error>
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    private var sendWaiter: CheckedContinuation<Void, Error>?
    private var closed = false

    init() {
        (inbound, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
    }

    func connect() async throws {}

    func send(_ data: Data) async throws {
        if closed { throw URLError(.cancelled) }
        try await withCheckedThrowingContinuation { sendWaiter = $0 }
    }

    func close() async {
        closed = true
        sendWaiter?.resume(throwing: URLError(.cancelled))
        sendWaiter = nil
        continuation.finish()
    }
}

/// Socket that takes `connectDelay` to connect, then accepts sends but never replies.
private actor SlowConnectSilentSocket: MOOSocket {
    nonisolated let inbound: AsyncThrowingStream<Data, Error>
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    private let connectDelay: TimeInterval

    init(connectDelay: TimeInterval) {
        self.connectDelay = connectDelay
        (inbound, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
    }

    func connect() async throws {
        try await Task.sleep(nanoseconds: UInt64(connectDelay * 1_000_000_000))
    }

    func send(_ data: Data) async throws {}

    func close() async { continuation.finish() }
}

final class CoreProbeTests: XCTestCase {
    private let core = DiscoveredCore(host: "192.0.2.1", port: 9330, displayName: "Core", coreId: "configured")

    private func probe(
        reply: String?, expected: String?, timeout: TimeInterval = 2.0
    ) async throws -> ProbeResult {
        let mock = MockMOOSocket()
        let scripter = MOOScripter(socket: mock)
        var script: Task<Void, Error>?
        if let reply {
            script = Task {
                try await scripter.run([.reply(path: "\(RoonService.registry)/info", with: Data(reply.utf8))])
            }
        }
        let sut = LiveCoreProbe(timeout: timeout, socketFactory: { _ in mock })
        let result = await sut.probe(core, expectedCoreId: expected)
        try await script?.value
        return result
    }

    func testInfoReplyMatchingCoreIdIsReachable() async throws {
        let r = try await probe(reply: #"{"core_id":"abc","display_name":"Core"}"#, expected: "abc")
        XCTAssertEqual(r, .reachable(coreId: "abc"))
    }

    func testWrongCoreIdIsAway() async throws {
        let r = try await probe(reply: #"{"core_id":"xyz","display_name":"other"}"#, expected: "abc")
        XCTAssertEqual(r, .wrongCore(coreId: "xyz"))
    }

    func testNoStoredCoreIdAcceptsAnyCore() async throws {
        let r = try await probe(reply: #"{"core_id":"xyz","display_name":"other"}"#, expected: nil)
        XCTAssertEqual(r, .reachable(coreId: "xyz"))
    }

    func testMalformedReplyIsUnreachable() async throws {
        let r = try await probe(reply: #"{"nope":1}"#, expected: "abc")
        XCTAssertEqual(r, .unreachable)
    }

    func testNoReplyWithinTimeoutIsUnreachable() async throws {
        let start = Date()
        let r = try await probe(reply: nil, expected: "abc", timeout: 0.2)
        XCTAssertEqual(r, .unreachable)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5)
    }

    /// Covers a send that blocks in the socket layer: the probe must still return
    /// on budget by closing the transport, not wait for TCP to give up.
    func testBlockedSendReturnsUnreachableWithinBudget() async {
        let start = Date()
        let sut = LiveCoreProbe(timeout: 0.3, socketFactory: { _ in BlockedSendSocket() })
        let r = await sut.probe(core, expectedCoreId: "abc")
        XCTAssertEqual(r, .unreachable)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.8)
    }

    /// Slow connect eats half the budget, so the hard cap (0.3s) fires well before
    /// the request's own timeout (0.15 + 0.3s); the cap must win and unwind cleanly.
    func testHardCapWinsOverRequestTimeout() async {
        let start = Date()
        let sut = LiveCoreProbe(timeout: 0.3, socketFactory: { _ in SlowConnectSilentSocket(connectDelay: 0.15) })
        let r = await sut.probe(core, expectedCoreId: "abc")
        XCTAssertEqual(r, .unreachable)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.45)
    }

    func testClassifyNotConnectedIsDenied() {
        XCTAssertEqual(LiveCoreProbe.classify(URLError(.notConnectedToInternet)), .localNetworkDenied)
        XCTAssertEqual(LiveCoreProbe.classify(URLError(.timedOut)), .unreachable)
        XCTAssertEqual(LiveCoreProbe.classify(URLError(.cannotConnectToHost)), .unreachable)
    }
}
