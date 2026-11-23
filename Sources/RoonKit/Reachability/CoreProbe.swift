import Foundation

/// Outcome of a one-shot "is my Roon Core at this address?" check.
public enum ProbeResult: Equatable, Sendable {
    /// The Core answered and its id matches the expected one (or none was expected).
    case reachable(coreId: String)
    /// Something answered, but it is a different Core than the expected one.
    case wrongCore(coreId: String)
    /// No usable answer (timeout, refused, malformed reply, ...).
    case unreachable
    /// macOS refused the connection because Local Network access is denied.
    case localNetworkDenied
}

public protocol CoreProbing: Sendable {
    func probe(_ core: DiscoveredCore, expectedCoreId: String?) async -> ProbeResult
}

/// Asks the Core for `registry:1/info` over a throwaway WebSocket. Does not
/// register or pair, so it is safe to run repeatedly and never prompts the user.
public struct LiveCoreProbe: CoreProbing {
    private let timeout: TimeInterval
    private let socketFactory: @Sendable (DiscoveredCore) -> any MOOSocket

    public init(
        timeout: TimeInterval = 2.0,
        socketFactory: @escaping @Sendable (DiscoveredCore) -> any MOOSocket = { core in
            var c = URLComponents()
            c.scheme = "ws"
            c.host = core.host
            c.port = core.port
            c.path = "/api"
            // Components come from a parsed host:port; fall back to a URL that
            // fails fast at connect rather than crashing on a malformed host.
            return WebSocketMOOSocket(url: c.url ?? URL(fileURLWithPath: "/invalid"))
        }
    ) {
        self.timeout = timeout
        self.socketFactory = socketFactory
    }

    private struct InfoResponse: Decodable {
        let coreId: String
    }

    public func probe(_ core: DiscoveredCore, expectedCoreId: String?) async -> ProbeResult {
        let transport = MOOTransport(socket: socketFactory(core))
        let budget = timeout
        let result: ProbeResult = await withTaskGroup(of: ProbeResult.self) { group in
            group.addTask {
                do {
                    try await transport.connect()
                    let body = try await transport.request(
                        path: "\(RoonService.registry)/info",
                        body: Data("{}".utf8),
                        timeout: budget
                    )
                    let info = try RoonJSON.decoder.decode(InfoResponse.self, from: body)
                    if let expectedCoreId, expectedCoreId != info.coreId {
                        return .wrongCore(coreId: info.coreId)
                    }
                    return .reachable(coreId: info.coreId)
                } catch {
                    return Self.classify(error)
                }
            }
            // Hard wall-clock cap. Connect/send on a URLSession socket can block
            // past the request timeout (the shared session has no request
            // timeout), and a blocked send ignores task cancellation. So on expiry
            // we close the transport ourselves: that cancels the socket task
            // (failing the stuck send) and resumes any parked request, letting the
            // group's other child finish instead of hanging the whole probe.
            group.addTask {
                do {
                    try await Task.sleep(nanoseconds: UInt64(budget * 1_000_000_000))
                } catch {
                    return .unreachable  // cancelled: the probe already finished
                }
                await transport.close()
                return .unreachable
            }
            let first = await group.next() ?? .unreachable
            group.cancelAll()
            return first
        }
        await transport.close()
        return result
    }

    /// `notConnectedToInternet` is what URLSession reports when Local Network
    /// privacy blocks a LAN connection; everything else is plain unreachability.
    static func classify(_ error: Error) -> ProbeResult {
        if let urlError = error as? URLError, urlError.code == .notConnectedToInternet {
            return .localNetworkDenied
        }
        return .unreachable
    }
}
