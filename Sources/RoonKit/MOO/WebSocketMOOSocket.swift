import Foundation

public final class WebSocketMOOSocket: MOOSocket, @unchecked Sendable {
    private let url: URL
    private var task: URLSessionWebSocketTask?
    private let session: URLSession
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    public let inbound: AsyncThrowingStream<Data, Error>

    /// URLSession configured for long-lived WebSocket use:
    /// - infinite request timeout (default of 60s would kill an idle WebSocket
    ///   the moment a tcp-level packet stops flowing for that long)
    /// - no caching, no cookies — these aren't relevant to a binary WS protocol
    private static let longLivedSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = .infinity
        config.timeoutIntervalForResource = .infinity
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }()

    public init(url: URL, session: URLSession? = nil) {
        self.url = url
        self.session = session ?? Self.longLivedSession
        let (stream, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
        self.inbound = stream
        self.continuation = continuation
    }

    public func connect() async throws {
        let task = session.webSocketTask(with: url)
        self.task = task
        task.resume()
        Task { await self.pump(task) }
    }

    public func send(_ data: Data) async throws {
        try await task?.send(.data(data))
    }

    public func close() async {
        task?.cancel(with: .goingAway, reason: nil)
        continuation.finish()
    }

    private func pump(_ task: URLSessionWebSocketTask) async {
        do {
            while true {
                let msg = try await task.receive()
                switch msg {
                case .data(let d): continuation.yield(d)
                case .string(let s): continuation.yield(Data(s.utf8))
                @unknown default: break
                }
            }
        } catch {
            continuation.finish(throwing: error)
        }
    }
}
