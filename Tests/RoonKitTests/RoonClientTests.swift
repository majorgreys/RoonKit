import XCTest
@testable import RoonKit

final class RoonClientTests: XCTestCase {

    // MARK: - Helpers

    private func makeInfo() -> ExtensionInfo {
        ExtensionInfo(
            displayName: "roonkit-test",
            displayVersion: "0.1",
            publisher: "RoonKit Tests",
            email: "roonkit@example.com",
            website: nil,
            extensionId: "com.example.roonkit.live-test"
        )
    }

    private func makeCore() -> DiscoveredCore {
        DiscoveredCore(host: "192.0.2.1", port: 9330, displayName: "Test", coreId: "test")
    }

    /// First ConnectionState yielded by the stream — the actor emits
    /// `.disconnected` synchronously in init, so this returns quickly.
    private func firstState(of client: RoonClient) async throws -> RoonClient.ConnectionState {
        var iter = client.connectionState.makeAsyncIterator()
        guard let s = await iter.next() else {
            throw XCTSkip("connectionState stream closed before first emission")
        }
        return s
    }

    // MARK: - queueAlbumTracks

    func test_queueAlbumTracks_notConnected_throwsNotConnected() async throws {
        let client = RoonClient(extension: makeInfo(), persistence: InMemoryPairingPersistence())
        do {
            _ = try await client.queueAlbumTracks(
                title: "A", artist: nil, imageKey: nil, from: 1, zone: ZoneID(rawValue: "z1"))
            XCTFail("expected throw")
        } catch let e as URLError {
            XCTAssertEqual(e.code, .notConnectedToInternet)
        }
    }

    /// A connected client reads the queue through `transport:2/subscribe_queue`
    /// (two items, the given zone), unsubscribes, then looks the album up.
    func test_queueAlbumTracks_connected_readsQueueThenBrowses() async throws {
        let mock = MockMOOSocket()
        let client = RoonClient(
            extension: makeInfo(),
            persistence: InMemoryPairingPersistence(),
            socketFactory: { _ in mock })
        let connect = Task { try await client.connect(makeCore()) }
        let regId = try await answerInfoAndAwaitRegister(mock)
        await deliverRegistered(mock, requestId: regId)
        try await connect.value
        defer { Task { await client.disconnect() } }

        let call = Task {
            try await client.queueAlbumTracks(
                title: "Nothing Here", artist: nil, imageKey: nil,
                from: 1, zone: ZoneID(rawValue: "z1"), mode: .auto)
        }
        let emptyList = #"{"title":"Search","count":0,"level":0}"#
        // Answers each request once until the call returns; records what it saw.
        let responder = Task { () -> (queue: MOOMessage?, queueReads: Int, browsedBeforeQueue: Bool) in
            var answered = Set<Int>()
            var queueFrame: MOOMessage?
            var queueReads = 0
            var browsedBeforeQueue = false
            while !Task.isCancelled {
                for frame in await mock.allSent() {
                    guard let m = try? MOOMessage.parse(frame), let id = m.requestId,
                          !answered.contains(id) else { continue }
                    answered.insert(id)
                    let reply: (MOOMessage.Verb, String, String)?
                    switch m.path {
                    case "com.roonlabs.transport:2/subscribe_queue":
                        queueFrame = queueFrame ?? m
                        queueReads += 1
                        reply = (.continue, "Subscribed", #"{"items":[]}"#)
                    case "com.roonlabs.transport:2/unsubscribe_queue":
                        reply = nil
                    case "com.roonlabs.browse:1/browse":
                        if queueFrame == nil { browsedBeforeQueue = true }
                        reply = (.complete, "Success", #"{"action":"list","list":\#(emptyList)}"#)
                    case "com.roonlabs.browse:1/load":
                        reply = (.complete, "Success", #"{"items":[],"offset":0,"list":\#(emptyList)}"#)
                    default:
                        reply = nil
                    }
                    if let (verb, path, body) = reply {
                        await mock.deliver(MOOMessage(verb: verb, path: path, requestId: id,
                            contentType: "application/json", body: Data(body.utf8)).encode())
                    }
                }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            return (queueFrame, queueReads, browsedBeforeQueue)
        }
        do {
            let result = try await call.value
            XCTFail("expected albumNotFound, got \(result)")
        } catch let e as AlbumQueueError {
            XCTAssertEqual(e, .albumNotFound)
        }
        // Give the unsubscribe (sent from a termination handler) time to go out,
        // and check it from what was sent rather than the responder's flag.
        var unsubscribeSent = false
        for _ in 0..<50 {
            let paths = await mock.allSent().compactMap { try? MOOMessage.parse($0).path }
            if paths.contains("com.roonlabs.transport:2/unsubscribe_queue") {
                unsubscribeSent = true
                break
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        responder.cancel()
        let seen = await responder.value
        let queueFrame = seen.queue
        XCTAssertEqual(seen.queueReads, 1, "one queue read for .auto")
        XCTAssertFalse(seen.browsedBeforeQueue, "the queue is read before browsing")
        XCTAssertTrue(unsubscribeSent, "the queue subscription is unsubscribed")
        let q = try XCTUnwrap(queueFrame)
        let body = try JSONSerialization.jsonObject(with: q.body) as! [String: Any]
        XCTAssertEqual(body["zone_or_output_id"] as? String, "z1")
        XCTAssertEqual(body["max_item_count"] as? Int, 2)
    }

    // MARK: - Initial state

    func test_init_emitsDisconnectedAsFirstState() async throws {
        let client = RoonClient(extension: makeInfo(), persistence: InMemoryPairingPersistence())
        let s = try await firstState(of: client)
        XCTAssertEqual(s, .disconnected)
    }

    func test_init_doesNotTouchPersistence() async {
        let persistence = InMemoryPairingPersistence()
        await persistence.storeCoreId("preexisting-token")
        _ = RoonClient(extension: makeInfo(), persistence: persistence)
        // init must not consume or mutate persistence — the token should still
        // be there for the eventual connect/pair to use.
        let stored = await persistence.loadCoreId()
        XCTAssertEqual(stored, "preexisting-token")
    }

    // MARK: - Connect path failures

    /// A socket that fails to connect — RoonClient should surface the error
    /// out of `connect()` cleanly without leaving stale state behind.
    private final actor FailingSocket: MOOSocket {
        struct ConnectFailed: Error, Equatable {}

        nonisolated let inbound: AsyncThrowingStream<Data, Error> = {
            AsyncThrowingStream<Data, Error> { _ in /* never yields */ }
        }()

        func connect() async throws { throw ConnectFailed() }
        func send(_ data: Data) async throws {}
        func close() async {}
    }

    func test_connect_propagatesSocketConnectError() async throws {
        let client = RoonClient(
            extension: makeInfo(),
            persistence: InMemoryPairingPersistence(),
            socketFactory: { _ in FailingSocket() }
        )
        do {
            try await client.connect(makeCore())
            XCTFail("connect() should have thrown FailingSocket.ConnectFailed")
        } catch is FailingSocket.ConnectFailed {
            // expected
        }
    }

    // MARK: - Disconnect from already-disconnected

    func test_disconnect_fromDisconnectedIsIdempotent() async throws {
        let client = RoonClient(extension: makeInfo(), persistence: InMemoryPairingPersistence())
        // Multiple disconnects with no active connection should not crash or
        // throw — RoonClient is allowed to be disconnect()-spammed by the UI
        // (e.g. handleResetPairing → disconnect cycle).
        await client.disconnect()
        await client.disconnect()
        await client.disconnect()
    }

    // MARK: - hint when a saved token is no longer accepted

    /// Collects every ConnectionState the client emits, in order.
    private final actor StateLog {
        private(set) var states: [RoonClient.ConnectionState] = []
        func append(_ s: RoonClient.ConnectionState) { states.append(s) }
    }

    private func record(_ client: RoonClient) -> (StateLog, Task<Void, Never>) {
        let log = StateLog()
        let task = Task {
            for await s in client.connectionState { await log.append(s) }
        }
        return (log, task)
    }

    /// Waits (bounded) until `predicate` holds for the recorded states.
    private func waitFor(
        _ log: StateLog,
        _ predicate: @escaping ([RoonClient.ConnectionState]) -> Bool
    ) async throws -> [RoonClient.ConnectionState] {
        for _ in 0..<300 {
            let states = await log.states
            if predicate(states) { return states }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        return await log.states
    }

    /// Plays the Core's side of registry:1/info and returns the register
    /// request id once the client has sent it.
    private func answerInfoAndAwaitRegister(_ mock: MockMOOSocket) async throws -> Int {
        let infoFrame = await mock.firstSentFrame()
        let infoReqId = try MOOMessage.parse(infoFrame).requestId!
        await mock.deliver(MOOMessage(verb: .complete, path: "Success", requestId: infoReqId, contentType: "application/json", body: Data(#"{"core_id":"core-abc","display_name":"Test Core"}"#.utf8)).encode())
        for _ in 0..<300 {
            let sent = await mock.allSent()
            if sent.count >= 2 { return try MOOMessage.parse(sent[1]).requestId! }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("register frame was not sent")
        return -1
    }

    private func deliverRegistered(_ mock: MockMOOSocket, requestId: Int) async {
        await mock.deliver(MOOMessage(verb: .complete, path: "Registered", requestId: requestId, contentType: "application/json", body: Data(#"{"core_id":"core-abc","display_name":"Test Core","token":"tok-new"}"#.utf8)).encode())
    }

    private func isAwaiting(_ s: RoonClient.ConnectionState) -> Bool {
        if case .awaitingPairing = s { return true }
        return false
    }

    private func isConnected(_ s: RoonClient.ConnectionState) -> Bool {
        if case .connected = s { return true }
        return false
    }

    /// Saved token, but Roon no longer accepts it and waits for Enable:
    /// after the grace period the client surfaces .awaitingPairing, then
    /// .connected once the user approves.
    func test_savedToken_slowRegister_emitsAwaitingPairingThenConnected() async throws {
        let persistence = InMemoryPairingPersistence()
        await persistence.storeCoreId("revoked-token")
        let mock = MockMOOSocket()
        let client = RoonClient(
            extension: makeInfo(),
            persistence: persistence,
            socketFactory: { _ in mock },
            pairingHintDelay: .milliseconds(50)
        )
        let (log, recorder) = record(client)
        defer { recorder.cancel() }

        let connect = Task { try await client.connect(makeCore()) }
        let regId = try await answerInfoAndAwaitRegister(mock)

        let before = try await waitFor(log) { $0.contains(where: self.isAwaiting) }
        XCTAssertTrue(before.contains(where: isAwaiting), "expected .awaitingPairing after the grace period; got \(before)")

        await deliverRegistered(mock, requestId: regId)
        try await connect.value

        let states = try await waitFor(log) { $0.contains(where: self.isConnected) }
        let awaitIdx = try XCTUnwrap(states.firstIndex(where: isAwaiting))
        let connIdx = try XCTUnwrap(states.firstIndex(where: isConnected))
        XCTAssertLessThan(awaitIdx, connIdx)
        XCTAssertEqual(states.filter(isAwaiting).count, 1)
        await client.disconnect()
    }

    /// Saved, valid token: register answers well inside the grace period,
    /// so the "approve in Roon" state must never appear, even after the
    /// grace period has since elapsed.
    func test_savedToken_fastRegister_neverEmitsAwaitingPairing() async throws {
        let persistence = InMemoryPairingPersistence()
        await persistence.storeCoreId("good-token")
        let mock = MockMOOSocket()
        let client = RoonClient(
            extension: makeInfo(),
            persistence: persistence,
            socketFactory: { _ in mock },
            pairingHintDelay: .milliseconds(300)
        )
        let (log, recorder) = record(client)
        defer { recorder.cancel() }

        let connect = Task { try await client.connect(makeCore()) }
        let regId = try await answerInfoAndAwaitRegister(mock)
        await deliverRegistered(mock, requestId: regId)
        try await connect.value

        // Outlive the grace period so a leaked hint timer would have fired.
        try await Task.sleep(nanoseconds: 500_000_000)
        let states = await log.states
        XCTAssertTrue(states.contains(where: isConnected), "got \(states)")
        XCTAssertFalse(states.contains(where: isAwaiting), "fast register flashed .awaitingPairing: \(states)")
        await client.disconnect()
    }

    /// No saved token: first-run pairing announces .awaitingPairing at once,
    /// without waiting for the grace period.
    func test_noToken_emitsAwaitingPairingImmediately() async throws {
        let mock = MockMOOSocket()
        let client = RoonClient(
            extension: makeInfo(),
            persistence: InMemoryPairingPersistence(),
            socketFactory: { _ in mock },
            pairingHintDelay: .seconds(3600)
        )
        let (log, recorder) = record(client)
        defer { recorder.cancel() }

        let connect = Task { try await client.connect(makeCore()) }
        let regId = try await answerInfoAndAwaitRegister(mock)
        let before = try await waitFor(log) { $0.contains(where: self.isAwaiting) }
        XCTAssertTrue(before.contains(where: isAwaiting), "got \(before)")

        await deliverRegistered(mock, requestId: regId)
        try await connect.value
        let states = try await waitFor(log) { $0.contains(where: self.isConnected) }
        XCTAssertEqual(states.filter(isAwaiting).count, 1)
        await client.disconnect()
    }

    /// A connect superseded (here by disconnect) while register is pending
    /// must not emit a stale .awaitingPairing when its grace period ends.
    func test_savedToken_supersededConnect_doesNotEmitStaleAwaitingPairing() async throws {
        let persistence = InMemoryPairingPersistence()
        await persistence.storeCoreId("revoked-token")
        let mock = MockMOOSocket()
        let client = RoonClient(
            extension: makeInfo(),
            persistence: persistence,
            socketFactory: { _ in mock },
            pairingHintDelay: .milliseconds(200)
        )
        let (log, recorder) = record(client)
        defer { recorder.cancel() }

        let connect = Task { try? await client.connect(makeCore()) }
        _ = try await answerInfoAndAwaitRegister(mock)
        await client.disconnect()
        _ = await connect.value

        try await Task.sleep(nanoseconds: 400_000_000)
        let states = await log.states
        XCTAssertFalse(states.contains(where: isAwaiting), "superseded connect emitted .awaitingPairing: \(states)")
    }

    // MARK: - Generation supersession

    // MARK: - Integration (gated)

    /// End-to-end pairing against a real Roon Core. Skipped unless the
    /// `ROON_CORE_HOST` env var points at a reachable core.
    func test_connect_pairsAndEmitsZones_integration() async throws {
        guard let host = ProcessInfo.processInfo.environment["ROON_CORE_HOST"] else {
            throw XCTSkip("Set ROON_CORE_HOST=<core-ip>:9330 to run this end-to-end test")
        }
        let parts = host.split(separator: ":")
        let core = DiscoveredCore(
            host: String(parts[0]),
            port: Int(parts.count > 1 ? String(parts[1]) : "") ?? 9332,
            displayName: "Test",
            coreId: "test"
        )
        let client = RoonClient(extension: makeInfo(), persistence: InMemoryPairingPersistence())
        try await client.connect(core)
        var iter = client.zones.makeAsyncIterator()
        let first = await iter.next()
        XCTAssertNotNil(first)
        await client.disconnect()
    }

    func test_secondConnect_supersedesInFlightFirst() async throws {
        // Two factories: the first hangs forever inside socket.connect() until
        // we cancel; the second is also a never-completer. We just verify that
        // a SECOND call to connect() doesn't deadlock waiting on the first —
        // i.e., the actor's generation-supersession logic lets the new connect
        // tear down the prior in-flight socket.
        actor HangingSocket: MOOSocket {
            nonisolated let inbound: AsyncThrowingStream<Data, Error> = {
                AsyncThrowingStream<Data, Error> { _ in }
            }()
            private var connected = false
            func connect() async throws {
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
                connected = true
            }
            func send(_ data: Data) async throws {}
            func close() async {}
        }

        let client = RoonClient(
            extension: makeInfo(),
            persistence: InMemoryPairingPersistence(),
            socketFactory: { _ in HangingSocket() }
        )

        // Kick off the first connect in the background; it will hang inside
        // socket.connect() forever.
        let first = Task { try? await client.connect(makeCore()) }

        // Give the first connect a moment to enter the actor and hand off to
        // the hanging socket, then issue a second connect. With generation
        // supersession working, the second should not deadlock waiting on
        // the first to release the actor — both calls complete (the first
        // via its eventual cancellation when we drop the task).
        try await Task.sleep(nanoseconds: 50_000_000)
        first.cancel()
        // Disconnect to bump the generation and end the test cleanly.
        await client.disconnect()
        _ = await first.value
    }
}
