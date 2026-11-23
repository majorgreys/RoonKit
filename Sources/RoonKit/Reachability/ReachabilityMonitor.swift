import Foundation
import Network

/// Whether the home Roon Core can currently be reached.
public enum Reachability: Equatable, Sendable {
    /// No probe has completed yet.
    case unknown
    case reachable
    /// Not reachable (off the home network, Core down, or a different Core answered).
    case away
    /// Local Network access was denied for a user who has connected before.
    case localNetworkDenied
}

/// Decides, over time, whether the Core is reachable. Probes on `start()`, every
/// `interval`, and whenever the network path changes; emits only on change.
/// Probes never overlap: a request that arrives while one is running queues
/// exactly one follow-up probe (requests that arrive while that follow-up is
/// still waiting coalesce into it), so a path change is never lost.
public actor ReachabilityMonitor {
    private let core: DiscoveredCore
    private let probe: any CoreProbing
    private let expectedCoreId: @Sendable () async -> String?
    private let interval: Duration
    private let pathChanges: AsyncStream<Bool>

    private var current: Reachability = .unknown
    private var pathSatisfied = true
    private var stopped = false
    private var loopTask: Task<Void, Never>?
    private var pathTask: Task<Void, Never>?

    // Probe serialization: `running` is the tail of the probe chain; `waiting`
    // is a queued probe that has not started yet (nil once it begins).
    private var running: Task<Reachability, Never>?
    private var waiting: Task<Reachability, Never>?
    private var waitingToken = 0

    private var subscribers: [Int: AsyncStream<Reachability>.Continuation] = [:]
    private var nextSubscriberId = 0

    public init(
        core: DiscoveredCore,
        probe: any CoreProbing,
        expectedCoreId: @escaping @Sendable () async -> String?,
        interval: Duration = .seconds(60),
        pathChanges: AsyncStream<Bool>
    ) {
        self.core = core
        self.probe = probe
        self.expectedCoreId = expectedCoreId
        self.interval = interval
        self.pathChanges = pathChanges
    }

    /// State changes (never `.unknown`). A subscriber that joins late first
    /// receives the current state if one has been determined.
    public var updates: AsyncStream<Reachability> {
        let id = nextSubscriberId
        nextSubscriberId += 1
        let (stream, continuation) = AsyncStream<Reachability>.makeStream()
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeSubscriber(id) }
        }
        if current != .unknown { continuation.yield(current) }
        return stream
    }

    public func start() {
        guard loopTask == nil else { return }
        stopped = false
        let interval = self.interval
        loopTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                _ = await self.checkNow()
                do { try await Task.sleep(for: interval) } catch { return }
            }
        }
        let changes = pathChanges
        pathTask = Task { [weak self] in
            for await satisfied in changes {
                guard let self else { return }
                await self.pathDidChange(satisfied)
            }
        }
    }

    /// Cancels the timers and ends every `updates` stream. A probe already in
    /// flight finishes but its result is discarded.
    public func stop() {
        stopped = true
        loopTask?.cancel(); loopTask = nil
        pathTask?.cancel(); pathTask = nil
        for continuation in subscribers.values { continuation.finish() }
        subscribers.removeAll()
    }

    /// Probes now (after any probe already in flight) and returns the resulting state.
    @discardableResult
    public func checkNow() async -> Reachability {
        if let waiting { return await waiting.value }
        let prior = running
        waitingToken += 1
        let token = waitingToken
        let task = Task { [weak self] () -> Reachability in
            _ = await prior?.value
            guard let self else { return .unknown }
            return await self.runProbe(token: token)
        }
        waiting = task
        running = task
        return await task.value
    }

    public static func decide(
        _ result: ProbeResult,
        hasPairedBefore: Bool,
        pathSatisfied: Bool
    ) -> Reachability {
        switch result {
        case .reachable:
            return .reachable
        case .wrongCore, .unreachable:
            return .away
        case .localNetworkDenied:
            return (hasPairedBefore && pathSatisfied) ? .localNetworkDenied : .away
        }
    }

    // MARK: - Internals

    private func pathDidChange(_ satisfied: Bool) async {
        pathSatisfied = satisfied
        await checkNow()
    }

    private func runProbe(token: Int) async -> Reachability {
        if waitingToken == token { waiting = nil }  // this probe has started
        let expected = await expectedCoreId()
        let result = await probe.probe(core, expectedCoreId: expected)
        // Read the path after the await: it may have changed during the probe.
        let state = Self.decide(result, hasPairedBefore: expected != nil, pathSatisfied: pathSatisfied)
        if !stopped, state != current {
            current = state
            for continuation in subscribers.values { continuation.yield(state) }
        }
        return state
    }

    private func removeSubscriber(_ id: Int) {
        subscribers[id] = nil
    }

    /// `true` while the network path is satisfied. Emits on every path update;
    /// the monitor assumes `true` until the first element.
    public static func liveDefaultPathChanges() -> AsyncStream<Bool> {
        AsyncStream { continuation in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { continuation.yield($0.status == .satisfied) }
            continuation.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: DispatchQueue(label: "roonkit.reachability"))
        }
    }
}
