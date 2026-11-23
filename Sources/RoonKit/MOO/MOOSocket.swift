import Foundation

public protocol MOOSocket: AnyObject, Sendable {
    func connect() async throws
    func send(_ data: Data) async throws
    /// Async stream of inbound frames already split on the application protocol's frame boundaries.
    var inbound: AsyncThrowingStream<Data, Error> { get }
    func close() async
}
