import XCTest
@testable import RoonKit

final class PairingTests: XCTestCase {
    func test_inMemoryPairingPersistence_roundtrips() async {
        let store = InMemoryPairingPersistence()
        await store.storeCoreId("core-123")
        let id = await store.loadCoreId()
        XCTAssertEqual(id, "core-123")
        await store.clear()
        let clearedId = await store.loadCoreId()
        XCTAssertNil(clearedId)
    }
}

final class PairingServiceTests: XCTestCase {
    func test_pair_completes_whenCoreApproves() async throws {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock)
        try await transport.connect()
        let store = InMemoryPairingPersistence()
        let info = ExtensionInfo(
            displayName: "roonkit-test",
            displayVersion: "0.1",
            publisher: "RoonKit Tests",
            email: "roonkit@example.com",
            website: nil,
            extensionId: "com.example.roonkit.test"
        )
        let pairing = PairingService(transport: transport, info: info, persistence: store)

        async let paired = pairing.pair()

        // Server side: respond to /info first
        let infoFrame = await mock.firstSentFrame()
        let infoReqId = try MOOMessage.parse(infoFrame).requestId!
        let infoResp = MOOMessage(verb: .complete, path: "Success", requestId: infoReqId, contentType: "application/json", body: Data(#"{"core_id":"core-abc","display_name":"Test Core"}"#.utf8))
        await mock.deliver(infoResp.encode())

        // Wait for register frame to be sent. Poll allSent() until count >= 2.
        var allSent: [Data] = []
        for _ in 0..<50 {
            allSent = await mock.allSent()
            if allSent.count >= 2 { break }
            try await Task.sleep(nanoseconds: 20_000_000)  // 20ms
        }
        XCTAssertGreaterThanOrEqual(allSent.count, 2, "register frame was not sent")

        let registerFrame = allSent[1]
        let regReqId = try MOOMessage.parse(registerFrame).requestId!

        // Verify the register body has the extension fields
        let regParsed = try MOOMessage.parse(registerFrame)
        let regBody = try JSONSerialization.jsonObject(with: regParsed.body) as! [String: Any]
        XCTAssertEqual(regBody["extension_id"] as? String, "com.example.roonkit.test")
        XCTAssertEqual(regBody["display_name"] as? String, "roonkit-test")

        // Reply with Registered
        let regResp = MOOMessage(verb: .complete, path: "Registered", requestId: regReqId, contentType: "application/json", body: Data(#"{"core_id":"core-abc","display_name":"Test Core","token":"tok-xyz"}"#.utf8))
        await mock.deliver(regResp.encode())

        let core = try await paired
        XCTAssertEqual(core.coreId, "core-abc")
        XCTAssertEqual(core.displayName, "Test Core")

        // PairingService stores Roon's `token` (not core_id) so re-register can skip approval.
        let stored = await store.loadCoreId()
        XCTAssertEqual(stored, "tok-xyz")
    }

    func test_pair_includesSavedToken_whenPresent() async throws {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock)
        try await transport.connect()
        let store = InMemoryPairingPersistence()
        await store.storeCoreId("previously-paired-core")
        let info = ExtensionInfo(
            displayName: "roonkit-test",
            displayVersion: "0.1",
            publisher: "RoonKit Tests",
            email: "roonkit@example.com",
            website: nil,
            extensionId: "com.example.roonkit.test"
        )
        let pairing = PairingService(transport: transport, info: info, persistence: store)

        let pairTask = Task { try await pairing.pair() }
        defer { pairTask.cancel() }

        // Reply to /info immediately
        let infoFrame = await mock.firstSentFrame()
        let infoReqId = try MOOMessage.parse(infoFrame).requestId!
        let infoResp = MOOMessage(verb: .complete, path: "Success", requestId: infoReqId, contentType: "application/json", body: Data(#"{"core_id":"previously-paired-core","display_name":"Test Core"}"#.utf8))
        await mock.deliver(infoResp.encode())

        // Wait for register frame
        var allSent: [Data] = []
        for _ in 0..<50 {
            allSent = await mock.allSent()
            if allSent.count >= 2 { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        let registerFrame = allSent[1]
        let regParsed = try MOOMessage.parse(registerFrame)
        let regBody = try JSONSerialization.jsonObject(with: regParsed.body) as! [String: Any]
        XCTAssertEqual(regBody["token"] as? String, "previously-paired-core")
    }

    // MARK: register waits for the user to Enable the extension

    private let testInfo = ExtensionInfo(
        displayName: "roonkit-test",
        displayVersion: "0.1",
        publisher: "RoonKit Tests",
        email: "roonkit@example.com",
        website: nil,
        extensionId: "com.example.roonkit.test"
    )

    /// Answers /info and returns the register request id once it is sent.
    private func answerInfoAndAwaitRegister(_ mock: MockMOOSocket) async throws -> Int {
        let infoFrame = await mock.firstSentFrame()
        let infoReqId = try MOOMessage.parse(infoFrame).requestId!
        await mock.deliver(MOOMessage(verb: .complete, path: "Success", requestId: infoReqId, contentType: "application/json", body: Data(#"{"core_id":"core-abc","display_name":"Test Core"}"#.utf8)).encode())
        for _ in 0..<100 {
            let sent = await mock.allSent()
            if sent.count >= 2 { return try MOOMessage.parse(sent[1]).requestId! }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("register frame was not sent")
        return -1
    }

    func test_pair_registerReplyAfterDefaultTimeout_stillSucceeds() async throws {
        let mock = MockMOOSocket()
        // Short default so "after the default timeout" takes milliseconds.
        let transport = MOOTransport(socket: mock, requestTimeout: 0.1)
        try await transport.connect()
        let pairing = PairingService(transport: transport, info: testInfo, persistence: InMemoryPairingPersistence())

        async let paired = pairing.pair()
        let regReqId = try await answerInfoAndAwaitRegister(mock)
        // Several default timeouts pass while the user finds Settings -> Extensions.
        try await Task.sleep(nanoseconds: 400_000_000)
        await mock.deliver(MOOMessage(verb: .continue, path: "Registered", requestId: regReqId, contentType: "application/json", body: Data(#"{"core_id":"core-abc","display_name":"Test Core","token":"tok"}"#.utf8)).encode())

        let core = try await paired
        XCTAssertEqual(core.coreId, "core-abc")
    }

    func test_pair_registerEnds_whenTransportCloses() async throws {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock, requestTimeout: 0.1)
        try await transport.connect()
        let pairing = PairingService(transport: transport, info: testInfo, persistence: InMemoryPairingPersistence())

        let pairTask = Task { try await pairing.pair() }
        _ = try await answerInfoAndAwaitRegister(mock)
        await transport.close()
        do {
            _ = try await pairTask.value
            XCTFail("expected throw")
        } catch let e as MOOTransport.TransportError {
            XCTAssertEqual(e, .closed)
        }
    }

    func test_pair_registerEnds_whenSocketEndsCleanly() async throws {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock, requestTimeout: 0.1)
        try await transport.connect()
        let pairing = PairingService(transport: transport, info: testInfo, persistence: InMemoryPairingPersistence())

        let pairTask = Task { try await pairing.pair() }
        _ = try await answerInfoAndAwaitRegister(mock)
        await mock.close()  // inbound stream finishes without an error
        do {
            _ = try await pairTask.value
            XCTFail("expected throw")
        } catch let e as MOOTransport.TransportError {
            XCTAssertEqual(e, .closed)
        }
    }

    func test_pair_registerEnds_whenCancelled() async throws {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock, requestTimeout: 0.1)
        try await transport.connect()
        let pairing = PairingService(transport: transport, info: testInfo, persistence: InMemoryPairingPersistence())

        let pairTask = Task { try await pairing.pair() }
        _ = try await answerInfoAndAwaitRegister(mock)
        pairTask.cancel()
        do {
            _ = try await pairTask.value
            XCTFail("expected throw")
        } catch is CancellationError {}
    }
}
