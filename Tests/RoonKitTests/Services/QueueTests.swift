import XCTest
@testable import RoonKit

final class QueueTests: XCTestCase {
    private let zone = ZoneID(rawValue: "z1")

    private func fixture(_ name: String) throws -> Data {
        let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures")!
        return try Data(contentsOf: url)
    }

    private func start() async throws -> (MockMOOSocket, MOOTransport, TransportService) {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock)
        try await transport.connect()
        return (mock, transport, TransportService(transport: transport))
    }

    private func deliver(_ mock: MockMOOSocket, id: Int, path: String, _ body: Data, verb: MOOMessage.Verb = .continue) async {
        await mock.deliver(MOOMessage(verb: verb, path: path, requestId: id, contentType: "application/json", body: body).encode())
    }

    func test_subscribeQueue_sendsExpectedRequest() async throws {
        let (mock, _, svc) = try await start()
        _ = await svc.subscribeQueue(for: zone)
        let parsed = try MOOMessage.parse(await mock.firstSentFrame())
        XCTAssertEqual(parsed.path, "com.roonlabs.transport:2/subscribe_queue")
        let json = try JSONSerialization.jsonObject(with: parsed.body) as! [String: Any]
        XCTAssertEqual(json["zone_or_output_id"] as? String, "z1")
        XCTAssertEqual(json["max_item_count"] as? Int, 100)
        XCTAssertNotNil(json["subscription_key"] as? String)
    }

    func test_subscribeQueue_emitsSnapshot() async throws {
        let (mock, _, svc) = try await start()
        let stream = await svc.subscribeQueue(for: zone)
        let id = try MOOMessage.parse(await mock.firstSentFrame()).requestId!
        await deliver(mock, id: id, path: "Subscribed", try fixture("subscribe_queue_subscribed"))
        var first: [QueueItem]?
        for try await items in stream { first = items; break }
        XCTAssertEqual(first?.count, 3)
        XCTAssertEqual(first?[0].queueItemId, 226365)
        XCTAssertEqual(first?[0].length, 168)
        XCTAssertEqual(first?[0].threeLine?.line3, "Alamo")
    }

    // The Changed fixture is synthetic, in the node-roon-api-transport shape; the
    // shape is confirmed by the live frames in test_subscribeQueue_appliesLiveTrackChange.
    func test_subscribeQueue_appliesChanges() async throws {
        let (mock, _, svc) = try await start()
        let stream = await svc.subscribeQueue(for: zone)
        let id = try MOOMessage.parse(await mock.firstSentFrame()).requestId!
        await deliver(mock, id: id, path: "Subscribed", try fixture("subscribe_queue_subscribed"))
        await deliver(mock, id: id, path: "Changed", try fixture("subscribe_queue_changed"))
        var seen: [[QueueItem]] = []
        for try await items in stream {
            seen.append(items)
            if seen.count == 2 { break }
        }
        XCTAssertEqual(seen[1].map(\.queueItemId), [226366, 226367, 226368])
    }

    // Real frames captured from a live Core (Roon 2.75, 2026-11-21) with
    // a queue-subscription probe. On a track change Roon removes the whole queue and
    // re-inserts it without the track that just finished: played items leave
    // the queue, so queue-mode history must come from the app's session history.
    func test_subscribeQueue_appliesLiveTrackChange() async throws {
        let (mock, _, svc) = try await start()
        let stream = await svc.subscribeQueue(for: zone)
        let id = try MOOMessage.parse(await mock.firstSentFrame()).requestId!
        await deliver(mock, id: id, path: "Subscribed", try fixture("subscribe_queue_live_subscribed"))
        await deliver(mock, id: id, path: "Changed", try fixture("subscribe_queue_live_changed"))
        var seen: [[QueueItem]] = []
        for try await items in stream {
            seen.append(items)
            if seen.count == 2 { break }
        }
        XCTAssertEqual(seen[0].count, 62)
        XCTAssertEqual(seen[1].count, 61)
        XCTAssertEqual(seen[1].first?.queueItemId, 229525)
        XCTAssertEqual(Array(seen[0].dropFirst()).map(\.queueItemId), seen[1].map(\.queueItemId))
    }

    func test_applyQueueUpdate_ignoresOutOfRangeChange() throws {
        let items = [QueueItem(queueItemId: 1), QueueItem(queueItemId: 2)]
        let json = #"{"changes":[{"operation":"remove","index":5,"count":1},{"operation":"insert","index":9,"items":[{"queue_item_id":7}]}]}"#
        let update = try RoonJSON.decoder.decode(QueueUpdate.self, from: Data(json.utf8))
        XCTAssertEqual(applyQueueUpdate(update, to: items), items)
    }

    func test_getQueue_returnsFirstSnapshot_andUnsubscribes() async throws {
        let (mock, _, svc) = try await start()
        let task = Task { try await svc.getQueue(for: zone) }
        let id = try MOOMessage.parse(await mock.firstSentFrame()).requestId!
        await deliver(mock, id: id, path: "Subscribed", try fixture("subscribe_queue_subscribed"))
        let items = try await task.value
        XCTAssertEqual(items.count, 3)
        var paths: [String] = []
        for _ in 0..<50 {
            paths = try await mock.allSent().map { try MOOMessage.parse($0).path }
            if paths.contains("com.roonlabs.transport:2/unsubscribe_queue") { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(paths.contains("com.roonlabs.transport:2/unsubscribe_queue"), "\(paths)")
    }

    func test_getQueue_rejectedSubscriptionThrows() async throws {
        let (mock, _, svc) = try await start()
        let task = Task { try await svc.getQueue(for: zone) }
        let id = try MOOMessage.parse(await mock.firstSentFrame()).requestId!
        await deliver(mock, id: id, path: "InvalidRequest", Data(), verb: .complete)
        do {
            _ = try await task.value
            XCTFail("expected throw")
        } catch MOOTransport.TransportError.completedNonSuccess(let s) {
            XCTAssertEqual(s, "InvalidRequest")
        }
    }

    func test_getQueue_timesOutWhenNoFrame() async throws {
        let (_, _, svc) = try await start()
        do {
            _ = try await svc.getQueue(for: zone, timeout: 0.2)
            XCTFail("expected timeout")
        } catch let e as TransportService.QueueError {
            XCTAssertEqual(e, .timeout)
        }
    }

    // MARK: queueState

    private func queueStateReply(_ body: Data) async throws -> (ZoneQueueState, [String: Any]) {
        let (mock, _, svc) = try await start()
        let task = Task { try await svc.queueState(for: zone) }
        let frame = await mock.firstSentFrame()
        let parsed = try MOOMessage.parse(frame)
        await deliver(mock, id: parsed.requestId!, path: "Subscribed", body)
        let state = try await task.value
        var paths: [String] = []
        for _ in 0..<50 {
            paths = try await mock.allSent().map { try MOOMessage.parse($0).path }
            if paths.contains("com.roonlabs.transport:2/unsubscribe_queue") { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(paths.contains("com.roonlabs.transport:2/unsubscribe_queue"), "\(paths)")
        XCTAssertEqual(paths.filter { $0.hasSuffix("/subscribe_queue") }.count, 1, "\(paths)")
        let json = try JSONSerialization.jsonObject(with: parsed.body) as! [String: Any]
        return (state, json)
    }

    func test_queueState_fromLiveSnapshot() async throws {
        let (state, request) = try await queueStateReply(try fixture("subscribe_queue_live_subscribed"))
        XCTAssertEqual(state, ZoneQueueState(currentQueueItemId: 229524, hasItemsAfterCurrent: true))
        XCTAssertEqual(request["max_item_count"] as? Int, 2)
        XCTAssertEqual(request["zone_or_output_id"] as? String, "z1")
    }

    func test_queueState_singleItem_nothingFollows() async throws {
        let (state, _) = try await queueStateReply(Data(#"{"items":[{"queue_item_id":42}]}"#.utf8))
        XCTAssertEqual(state, ZoneQueueState(currentQueueItemId: 42, hasItemsAfterCurrent: false))
    }

    func test_queueState_empty() async throws {
        let (state, _) = try await queueStateReply(Data(#"{"items":[]}"#.utf8))
        XCTAssertEqual(state, ZoneQueueState(currentQueueItemId: nil, hasItemsAfterCurrent: false))
    }

    private func waitForUnsubscribe(_ mock: MockMOOSocket) async throws {
        var paths: [String] = []
        for _ in 0..<50 {
            paths = try await mock.allSent().map { try MOOMessage.parse($0).path }
            if paths.contains("com.roonlabs.transport:2/unsubscribe_queue") { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(paths.contains("com.roonlabs.transport:2/unsubscribe_queue"), "\(paths)")
    }

    func test_queueState_timesOutWhenNoFrame() async throws {
        let (mock, _, svc) = try await start()
        do {
            _ = try await svc.queueState(for: zone, timeout: 0.2)
            XCTFail("expected timeout")
        } catch let e as TransportService.QueueError {
            XCTAssertEqual(e, .timeout)
        }
        try await waitForUnsubscribe(mock)
    }

    func test_queueState_cancelledBeforeFrame_throws() async throws {
        let (mock, _, svc) = try await start()
        let task = Task { try await svc.queueState(for: zone) }
        _ = await mock.firstSentFrame()
        task.cancel()
        do {
            let state = try await task.value
            XCTFail("expected throw, got \(state)")
        } catch is CancellationError {
        }
        try await waitForUnsubscribe(mock)
    }

    func test_queueState_streamEndsBeforeFrame_throws() async throws {
        let (mock, _, svc) = try await start()
        let task = Task { try await svc.queueState(for: zone) }
        let id = try MOOMessage.parse(await mock.firstSentFrame()).requestId!
        await deliver(mock, id: id, path: "Unsubscribed", Data(), verb: .complete)
        do {
            let state = try await task.value
            XCTFail("expected throw, got \(state)")
        } catch let e as TransportService.QueueError {
            XCTAssertEqual(e, .noSnapshot)
        }
        try await waitForUnsubscribe(mock)
    }

    // MARK: M1: subscription_key unique per subscription

    private func body(_ frame: Data) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: try MOOMessage.parse(frame).body) as! [String: Any]
    }

    func test_subscribeQueue_usesDistinctKeyPerSubscription_andUnsubscribesWithItsOwnKey() async throws {
        let (mock, _, svc) = try await start()
        let a = await svc.subscribeQueue(for: zone)
        let b = await svc.subscribeQueue(for: zone)
        let sent = await mock.allSent()
        XCTAssertEqual(sent.count, 2)
        let keyA = try body(sent[0])["subscription_key"] as? String
        let keyB = try body(sent[1])["subscription_key"] as? String
        XCTAssertNotNil(keyA)
        XCTAssertNotEqual(keyA, keyB, "A late unsubscribe for A must not end B")

        // Ending A sends unsubscribe_queue carrying A's key only.
        let consumer = Task { for try await _ in a {} }
        consumer.cancel()
        var unsub: [String: Any]?
        for _ in 0..<50 {
            if let f = try await mock.allSent().first(where: { try MOOMessage.parse($0).path == "com.roonlabs.transport:2/unsubscribe_queue" }) {
                unsub = try body(f); break
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(unsub?["subscription_key"] as? String, keyA)
        _ = b
    }

    // MARK: an undecodable frame resubscribes (bounded)

    private let subscribePath = "com.roonlabs.transport:2/subscribe_queue"
    private let unsubscribePath = "com.roonlabs.transport:2/unsubscribe_queue"

    /// Sent frames at `path`, waiting until there are at least `count`.
    private func sent(_ mock: MockMOOSocket, path: String, atLeast count: Int) async throws -> [MOOMessage] {
        var found: [MOOMessage] = []
        for _ in 0..<100 {
            found = try await mock.allSent().map { try MOOMessage.parse($0) }.filter { $0.path == path }
            if found.count >= count { return found }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("expected \(count) frame(s) at \(path), saw \(found.count)")
        return found
    }

    private func key(_ msg: MOOMessage) throws -> String? {
        (try JSONSerialization.jsonObject(with: msg.body) as? [String: Any])?["subscription_key"] as? String
    }

    func test_subscribeQueue_undecodableFrame_resubscribesWithFreshKey_andResyncs() async throws {
        let (mock, _, svc) = try await start()
        let stream = await svc.subscribeQueue(for: zone)
        let firstSub = try MOOMessage.parse(await mock.firstSentFrame())
        await deliver(mock, id: firstSub.requestId!, path: "Subscribed", try fixture("subscribe_queue_subscribed"))
        await deliver(mock, id: firstSub.requestId!, path: "Changed", Data(#"{"changes":"oops"}"#.utf8))

        let subs = try await sent(mock, path: subscribePath, atLeast: 2)
        XCTAssertEqual(subs.count, 2)
        XCTAssertNotEqual(try key(subs[1]), try key(subs[0]), "fresh subscription_key")
        let unsubs = try await sent(mock, path: unsubscribePath, atLeast: 1)
        XCTAssertEqual(try key(unsubs[0]), try key(subs[0]), "the old subscription is unsubscribed with its own key")

        // The new subscription's snapshot (the Changed fixture's result) replaces the list.
        await deliver(mock, id: subs[1].requestId!, path: "Subscribed",
                      Data(#"{"items":[{"queue_item_id":9}]}"#.utf8))
        var seen: [[QueueItem]] = []
        for try await items in stream {
            seen.append(items)
            if seen.count == 2 { break }
        }
        XCTAssertEqual(seen[0].count, 3)
        XCTAssertEqual(seen[1].map(\.queueItemId), [9], "re-synced from the fresh snapshot, not drifted")
    }

    func test_subscribeQueue_secondUndecodableFrameWithinCooldown_endsStream() async throws {
        let (mock, _, svc) = try await start()
        let stream = await svc.subscribeQueue(for: zone, resubscribeCooldown: .seconds(30))
        let firstSub = try MOOMessage.parse(await mock.firstSentFrame())
        await deliver(mock, id: firstSub.requestId!, path: "Subscribed", Data("not json".utf8))
        let subs = try await sent(mock, path: subscribePath, atLeast: 2)
        await deliver(mock, id: subs[1].requestId!, path: "Subscribed", Data("not json".utf8))
        do {
            for try await _ in stream {}
            XCTFail("expected the stream to end with an error")
        } catch let e as TransportService.QueueError {
            XCTAssertEqual(e, .undecodableFrames)
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        let all = try await mock.allSent().map { try MOOMessage.parse($0) }.filter { $0.path == subscribePath }
        XCTAssertEqual(all.count, 2, "gave up instead of resubscribing again")
    }

    func test_subscribeQueue_undecodableFrameAfterCooldown_resubscribesAgain() async throws {
        let (mock, _, svc) = try await start()
        let stream = await svc.subscribeQueue(for: zone, resubscribeCooldown: .milliseconds(50))
        let consumer = Task { () -> [[QueueItem]] in
            var seen: [[QueueItem]] = []
            for try await items in stream {
                seen.append(items)
                if seen.count == 1 { break }
            }
            return seen
        }
        let firstSub = try MOOMessage.parse(await mock.firstSentFrame())
        await deliver(mock, id: firstSub.requestId!, path: "Changed", Data("not json".utf8))
        var subs = try await sent(mock, path: subscribePath, atLeast: 2)
        try await Task.sleep(nanoseconds: 100_000_000)   // past the cooldown
        await deliver(mock, id: subs[1].requestId!, path: "Changed", Data("not json".utf8))
        subs = try await sent(mock, path: subscribePath, atLeast: 3)
        XCTAssertEqual(subs.count, 3)
        await deliver(mock, id: subs[2].requestId!, path: "Subscribed", try fixture("subscribe_queue_subscribed"))
        let seen = try await consumer.value
        XCTAssertEqual(seen.first?.count, 3)
    }
}
