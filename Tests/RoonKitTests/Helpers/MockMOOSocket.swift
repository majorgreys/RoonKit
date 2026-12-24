import Foundation
@testable import RoonKit

actor MockMOOSocket: MOOSocket {
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    nonisolated let inbound: AsyncThrowingStream<Data, Error>
    private(set) var sent: [Data] = []
    private var firstSentWaiter: CheckedContinuation<Data, Never>?

    init() {
        let (stream, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
        self.inbound = stream
        self.continuation = continuation
    }

    func connect() async throws {}

    func send(_ data: Data) async throws {
        sent.append(data)
        if let w = firstSentWaiter {
            firstSentWaiter = nil
            w.resume(returning: data)
        }
    }

    func deliver(_ data: Data) {
        continuation.yield(data)
    }

    /// Simulates the Core dropping the WebSocket: the inbound stream errors.
    func drop(_ error: Error = URLError(.networkConnectionLost)) {
        continuation.finish(throwing: error)
    }

    func close() async {
        continuation.finish()
    }

    func firstSentFrame() async -> Data {
        if let f = sent.first { return f }
        return await withCheckedContinuation { c in firstSentWaiter = c }
    }

    func allSent() -> [Data] { sent }
}
