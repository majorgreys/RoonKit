import Foundation

/// Set ROONKIT_VERBOSE=1 in the environment to dump every MOO frame in/out
/// to stderr. Useful for debugging protocol-level interactions.
private let verbose = ProcessInfo.processInfo.environment["ROONKIT_VERBOSE"] == "1"

private func vlog(_ s: @autoclosure () -> String) {
    guard verbose else { return }
    FileHandle.standardError.write(Data((s() + "\n").utf8))
}

public actor MOOTransport {
    /// Default per-request timeout. Callers may override via `request(timeout:)`
    /// (`nil` = no timeout), and tests may inject a shorter one via `init`.
    /// Subscriptions are long-lived and intentionally untimed.
    public static let defaultRequestTimeout: TimeInterval = 30

    /// Outbound heartbeat interval. Roon Server closes idle WebSockets after
    /// roughly 60s of silence; sending a ping every 20s keeps the connection
    /// warm through paused-track stretches when no zone events flow.
    public static let heartbeatInterval: TimeInterval = 20

    /// Heartbeat ping uses a short request timeout — if Roon doesn't answer
    /// within a few seconds the socket is almost certainly dead, and waiting
    /// the default 30s just delays the inevitable reconnect.
    public static let heartbeatTimeout: TimeInterval = 5

    private let socket: any MOOSocket
    /// Timeout for `request` calls that don't pass `timeout:`.
    private let requestTimeout: TimeInterval
    private var nextRequestId = 1
    private var pending: [Int: PendingReply] = [:]
    private var pendingSuccessStatuses: [Int: Set<String>] = [:]
    private var subscriptions: [Int: AsyncThrowingStream<Data, Error>.Continuation] = [:]
    private var inboundTask: Task<Void, Never>?
    private var heartbeatTask: Task<Void, Never>?

    /// Inbound REQUEST handler. Receives the parsed message; should send a
    /// response via `sendComplete(requestId:status:body:)`. Used to answer
    /// Roon's heartbeat pings (`com.roonlabs.ping:1/ping`) and any other
    /// service the extension provides.
    public typealias RequestHandler = @Sendable (MOOMessage) async -> Void
    private var requestHandlers: [String: RequestHandler] = [:]

    public enum TransportError: Error, Equatable {
        case completedNonSuccess(String)
        case unexpectedFrame
        case closed
        case timeout
    }

    public init(socket: any MOOSocket, requestTimeout: TimeInterval = MOOTransport.defaultRequestTimeout) {
        self.socket = socket
        self.requestTimeout = requestTimeout
        // Roon sends `com.roonlabs.ping:1/ping` periodically; without a response
        // it concludes the extension is dead and drops the WebSocket. Default
        // handler answers immediately.
        requestHandlers["com.roonlabs.ping:1/ping"] = { [weak self] msg in
            guard let self, let id = msg.requestId else { return }
            try? await self.sendComplete(requestId: id, status: "Success")
        }
    }

    public func connect() async throws {
        try await socket.connect()
        inboundTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await frame in await self.socket.inbound {
                    await self.handleInbound(frame)
                }
                vlog("⚠ inbound stream ended cleanly")
                // No reply can arrive any more. Without this, an untimed
                // request (e.g. registry register) would wait forever.
                await self.failPendingRequests(error: TransportError.closed)
            } catch {
                vlog("⚠ inbound stream errored: \(error)")
                await self.failAllPending(error: error)
            }
        }
        heartbeatTask = Task { [weak self] in
            await self?.runHeartbeat()
        }
    }

    /// Periodic outbound ping that keeps Roon's server-side WebSocket from
    /// idle-closing during paused-track stretches when no zone events flow.
    /// A failed ping (timeout or transport error) is logged but not acted on
    /// directly — the inbound stream will surface the underlying close and
    /// the surrounding RoonClient will trigger reconnect through its normal
    /// path. The heartbeat task simply ends in that case.
    private func runHeartbeat() async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: UInt64(Self.heartbeatInterval * 1_000_000_000))
            if Task.isCancelled { return }
            do {
                _ = try await request(
                    path: "com.roonlabs.ping:1/ping",
                    body: Data(),
                    timeout: Self.heartbeatTimeout
                )
            } catch {
                vlog("⚠ heartbeat failed: \(error) — letting inbound stream surface the close")
                return
            }
        }
    }

    /// Register a handler for inbound REQUESTs at the given service path
    /// (e.g. `com.roonlabs.ping:1/ping`). Replaces any prior handler at that path.
    public func setRequestHandler(path: String, handler: @escaping RequestHandler) {
        requestHandlers[path] = handler
    }

    /// Send a COMPLETE response to a previously-received inbound REQUEST.
    public func sendComplete(requestId: Int, status: String, body: Data = Data()) async throws {
        let msg = MOOMessage(verb: .complete, path: status, requestId: requestId, contentType: nil, body: body)
        vlog("→ COMPLETE id=\(requestId) status=\(status)")
        try await socket.send(msg.encode())
    }

    public func close() async {
        heartbeatTask?.cancel()
        heartbeatTask = nil
        inboundTask?.cancel()
        await socket.close()
        await failAllPending(error: TransportError.closed)
    }

    /// Open a long-lived subscription. When `unsubscribePath` is provided
    /// (e.g. `com.roonlabs.transport:2/unsubscribe_zones`), terminating the
    /// returned stream — by `disconnect()` or by the consumer breaking out
    /// of `for try await` — fires an outbound REQUEST at that path with the
    /// same body, so the Roon Server can stop the per-subscription update
    /// flow instead of keeping it open until the WebSocket itself drops.
    public func subscribe(
        path: String,
        body: Data,
        contentType: String = "application/json",
        unsubscribePath: String? = nil
    ) async -> AsyncThrowingStream<Data, Error> {
        let id = nextRequestId
        nextRequestId += 1
        // Capture the unsubscribe context up front so the termination handler
        // doesn't need to look anything up at fire time.
        let unsubscribeBody = body
        let unsubscribeContentType = contentType
        let stream = AsyncThrowingStream<Data, Error> { cont in
            subscriptions[id] = cont
            cont.onTermination = { [weak self] _ in
                Task {
                    await self?.unsubscribe(
                        id,
                        path: unsubscribePath,
                        body: unsubscribeBody,
                        contentType: unsubscribeContentType
                    )
                }
            }
        }
        let msg = MOOMessage.request(path: path, requestId: id, contentType: contentType, body: body)
        try? await socket.send(msg.encode())  // errors flow through inbound stream / future close
        return stream
    }

    private func unsubscribe(_ id: Int, path: String?, body: Data, contentType: String) async {
        if let c = subscriptions.removeValue(forKey: id) { c.finish() }
        guard let path else { return }
        // Best-effort UNSUBSCRIBE — use a fresh request id so the server
        // doesn't conflate it with the still-tracked subscription frame, and
        // swallow send errors because the only thing they'd indicate (socket
        // gone) means there's nothing left to unsubscribe from anyway.
        let unsubId = nextRequestId
        nextRequestId += 1
        let msg = MOOMessage.request(path: path, requestId: unsubId, contentType: contentType, body: body)
        try? await socket.send(msg.encode())
    }

    /// One-shot request using this transport's default timeout.
    public func request(path: String, body: Data, contentType: String = "application/json", successStatuses: Set<String> = ["Success"]) async throws -> Data {
        try await request(path: path, body: body, contentType: contentType, successStatuses: successStatuses, timeout: requestTimeout)
    }

    /// One-shot request. `timeout: nil` waits until a reply arrives, the
    /// transport closes (or its socket ends), or the caller is cancelled:
    /// used where Roon replies only after a user action, e.g. register.
    public func request(path: String, body: Data, contentType: String = "application/json", successStatuses: Set<String> = ["Success"], timeout: TimeInterval?) async throws -> Data {
        let id = nextRequestId
        nextRequestId += 1
        pendingSuccessStatuses[id] = successStatuses
        let msg = MOOMessage.request(path: path, requestId: id, contentType: contentType, body: body)
        vlog("→ REQUEST id=\(id) path=\(path) body=\(String(data: body, encoding: .utf8) ?? "<binary>")")
        // Register the reply slot *before* sending, synchronously on the actor, so
        // a reply that arrives before `send` returns is buffered rather than
        // dropped. The slot is a buffered stream, not a continuation: it holds an
        // early reply, resolves at most once, and never leaves a task parked
        // uncancellably (timeout, close() and cancellation all just finish it).
        let (replies, slot) = AsyncThrowingStream<Data, Error>.makeStream()
        pending[id] = PendingReply(slot)
        let timer: Task<Void, Never>? = timeout.map { timeout in
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                await self?.cancelPending(id)
            }
        }
        defer {
            timer?.cancel()
            forgetPending(id)
        }
        try await socket.send(msg.encode())
        for try await reply in replies { return reply }
        // Stream ended without a value: only a cancelled caller gets here
        // (close/timeout finish it with an error).
        throw Task.isCancelled ? CancellationError() : TransportError.closed
    }

    /// One-shot request for a Core that may act on a request without ever
    /// replying (Roon 2.75's `transport:2/play_from_here`, see
    /// `TransportService.playFromQueue`). Waits up to `replyWindow` seconds:
    /// a reply in `successStatuses` returns its body, any other reply throws
    /// `completedNonSuccess`, and no reply returns `nil` ("accepted, no word").
    /// When the window passes the pending slot is dropped, so a reply that
    /// arrives later matches nothing and is ignored. Transport errors (closed
    /// socket, send failure, cancellation) still throw.
    public func requestAllowingNoReply(path: String, body: Data, contentType: String = "application/json", successStatuses: Set<String> = ["Success"], replyWindow: TimeInterval) async throws -> Data? {
        do {
            return try await request(path: path, body: body, contentType: contentType, successStatuses: successStatuses, timeout: replyWindow)
        } catch TransportError.timeout {
            vlog("… no reply to \(path) within \(replyWindow)s; treating as accepted")
            return nil
        }
    }

    /// Drop pending state for a request id without resuming anything.
    private func forgetPending(_ id: Int) {
        pending.removeValue(forKey: id)
        pendingSuccessStatuses.removeValue(forKey: id)
    }

    /// Drop pending state for a request id and resume the continuation with
    /// `.timeout` if it's still alive — without that resume, a timed-out
    /// CheckedContinuation would trip the runtime's "never resumed" check.
    /// Safe to call multiple times; a no-op once the entry is gone.
    private func cancelPending(_ id: Int) {
        if let c = pending.removeValue(forKey: id) {
            c.resume(throwing: TransportError.timeout)
        }
        pendingSuccessStatuses.removeValue(forKey: id)
    }

    private func handleInbound(_ data: Data) {
        guard let msg = try? MOOMessage.parse(data) else {
            vlog("← UNPARSEABLE bytes=\(data.count) head=\(String(data: data.prefix(120), encoding: .utf8) ?? "<binary>")")
            return
        }
        vlog("← \(msg.verb.rawValue) id=\(msg.requestId.map(String.init) ?? "-") path=\(msg.path) body=\(String(data: msg.body, encoding: .utf8) ?? "<binary>")")
        guard let id = msg.requestId else { return }
        switch msg.verb {
        case .complete:
            if let c = pending.removeValue(forKey: id) {
                let accepted = pendingSuccessStatuses.removeValue(forKey: id) ?? ["Success"]
                if accepted.contains(msg.path) {
                    c.resume(returning: msg.body)
                } else {
                    c.resume(throwing: TransportError.completedNonSuccess(msg.path))
                }
            } else if let sc = subscriptions.removeValue(forKey: id) {
                // COMPLETE ends a subscription. A rejection (e.g. InvalidRequest)
                // must surface as an error instead of leaving the stream hanging.
                if msg.path == "Success" || msg.path == "Unsubscribed" {
                    sc.finish()
                } else {
                    sc.finish(throwing: TransportError.completedNonSuccess(msg.path))
                }
            }
        case .continue:
            // Roon's registry returns CONTINUE Registered (not COMPLETE) for register
            // responses, so a CONTINUE matching a pending one-shot request must resolve it.
            // True subscriptions live in `subscriptions`; per-id storage is mutually exclusive.
            if let c = pending.removeValue(forKey: id) {
                let accepted = pendingSuccessStatuses.removeValue(forKey: id) ?? ["Success"]
                if accepted.contains(msg.path) {
                    c.resume(returning: msg.body)
                } else {
                    c.resume(throwing: TransportError.completedNonSuccess(msg.path))
                }
            } else if let cont = subscriptions[id] {
                cont.yield(msg.body)
            }
        case .request:
            // Inbound REQUEST from Roon (e.g. heartbeat ping). Dispatch to a
            // registered handler if any; otherwise silently drop.
            if let handler = requestHandlers[msg.path] {
                Task { await handler(msg) }
            }
        }
    }

    /// Fail outstanding one-shot requests only; subscriptions are left alone.
    private func failPendingRequests(error: Error) {
        for (_, c) in pending { c.resume(throwing: error) }
        pending.removeAll()
        pendingSuccessStatuses.removeAll()
    }

    private func failAllPending(error: Error) {
        for (_, c) in pending { c.resume(throwing: error) }
        pending.removeAll()
        pendingSuccessStatuses.removeAll()
        for (_, sc) in subscriptions { sc.finish(throwing: error) }
        subscriptions.removeAll()
    }
}

/// One-shot reply slot for an outstanding request; resolving twice is harmless.
private struct PendingReply {
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    init(_ continuation: AsyncThrowingStream<Data, Error>.Continuation) { self.continuation = continuation }
    func resume(returning data: Data) { continuation.yield(data); continuation.finish() }
    func resume(throwing error: Error) { continuation.finish(throwing: error) }
}
