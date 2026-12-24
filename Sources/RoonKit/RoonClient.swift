import Foundation
import os

private var log: Logger { RoonKitLog.logger("roon-client") }

public actor RoonClient {
    public enum ConnectionState: Sendable, Equatable {
        case disconnected
        case discovering
        case awaitingPairing
        case connected(PairedCore)
        case reconnecting(attempt: Int)
        case failed(String)   // collapse non-Equatable errors to String
    }

    /// Factory that creates the underlying MOOSocket given the WebSocket URL.
    /// Tests inject a mock; production callers get the WebSocketMOOSocket
    /// default. Made public on the type so tests in another module can build
    /// these without touching internal initializers.
    public typealias SocketFactory = @Sendable (URL) -> any MOOSocket

    private let info: ExtensionInfo
    private let persistence: any PairingPersistence
    private let socketFactory: SocketFactory
    private let library: (any LibraryLookup)?
    /// How long register may take with a saved token before we assume Roon
    /// no longer accepts it and is waiting for the user to click Enable.
    private let pairingHintDelay: Duration
    typealias ReconnectSleep = @Sendable (Duration) async throws -> Void
    private let reconnectSleep: ReconnectSleep

    /// How long a register carrying a saved token may run before the client
    /// surfaces `.awaitingPairing`. A valid token registers in well
    /// under a second; a revoked one waits for approval indefinitely.
    public static let defaultPairingHintDelay: Duration = .seconds(5)

    private var transport: MOOTransport?
    private var pairing: PairingService?
    private var transportSvc: TransportService?
    private var images: ImageService?
    private var browseSvc: BrowseService?
    private let stateContinuation: AsyncStream<ConnectionState>.Continuation
    public nonisolated let connectionState: AsyncStream<ConnectionState>
    private let zonesContinuation: AsyncStream<[Zone]>.Continuation
    public nonisolated let zones: AsyncStream<[Zone]>
    private var pumpTask: Task<Void, Never>?
    /// Runs the retry loop after the Core drops the socket. Separate from
    /// `pumpTask` (which notices the drop) because each attempt's connect
    /// cancels the pump task; a loop running inside it would cancel itself.
    /// Cancelled by `disconnect()` and by a caller's `connect(_:)`.
    private var reconnectTask: Task<Void, Never>?
    static let maxReconnectAttempts = 5
    /// Attempts logged as failed tries, across all loops (for tests).
    private var failedReconnectAttempts = 0
    private var lastCore: DiscoveredCore?
    /// Bumped at the entry to every connect/disconnect/reconnect operation.
    /// Long-running methods capture the value at start and bail at each
    /// suspension point if it has changed — that way a newer operation
    /// supersedes the in-flight one without leaving the actor in a
    /// half-torn-down state.
    private var connectionGeneration: UInt64 = 0
    /// Identifies the register call currently awaiting a reply; nil when
    /// none is pending. The delayed `.awaitingPairing` hint fires only if its
    /// attempt is still pending, so a register that finished (or failed)
    /// first can never be followed by a stale hint. Separate from the
    /// generation because reconnect attempts share one generation.
    private var pendingPairingAttempt: UInt64?
    private var pairingAttemptCounter: UInt64 = 0

    public init(
        extension info: ExtensionInfo,
        persistence: any PairingPersistence,
        socketFactory: @escaping SocketFactory = { url in WebSocketMOOSocket(url: url) },
        library: (any LibraryLookup)? = nil,
        pairingHintDelay: Duration = RoonClient.defaultPairingHintDelay
    ) {
        self.init(
            extension: info, persistence: persistence, socketFactory: socketFactory,
            library: library, pairingHintDelay: pairingHintDelay,
            reconnectSleep: { try await Task.sleep(for: $0) })
    }

    /// Test seam: `reconnectSleep` waits out each reconnect backoff. It must
    /// throw when its task is cancelled, as `Task.sleep` does.
    init(
        extension info: ExtensionInfo,
        persistence: any PairingPersistence,
        socketFactory: @escaping SocketFactory,
        library: (any LibraryLookup)?,
        pairingHintDelay: Duration,
        reconnectSleep: @escaping ReconnectSleep
    ) {
        self.reconnectSleep = reconnectSleep
        self.info = info
        self.persistence = persistence
        self.socketFactory = socketFactory
        self.library = library
        self.pairingHintDelay = pairingHintDelay

        let (stateStream, stateCont) = AsyncStream<ConnectionState>.makeStream()
        self.connectionState = stateStream
        self.stateContinuation = stateCont

        let (zonesStream, zonesCont) = AsyncStream<[Zone]>.makeStream()
        self.zones = zonesStream
        self.zonesContinuation = zonesCont

        stateCont.yield(.disconnected)
    }

    public func discover() async -> [DiscoveredCore] {
        setState(.discovering)
        return await SOOD.discover(timeout: 3)
    }

    public func connect(_ core: DiscoveredCore) async throws {
        let gen = bumpGeneration()
        reconnectTask?.cancel()
        reconnectTask = nil
        try await connect(core, gen: gen)
    }

    private func connect(_ core: DiscoveredCore, gen: UInt64) async throws {
        self.lastCore = core

        // Tear down any prior transport before opening a new one. Without this,
        // reconnects accumulate orphaned heartbeat tasks pinging dead sockets.
        if let priorTransport = self.transport {
            await priorTransport.close()
        }
        guard gen == connectionGeneration else { return }
        pumpTask?.cancel()
        pumpTask = nil

        guard let wsURL = Self.makeURL(scheme: "ws", host: core.host, port: core.port, path: "/api"),
              let httpURL = Self.makeURL(scheme: "http", host: core.host, port: core.port)
        else {
            throw URLError(.badURL)
        }
        let socket = socketFactory(wsURL)
        let transport = MOOTransport(socket: socket)
        try await transport.connect()
        guard gen == connectionGeneration else {
            await transport.close()
            return
        }
        self.transport = transport

        let pairing = PairingService(transport: transport, info: info, persistence: persistence)
        self.pairing = pairing
        // No saved token: register needs the user's approval, so say so now.
        // Saved token: a valid one registers almost at once and we must never
        // flash the "approve in Roon" UI; but a token Roon no longer accepts
        // (extension removed, Core reset) blocks register waiting for Enable.
        // Surface .awaitingPairing only if register is still pending after
        // the grace period.
        pairingAttemptCounter &+= 1
        let attempt = pairingAttemptCounter
        pendingPairingAttempt = attempt
        let hintTask: Task<Void, Never>?
        if await persistence.loadCoreId() == nil {
            hintTask = nil
            guard gen == connectionGeneration else {
                pendingPairingAttempt = nil
                return
            }
            setState(.awaitingPairing)
        } else {
            let delay = pairingHintDelay
            hintTask = Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                await self?.emitAwaitingPairingIfPending(attempt: attempt, gen: gen)
            }
        }
        let paired: PairedCore
        do {
            paired = try await pairing.pair()
        } catch {
            endPairingAttempt(attempt, hintTask: hintTask)
            throw error
        }
        endPairingAttempt(attempt, hintTask: hintTask)
        guard gen == connectionGeneration else {
            await transport.close()
            return
        }

        self.transportSvc = TransportService(transport: transport)
        self.images = ImageService(httpEndpoint: httpURL)
        self.browseSvc = BrowseService(transport: transport, library: library)
        setState(.connected(paired))

        startZonePump(gen: gen)
    }

    public func disconnect() async {
        let gen = bumpGeneration()
        reconnectTask?.cancel()
        reconnectTask = nil
        pumpTask?.cancel()
        pumpTask = nil
        let oldTransport = transport
        if let t = oldTransport { await t.close() }
        // If a newer connect/disconnect superseded us during close(), don't
        // clobber its freshly-installed transport/pairing/etc.
        guard gen == connectionGeneration else { return }
        transport = nil
        pairing = nil
        transportSvc = nil
        images = nil
        browseSvc = nil
        // Clear lastCore so a stray reconnect path can't revive the old
        // core after the user has explicitly disconnected (or reset pairing,
        // which also routes through here).
        lastCore = nil
        setState(.disconnected)
    }

    /// Delayed half of the saved-token hint: fires only while the same
    /// register is still pending and its connect has not been superseded.
    private func emitAwaitingPairingIfPending(attempt: UInt64, gen: UInt64) {
        guard pendingPairingAttempt == attempt, gen == connectionGeneration else { return }
        setState(.awaitingPairing)
    }

    private func endPairingAttempt(_ attempt: UInt64, hintTask: Task<Void, Never>?) {
        hintTask?.cancel()
        if pendingPairingAttempt == attempt { pendingPairingAttempt = nil }
    }

    private func bumpGeneration() -> UInt64 {
        connectionGeneration &+= 1
        return connectionGeneration
    }

    /// Build a URL via URLComponents so a hand-edited config.json with
    /// whitespace, IPv6 brackets, or stray slashes in `host` returns nil
    /// instead of trapping on a force-unwrap. Returns nil for any host
    /// that URLComponents rejects.
    private static func makeURL(scheme: String, host: String, port: Int, path: String = "") -> URL? {
        var c = URLComponents()
        c.scheme = scheme
        c.host = host
        c.port = port
        c.path = path
        return c.url
    }

    public func control(_ action: TransportAction, in zone: ZoneID) async throws {
        guard let svc = transportSvc else { throw URLError(.notConnectedToInternet) }
        try await svc.control(action, in: zone)
    }

    public func setVolume(_ value: Int, outputId: String) async throws {
        guard let svc = transportSvc else { throw URLError(.notConnectedToInternet) }
        try await svc.setVolume(value, outputId: outputId)
    }

    public func adjustVolume(_ delta: Int, outputId: String) async throws {
        guard let svc = transportSvc else { throw URLError(.notConnectedToInternet) }
        try await svc.adjustVolume(delta, outputId: outputId)
    }

    public func setMute(_ muted: Bool, outputId: String) async throws {
        guard let svc = transportSvc else { throw URLError(.notConnectedToInternet) }
        try await svc.setMute(muted, outputId: outputId)
    }

    public func changeSettings(
        in zone: ZoneID,
        shuffle: Bool? = nil,
        loop: String? = nil,
        autoRadio: Bool? = nil
    ) async throws {
        guard let svc = transportSvc else { throw URLError(.notConnectedToInternet) }
        try await svc.changeSettings(in: zone, shuffle: shuffle, loop: loop, autoRadio: autoRadio)
    }

    public func seek(toSeconds seconds: Int, in zone: ZoneID) async throws {
        guard let svc = transportSvc else { throw URLError(.notConnectedToInternet) }
        try await svc.seek(toSeconds: seconds, in: zone)
    }

    public func subscribeQueueRaw(for zone: ZoneID, maxItemCount: Int = 100) async throws -> AsyncThrowingStream<Data, Error> {
        guard let svc = transportSvc else { throw URLError(.notConnectedToInternet) }
        return await svc.subscribeQueueRaw(for: zone, maxItemCount: maxItemCount)
    }

    public func queue(for zone: ZoneID, maxItemCount: Int = 100) async throws -> AsyncThrowingStream<[QueueItem], Error> {
        guard let svc = transportSvc else { throw URLError(.notConnectedToInternet) }
        return await svc.subscribeQueue(for: zone, maxItemCount: maxItemCount)
    }

    public func getQueue(for zone: ZoneID, maxItemCount: Int = 100) async throws -> [QueueItem] {
        guard let svc = transportSvc else { throw URLError(.notConnectedToInternet) }
        return try await svc.getQueue(for: zone, maxItemCount: maxItemCount)
    }

    public func groupOutputs(_ outputIds: [String]) async throws {
        guard let svc = transportSvc else { throw URLError(.notConnectedToInternet) }
        try await svc.groupOutputs(outputIds)
    }

    public func ungroupOutputs(_ outputIds: [String]) async throws {
        guard let svc = transportSvc else { throw URLError(.notConnectedToInternet) }
        try await svc.ungroupOutputs(outputIds)
    }

    public func transferZone(from source: ZoneID, to destination: ZoneID) async throws {
        guard let svc = transportSvc else { throw URLError(.notConnectedToInternet) }
        try await svc.transferZone(from: source, to: destination)
    }

    public func playFromQueue(queueItemId: Int, in zone: ZoneID) async throws {
        guard let svc = transportSvc else { throw URLError(.notConnectedToInternet) }
        try await svc.playFromQueue(queueItemId: queueItemId, in: zone)
    }

    public func image(_ key: ImageKey, scale: ImageScale = .medium) async throws -> Data {
        guard let images else { throw URLError(.notConnectedToInternet) }
        return try await images.get(key, scale: scale)
    }

    public func searchAndPlay(
        query: String,
        zone: ZoneID,
        action: BrowseAction = .playNow,
        match: PlayMatch? = nil
    ) async throws -> PlayResult {
        guard let svc = browseSvc else { throw URLError(.notConnectedToInternet) }
        return try await svc.searchAndPlay(query: query, zone: zone, action: action, match: match)
    }

    public func search(query: String, limitPerCategory: Int = 10) async throws -> SearchResults {
        guard let svc = browseSvc else { throw URLError(.notConnectedToInternet) }
        return try await svc.search(query: query, limitPerCategory: limitPerCategory)
    }

    public func browseLibrary(
        hierarchy: String = "browse",
        itemKey: String? = nil,
        sessionKey: String? = nil,
        limit: Int = 100
    ) async throws -> BrowseService.LibraryBrowseResult {
        guard let svc = browseSvc else { throw URLError(.notConnectedToInternet) }
        return try await svc.browseLibrary(
            hierarchy: hierarchy,
            itemKey: itemKey,
            sessionKey: sessionKey,
            limit: limit
        )
    }

    public func playByItemKey(
        itemKey: String,
        sessionKey: String,
        hierarchy: String = "browse",
        zone: ZoneID,
        action: BrowseAction = .playNow
    ) async throws -> PlayResult {
        guard let svc = browseSvc else { throw URLError(.notConnectedToInternet) }
        return try await svc.playByItemKey(
            itemKey: itemKey,
            sessionKey: sessionKey,
            hierarchy: hierarchy,
            zone: zone,
            action: action
        )
    }

    public func albumTracks(title: String, artist: String?, imageKey: ImageKey?) async throws -> AlbumTrackList? {
        guard let svc = browseSvc else { throw URLError(.notConnectedToInternet) }
        return try await svc.albumTracks(title: title, artist: artist, imageKey: imageKey)
    }

    /// CHANGES PLAYBACK: re-queues the album on `zone` via browse.
    public func playAlbum(title: String, artist: String?, imageKey: ImageKey?, zone: ZoneID) async throws {
        guard let svc = browseSvc else { throw URLError(.notConnectedToInternet) }
        try await svc.playAlbum(title: title, artist: artist, imageKey: imageKey, zone: zone)
    }

    /// Queues the album's tracks from position `from` (1-based, as
    /// `albumTracks` numbers them) through the album's last track on `zone`.
    /// CHANGES THE QUEUE.
    ///
    /// `.auto` appends exactly when nothing follows the current item; "Queue"
    /// on an idle or empty zone may start playback (unverified). See
    /// `BrowseService.queueAlbumTracks` for the modes, the current-track
    /// check and the errors; the queue is read with
    /// `TransportService.queueState(for:)`, one fresh snapshot per check.
    public func queueAlbumTracks(
        title: String, artist: String?, imageKey: ImageKey?,
        from: Int, zone: ZoneID, mode: AlbumQueueMode = .auto
    ) async throws -> AlbumQueueResult {
        guard let browse = browseSvc, let transport = transportSvc else {
            throw URLError(.notConnectedToInternet)
        }
        return try await browse.queueAlbumTracks(
            title: title, artist: artist, imageKey: imageKey,
            from: from, zone: zone, mode: mode,
            queueState: { try await transport.queueState(for: zone) })
    }

    public func walkLibrary(
        into sink: any LibraryWalkSink,
        progress: @escaping @Sendable (LibraryWalkProgress) -> Void = { _ in }
    ) async throws {
        guard let svc = browseSvc else { throw URLError(.notConnectedToInternet) }
        try await svc.walkLibrary(into: sink, progress: progress)
    }

    private func startZonePump(gen: UInt64) {
        pumpTask?.cancel()
        pumpTask = Task { [weak self] in
            await self?.pumpZones(gen: gen)
        }
    }

    private func pumpZones(gen: UInt64) async {
        guard let svc = transportSvc else { return }
        let stream = await svc.subscribeZones()
        do {
            for try await zs in stream {
                zonesContinuation.yield(zs)
            }
        } catch is CancellationError {
            // Explicit disconnect — leave state alone.
            return
        } catch {
            // Cancellation may surface as a non-CancellationError when bridged
            // through URLSession (NSURLErrorCancelled); treat any cancelled
            // task as an intentional teardown rather than a stream failure.
            if Task.isCancelled { return }
            log.error("zone stream failed: \(error.localizedDescription, privacy: .public)")
            startReconnect(after: gen)
        }
    }

    /// Starts the retry loop in its own task, unless the session whose pump
    /// saw the drop has already been superseded.
    private func startReconnect(after sessionGen: UInt64) {
        guard sessionGen == connectionGeneration else { return }
        guard let core = lastCore else {
            setState(.failed("No core to reconnect to"))
            return
        }
        // The retry loop shares one generation across all attempts so a
        // user-initiated disconnect mid-sequence breaks out at the next
        // checkpoint. The inner connect(_:gen:) reuses our gen so its own
        // suspension checks line up.
        let gen = bumpGeneration()
        let droppedAt = ContinuousClock.now
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            await self?.reconnect(to: core, gen: gen, droppedAt: droppedAt)
        }
    }

    /// Backoff before attempt `n` (1-based): 1, 2, 4, 8, 16 s, capped at 30.
    static func reconnectBackoff(attempt: Int) -> Duration {
        .seconds(min(30, 1 << min(attempt - 1, 5)))
    }

    private func reconnect(to core: DiscoveredCore, gen: UInt64, droppedAt: ContinuousClock.Instant) async {
        // A superseded loop leaves reconnectTask alone: it may hold a newer loop.
        defer { if gen == connectionGeneration { reconnectTask = nil } }
        for attempt in 1...Self.maxReconnectAttempts {
            guard gen == connectionGeneration, !Task.isCancelled else { return }
            setState(.reconnecting(attempt: attempt))
            do {
                try await reconnectSleep(Self.reconnectBackoff(attempt: attempt))
            } catch {
                // Cancelled by disconnect() or a new connect(_:): stop here.
                return
            }
            guard gen == connectionGeneration, !Task.isCancelled else { return }
            do {
                try await connect(core, gen: gen)
                // connect(_:gen:) returns quietly when superseded.
                guard gen == connectionGeneration else { return }
                let outage = ContinuousClock.now - droppedAt
                log.notice("reconnected on attempt \(attempt) after an outage of \(outage.formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 1))), privacy: .public)")
                return
            } catch {
                // An explicit disconnect (or newer connect) cancels this task
                // or bumps the generation; that is not a failed try.
                if Task.isCancelled || gen != connectionGeneration { return }
                failedReconnectAttempts += 1
                log.error("reconnect attempt \(attempt) failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        guard gen == connectionGeneration, !Task.isCancelled else { return }
        log.error("reconnect attempts exhausted after \(Self.maxReconnectAttempts) tries")
        setState(.failed("Reconnect attempts exhausted"))
    }

    private func setState(_ s: ConnectionState) {
        stateContinuation.yield(s)
    }
}

extension RoonClient {
    /// The connected browse service, for tests that drive it directly
    /// (reachable only through `@testable import`).
    func browseServiceForTesting() -> BrowseService? { browseSvc }

    func failedReconnectAttemptsForTesting() -> Int { failedReconnectAttempts }
    func hasReconnectTaskForTesting() -> Bool { reconnectTask != nil }
}
