import XCTest
@testable import RoonKit

/// Answers every REQUEST from inside `send`, i.e. before `send` returns to the
/// caller, like a fast Core on a loopback link.
private final class ReplyInsideSendSocket: MOOSocket, @unchecked Sendable {
    let inbound: AsyncThrowingStream<Data, Error>
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation

    init() {
        (inbound, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
    }

    func connect() async throws {}

    func send(_ data: Data) async throws {
        let req = try MOOMessage.parse(data)
        let reply = MOOMessage(verb: .complete, path: "Success", requestId: req.requestId, contentType: "application/json", body: Data("{}".utf8))
        continuation.yield(reply.encode())
        // Let the transport's inbound task process the reply before we return.
        try await Task.sleep(nanoseconds: 50_000_000)
    }

    func close() async { continuation.finish() }
}

final class MOOTransportTests: XCTestCase {
    func test_request_keepsReplyDeliveredBeforeSendReturns() async throws {
        let transport = MOOTransport(socket: ReplyInsideSendSocket())
        try await transport.connect()
        let start = Date()
        let body = try await transport.request(path: "com.roonlabs.transport:2/control", body: Data("{}".utf8), timeout: 2)
        XCTAssertEqual(body, Data("{}".utf8))
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.0)
        await transport.close()
    }

    func test_request_completesWithMatchingResponse() async throws {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock)
        try await transport.connect()

        async let result = transport.request(path: "com.roonlabs.transport:2/control", body: Data("{}".utf8))

        // Wait until the transport has sent its REQUEST so we know the request_id
        let sent = await mock.firstSentFrame()
        let parsed = try MOOMessage.parse(sent)
        let reqId = parsed.requestId!

        // Deliver a COMPLETE/Success
        let response = MOOMessage(verb: .complete, path: "Success", requestId: reqId, contentType: "application/json", body: Data("{}".utf8))
        await mock.deliver(response.encode())

        let body = try await result
        XCTAssertEqual(body, Data("{}".utf8))
    }

    func test_request_throwsOnNonSuccessComplete() async throws {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock)
        try await transport.connect()

        async let result = transport.request(path: "com.roonlabs.transport:2/control", body: Data("{}".utf8))
        let sent = await mock.firstSentFrame()
        let reqId = try MOOMessage.parse(sent).requestId!

        let errorResp = MOOMessage(verb: .complete, path: "InvalidRequest", requestId: reqId, contentType: "application/json", body: Data("{}".utf8))
        await mock.deliver(errorResp.encode())

        do {
            _ = try await result
            XCTFail("expected throw")
        } catch MOOTransport.TransportError.completedNonSuccess(let status) {
            XCTAssertEqual(status, "InvalidRequest")
        }
    }

    func test_subscription_emitsContinueFrames() async throws {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock)
        try await transport.connect()

        let stream = await transport.subscribe(path: "com.roonlabs.transport:2/subscribe_zones", body: Data("{}".utf8))
        let firstSent = await mock.firstSentFrame()
        let reqId = try MOOMessage.parse(firstSent).requestId!

        // Deliver two CONTINUE frames
        for payload in ["{\"zones\":[]}", "{\"zones\":[{\"id\":\"z1\"}]}"] {
            let frame = MOOMessage(verb: .continue, path: "Subscribed", requestId: reqId, contentType: "application/json", body: Data(payload.utf8))
            await mock.deliver(frame.encode())
        }

        var received: [String] = []
        for try await body in stream {
            received.append(String(data: body, encoding: .utf8)!)
            if received.count == 2 { break }
        }
        XCTAssertEqual(received, ["{\"zones\":[]}", "{\"zones\":[{\"id\":\"z1\"}]}"])
    }

    func test_subscription_completeNonSuccessEndsStreamWithError() async throws {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock)
        try await transport.connect()
        let stream = await transport.subscribe(path: "x/subscribe", body: Data("{}".utf8))
        let reqId = try MOOMessage.parse(await mock.firstSentFrame()).requestId!
        await mock.deliver(MOOMessage(verb: .complete, path: "InvalidRequest", requestId: reqId, contentType: nil, body: Data()).encode())
        do {
            for try await _ in stream {}
            XCTFail("expected throw")
        } catch MOOTransport.TransportError.completedNonSuccess(let s) {
            XCTAssertEqual(s, "InvalidRequest")
        }
    }

    func test_subscription_completeSuccessFinishesStream() async throws {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock)
        try await transport.connect()
        let stream = await transport.subscribe(path: "x/subscribe", body: Data("{}".utf8))
        let reqId = try MOOMessage.parse(await mock.firstSentFrame()).requestId!
        await mock.deliver(MOOMessage(verb: .complete, path: "Success", requestId: reqId, contentType: nil, body: Data()).encode())
        var n = 0
        for try await _ in stream { n += 1 }
        XCTAssertEqual(n, 0)
    }

    // MARK: Injectable default timeout / timeout: nil

    func test_request_usesInjectedDefaultTimeout() async throws {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock, requestTimeout: 0.05)
        try await transport.connect()
        do {
            _ = try await transport.request(path: "x:1/y", body: Data("{}".utf8))
            XCTFail("expected timeout")
        } catch let e as MOOTransport.TransportError {
            XCTAssertEqual(e, .timeout)
        }
    }

    func test_request_withNilTimeout_outlivesDefault() async throws {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock, requestTimeout: 0.05)
        try await transport.connect()
        async let reply = transport.request(path: "x:1/y", body: Data("{}".utf8), timeout: nil)
        let frame = await mock.firstSentFrame()
        let id = try MOOMessage.parse(frame).requestId!
        try await Task.sleep(nanoseconds: 250_000_000)
        await mock.deliver(MOOMessage(verb: .complete, path: "Success", requestId: id, contentType: "application/json", body: Data("{\"ok\":1}".utf8)).encode())
        let body = try await reply
        XCTAssertEqual(String(data: body, encoding: .utf8), "{\"ok\":1}")
    }
}

// MARK: requestAllowingNoReply (play_from_here on Roon 2.75)

extension MOOTransportTests {
    func test_requestAllowingNoReply_noReply_returnsNil() async throws {
        let transport = MOOTransport(socket: MockMOOSocket(), requestTimeout: 30)
        try await transport.connect()
        let body = try await transport.requestAllowingNoReply(path: "x:1/y", body: Data("{}".utf8), replyWindow: 0.05)
        XCTAssertNil(body)
    }

    func test_requestAllowingNoReply_reply_returnsBody() async throws {
        let transport = MOOTransport(socket: ReplyInsideSendSocket())
        try await transport.connect()
        let body = try await transport.requestAllowingNoReply(path: "x:1/y", body: Data("{}".utf8), replyWindow: 2)
        XCTAssertEqual(body, Data("{}".utf8))
    }

    func test_requestAllowingNoReply_closedTransport_stillThrows() async throws {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock, requestTimeout: 30)
        try await transport.connect()
        async let r = transport.requestAllowingNoReply(path: "x:1/y", body: Data("{}".utf8), replyWindow: 5)
        _ = await mock.firstSentFrame()
        await transport.close()
        do {
            _ = try await r
            XCTFail("expected an error")
        } catch {
            XCTAssertNotEqual(error as? MOOTransport.TransportError, .timeout)
        }
    }
}
