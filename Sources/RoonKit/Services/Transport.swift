import Foundation
import os

private var queueLog: Logger { RoonKitLog.logger("queue") }

public struct ZoneID: Hashable, Sendable, Codable, RawRepresentable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
}

public struct ImageKey: Hashable, Sendable, Codable, RawRepresentable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
}

public enum ImageScale: String, Sendable, Codable {
    case small, medium, large
}

public struct NowPlaying: Sendable, Equatable, Codable {
    public let oneLine: OneLine?
    public let twoLine: TwoLine?
    public let threeLine: ThreeLine?
    public let imageKey: ImageKey?
    public let length: Int?              // seconds
    public var seekPosition: Int?        // seconds — `var` so seek_changed updates can mutate it in place

    public struct OneLine: Sendable, Equatable, Codable { public let line1: String }
    public struct TwoLine: Sendable, Equatable, Codable {
        public let line1: String
        public let line2: String?
    }
    public struct ThreeLine: Sendable, Equatable, Codable {
        public let line1: String
        public let line2: String?
        public let line3: String?
    }
}

public struct Zone: Sendable, Equatable, Codable, Identifiable {
    public let id: ZoneID
    public let displayName: String
    public let state: State
    public var nowPlaying: NowPlaying?       // `var` for in-place seek_changed updates
    public let isSeekAllowed: Bool
    public let isPauseAllowed: Bool
    public let isPlayAllowed: Bool
    public let isPreviousAllowed: Bool
    public let isNextAllowed: Bool
    public let outputs: [Output]
    public let queueItemsRemaining: Int?
    public let queueTimeRemaining: Int?      // seconds
    public let settings: Settings?

    public struct Settings: Sendable, Equatable, Codable {
        public let shuffle: Bool
        public let loop: String
        public let autoRadio: Bool

        public init(shuffle: Bool, loop: String, autoRadio: Bool) {
            self.shuffle = shuffle
            self.loop = loop
            self.autoRadio = autoRadio
        }
    }

    public init(
        id: ZoneID,
        displayName: String,
        state: State,
        nowPlaying: NowPlaying?,
        isSeekAllowed: Bool,
        isPauseAllowed: Bool,
        isPlayAllowed: Bool,
        isPreviousAllowed: Bool,
        isNextAllowed: Bool,
        outputs: [Output],
        queueItemsRemaining: Int? = nil,
        queueTimeRemaining: Int? = nil,
        settings: Settings? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.state = state
        self.nowPlaying = nowPlaying
        self.isSeekAllowed = isSeekAllowed
        self.isPauseAllowed = isPauseAllowed
        self.isPlayAllowed = isPlayAllowed
        self.isPreviousAllowed = isPreviousAllowed
        self.isNextAllowed = isNextAllowed
        self.outputs = outputs
        self.queueItemsRemaining = queueItemsRemaining
        self.queueTimeRemaining = queueTimeRemaining
        self.settings = settings
    }

    public enum State: String, Sendable, Codable { case playing, paused, loading, stopped }

    public struct Output: Sendable, Equatable, Codable, Identifiable {
        public let id: String
        public let displayName: String
        public let volume: Volume?

        enum CodingKeys: String, CodingKey {
            case id = "outputId"  // becomes "output_id" via snake_case strategy
            case displayName, volume
        }
    }

    public struct Volume: Sendable, Equatable, Codable {
        public let value: Int
        public let min: Int
        public let max: Int
        public let isMuted: Bool

        public init(value: Int, min: Int, max: Int, isMuted: Bool) {
            self.value = value
            self.min = min
            self.max = max
            self.isMuted = isMuted
        }
    }

    enum CodingKeys: String, CodingKey {
        case id = "zoneId"     // becomes "zone_id" via snake_case strategy
        case displayName, state, nowPlaying, isSeekAllowed, isPauseAllowed, isPlayAllowed, isPreviousAllowed, isNextAllowed, outputs
        case queueItemsRemaining, queueTimeRemaining, settings
    }
}

public enum TransportAction: String, Sendable {
    case play, pause
    case playPause = "playpause"
    case stop, next, previous
}

public enum RoonJSON {
    public static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }()
    public static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        return e
    }()
}

/// Wire-format service identifiers as Roon expects them.
public enum RoonService {
    public static let registry  = "com.roonlabs.registry:1"
    public static let transport = "com.roonlabs.transport:2"
    public static let image     = "com.roonlabs.image:1"
    public static let browse    = "com.roonlabs.browse:1"
    /// Heartbeat — Roon sends `<service>/ping` REQUESTs periodically and drops
    /// the connection if we don't respond.
    public static let ping      = "com.roonlabs.ping:1"
}

public actor TransportService {
    private let transport: MOOTransport
    /// How long `playFromQueue` waits for a reply Roon 2.75 never sends.
    public static let defaultPlayFromHereReplyWindow: TimeInterval = 1.5
    private let playFromHereReplyWindow: TimeInterval

    public init(transport: MOOTransport, playFromHereReplyWindow: TimeInterval = TransportService.defaultPlayFromHereReplyWindow) {
        self.transport = transport
        self.playFromHereReplyWindow = playFromHereReplyWindow
    }

    public func subscribeZones() async -> AsyncThrowingStream<[Zone], Error> {
        // Roon requires a `subscription_key` STRING — sending `{}` returns InvalidRequest.
        let body = #"{"subscription_key":"zones"}"#
        let raw = await transport.subscribe(
            path: "\(RoonService.transport)/subscribe_zones",
            body: Data(body.utf8),
            unsubscribePath: "\(RoonService.transport)/unsubscribe_zones"
        )
        return AsyncThrowingStream { cont in
            Task {
                do {
                    struct SeekUpdate: Decodable {
                        let zoneId: String
                        let seekPosition: Int?
                        let queueTimeRemaining: Int?
                    }
                    struct Wrapper: Decodable {
                        let zones: [Zone]?
                        let zonesAdded: [Zone]?
                        let zonesChanged: [Zone]?
                        let zonesRemoved: [String]?
                        let zonesSeekChanged: [SeekUpdate]?
                    }
                    var current: [ZoneID: Zone] = [:]
                    for try await body in raw {
                        let w = try RoonJSON.decoder.decode(Wrapper.self, from: body)
                        var didChange = false
                        if let z = w.zones {
                            current = Dictionary(uniqueKeysWithValues: z.map { ($0.id, $0) })
                            didChange = true
                        }
                        for z in w.zonesAdded ?? []   { current[z.id] = z; didChange = true }
                        for z in w.zonesChanged ?? [] { current[z.id] = z; didChange = true }
                        for r in w.zonesRemoved ?? [] {
                            if current.removeValue(forKey: ZoneID(rawValue: r)) != nil { didChange = true }
                        }
                        for s in w.zonesSeekChanged ?? [] {
                            let zid = ZoneID(rawValue: s.zoneId)
                            guard var zone = current[zid], let pos = s.seekPosition else { continue }
                            // Roon occasionally emits past-end seek positions
                            // around track boundaries; clamp so the UI's
                            // progress bar can't overshoot 100%.
                            let clamped: Int
                            if let len = zone.nowPlaying?.length, len > 0 {
                                clamped = max(0, min(pos, len))
                            } else {
                                clamped = max(0, pos)
                            }
                            if zone.nowPlaying?.seekPosition != clamped {
                                zone.nowPlaying?.seekPosition = clamped
                                current[zid] = zone
                                didChange = true
                            }
                        }
                        if didChange {
                            cont.yield(Array(current.values).sorted { $0.id.rawValue < $1.id.rawValue })
                        }
                    }
                    cont.finish()
                } catch {
                    cont.finish(throwing: error)
                }
            }
        }
    }

    public func control(_ action: TransportAction, in zone: ZoneID) async throws {
        let body: [String: Any] = [
            "zone_or_output_id": zone.rawValue,
            "control": action.rawValue,
        ]
        let data = try JSONSerialization.data(withJSONObject: body)
        _ = try await transport.request(path: "\(RoonService.transport)/control", body: data)
    }

    public func setVolume(_ value: Int, outputId: String) async throws {
        let body: [String: Any] = [
            "output_id": outputId,
            "how": "absolute",
            "value": value,
        ]
        let data = try JSONSerialization.data(withJSONObject: body)
        _ = try await transport.request(path: "\(RoonService.transport)/change_volume", body: data)
    }

    public func setMute(_ muted: Bool, outputId: String) async throws {
        let body: [String: Any] = [
            "output_id": outputId,
            "how": muted ? "mute" : "unmute",
        ]
        let data = try JSONSerialization.data(withJSONObject: body)
        _ = try await transport.request(path: "\(RoonService.transport)/mute", body: data)
    }

    /// Change zone-level playback settings: shuffle, loop (repeat), auto_radio.
    /// Roon's `change_settings` accepts any subset — only the supplied fields
    /// are updated. `loop` valid values: `"disabled"`, `"loop"`, `"loop_one"`.
    public func changeSettings(
        in zone: ZoneID,
        shuffle: Bool? = nil,
        loop: String? = nil,
        autoRadio: Bool? = nil
    ) async throws {
        var settings: [String: Any] = [:]
        if let shuffle { settings["shuffle"] = shuffle }
        if let loop { settings["loop"] = loop }
        if let autoRadio { settings["auto_radio"] = autoRadio }
        let body: [String: Any] = [
            "zone_or_output_id": zone.rawValue,
            "settings": settings,
        ]
        let data = try JSONSerialization.data(withJSONObject: body)
        _ = try await transport.request(path: "\(RoonService.transport)/change_settings", body: data)
    }

    /// Adjust volume by a relative delta (positive = louder, negative = quieter).
    /// Roon's `change_volume` accepts `how: "relative"` natively.
    public func adjustVolume(_ delta: Int, outputId: String) async throws {
        let body: [String: Any] = [
            "output_id": outputId,
            "how": "relative",
            "value": delta,
        ]
        let data = try JSONSerialization.data(withJSONObject: body)
        _ = try await transport.request(path: "\(RoonService.transport)/change_volume", body: data)
    }

    /// Seek to an absolute position in the current track, in seconds.
    public func seek(toSeconds seconds: Int, in zone: ZoneID) async throws {
        let body: [String: Any] = [
            "zone_or_output_id": zone.rawValue,
            "how": "absolute",
            "seconds": seconds,
        ]
        let data = try JSONSerialization.data(withJSONObject: body)
        _ = try await transport.request(path: "\(RoonService.transport)/seek", body: data)
    }

    /// Combine multiple outputs into a single synchronized zone. The new
    /// zone's id is whatever Roon assigns; subsequent subscribe_zones snapshots
    /// surface it.
    public func groupOutputs(_ outputIds: [String]) async throws {
        let body: [String: Any] = ["output_ids": outputIds]
        let data = try JSONSerialization.data(withJSONObject: body)
        _ = try await transport.request(path: "\(RoonService.transport)/group_outputs", body: data)
    }

    /// Split the named outputs back into separate zones.
    public func ungroupOutputs(_ outputIds: [String]) async throws {
        let body: [String: Any] = ["output_ids": outputIds]
        let data = try JSONSerialization.data(withJSONObject: body)
        _ = try await transport.request(path: "\(RoonService.transport)/ungroup_outputs", body: data)
    }

    /// Transfer playback (queue + position + state) from one zone/output to
    /// another. The source zone stops; the destination zone starts where the
    /// source left off. Useful for "move the music to the living room".
    public func transferZone(from source: ZoneID, to destination: ZoneID) async throws {
        let body: [String: Any] = [
            "from_zone_or_output_id": source.rawValue,
            "to_zone_or_output_id": destination.rawValue,
        ]
        let data = try JSONSerialization.data(withJSONObject: body)
        _ = try await transport.request(path: "\(RoonService.transport)/transfer_zone", body: data)
    }

    /// Jump to a specific item already in the queue. `queueItemId` comes from
    /// the QueueItem.queueItemId values returned by getQueue.
    ///
    /// Roon 2.75 (build 1725, captured 2026-11-22) acts on `play_from_here` at
    /// once (the zone's `Changed` frame with the new track follows within
    /// milliseconds) but never sends a COMPLETE or CONTINUE for the request.
    /// Waiting for one made every jump "fail" with a timeout 30 s later. So
    /// this waits only `playFromHereReplyWindow`: an error reply inside the
    /// window throws; Success, or no reply at all, returns. Returning means
    /// "sent and not rejected", not "playing": callers that need confirmation
    /// should watch the zone's now-playing.
    public func playFromQueue(queueItemId: Int, in zone: ZoneID) async throws {
        let body: [String: Any] = [
            "zone_or_output_id": zone.rawValue,
            "queue_item_id": queueItemId,
        ]
        let data = try JSONSerialization.data(withJSONObject: body)
        _ = try await transport.requestAllowingNoReply(
            path: "\(RoonService.transport)/play_from_here", body: data,
            replyWindow: playFromHereReplyWindow
        )
    }

    /// Raw `subscribe_queue` bodies, undecoded. Used by protocol-probing tools
    /// and as the transport under `subscribeQueue`.
    ///
    /// Each call gets its own `subscription_key`, which the unsubscribe
    /// re-sends. A key shared per zone would let a late unsubscribe from an
    /// old stream (A -> nil -> A, or the queue toggled off and on) end the
    /// newer subscription on the Core.
    public func subscribeQueueRaw(for zone: ZoneID, maxItemCount: Int = 100) async -> AsyncThrowingStream<Data, Error> {
        let body: [String: Any] = [
            "zone_or_output_id": zone.rawValue,
            "max_item_count": maxItemCount,
            "subscription_key": "queue-\(zone.rawValue)-\(UUID().uuidString)",
        ]
        let data = (try? JSONSerialization.data(withJSONObject: body)) ?? Data("{}".utf8)
        return await transport.subscribe(
            path: "\(RoonService.transport)/subscribe_queue",
            body: data,
            unsubscribePath: "\(RoonService.transport)/unsubscribe_queue"
        )
    }

    /// Live queue for a zone: one `[QueueItem]` per snapshot or applied change.
    /// Roon's `transport:2/get_queue` answers InvalidRequest, so the queue is
    /// only readable through `subscribe_queue`.
    ///
    /// A frame that doesn't decode would leave the list empty (a lost
    /// `Subscribed`) or drifted (a lost `Changed`), so the stream drops that
    /// subscription and opens a new one (fresh `subscription_key`); the new
    /// `Subscribed` snapshot re-syncs the list. Consumers see no gap: the last
    /// list stays until the snapshot arrives. At most one resubscribe per
    /// `resubscribeCooldown`: another undecodable frame inside that window
    /// ends the stream with `QueueError.undecodableFrames`, so a Core whose
    /// every frame fails can't cause a resubscribe loop.
    public func subscribeQueue(
        for zone: ZoneID, maxItemCount: Int = 100,
        resubscribeCooldown: Duration = .seconds(30)
    ) async -> AsyncThrowingStream<[QueueItem], Error> {
        // Boxed so the task can drop its only reference: a raw stream
        // unsubscribes when released, and a plain capture would keep the first
        // one alive for the task's lifetime.
        let first = RawQueueStreamBox(await subscribeQueueRaw(for: zone, maxItemCount: maxItemCount))
        return AsyncThrowingStream { cont in
            let task = Task {
                do {
                    var raw: AsyncThrowingStream<Data, Error>? = first.take()
                    var current: [QueueItem] = []
                    var lastResubscribe: ContinuousClock.Instant?
                    while let stream = raw {
                        raw = nil
                        var undecodable = false
                        for try await body in stream {
                            guard let update = try? RoonJSON.decoder.decode(QueueUpdate.self, from: body) else {
                                undecodable = true
                                break
                            }
                            current = applyQueueUpdate(update, to: current)
                            cont.yield(current)
                        }
                        // Ended by Roon or the socket, not by a bad frame.
                        guard undecodable else { break }
                        let now = ContinuousClock.now
                        if let lastResubscribe, now - lastResubscribe < resubscribeCooldown {
                            queueLog.error("undecodable queue frame for zone \(zone.rawValue, privacy: .public) again within \(resubscribeCooldown, privacy: .public) of resubscribing; ending the subscription")
                            throw QueueError.undecodableFrames
                        }
                        queueLog.error("undecodable queue frame for zone \(zone.rawValue, privacy: .public); resubscribing")
                        lastResubscribe = now
                        // The next `Subscribed` carries the full list.
                        current = []
                        // Releasing `stream` unsubscribes it with its own key.
                        raw = await self.subscribeQueueRaw(for: zone, maxItemCount: maxItemCount)
                    }
                    cont.finish()
                } catch {
                    cont.finish(throwing: error)
                }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }

    public enum QueueError: Error, Equatable {
        /// `getQueue` got no frame in time.
        case timeout
        /// `subscribeQueue` gave up after undecodable frames kept arriving.
        case undecodableFrames
        /// `queueState`'s subscription ended before Roon sent a snapshot.
        case noSnapshot
    }

    /// First snapshot of `subscribeQueue`, then unsubscribes. Throws
    /// `QueueError.timeout` when no snapshot arrives within `timeout` seconds,
    /// but returns `[]` when the calling task is cancelled or the subscription
    /// ends before a frame, so an empty result may not mean an empty queue.
    /// Use `queueState(for:)` for a read that throws in those cases instead.
    public func getQueue(for zone: ZoneID, maxItemCount: Int = 100, timeout: TimeInterval = 10) async throws -> [QueueItem] {
        let stream = await subscribeQueue(for: zone, maxItemCount: maxItemCount)
        return try await withThrowingTaskGroup(of: [QueueItem].self) { group in
            group.addTask {
                for try await items in stream { return items }
                return []
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                throw QueueError.timeout
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { return [] }
            return first
        }
    }

    /// The zone's current queue item and whether anything follows it, from
    /// one `subscribe_queue` snapshot (at most two items), then unsubscribes.
    /// Read-only: never changes the queue or playback. Throws
    /// `QueueError.timeout` when no snapshot arrives within `timeout` seconds.
    ///
    /// Unlike `getQueue`, it never reads a missing snapshot as an empty queue:
    /// it throws `CancellationError` when the calling task is cancelled and
    /// `QueueError.noSnapshot` when the subscription ends before the first
    /// frame. Every path unsubscribes.
    public func queueState(for zone: ZoneID, timeout: TimeInterval = 10) async throws -> ZoneQueueState {
        try Task.checkCancellation()
        let stream = await subscribeQueue(for: zone, maxItemCount: 2)
        let items = try await withThrowingTaskGroup(of: [QueueItem].self) { group in
            group.addTask {
                for try await items in stream { return items }
                // Cancellation ends the iteration quietly; say so.
                try Task.checkCancellation()
                throw QueueError.noSnapshot
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                throw QueueError.timeout
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw QueueError.noSnapshot }
            return first
        }
        try Task.checkCancellation()
        return ZoneQueueState(
            currentQueueItemId: items.first?.queueItemId,
            hasItemsAfterCurrent: items.count > 1)
    }
}

/// Hands its stream over once (`take`), keeping no reference afterwards.
private final class RawQueueStreamBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stream: AsyncThrowingStream<Data, Error>?
    init(_ stream: AsyncThrowingStream<Data, Error>) { self.stream = stream }
    func take() -> AsyncThrowingStream<Data, Error>? {
        lock.withLock {
            defer { stream = nil }
            return stream
        }
    }
}

/// A single item in the playback queue. Reuses NowPlaying's line types since
/// Roon serializes them identically — line1/line2/line3 strings.
public struct QueueItem: Sendable, Equatable, Codable {
    public let queueItemId: Int?
    public let length: Int?       // seconds
    public let imageKey: ImageKey?
    public let oneLine: NowPlaying.OneLine?
    public let twoLine: NowPlaying.TwoLine?
    public let threeLine: NowPlaying.ThreeLine?

    public init(
        queueItemId: Int? = nil,
        length: Int? = nil,
        imageKey: ImageKey? = nil,
        oneLine: NowPlaying.OneLine? = nil,
        twoLine: NowPlaying.TwoLine? = nil,
        threeLine: NowPlaying.ThreeLine? = nil
    ) {
        self.queueItemId = queueItemId
        self.length = length
        self.imageKey = imageKey
        self.oneLine = oneLine
        self.twoLine = twoLine
        self.threeLine = threeLine
    }
}
