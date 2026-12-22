import Foundation

// MARK: - Wire Types

public enum BrowseHint: String, Sendable, Codable, Equatable {
    case action
    case actionList = "action_list"
    case list
    case `static`
    case header
    case unknown

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = BrowseHint(rawValue: raw) ?? .unknown
    }
}

public struct BrowseList: Sendable, Codable, Equatable {
    public let title: String
    public let count: Int
    public let level: Int
    public let subtitle: String?
    public let imageKey: String?
    public let hint: String?
    public let displayOffset: Int?

    enum CodingKeys: String, CodingKey {
        case title, count, level, subtitle, imageKey, hint, displayOffset
    }
}

public struct BrowseItem: Sendable, Codable, Equatable {
    public let title: String
    public let subtitle: String?
    public let imageKey: String?
    public let itemKey: String?
    public let hint: BrowseHint?

    public init(title: String, subtitle: String? = nil, imageKey: String? = nil, itemKey: String? = nil, hint: BrowseHint? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.imageKey = imageKey
        self.itemKey = itemKey
        self.hint = hint
    }

    enum CodingKeys: String, CodingKey {
        case title, subtitle, imageKey, itemKey, hint
    }
}

public enum BrowseAction: Sendable, Equatable, Hashable {
    case playNow
    case queueNext     // Roon name: "Play From Here" / "Queue Next" — we map "Play Now" variants in matching
    case addToQueue
    case startRadio
    case other(String)

    /// Title strings Roon uses on the action items in an action_list. Match
    /// case-insensitively, first match wins. The variants beyond "play now"
    /// cover the level-specific actions Roon emits at the artist/album/track
    /// levels — verified live: searching "Big Thief" → drilling in produces
    /// "Play Artist" rather than "Play Now".
    public var titleKeywords: [String] {
        switch self {
        case .playNow:     return ["play now", "play artist", "play album", "play track", "play playlist", "play genre"]
        case .queueNext:   return ["queue next", "play next", "add next"]
        case .addToQueue:  return ["add to queue", "queue"]
        case .startRadio:  return ["start radio", "radio"]
        case .other(let s): return [s]
        }
    }

    public var displayName: String {
        switch self {
        case .playNow:     return "play_now"
        case .queueNext:   return "queue_next"
        case .addToQueue:  return "add_to_queue"
        case .startRadio:  return "start_radio"
        case .other(let s): return s
        }
    }

    public static let recognized: [BrowseAction] = [.playNow, .queueNext, .addToQueue, .startRadio]
}

// MARK: - Request / Response

public struct BrowseRequest: Sendable, Equatable {
    public var hierarchy: String
    public var itemKey: String?
    public var input: String?
    public var zoneOrOutputIds: [String]?
    public var pop: Bool?
    public var popAll: Bool?
    public var popLevels: Int?
    public var refreshList: Bool?
    public var setDisplayOffset: Int?
    public var multiSessionKey: String?

    public init(
        hierarchy: String,
        itemKey: String? = nil,
        input: String? = nil,
        zoneOrOutputIds: [String]? = nil,
        pop: Bool? = nil,
        popAll: Bool? = nil,
        popLevels: Int? = nil,
        refreshList: Bool? = nil,
        setDisplayOffset: Int? = nil,
        multiSessionKey: String? = nil
    ) {
        self.hierarchy = hierarchy
        self.itemKey = itemKey
        self.input = input
        self.zoneOrOutputIds = zoneOrOutputIds
        self.pop = pop
        self.popAll = popAll
        self.popLevels = popLevels
        self.refreshList = refreshList
        self.setDisplayOffset = setDisplayOffset
        self.multiSessionKey = multiSessionKey
    }

    func bodyJSON() -> [String: Any] {
        var d: [String: Any] = ["hierarchy": hierarchy]
        if let v = itemKey            { d["item_key"] = v }
        if let v = input              { d["input"] = v }
        // Roon's browse:1 docs: when `zone_or_output_ids` is supplied on a
        // browse request whose target is an action item (e.g. Play Now), the
        // server triggers the action against those zones. Singular
        // `zone_or_output_id` is also accepted; we send the list form.
        if let v = zoneOrOutputIds, !v.isEmpty {
            if v.count == 1 { d["zone_or_output_id"] = v[0] }
            d["zone_or_output_ids"] = v
        }
        if let v = pop                { d["pop"] = v }
        if let v = popAll             { d["pop_all"] = v }
        if let v = popLevels          { d["pop_levels"] = v }
        if let v = refreshList        { d["refresh_list"] = v }
        if let v = setDisplayOffset   { d["set_display_offset"] = v }
        if let v = multiSessionKey    { d["multi_session_key"] = v }
        return d
    }
}

public struct BrowseResponse: Sendable, Codable, Equatable {
    public let action: String?       // "list", "message", "replace_item", "remove_item", "none"
    public let list: BrowseList?
    public let item: BrowseItem?
    public let message: String?
    public let isError: Bool?

    enum CodingKeys: String, CodingKey {
        case action, list, item, message, isError
    }
}

public struct BrowseLoadResponse: Sendable, Codable, Equatable {
    public let items: [BrowseItem]
    public let offset: Int
    public let list: BrowseList?
}

public struct PlayResult: Sendable, Equatable {
    public let matchedItem: BrowseItem?
    public let action: BrowseAction
    public let alternates: [BrowseItem]

    public init(matchedItem: BrowseItem?, action: BrowseAction, alternates: [BrowseItem]) {
        self.matchedItem = matchedItem
        self.action = action
        self.alternates = alternates
    }
}

/// `PlayResult` under a name that stays unambiguous in client modules that
/// declare their own `PlayResult` (`RoonKit.PlayResult` can't be spelled
/// there: the module's `RoonKit` enum shadows the module name).
public typealias BrowsePlayResult = PlayResult

/// Top-level + per-category search results. The orchestrator's pickBestMatch
/// heuristic operates over the same shape, but `search()` exposes the raw
/// hierarchy so an LLM caller can disambiguate ambiguous queries (e.g.
/// "Clipse" matches both a sparse local artist and the streaming catalog's
/// real Clipse — the LLM picks).
public struct SearchResults: Sendable, Equatable {
    public let topLevel: [BrowseItem]
    public let artists: [BrowseItem]
    public let albums: [BrowseItem]
    public let tracks: [BrowseItem]

    public init(topLevel: [BrowseItem] = [], artists: [BrowseItem] = [], albums: [BrowseItem] = [], tracks: [BrowseItem] = []) {
        self.topLevel = topLevel
        self.artists = artists
        self.albums = albums
        self.tracks = tracks
    }
}

public enum BrowseError: Error, Equatable {
    case noResults
    case noPlayableMatch
    case actionNotAvailable(requested: BrowseAction, available: [BrowseAction])
    case protocolViolation(String)
}

// MARK: - Album tracks

public struct AlbumTrack: Sendable, Equatable {
    public let position: Int   // 1-based list order
    public let title: String   // "N. " prefix stripped

    public init(position: Int, title: String) {
        self.position = position
        self.title = title
    }
}

public struct AlbumTrackList: Sendable, Equatable {
    public let title: String
    public let tracks: [AlbumTrack]

    public init(title: String, tracks: [AlbumTrack]) {
        self.title = title
        self.tracks = tracks
    }
}

// MARK: - Library walk

/// Progress emitted while `walkLibrary` is running. Counts are cumulative.
/// Final emission has `isComplete: true`.
public struct LibraryWalkProgress: Sendable, Equatable {
    public let artistsUpserted: Int
    public let albumsUpserted: Int
    public let tracksUpserted: Int
    public let currentlyAt: String
    public let isComplete: Bool

    public init(
        artistsUpserted: Int,
        albumsUpserted: Int,
        tracksUpserted: Int,
        currentlyAt: String,
        isComplete: Bool
    ) {
        self.artistsUpserted = artistsUpserted
        self.albumsUpserted = albumsUpserted
        self.tracksUpserted = tracksUpserted
        self.currentlyAt = currentlyAt
        self.isComplete = isComplete
    }
}

/// Protocol-shaped sink for `walkLibrary`. A client's library cache conforms
/// (in its own module). The protocol lives in RoonKit so the walker needs no
/// knowledge of the cache — clients depend on RoonKit, never the reverse.
public protocol LibraryWalkSink: Sendable {
    func upsertWalkArtist(roonId: String, name: String, imageKey: String?, source: String) async throws
    func upsertWalkAlbum(roonId: String, title: String, artistId: String?, year: Int?, imageKey: String?, source: String) async throws
    func upsertWalkTrack(roonId: String, title: String, albumId: String?, artistId: String?, lengthSec: Int?, imageKey: String?) async throws
    func setWalkCompleted(at: Date) async throws
}

/// Read-side hooks the orchestrator uses for the strategy-0 "library-first"
/// preflight. Mirrored shape: tuples in, no Cached* types — keeps the
/// dependency direction clean (RoonKit knows nothing about the client's cache).
public protocol LibraryLookup: Sendable {
    func lookupArtistExact(name: String) async throws -> (roonId: String, name: String)?
    func artistHasAlbums(roonId: String) async throws -> Bool
    func lookupAlbumExact(title: String) async throws -> (roonId: String, title: String, artistId: String?)?
    func albumHasTracks(roonId: String) async throws -> Bool
}

// MARK: - Service

public actor BrowseService {
    private let transport: MOOTransport
    private let library: (any LibraryLookup)?

    public init(transport: MOOTransport, library: (any LibraryLookup)? = nil) {
        self.transport = transport
        self.library = library
    }

    public func browse(_ opts: BrowseRequest) async throws -> BrowseResponse {
        let body = try JSONSerialization.data(withJSONObject: opts.bodyJSON())
        let raw = try await transport.request(
            path: "\(RoonService.browse)/browse",
            body: body
        )
        // Browse responses to action invocations sometimes return an empty
        // body alongside COMPLETE Success. Treat that as a "no list" response.
        if raw.isEmpty {
            return BrowseResponse(action: nil, list: nil, item: nil, message: nil, isError: nil)
        }
        return try RoonJSON.decoder.decode(BrowseResponse.self, from: raw)
    }

    public func load(
        offset: Int = 0,
        count: Int = 100,
        hierarchy: String? = nil,
        levels: Int? = nil,
        multiSessionKey: String? = nil
    ) async throws -> BrowseLoadResponse {
        var d: [String: Any] = ["offset": offset, "count": count]
        if let hierarchy { d["hierarchy"] = hierarchy }
        if let levels    { d["level"] = levels }
        if let multiSessionKey { d["multi_session_key"] = multiSessionKey }
        let body = try JSONSerialization.data(withJSONObject: d)
        let raw = try await transport.request(
            path: "\(RoonService.browse)/load",
            body: body
        )
        return try RoonJSON.decoder.decode(BrowseLoadResponse.self, from: raw)
    }

    /// Searches and plays the best match. Walks Roon's hierarchy iteratively:
    /// for "Big Thief" against a library with no local Big Thief but Qobuz
    /// connected, the top-level search returns a stub artist (subtitle "0
    /// Albums") AND category headers (Artists / Albums / Tracks with N
    /// Results from streaming sources). We try direct match first, skipping
    /// stubs. If that path produces no play action, we fall back to the
    /// Artists header → drill → first album → play. Then Albums header.
    /// Then Tracks header. Each strategy resets the search session via
    /// `pop_all: true` so we don't leak browse-level state between attempts.
    public func searchAndPlay(
        query: String,
        zone: ZoneID,
        action: BrowseAction = .playNow,
        multiSessionKey: String? = nil
    ) async throws -> PlayResult {
        let session = multiSessionKey ?? "roonkit-browse-\(UUID().uuidString)"

        // Strategy 0: library-first. Skip Roon's `/search` round-trip when an
        // exact-name artist (with albums) or exact-title album (with tracks)
        // is already in the local cache. Drilling straight into the cached
        // roon_id zero-roundtrips the search tier; the existing
        // drillForAction branch handles action discovery + invocation.
        if let library {
            let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if let hit = try? await library.lookupArtistExact(name: q),
               let hasAlbums = try? await library.artistHasAlbums(roonId: hit.roonId), hasAlbums {
                let synthetic = BrowseItem(title: hit.name, subtitle: nil, imageKey: nil, itemKey: hit.roonId, hint: .list)
                if let result = try await drillForAction(
                    from: synthetic,
                    session: session,
                    action: action,
                    zone: zone,
                    depth: 0,
                    originalQuery: query,
                    alternatesPool: [],
                    topMatched: synthetic,
                    hierarchy: "browse"
                ) {
                    return result
                }
            }
            if let hit = try? await library.lookupAlbumExact(title: q),
               let hasTracks = try? await library.albumHasTracks(roonId: hit.roonId), hasTracks {
                let synthetic = BrowseItem(title: hit.title, subtitle: nil, imageKey: nil, itemKey: hit.roonId, hint: .list)
                if let result = try await drillForAction(
                    from: synthetic,
                    session: session,
                    action: action,
                    zone: zone,
                    depth: 0,
                    originalQuery: query,
                    alternatesPool: [],
                    topMatched: synthetic,
                    hierarchy: "browse"
                ) {
                    return result
                }
            }
        }

        // Initial search to seed the session and fetch the top-level result
        // shape — also serves as the "no results at all" check before we try
        // any strategy.
        _ = try await browse(BrowseRequest(
            hierarchy: "search",
            input: query,
            popAll: true,
            multiSessionKey: session
        ))
        let top = try await load(hierarchy: "search", multiSessionKey: session)
        let topNonHeader = top.items.filter { $0.hint != .header }
        guard !topNonHeader.isEmpty else { throw BrowseError.noResults }

        // Alternates are sourced from the top-level result list — the things
        // a user might have meant. We don't recompute these per strategy.
        let alternatesPool = topNonHeader

        // Strategy 1: direct top-level match (skipping stubs). Reuses the
        // already-loaded top level.
        if let pick = pickDirectMatch(query: query, in: topNonHeader),
           let result = try await drillForAction(
               from: pick,
               session: session,
               action: action,
               zone: zone,
               depth: 0,
               originalQuery: query,
               alternatesPool: alternatesPool,
               topMatched: pick
           ) {
            return result
        }

        // Strategies 2–4: category headers (Artists → Albums → Tracks). Each
        // resets the session to top-level then drills into the named header.
        //
        // Critical: must re-load AFTER pop_all + search and use the FRESH
        // item_keys from that load — Roon assigns new level-prefixed keys on
        // every search push (e.g. "15:1" becomes "16:1" after a re-anchor),
        // and the old keys return InvalidItemKey if reused.
        for categoryName in ["Artists", "Albums", "Tracks"] {
            // Quick check using the original top — only re-anchor if the
            // category header actually exists with results AND a usable key.
            // (Some Roon search shapes return header rows with item_key=null;
            // those can't be drilled into so re-anchoring is wasted IO.)
            guard top.items.contains(where: {
                $0.title == categoryName && hasResults($0) && $0.itemKey != nil
            }) else { continue }

            _ = try await browse(BrowseRequest(
                hierarchy: "search",
                input: query,
                popAll: true,
                multiSessionKey: session
            ))
            let freshTop = try await load(hierarchy: "search", multiSessionKey: session)
            guard let freshHeader = freshTop.items.first(where: { $0.title == categoryName && hasResults($0) }),
                  let freshHeaderKey = freshHeader.itemKey else { continue }

            _ = try await browse(BrowseRequest(
                hierarchy: "search",
                itemKey: freshHeaderKey,
                multiSessionKey: session
            ))
            let categoryLoad = try await load(hierarchy: "search", multiSessionKey: session)
            let categoryItems = categoryLoad.items.filter { $0.hint != .header && !isStub($0) }
            guard let pick = pickBestMatchInList(query: query, in: categoryItems) else { continue }
            if let result = try await drillForAction(
                from: pick,
                session: session,
                action: action,
                zone: zone,
                depth: 1,
                originalQuery: query,
                alternatesPool: alternatesPool,
                topMatched: pick
            ) {
                return result
            }
        }

        throw BrowseError.noPlayableMatch
    }

    // MARK: - Discovery (search without acting)

    /// Searches Roon and returns top-level + per-category candidates without
    /// triggering playback. Caller (typically an LLM via the `search` MCP
    /// tool) picks the right candidate then invokes `play(query: ...)` with
    /// a more specific title.
    ///
    /// Roundtrips: 2 (initial search + load) + 2 per requested category. With
    /// the default of artists+albums+tracks, that's 8 total — acceptable for
    /// an interactive disambiguation tool.
    public func search(
        query: String,
        limitPerCategory: Int = 10,
        multiSessionKey: String? = nil
    ) async throws -> SearchResults {
        let session = multiSessionKey ?? "roonkit-search-\(UUID().uuidString)"

        // Initial search + load top-level (categories + best-hit stub).
        _ = try await browse(BrowseRequest(
            hierarchy: "search",
            input: query,
            popAll: true,
            multiSessionKey: session
        ))
        let topLoad = try await load(hierarchy: "search", multiSessionKey: session)
        let topItems = topLoad.items.filter { $0.hint != .header }

        var artists: [BrowseItem] = []
        var albums: [BrowseItem] = []
        var tracks: [BrowseItem] = []

        // For each category, re-anchor + drill. Re-anchoring is required because
        // Roon assigns new level-prefixed item_keys after each search push, so
        // we can't just drill into the original top-load's header keys after
        // the previous category drill descended a level. (Same reason as the
        // searchAndPlay strategy 2-4 anchoring — see PR #33.)
        for name in ["Artists", "Albums", "Tracks"] {
            // Quick check: skip if no header for this category in original top
            guard topLoad.items.contains(where: { $0.title == name && hasResults($0) && $0.itemKey != nil }) else { continue }

            _ = try await browse(BrowseRequest(
                hierarchy: "search",
                input: query,
                popAll: true,
                multiSessionKey: session
            ))
            let freshTop = try await load(hierarchy: "search", multiSessionKey: session)
            guard let header = freshTop.items.first(where: { $0.title == name && hasResults($0) }),
                  let key = header.itemKey else { continue }

            _ = try await browse(BrowseRequest(
                hierarchy: "search",
                itemKey: key,
                multiSessionKey: session
            ))
            let categoryLoad = try await load(hierarchy: "search", multiSessionKey: session)
            let items = Array(categoryLoad.items.filter { $0.hint != .header }.prefix(limitPerCategory))

            switch name {
            case "Artists": artists = items
            case "Albums": albums = items
            case "Tracks": tracks = items
            default: break
            }
        }

        return SearchResults(topLevel: topItems, artists: artists, albums: albums, tracks: tracks)
    }

    // MARK: - Library browse (non-search hierarchies)

    public struct LibraryBrowseResult: Sendable, Equatable {
        public let items: [BrowseItem]
        /// Pass back to subsequent browse_library calls to keep the same browse
        /// session open — required because Roon's item_keys are session-scoped
        /// and the LLM's drill follow-ups need the same session to use them.
        public let sessionKey: String
        /// The list metadata Roon returns alongside items (title, level, count).
        public let listTitle: String?
        public let listLevel: Int?

        public init(items: [BrowseItem], sessionKey: String, listTitle: String? = nil, listLevel: Int? = nil) {
            self.items = items
            self.sessionKey = sessionKey
            self.listTitle = listTitle
            self.listLevel = listLevel
        }
    }

    /// Opens or drills into Roon's non-search browse hierarchies. Without
    /// itemKey, anchors at the top of the named hierarchy (default "browse",
    /// the main library). With itemKey, drills into a previously returned
    /// item. Caller must reuse the returned `sessionKey` on subsequent
    /// drill calls — Roon's item_keys are scoped to the browse session.
    public func browseLibrary(
        hierarchy: String = "browse",
        itemKey: String? = nil,
        sessionKey: String? = nil,
        limit: Int = 100
    ) async throws -> LibraryBrowseResult {
        let session = sessionKey ?? "roonkit-lib-\(UUID().uuidString)"

        if let itemKey {
            // Drill into a specific item using the existing session.
            _ = try await browse(BrowseRequest(
                hierarchy: hierarchy,
                itemKey: itemKey,
                multiSessionKey: session
            ))
        } else {
            // Anchor at top with pop_all so any prior level state in this
            // session is reset.
            _ = try await browse(BrowseRequest(
                hierarchy: hierarchy,
                popAll: true,
                multiSessionKey: session
            ))
        }
        let loaded = try await load(hierarchy: hierarchy, multiSessionKey: session)
        let limitedItems = Array(loaded.items.prefix(limit))
        return LibraryBrowseResult(
            items: limitedItems,
            sessionKey: session,
            listTitle: loaded.list?.title,
            listLevel: loaded.list?.level
        )
    }

    // MARK: - Library walk

    /// Walks Roon's `browse` hierarchy: Library → Artists → per-artist albums →
    /// per-album tracks. Upserts everything into `sink` as it goes. Reruns are
    /// safe — `LibraryCache.upsert*` is keyed on `roon_id` and refreshes
    /// `last_seen` on existing rows.
    ///
    /// Item keys returned by Roon are session-scoped, so this uses a unique
    /// `multi_session_key` to avoid collisions with concurrent UI browses.
    /// Per-item drill failures are swallowed (logged via `log`) so a single
    /// rotten artist doesn't kill the whole walk.
    ///
    /// Throttle: ~10 req/sec via a 100ms sleep between paged drills. The walk
    /// runs in a detached task so callers don't block on it.
    public func walkLibrary(
        into sink: any LibraryWalkSink,
        progress: @escaping @Sendable (LibraryWalkProgress) -> Void = { _ in }
    ) async throws {
        let session = "roonkit-walk-\(UUID().uuidString)"
        let pageSize = 100
        let throttleNS: UInt64 = 100_000_000  // 100ms ⇒ ≤10 req/sec
        var artistsUpserted = 0
        var albumsUpserted = 0
        var tracksUpserted = 0

        // 1. Anchor at top of the browse hierarchy.
        _ = try await browse(BrowseRequest(
            hierarchy: "browse",
            popAll: true,
            multiSessionKey: session
        ))
        let topLoad = try await load(hierarchy: "browse", multiSessionKey: session)

        // 2. Find a Library node. Some Roon configurations show the library
        //    contents at the top level directly (no separate "Library" wrapper);
        //    fall through if there's no node titled Library.
        let libraryItems: [BrowseItem]
        if let libraryNode = topLoad.items.first(where: { $0.title.lowercased() == "library" }),
           let libKey = libraryNode.itemKey {
            _ = try await browse(BrowseRequest(
                hierarchy: "browse",
                itemKey: libKey,
                multiSessionKey: session
            ))
            libraryItems = try await load(hierarchy: "browse", multiSessionKey: session).items
        } else {
            libraryItems = topLoad.items
        }

        // 3. Find the Artists list inside Library and drill in.
        guard let artistsNode = libraryItems.first(where: { $0.title.lowercased() == "artists" }),
              let artistsKey = artistsNode.itemKey else {
            // No Artists node at all — emit completion and return.
            progress(LibraryWalkProgress(
                artistsUpserted: 0, albumsUpserted: 0, tracksUpserted: 0,
                currentlyAt: "no artists list found", isComplete: true
            ))
            try? await sink.setWalkCompleted(at: Date())
            return
        }
        _ = try await browse(BrowseRequest(
            hierarchy: "browse",
            itemKey: artistsKey,
            multiSessionKey: session
        ))

        // 4. Page through artists.
        var offset = 0
        var pendingArtists: [BrowseItem] = []
        while true {
            let page = try await load(
                offset: offset,
                count: pageSize,
                hierarchy: "browse",
                multiSessionKey: session
            )
            let items = page.items.filter { $0.hint != .header && $0.itemKey != nil }
            pendingArtists.append(contentsOf: items)
            if page.items.count < pageSize { break }
            offset += page.items.count
            try? await Task.sleep(nanoseconds: throttleNS)
        }

        // Bulk-upsert artists by batches of pageSize so the sink sees periodic
        // commits even if the per-artist drill loop runs long.
        for batch in pendingArtists.chunked(by: pageSize) {
            for artist in batch {
                guard let key = artist.itemKey else { continue }
                try? await sink.upsertWalkArtist(
                    roonId: key,
                    name: artist.title,
                    imageKey: artist.imageKey,
                    source: "library"
                )
                artistsUpserted += 1
            }
            progress(LibraryWalkProgress(
                artistsUpserted: artistsUpserted,
                albumsUpserted: albumsUpserted,
                tracksUpserted: tracksUpserted,
                currentlyAt: "indexed \(artistsUpserted) artists",
                isComplete: false
            ))
        }

        // 5. For each artist, drill in to find albums and (per album) tracks.
        for artist in pendingArtists {
            guard let artistKey = artist.itemKey else { continue }
            do {
                let albumItems = try await drillAlbumsForArtist(
                    artistKey: artistKey,
                    session: session,
                    pageSize: pageSize,
                    throttleNS: throttleNS
                )
                for album in albumItems {
                    guard let albumKey = album.itemKey else { continue }
                    try? await sink.upsertWalkAlbum(
                        roonId: albumKey,
                        title: album.title,
                        artistId: artistKey,
                        year: parseYear(album.subtitle),
                        imageKey: album.imageKey,
                        source: "library"
                    )
                    albumsUpserted += 1

                    // Drill tracks for this album.
                    do {
                        let trackItems = try await drillTracksForAlbum(
                            albumKey: albumKey,
                            session: session,
                            pageSize: pageSize,
                            throttleNS: throttleNS
                        )
                        for track in trackItems {
                            guard let trackKey = track.itemKey else { continue }
                            try? await sink.upsertWalkTrack(
                                roonId: trackKey,
                                title: track.title,
                                albumId: albumKey,
                                artistId: artistKey,
                                lengthSec: parseTrackLength(track.subtitle),
                                imageKey: track.imageKey
                            )
                            tracksUpserted += 1
                        }
                    } catch {
                        // Tracks for this album failed; continue with next album.
                    }
                    try? await Task.sleep(nanoseconds: throttleNS)
                }
                progress(LibraryWalkProgress(
                    artistsUpserted: artistsUpserted,
                    albumsUpserted: albumsUpserted,
                    tracksUpserted: tracksUpserted,
                    currentlyAt: "Albums by \(artist.title)",
                    isComplete: false
                ))
            } catch {
                // Drill into this artist failed; skip to next.
                continue
            }
            try? await Task.sleep(nanoseconds: throttleNS)
        }

        try? await sink.setWalkCompleted(at: Date())
        progress(LibraryWalkProgress(
            artistsUpserted: artistsUpserted,
            albumsUpserted: albumsUpserted,
            tracksUpserted: tracksUpserted,
            currentlyAt: "complete",
            isComplete: true
        ))
    }

    /// Drills into an artist node, looking for an "Albums" sub-section then
    /// paging through it. Some Roon hierarchies present albums directly under
    /// the artist node (no Albums wrapper); we handle both. Returns the album
    /// list items (filtered to ones with item_keys).
    private func drillAlbumsForArtist(
        artistKey: String,
        session: String,
        pageSize: Int,
        throttleNS: UInt64
    ) async throws -> [BrowseItem] {
        _ = try await browse(BrowseRequest(
            hierarchy: "browse",
            itemKey: artistKey,
            multiSessionKey: session
        ))
        let firstLoad = try await load(
            offset: 0,
            count: pageSize,
            hierarchy: "browse",
            multiSessionKey: session
        )
        let firstItems = firstLoad.items

        // If there's an explicit "Albums" sub-section, drill into it.
        if let albumsNode = firstItems.first(where: { $0.title.lowercased() == "albums" }),
           let albumsKey = albumsNode.itemKey {
            _ = try await browse(BrowseRequest(
                hierarchy: "browse",
                itemKey: albumsKey,
                multiSessionKey: session
            ))
            return try await pageAll(session: session, pageSize: pageSize, throttleNS: throttleNS)
        }

        // Otherwise: assume the artist drill returned albums directly.
        var collected = firstItems.filter { $0.hint != .header && $0.itemKey != nil }
        if firstLoad.items.count >= pageSize {
            try? await Task.sleep(nanoseconds: throttleNS)
            var offset = firstLoad.items.count
            while true {
                let page = try await load(
                    offset: offset,
                    count: pageSize,
                    hierarchy: "browse",
                    multiSessionKey: session
                )
                collected.append(contentsOf: page.items.filter { $0.hint != .header && $0.itemKey != nil })
                if page.items.count < pageSize { break }
                offset += page.items.count
                try? await Task.sleep(nanoseconds: throttleNS)
            }
        }
        return collected
    }

    /// Drills into an album, returning the track list items. Roon presents
    /// album pages with header rows + a Play action_list followed by tracks;
    /// the filter keeps anything that's not a header / not action_list.
    private func drillTracksForAlbum(
        albumKey: String,
        session: String,
        pageSize: Int,
        throttleNS: UInt64
    ) async throws -> [BrowseItem] {
        _ = try await browse(BrowseRequest(
            hierarchy: "browse",
            itemKey: albumKey,
            multiSessionKey: session
        ))
        let all = try await pageAll(session: session, pageSize: pageSize, throttleNS: throttleNS)
        return all.filter { $0.hint != .actionList && $0.hint != .header && $0.itemKey != nil }
    }

    /// Pages an open browse level until the count is exhausted.
    private func pageAll(session: String, pageSize: Int, throttleNS: UInt64) async throws -> [BrowseItem] {
        var collected: [BrowseItem] = []
        var offset = 0
        while true {
            let page = try await load(
                offset: offset,
                count: pageSize,
                hierarchy: "browse",
                multiSessionKey: session
            )
            collected.append(contentsOf: page.items)
            if page.items.count < pageSize { break }
            offset += page.items.count
            try? await Task.sleep(nanoseconds: throttleNS)
        }
        return collected
    }

    /// Best-effort year parse from album subtitles like "2019" or "2019 / Indie".
    /// Returns nil if no four-digit year prefix is found.
    private func parseYear(_ subtitle: String?) -> Int? {
        guard let s = subtitle else { return nil }
        var digits = ""
        for ch in s {
            if ch.isNumber { digits.append(ch); if digits.count == 4 { break } }
            else if !digits.isEmpty { break }
            else if !ch.isWhitespace { break }
        }
        return digits.count == 4 ? Int(digits) : nil
    }

    /// Best-effort track-length parse from subtitles like "3:42" or "Disc 1 · 3:42".
    /// Returns nil if no m:ss pattern is found.
    private func parseTrackLength(_ subtitle: String?) -> Int? {
        guard let s = subtitle else { return nil }
        let parts = s.split(whereSeparator: { !$0.isNumber && $0 != ":" })
        for token in parts {
            let bits = token.split(separator: ":")
            if bits.count == 2, let m = Int(bits[0]), let sec = Int(bits[1]), sec < 60 {
                return m * 60 + sec
            }
            if bits.count == 3, let h = Int(bits[0]), let m = Int(bits[1]), let sec = Int(bits[2]) {
                return h * 3600 + m * 60 + sec
            }
        }
        return nil
    }

    // MARK: - Recursive drill

    /// Drills into `from`, loads the result, and either triggers a play
    /// action or recurses into the most promising sub-item. Returns nil if
    /// this branch leads to a dead-end. Bounded by `maxDrillDepth`.
    private static let maxDrillDepth = 4

    private func drillForAction(
        from item: BrowseItem,
        session: String,
        action: BrowseAction,
        zone: ZoneID,
        depth: Int,
        originalQuery: String,
        alternatesPool: [BrowseItem],
        topMatched: BrowseItem,
        hierarchy: String = "search"
    ) async throws -> PlayResult? {
        guard depth < Self.maxDrillDepth, let key = item.itemKey else { return nil }

        _ = try await browse(BrowseRequest(
            hierarchy: hierarchy,
            itemKey: key,
            multiSessionKey: session
        ))
        let loaded = try await load(hierarchy: hierarchy, multiSessionKey: session)
        let items = loaded.items

        // 1. Try to play directly from this load.
        let availableActions = items.compactMap { recognizeAction($0.title) }
        // A queue request never presses an action that replaces playback.
        // It may open an action list ("Play Artist" lists Play Now, Add Next,
        // Queue and Start Radio), but only the requested action is pressed.
        let isQueue = action == .queueNext || action == .addToQueue
        if !availableActions.isEmpty {
            let chosenItem: BrowseItem
            let chosenAction: BrowseAction
            if let direct = items.first(where: { matches(action: action, title: $0.title) }) {
                chosenItem = direct
                chosenAction = action
            } else {
                let priority: [BrowseAction] = [.playNow, .queueNext, .addToQueue, .startRadio]
                let fallback = priority.first(where: { availableActions.contains($0) }) ?? availableActions[0]
                guard let it = items.first(where: { matches(action: fallback, title: $0.title) }) else {
                    return nil
                }
                if isQueue && it.hint != .actionList {
                    throw BrowseError.actionNotAvailable(requested: action, available: availableActions)
                }
                chosenItem = it
                chosenAction = fallback
            }
            var pressedAction = chosenAction
            guard let actionKey = chosenItem.itemKey else {
                throw BrowseError.protocolViolation("action item has no item_key")
            }
            let triggerResponse = try await browse(BrowseRequest(
                hierarchy: hierarchy,
                itemKey: actionKey,
                zoneOrOutputIds: [zone.rawValue],
                multiSessionKey: session
            ))
            if triggerResponse.action == "list" {
                let subLoad = try await load(hierarchy: hierarchy, multiSessionKey: session)
                let actionItems = subLoad.items.filter { $0.hint == .action }
                let requested = actionItems.first(where: { matches(action: action, title: $0.title) })
                if requested == nil && isQueue {
                    throw BrowseError.actionNotAvailable(
                        requested: action, available: actionItems.compactMap { recognizeAction($0.title) })
                }
                let realAction = requested
                    ?? actionItems.first(where: { matches(action: chosenAction, title: $0.title) })
                    ?? actionItems.first(where: { recognizeAction($0.title) != nil })
                    ?? actionItems.first
                if let realAction, let realKey = realAction.itemKey {
                    pressedAction = recognizeAction(realAction.title) ?? chosenAction
                    _ = try await browse(BrowseRequest(
                        hierarchy: hierarchy,
                        itemKey: realKey,
                        zoneOrOutputIds: [zone.rawValue],
                        multiSessionKey: session
                    ))
                }
            }
            let alternates = Array(alternatesPool.prefix(6).filter { $0.itemKey != topMatched.itemKey }.prefix(5))
            return PlayResult(matchedItem: topMatched, action: pressedAction, alternates: alternates)
        }

        let drillable = items.filter { !isStub($0) && $0.hint == .list && $0.itemKey != nil }
        if drillable.isEmpty { return nil }

        if let albumsBucket = drillable.first(where: { $0.title.lowercased() == "albums" || $0.title.lowercased() == "top albums" }) {
            if let result = try await drillForAction(
                from: albumsBucket,
                session: session,
                action: action,
                zone: zone,
                depth: depth + 1,
                originalQuery: originalQuery,
                alternatesPool: alternatesPool,
                topMatched: topMatched,
                hierarchy: hierarchy
            ) {
                return result
            }
        }

        let pick = pickBestMatchInList(query: originalQuery, in: drillable) ?? drillable.first
        guard let pick else { return nil }
        return try await drillForAction(
            from: pick,
            session: session,
            action: action,
            zone: zone,
            depth: depth + 1,
            originalQuery: originalQuery,
            alternatesPool: alternatesPool,
            topMatched: topMatched,
            hierarchy: hierarchy
        )
    }

    /// Trigger playback for an item the LLM previously discovered via
    /// browse_library / list_playlists. Reuses the same drill orchestrator
    /// as searchAndPlay but anchored on a known item_key inside an existing
    /// browse session (the LLM passes back the session_key from the prior
    /// response — Roon's item_keys are session-scoped).
    public func playByItemKey(
        itemKey: String,
        sessionKey: String,
        hierarchy: String = "browse",
        zone: ZoneID,
        action: BrowseAction = .playNow
    ) async throws -> PlayResult {
        let synthetic = BrowseItem(title: "", subtitle: nil, imageKey: nil, itemKey: itemKey, hint: .list)
        if let result = try await drillForAction(
            from: synthetic,
            session: sessionKey,
            action: action,
            zone: zone,
            depth: 0,
            originalQuery: "",
            alternatesPool: [],
            topMatched: synthetic,
            hierarchy: hierarchy
        ) {
            return result
        }
        throw BrowseError.noPlayableMatch
    }

    // MARK: - Album track lookup

    /// Prefix for album-lookup `multi_session_key`s. Each call appends a UUID:
    /// the actor is reentrant at every await, so a shared session would let
    /// concurrent calls clobber each other's current list and item keys.
    public static let albumSessionKeyPrefix = "roonkit-album"

    private static func newAlbumSession() -> String {
        "\(albumSessionKeyPrefix)-\(UUID().uuidString)"
    }

    /// Browse replies that mean the navigation did not happen.
    private func isFailedBrowse(_ r: BrowseResponse) -> Bool {
        r.isError == true || r.action == "message"
    }

    /// Finds an album via search and returns its ordered track list, or nil
    /// when no album matches confidently (or Roon reports an error). Match
    /// order: `imageKey` equality; without an `imageKey`, case-insensitive
    /// title plus (when given) an artist contained in the subtitle.
    public func albumTracks(title: String, artist: String?, imageKey: ImageKey?) async throws -> AlbumTrackList? {
        let session = Self.newAlbumSession()
        guard let (album, rows) = try await albumTrackRows(
            title: title, artist: artist, imageKey: imageKey, session: session) else { return nil }
        let tracks = rows.enumerated().map { idx, item in
            AlbumTrack(position: idx + 1, title: Self.stripTrackNumber(item.title))
        }
        return AlbumTrackList(title: album.title, tracks: tracks)
    }

    /// Search -> Albums -> album page, then the page's track rows in album
    /// order (no headers, no "Play Album"). Row `n - 1` is `AlbumTrack`
    /// position `n`. Nil when no album matches or a browse fails. Read-only.
    private func albumTrackRows(
        title: String, artist: String?, imageKey: ImageKey?, session: String
    ) async throws -> (album: BrowseItem, rows: [BrowseItem])? {
        guard let album = try await findAlbumItem(title: title, artist: artist, imageKey: imageKey, session: session),
              let all = try await openAlbumPage(album, imageKey: imageKey, session: session) else { return nil }
        return (album, all.filter { $0.hint != .header && $0.title.lowercased() != "play album" })
    }

    /// Re-runs the lookup (item keys are session-scoped and go stale) and
    /// triggers "Play Album" then "Play Now" on `zone`. CHANGES PLAYBACK.
    /// Strict: requires rows titled exactly "Play Album" and "Play Now"
    /// (case-insensitive); otherwise throws without triggering any action.
    public func playAlbum(title: String, artist: String?, imageKey: ImageKey?, zone: ZoneID) async throws {
        let session = Self.newAlbumSession()
        guard let album = try await findAlbumItem(title: title, artist: artist, imageKey: imageKey, session: session),
              album.itemKey != nil else {
            throw BrowseError.noResults
        }
        guard let page = try await openAlbumPage(album, imageKey: imageKey, session: session) else {
            throw BrowseError.noPlayableMatch
        }
        guard let playAlbumRow = page.first(where: { $0.title.lowercased() == "play album" && $0.itemKey != nil }),
              let playAlbumKey = playAlbumRow.itemKey else {
            throw BrowseError.noPlayableMatch
        }
        let first = try await browse(BrowseRequest(
            hierarchy: "search", itemKey: playAlbumKey,
            zoneOrOutputIds: [zone.rawValue], multiSessionKey: session))
        guard !isFailedBrowse(first), first.action == "list" else { throw BrowseError.noPlayableMatch }
        let actions = try await load(hierarchy: "search", multiSessionKey: session)
        guard let playNow = actions.items.first(where: { $0.title.lowercased() == "play now" && $0.itemKey != nil }),
              let playNowKey = playNow.itemKey else {
            throw BrowseError.actionNotAvailable(requested: .playNow, available: actions.items.compactMap { recognizeAction($0.title) })
        }
        let final = try await browse(BrowseRequest(
            hierarchy: "search", itemKey: playNowKey,
            zoneOrOutputIds: [zone.rawValue], multiSessionKey: session))
        // Only an explicit error fails here. By now "Play Album" has run, and
        // Roon may answer "Play Now" with an informational (non-error)
        // message; treating that as failure would report an error after
        // playback already changed.
        if final.isError == true { throw BrowseError.noPlayableMatch }
    }

    /// Queues the album's tracks `from` (1-based, as `albumTracks` numbers
    /// them) through the album's last track on `zone`, one track at a time.
    /// CHANGES THE QUEUE.
    ///
    /// Finds the album as `albumTracks` does, then for each track opens its
    /// action list with the zone and presses the action titled exactly (case
    /// insensitive) one of the mode's labels: "Queue" to append, "Add Next"
    /// to add after the current track. Item keys are session-scoped, so every
    /// track after the first re-runs the whole lookup and stops with
    /// `AlbumQueueError.albumPageChanged` if the track list differs.
    ///
    /// `.auto` calls `queueState` once before sending anything: append in
    /// order exactly when nothing follows the current item (an empty queue
    /// included), else add next in reverse. `.appendInOrder` never calls
    /// `queueState`. "Queue" on an idle or empty zone may start playback
    /// (unverified).
    ///
    /// Add next in reverse presses the last track first, so the tracks end
    /// up in album order after the current one (assuming Roon stacks each Add
    /// Next directly after the current track; unverified). It records the
    /// current queue item id before sending anything (the `.auto` read
    /// doubles as this), then calls `queueState` again right before every
    /// press and once after the last: if the id differs (nil, an empty queue, compares equal to
    /// nil), it stops with `AlbumQueueError.currentTrackChanged`. Roon has no
    /// conditional insert, so a track that ends between a check and its press
    /// is caught only by the next check, after one track may already sit in
    /// the wrong place. The check fails closed: if `queueState` throws,
    /// nothing more is pressed.
    ///
    /// Errors after the first press carry the tracks already queued, in album
    /// order; nothing is rolled back. A press answered with a non-error
    /// message counts as queued; one answered with an error or a list is
    /// `AlbumQueueError.actionRejected`. Any other failure (transport error, timeout,
    /// a throwing `queueState`, cancellation) propagates unchanged until a
    /// press has been sent, and becomes `AlbumQueueError.interrupted` after.
    /// Only `action_list` track rows are opened with the zone.
    public func queueAlbumTracks(
        title: String, artist: String?, imageKey: ImageKey?,
        from: Int, zone: ZoneID, mode: AlbumQueueMode = .auto,
        queueState: @Sendable () async throws -> ZoneQueueState
    ) async throws -> AlbumQueueResult {
        // The queue is read before anything is sent; a failed read throws
        // unwrapped, with nothing pressed.
        let resolved: AlbumQueueMode
        var startItemId: Int?
        switch mode {
        case .auto:
            let state = try await queueState()
            resolved = state.hasItemsAfterCurrent ? .nextInReverse : .appendInOrder
            startItemId = state.currentQueueItemId
        case .nextInReverse:
            resolved = mode
            startItemId = try await queueState().currentQueueItemId
        case .appendInOrder:
            resolved = mode
        }
        let labels = resolved == .nextInReverse ? AlbumQueueLabels.addNext : AlbumQueueLabels.append

        let session = Self.newAlbumSession()
        guard let initial = try await albumTrackRows(
            title: title, artist: artist, imageKey: imageKey, session: session) else {
            throw AlbumQueueError.albumNotFound
        }
        let titles = initial.rows.map { Self.stripTrackNumber($0.title) }
        guard from >= 1, from <= titles.count else {
            throw AlbumQueueError.startOutOfRange(from: from, trackCount: titles.count)
        }
        let tracks = titles.enumerated().map { AlbumTrack(position: $0.offset + 1, title: $0.element) }
        var order = Array(tracks[(from - 1)...])
        if resolved == .nextInReverse { order.reverse() }

        var queued: [AlbumTrack] = []
        func inAlbumOrder() -> [AlbumTrack] { queued.sorted { $0.position < $1.position } }
        // Add Next places tracks after the current one, so a different
        // current item means later presses would land elsewhere. Appending
        // does not depend on it and never reads the queue.
        func checkCurrentTrack() async throws {
            guard resolved == .nextInReverse else { return }
            guard try await queueState().currentQueueItemId == startItemId else {
                throw AlbumQueueError.currentTrackChanged(queued: inAlbumOrder())
            }
        }

        var rows = initial.rows
        var pressSent = false
        var inFlight: AlbumTrack?
        do {
            for (index, track) in order.enumerated() {
                if index > 0 {
                    guard let again = try await albumTrackRows(
                        title: title, artist: artist, imageKey: imageKey, session: session),
                          again.rows.map({ Self.stripTrackNumber($0.title) }) == titles else {
                        throw AlbumQueueError.albumPageChanged(queued: inAlbumOrder())
                    }
                    rows = again.rows
                }
                // Opening a row with the zone runs it if it is an action, so
                // only open `action_list` rows.
                let row = rows[track.position - 1]
                guard row.hint == .actionList, let rowKey = row.itemKey else {
                    throw AlbumQueueError.actionNotFound(
                        track: track, wanted: labels, available: [], queued: inAlbumOrder())
                }
                let opened = try await browse(BrowseRequest(
                    hierarchy: "search", itemKey: rowKey,
                    zoneOrOutputIds: [zone.rawValue], multiSessionKey: session))
                guard !isFailedBrowse(opened), opened.action == "list" else {
                    throw AlbumQueueError.actionNotFound(
                        track: track, wanted: labels, available: [], queued: inAlbumOrder())
                }
                // A track's action list is a handful of rows (the capture has
                // four), so one page of `load`'s default 100 holds all of it.
                let actions = try await load(hierarchy: "search", multiSessionKey: session).items
                    .filter { $0.hint == .action }
                guard let actionKey = actions.first(where: {
                    $0.itemKey != nil && labels.contains($0.title.lowercased())
                })?.itemKey else {
                    throw AlbumQueueError.actionNotFound(
                        track: track, wanted: labels, available: actions.map(\.title), queued: inAlbumOrder())
                }
                // Fail closed: if the check throws, nothing more is pressed.
                try await checkCurrentTrack()
                inFlight = track
                pressSent = true
                let reply = try await browse(BrowseRequest(
                    hierarchy: "search", itemKey: actionKey,
                    zoneOrOutputIds: [zone.rawValue], multiSessionKey: session))
                inFlight = nil
                // A list reply means the press opened something instead of
                // running an action: treat it like an error, not as queued.
                if reply.isError == true || reply.action == "list" {
                    throw AlbumQueueError.actionRejected(track: track, message: reply.message, queued: inAlbumOrder())
                }
                queued.append(track)
            }
            // A track that ended during the last press is caught only here.
            try await checkCurrentTrack()
        } catch let error as AlbumQueueError {
            throw error
        } catch {
            // Nothing was sent that could have changed the queue: rethrow as is.
            guard pressSent else { throw error }
            throw AlbumQueueError.interrupted(
                reason: String(describing: error), queued: inAlbumOrder(), uncertain: inFlight)
        }
        return AlbumQueueResult(album: initial.album.title, mode: resolved, queued: inAlbumOrder())
    }

    /// Extra levels `openAlbumPage` will descend through single-item wrapper
    /// lists before giving up on finding the real album page.
    static let maxAlbumWrapperDepth = 2

    /// Opens `album` and returns the items of its album page (the one with
    /// "Play Album" and the tracks), or nil when a browse fails. Roon 2.75
    /// can put an intermediate list between the search result and the album
    /// page whose only item is the album again (same title and image, hint
    /// `list`); this descends through up to `maxAlbumWrapperDepth` of those
    /// and returns nil if the page is still a wrapper after that.
    /// Read-only: it only browses `list` items and loads; never an action.
    private func openAlbumPage(_ album: BrowseItem, imageKey: ImageKey?, session: String) async throws -> [BrowseItem]? {
        guard let key = album.itemKey else { return nil }
        let drill = try await browse(BrowseRequest(hierarchy: "search", itemKey: key, multiSessionKey: session))
        if isFailedBrowse(drill) { return nil }
        var page = try await pageAllItems(hierarchy: "search", session: session)
        for _ in 0..<Self.maxAlbumWrapperDepth {
            guard let wrapper = albumWrapper(in: page, album: album, imageKey: imageKey),
                  let wrapperKey = wrapper.itemKey else { break }
            let next = try await browse(BrowseRequest(hierarchy: "search", itemKey: wrapperKey, multiSessionKey: session))
            if isFailedBrowse(next) || next.action != "list" { return nil }
            page = try await pageAllItems(hierarchy: "search", session: session)
        }
        // Still a wrapper after the bound: not an album page we understand.
        if albumWrapper(in: page, album: album, imageKey: imageKey) != nil { return nil }
        return page
    }

    /// The page's only item when it is the album again rather than a track:
    /// a single `list` row with the album's title (case-insensitive) and,
    /// when `imageKey` is given, that image. Pages with "Play Album" or
    /// track rows never qualify.
    private func albumWrapper(in page: [BrowseItem], album: BrowseItem, imageKey: ImageKey?) -> BrowseItem? {
        let rows = page.filter { $0.hint != .header }
        guard rows.count == 1, let only = rows.first,
              only.hint == .list, only.itemKey != nil,
              only.title.lowercased() == album.title.lowercased() else { return nil }
        if let imageKey, only.imageKey != imageKey.rawValue { return nil }
        return only
    }

    /// Search -> "Albums" category -> matching album item. Leaves the session
    /// positioned at the Albums category list.
    private func findAlbumItem(title: String, artist: String?, imageKey: ImageKey?, session: String) async throws -> BrowseItem? {
        let start = try await browse(BrowseRequest(hierarchy: "search", input: title, popAll: true, multiSessionKey: session))
        if isFailedBrowse(start) { return nil }
        let top = try await load(hierarchy: "search", multiSessionKey: session)
        guard let header = top.items.first(where: { $0.title == "Albums" && hasResults($0) && $0.itemKey != nil }),
              let headerKey = header.itemKey else { return nil }
        let open = try await browse(BrowseRequest(hierarchy: "search", itemKey: headerKey, multiSessionKey: session))
        if isFailedBrowse(open) { return nil }
        let cat = try await pageAllItems(hierarchy: "search", session: session)
        let candidates = cat.filter { $0.hint != .header && $0.itemKey != nil }

        if let imageKey {
            return candidates.first(where: { $0.imageKey == imageKey.rawValue })
        }
        let t = title.lowercased()
        let titled = candidates.filter { $0.title.lowercased() == t }
        guard let artist, !artist.isEmpty else { return titled.first }
        let a = artist.lowercased()
        return titled.first(where: { subtitleArtistMatches($0, a) })
    }

    private func pageAllItems(hierarchy: String, session: String, pageSize: Int = 100) async throws -> [BrowseItem] {
        var collected: [BrowseItem] = []
        var offset = 0
        while true {
            let page = try await load(offset: offset, count: pageSize, hierarchy: hierarchy, multiSessionKey: session)
            collected.append(contentsOf: page.items)
            if page.items.count < pageSize { break }
            offset += page.items.count
        }
        return collected
    }

    /// Strips Roon's track prefix once: "N. " on single-disc albums, "D-N "
    /// on multi-disc ones. Titles without it are unchanged.
    static func stripTrackNumber(_ title: String) -> String {
        title.replacingOccurrences(of: #"^(\d+\.|\d+-\d+)\s+"#, with: "", options: .regularExpression)
    }

    // MARK: - Heuristics

    /// Picks the best top-level match: exact-title or prefix/substring title
    /// match, but only among items that aren't stubs (subtitle "0 Albums" /
    /// "0 Results") and aren't header rows. Returns nil if nothing's viable.
    private func pickDirectMatch(query: String, in items: [BrowseItem]) -> BrowseItem? {
        let q = query.lowercased()
        let viable = items.filter { !isStub($0) && $0.hint != .header }
        if let exact = viable.first(where: { $0.title.lowercased() == q }) { return exact }
        if let prefix = viable.first(where: { $0.title.lowercased().hasPrefix(q) }) { return prefix }
        if let sub = viable.first(where: { $0.title.lowercased().contains(q) }) { return sub }
        return nil
    }

    /// Pick the best match inside an already-filtered list (e.g. inside the
    /// Artists or Albums category). No stub-skipping here because callers
    /// filter first.
    ///
    /// When drilling into Roon's Albums/Tracks results, the same query string
    /// can match two distinct things: a song/album BY the queried artist
    /// (subtitle = artist), OR a song/album TITLED that name by some other
    /// artist (title = query, subtitle = different artist). For a query like
    /// "Big Thief" against 28 search-result albums, items 0-19 are albums
    /// BY Big Thief and items 20-26 are albums named "Big Thief" by random
    /// artists. The user wants the former — so subtitle/artist match wins.
    /// Falls back to title match when no artist-shaped subtitle matches.
    private func pickBestMatchInList(query: String, in items: [BrowseItem]) -> BrowseItem? {
        let q = query.lowercased()

        // 1. Subtitle-as-artist match — Roon writes album/track artists as the
        // subtitle, often wrapped in its own link markup like
        // "[[5601658|Big Thief]]". Strip the markup before matching.
        if let byArtist = items.first(where: { subtitleArtistMatches($0, q) }) {
            return byArtist
        }

        // 2. Title-only matches (less preferred — these are likely sound-alike
        // titles by unrelated artists in a streaming search).
        if let exact = items.first(where: { $0.title.lowercased() == q }) { return exact }
        if let prefix = items.first(where: { $0.title.lowercased().hasPrefix(q) }) { return prefix }
        if let sub = items.first(where: { $0.title.lowercased().contains(q) }) { return sub }
        return items.first
    }

    /// True when the item's subtitle, after stripping Roon's `[[id|name]]`
    /// link markup, contains the query (case-insensitive). Used to identify
    /// "by the queried artist" matches in Albums/Tracks lists.
    private func subtitleArtistMatches(_ item: BrowseItem, _ q: String) -> Bool {
        guard let subtitle = item.subtitle?.lowercased() else { return false }
        let stripped = subtitle
            .replacingOccurrences(of: #"\[\[\d+\|"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "]]", with: "")
        return stripped.contains(q)
    }

    /// Roon flags empty results with subtitles like "0 Albums" / "0 Results".
    /// Drilling into them is always a dead-end, so we skip them in matching.
    private func isStub(_ item: BrowseItem) -> Bool {
        guard let s = item.subtitle?.lowercased() else { return false }
        return s.hasPrefix("0 albums") || s.hasPrefix("0 results") || s.hasPrefix("0 tracks") || s.hasPrefix("0 ")
    }

    /// Counts results from a header subtitle like "28 Results" / "2 Results".
    /// Returns true unless the subtitle clearly indicates zero or is missing.
    private func hasResults(_ item: BrowseItem) -> Bool {
        guard let s = item.subtitle?.lowercased() else { return true }
        return !(s.hasPrefix("0 ") || s.isEmpty)
    }

    private func matches(action: BrowseAction, title: String) -> Bool {
        let t = title.lowercased()
        return action.titleKeywords.contains(where: { t.contains($0) })
    }

    private func recognizeAction(_ title: String) -> BrowseAction? {
        for a in BrowseAction.recognized where matches(action: a, title: title) {
            return a
        }
        return nil
    }
}

private extension Array {
    func chunked(by size: Int) -> [[Element]] {
        guard size > 0 else { return [self] }
        var out: [[Element]] = []
        var i = 0
        while i < count {
            out.append(Array(self[i..<Swift.min(i + size, count)]))
            i += size
        }
        return out
    }
}
