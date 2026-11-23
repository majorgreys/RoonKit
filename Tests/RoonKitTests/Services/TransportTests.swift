import XCTest
@testable import RoonKit

final class TransportTypesTests: XCTestCase {
    func test_zone_decodes_fromFixture() throws {
        let url = Bundle.module.url(forResource: "zone_sample", withExtension: "json", subdirectory: "Fixtures")!
        let data = try Data(contentsOf: url)
        let zone = try RoonJSON.decoder.decode(Zone.self, from: data)
        XCTAssertEqual(zone.id.rawValue, "z1")
        XCTAssertEqual(zone.displayName, "Office")
        XCTAssertEqual(zone.state, .playing)
        XCTAssertEqual(zone.outputs.first?.id, "o1")
        XCTAssertEqual(zone.outputs.first?.volume?.value, 42)
        XCTAssertEqual(zone.outputs.first?.volume?.isMuted, false)
    }

    func test_zone_decodesQueueFieldsAndSettings() throws {
        let url = Bundle.module.url(forResource: "subscribe_zones_continue", withExtension: "bin", subdirectory: "Fixtures")!
        let msg = try MOOMessage.parse(try Data(contentsOf: url))
        struct Body: Decodable { let zones: [Zone] }
        let body = try RoonJSON.decoder.decode(Body.self, from: msg.body)
        let zone = try XCTUnwrap(body.zones.first)
        XCTAssertEqual(zone.queueItemsRemaining, 12)
        XCTAssertEqual(zone.queueTimeRemaining, 2710)
        XCTAssertEqual(zone.settings?.shuffle, false)
        XCTAssertEqual(zone.settings?.loop, "disabled")
        XCTAssertEqual(zone.settings?.autoRadio, true)
    }

    func test_zone_decodesWithoutQueueFields() throws {
        let url = Bundle.module.url(forResource: "zone_sample", withExtension: "json", subdirectory: "Fixtures")!
        let zone = try RoonJSON.decoder.decode(Zone.self, from: try Data(contentsOf: url))
        XCTAssertNil(zone.queueItemsRemaining)
        XCTAssertNil(zone.queueTimeRemaining)
        XCTAssertNil(zone.settings)
    }
}

final class TransportServiceTests: XCTestCase {
    func test_subscribeZones_emitsParsedZonesOnContinue() async throws {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock)
        try await transport.connect()
        let svc = TransportService(transport: transport)

        let stream = await svc.subscribeZones()

        let firstSent = await mock.firstSentFrame()
        let parsed = try MOOMessage.parse(firstSent)
        XCTAssertEqual(parsed.path, "com.roonlabs.transport:2/subscribe_zones")
        let id = parsed.requestId!

        let payload = #"{"zones":[{"zone_id":"z1","display_name":"Office","state":"playing","is_seek_allowed":true,"is_pause_allowed":true,"is_play_allowed":false,"is_previous_allowed":true,"is_next_allowed":true,"outputs":[]}]}"#
        let frame = MOOMessage(verb: .continue, path: "Subscribed", requestId: id, contentType: "application/json", body: Data(payload.utf8))
        await mock.deliver(frame.encode())

        var received: [[Zone]] = []
        for try await zones in stream {
            received.append(zones)
            if received.count == 1 { break }
        }
        XCTAssertEqual(received.first?.first?.id.rawValue, "z1")
        XCTAssertEqual(received.first?.first?.state, .playing)
    }
}

extension TransportServiceTests {
    func test_subscribeZones_appliesIncrementalDeltas() async throws {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock)
        try await transport.connect()
        let svc = TransportService(transport: transport)

        let stream = await svc.subscribeZones()
        let firstSent = await mock.firstSentFrame()
        let id = try MOOMessage.parse(firstSent).requestId!

        func zone(_ zid: String, state: String = "playing") -> String {
            #"{"zone_id":"\#(zid)","display_name":"\#(zid)","state":"\#(state)","is_seek_allowed":true,"is_pause_allowed":true,"is_play_allowed":true,"is_previous_allowed":true,"is_next_allowed":true,"outputs":[]}"#
        }
        func deliver(_ json: String) async {
            let f = MOOMessage(verb: .continue, path: "Subscribed", requestId: id, contentType: "application/json", body: Data(json.utf8))
            await mock.deliver(f.encode())
        }

        await deliver(#"{"zones":[\#(zone("a"))]}"#)
        await deliver(#"{"zones_added":[\#(zone("b"))]}"#)
        await deliver(#"{"zones_changed":[\#(zone("a", state: "paused"))]}"#)
        await deliver(#"{"zones_removed":["b"]}"#)

        var snapshots: [[Zone]] = []
        for try await zones in stream {
            snapshots.append(zones)
            if snapshots.count == 4 { break }
        }
        XCTAssertEqual(snapshots[0].map(\.id.rawValue), ["a"])
        XCTAssertEqual(Set(snapshots[1].map(\.id.rawValue)), Set(["a", "b"]))
        XCTAssertEqual(snapshots[2].first { $0.id.rawValue == "a" }?.state, .paused)
        XCTAssertEqual(snapshots[3].map(\.id.rawValue), ["a"])
    }

    func test_control_sendsCorrectRequest() async throws {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock)
        try await transport.connect()
        let svc = TransportService(transport: transport)

        let task = Task { try await svc.control(.playPause, in: ZoneID(rawValue: "z1")) }
        defer { task.cancel() }

        let sent = await mock.firstSentFrame()
        let parsed = try MOOMessage.parse(sent)
        XCTAssertEqual(parsed.path, "com.roonlabs.transport:2/control")
        let json = try JSONSerialization.jsonObject(with: parsed.body) as! [String: Any]
        XCTAssertEqual(json["zone_or_output_id"] as? String, "z1")
        XCTAssertEqual(json["control"] as? String, "playpause")

        // Reply with COMPLETE/Success so the call returns and the Task completes naturally
        let resp = MOOMessage(verb: .complete, path: "Success", requestId: parsed.requestId!, contentType: "application/json", body: Data("{}".utf8))
        await mock.deliver(resp.encode())
        try await task.value
    }

    func test_setVolume_sendsCorrectRequest() async throws {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock)
        try await transport.connect()
        let svc = TransportService(transport: transport)

        let task = Task { try await svc.setVolume(35, outputId: "o1") }
        defer { task.cancel() }

        let sent = await mock.firstSentFrame()
        let parsed = try MOOMessage.parse(sent)
        XCTAssertEqual(parsed.path, "com.roonlabs.transport:2/change_volume")
        let json = try JSONSerialization.jsonObject(with: parsed.body) as! [String: Any]
        XCTAssertEqual(json["output_id"] as? String, "o1")
        XCTAssertEqual(json["how"] as? String, "absolute")
        XCTAssertEqual(json["value"] as? Int, 35)

        let resp = MOOMessage(verb: .complete, path: "Success", requestId: parsed.requestId!, contentType: "application/json", body: Data("{}".utf8))
        await mock.deliver(resp.encode())
        try await task.value
    }
}

// MARK: play_from_here: Roon 2.75 acts on it but never replies (2026-11-22)

extension TransportServiceTests {
    private func startPlayFromQueue(window: TimeInterval) async throws -> (MockMOOSocket, MOOTransport, Task<Void, Error>, Int, Date) {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock, requestTimeout: 30)
        try await transport.connect()
        let svc = TransportService(transport: transport, playFromHereReplyWindow: window)
        let start = Date()
        let task = Task { try await svc.playFromQueue(queueItemId: 232758, in: ZoneID(rawValue: "z1")) }
        let parsed = try MOOMessage.parse(await mock.firstSentFrame())
        XCTAssertEqual(parsed.path, "com.roonlabs.transport:2/play_from_here")
        let json = try JSONSerialization.jsonObject(with: parsed.body) as! [String: Any]
        XCTAssertEqual(json["zone_or_output_id"] as? String, "z1")
        XCTAssertEqual(json["queue_item_id"] as? Int, 232758)
        return (mock, transport, task, parsed.requestId!, start)
    }

    func test_playFromQueue_noReply_returnsAfterWindow() async throws {
        let (_, _, task, _, start) = try await startPlayFromQueue(window: 0.1)
        try await task.value
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertGreaterThanOrEqual(elapsed, 0.09)
        XCTAssertLessThan(elapsed, 2, "must not wait for the 30 s request timeout")
    }

    func test_playFromQueue_successReply_returnsAtOnce() async throws {
        let (mock, _, task, id, start) = try await startPlayFromQueue(window: 5)
        await mock.deliver(MOOMessage(verb: .complete, path: "Success", requestId: id, contentType: "application/json", body: Data("{}".utf8)).encode())
        try await task.value
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    func test_playFromQueue_errorReply_throws() async throws {
        let (mock, _, task, id, _) = try await startPlayFromQueue(window: 5)
        await mock.deliver(MOOMessage(verb: .complete, path: "InvalidRequest", requestId: id, contentType: "application/json", body: Data("{}".utf8)).encode())
        do {
            try await task.value
            XCTFail("expected an error")
        } catch let e as MOOTransport.TransportError {
            XCTAssertEqual(e, .completedNonSuccess("InvalidRequest"))
        }
    }

    func test_playFromQueue_lateReplyAfterReturn_isIgnored() async throws {
        let (mock, transport, task, id, _) = try await startPlayFromQueue(window: 0.05)
        try await task.value
        // The reply Roon never sends today, arriving anyway: no crash, no effect.
        await mock.deliver(MOOMessage(verb: .complete, path: "InvalidRequest", requestId: id, contentType: "application/json", body: Data("{}".utf8)).encode())
        // The transport still works and doesn't hand the stale reply to the next request.
        async let next = transport.request(path: "x:1/y", body: Data("{}".utf8), timeout: 2)
        var nextId: Int?
        while nextId == nil {
            let frames = await mock.allSent()
            if frames.count >= 2 { nextId = try MOOMessage.parse(frames[1]).requestId }
            else { try await Task.sleep(nanoseconds: 5_000_000) }
        }
        XCTAssertNotEqual(nextId, id)
        await mock.deliver(MOOMessage(verb: .complete, path: "Success", requestId: nextId, contentType: "application/json", body: Data("{\"ok\":1}".utf8)).encode())
        let body = try await next
        XCTAssertEqual(String(data: body, encoding: .utf8), "{\"ok\":1}")
    }
}
