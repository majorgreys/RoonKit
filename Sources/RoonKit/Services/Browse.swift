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
    /// Other things the query might have meant, from the search's top level.
    /// They are titles to show or to retry by name (`searchAndPlay` with a
    /// more specific query), not keys to replay: their item keys belong to a
    /// search level the session has since left.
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

/// What a `searchAndPlay` request must resolve to. With one, `searchAndPlay`
/// opens only the search category for `kind` and plays a row whose title is
/// the query (for a track or album, also the query plus a " (…)" / " - …"
/// suffix) and, when `artist` is given, whose subtitle credits that artist.
/// It searches "query artist" first and, when that has no such row, the
/// query alone once. The row's page may only play its own action, open its
/// own Albums bucket, or open a single row that is the same item again
/// (Roon's intermediate album level). Nothing else is ever played.
public struct PlayMatch: Sendable, Equatable {
    public enum Kind: String, Sendable {
        case track, album, artist
    }

    public var kind: Kind
    /// The artist the track or album must be by. Ignored for `.artist`,
    /// where the query itself names the artist. Blank counts as none.
    public var artist: String?

    public init(kind: Kind, artist: String? = nil) {
        self.kind = kind
        self.artist = artist
    }
}

public enum BrowseError: Error, Equatable {
    case noResults
    case noPlayableMatch
    /// A `searchAndPlay` with a `PlayMatch` found no row of that kind (by
    /// that artist, when one was given) with something playable, so it
    /// played nothing. A match throws this, not `noResults`, also when the
    /// search found nothing at all or had no category for the kind.
    /// `artist` is the match's `artist` as given, even for `.artist`.
    case noMatchingItem(kind: PlayMatch.Kind, artist: String?)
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
/// Only the final emission, after the walk reached the end, has
/// `isComplete: true`; a walk that throws never emits one.
public struct LibraryWalkProgress: Sendable, Equatable {
    public let artistsUpserted: Int
    public let albumsUpserted: Int
    public let tracksUpserted: Int
    /// Artists or albums the walk skipped (Roon refused the drill, or the row changed).
    public let failures: Int
    /// Where the walk is, as counts ("artist 12 of 150"); never library names.
    public let currentlyAt: String
    public let isComplete: Bool

    public init(
        artistsUpserted: Int,
        albumsUpserted: Int,
        tracksUpserted: Int,
        failures: Int,
        currentlyAt: String,
        isComplete: Bool
    ) {
        self.artistsUpserted = artistsUpserted
        self.albumsUpserted = albumsUpserted
        self.tracksUpserted = tracksUpserted
        self.failures = failures
        self.currentlyAt = currentlyAt
        self.isComplete = isComplete
    }
}

/// Why `walkLibrary` ended without completing, besides transport errors,
/// cancellation and sink errors (which it rethrows as they are).
public enum LibraryWalkError: Error, Equatable {
    /// Roon listed `artists` artists but every artist drill failed, so the
    /// walk read no albums or tracks. It is not complete: a client that
    /// prunes what a complete walk didn't see would empty its library.
    case everyDrillFailed(artists: Int)
}

/// Protocol-shaped sink for `walkLibrary`. A client's library cache conforms
/// (in its own module). The protocol lives in RoonKit so the walker needs no
/// knowledge of the cache — clients depend on RoonKit, never the reverse.
///
/// The walk hands over names only. Roon's item keys are valid only inside
/// the browse session and list they came from, so none leaves the walk;
/// a client mints its own ids from the names. Track titles come without
/// Roon's "N. " / "D-N " prefix. An error thrown by the sink ends the walk.
public protocol LibraryWalkSink: Sendable {
    func upsertWalkArtist(name: String, imageKey: String?) async throws
    func upsertWalkAlbum(title: String, artistName: String, year: Int?, imageKey: String?) async throws
    func upsertWalkTrack(title: String, albumTitle: String, artistName: String, lengthSec: Int?, imageKey: String?) async throws
    func setWalkCompleted(at: Date) async throws
}

/// Read-side hooks for `searchAndPlay`'s library-first step. Names only:
/// RoonKit never sends a stored id to Roon, because item keys go stale
/// outside the browse session and list they came from. A library hit
/// decides which search category to open (Artists or Albums) and which
/// title to pick there; the keys come from that search.
public protocol LibraryLookup: Sendable {
    /// The library's spelling of an artist whose name equals `name` (case-insensitive), or nil.
    func lookupArtistExact(name: String) async throws -> String?
    /// The library's spelling of an album whose title equals `title`, with its artist's name, or nil.
    func lookupAlbumExact(title: String) async throws -> (title: String, artistName: String?)?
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
    ///
    /// With a `LibraryLookup`, an exact-name library artist (or album) goes
    /// first: the search's Artists (or Albums) category, the row with that
    /// exact title. Every key sent comes from a load in this session.
    public func searchAndPlay(
        query: String,
        zone: ZoneID,
        action: BrowseAction = .playNow,
        multiSessionKey: String? = nil,
        match: PlayMatch? = nil
    ) async throws -> PlayResult {
        let session = multiSessionKey ?? "roonkit-browse-\(UUID().uuidString)"

        if let match {
            return try await searchAndPlay(query: query, match: match, zone: zone, action: action, session: session)
        }

        // Library hits, looked up before any request. A lookup error just
        // means no hit: the usual strategies still run.
        var libraryHits: [(category: String, title: String, artistName: String?)] = []
        if let library {
            let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if let name = try? await library.lookupArtistExact(name: q) {
                libraryHits.append(("Artists", name, nil))
            }
            if let album = try? await library.lookupAlbumExact(title: q) {
                libraryHits.append(("Albums", album.title, album.artistName))
            }
        }

        // Initial search to seed the session and fetch the top-level result
        // shape — also serves as the "no results at all" check before we try
        // any strategy.
        var top = try await anchorSearch(query: query, session: session)
        let topNonHeader = top.items.filter { $0.hint != .header }
        guard !topNonHeader.isEmpty else { throw BrowseError.noResults }

        // Alternates are sourced from the top-level result list — the things
        // a user might have meant. We don't recompute these per strategy.
        var alternatesPool = topNonHeader

        // Strategy 0: library-first. An exact-name artist (or album) in the
        // client's library means the query names it, even when Roon ranks a
        // track of that title first. Open the search's Artists (or Albums)
        // category with keys from the current load, pick the row with that
        // exact title, and play it. Nothing playable there: fall through.
        var topIsCurrent = true
        for hit in libraryHits {
            if !topIsCurrent {
                top = try await anchorSearch(query: query, session: session)
                topIsCurrent = true
            }
            guard top.items.contains(where: { $0.title == hit.category && hasResults($0) && $0.itemKey != nil }) else {
                continue
            }
            topIsCurrent = false
            guard let categoryItems = try await openSearchCategory(hit.category, in: top, session: session) else {
                continue
            }
            let exact = categoryItems.filter { $0.title.lowercased() == hit.title.lowercased() }
            guard let pick = pickBestMatchInList(query: hit.artistName ?? hit.title, in: exact) else { continue }
            if let result = try await drillForAction(
                from: pick,
                session: session,
                action: action,
                zone: zone,
                depth: 1,
                originalQuery: hit.title,
                alternatesPool: alternatesPool,
                topMatched: pick
            ) {
                return result
            }
        }
        // Strategy 0 moved the session off the top level, so its keys are
        // stale: search again (alternates too, so they share the pick's keys).
        if !topIsCurrent {
            top = try await anchorSearch(query: query, session: session)
            alternatesPool = top.items.filter { $0.hint != .header }
        }

        // Strategy 1: direct top-level match (skipping stubs). Reuses the
        // current top-level load.
        if let pick = pickDirectMatch(query: query, in: alternatesPool),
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

            let freshTop = try await anchorSearch(query: query, session: session)
            guard let categoryItems = try await openSearchCategory(categoryName, in: freshTop, session: session),
                  let pick = pickBestMatchInList(query: query, in: categoryItems) else { continue }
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

    /// `searchAndPlay` with a `PlayMatch`: one search, one category, and a
    /// row that is the query by the artist, or nothing played at all. It
    /// never falls back to the unconstrained strategies.
    private func searchAndPlay(
        query: String,
        match: PlayMatch,
        zone: ZoneID,
        action: BrowseAction,
        session: String
    ) async throws -> PlayResult {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = match.kind == .artist ? nil : match.artist?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty
        let notFound = BrowseError.noMatchingItem(kind: match.kind, artist: match.artist)

        // Library-first, for artists and albums only: the library's spelling
        // of the title is tried before the query's. A lookup error is no hit.
        var titles = [q]
        if let library {
            switch match.kind {
            case .artist:
                if let name = try? await library.lookupArtistExact(name: q) {
                    titles.insert(name, at: 0)
                }
            case .album:
                if let album = try? await library.lookupAlbumExact(title: q),
                   album.artistName == nil || artist == nil
                    || Self.normalized(album.artistName!) == Self.normalized(artist!) {
                    titles.insert(album.title, at: 0)
                }
            case .track:
                break
            }
        }

        let category: String
        switch match.kind {
        case .track: category = "Tracks"
        case .album: category = "Albums"
        case .artist: category = "Artists"
        }

        // Roon ranks the artist's rows first when the input names them. When
        // that search has no candidate (it can find nothing at all), search
        // the query alone once, with the same filter.
        var inputs = [q]
        if let artist { inputs.insert("\(q) \(artist)", at: 0) }
        for input in inputs {
            let top = try await anchorSearch(query: input, session: session)
            guard let rows = try await openSearchCategory(category, in: top, session: session, keepZeroRows: true),
                  let pick = pickMatch(in: rows, titles: titles, kind: match.kind, artist: artist) else {
                continue
            }
            guard let result = try await drillForAction(
                from: pick,
                session: session,
                action: action,
                zone: zone,
                depth: 1,
                originalQuery: q,
                alternatesPool: top.items.filter { $0.hint != .header },
                topMatched: pick,
                strict: true
            ) else { throw notFound }
            return result
        }
        throw notFound
    }

    /// The first row by `artist` (when given) whose title is one of
    /// `titles`, tried in order; for tracks and albums, else one that is
    /// the title plus a " (…)" / " - …" suffix. Artists need the exact name.
    /// Rows whose credits start with the artist are tried first, then rows
    /// that credit the artist anywhere: a track's subtitle lists performers
    /// before composers, so a cover that credits the artist only as its
    /// songwriter loses to the artist's own recording.
    private func pickMatch(in rows: [BrowseItem], titles: [String], kind: PlayMatch.Kind, artist: String?) -> BrowseItem? {
        guard let artist else { return pickTitle(in: rows, titles: titles, kind: kind) }
        let led = rows.filter { Self.subtitleLeadsWithArtist($0.subtitle, artist) }
        if let pick = pickTitle(in: led, titles: titles, kind: kind) { return pick }
        let credited = rows.filter { Self.subtitleNamesArtist($0.subtitle, artist) }
        return pickTitle(in: credited, titles: titles, kind: kind)
    }

    private func pickTitle(in candidates: [BrowseItem], titles: [String], kind: PlayMatch.Kind) -> BrowseItem? {
        for title in titles {
            if let exact = candidates.first(where: { Self.normalized($0.title) == Self.normalized(title) }) {
                return exact
            }
            if kind != .artist, let suffixed = candidates.first(where: { Self.titleIsQueryWithSuffix($0.title, title) }) {
                return suffixed
            }
        }
        return nil
    }

    private static func normalized(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// "White Rabbit - Remastered" or "Fearless (Taylor's Version)" for the
    /// query "White Rabbit" or "Fearless"; never "Fearless Hearts".
    static func titleIsQueryWithSuffix(_ title: String, _ query: String) -> Bool {
        let t = normalized(title), q = normalized(query)
        return t.hasPrefix(q + " (") || t.hasPrefix(q + " - ")
    }

    /// True when a row's subtitle credits `artist`. Roon's `[[id|Name]]` link
    /// markup is stripped, then the subtitle is split into credits on ", ",
    /// " / ", " & ", " and ", " feat. ", " ft. " and " with ". A
    /// credit must equal the artist (trimmed, ignoring case): "Bruce
    /// Springsteen & The E Street Band" credits Bruce Springsteen, and
    /// "Jefferson Airplane Tribute Band" does not credit Jefferson Airplane.
    /// An artist whose own name has a separator ("Simon & Garfunkel") matches
    /// the same run of credits. Containing the query is never enough.
    static func subtitleNamesArtist(_ subtitle: String?, _ artist: String) -> Bool {
        guard let subtitle else { return false }
        let credits = splitCredits(strippingLinks(subtitle))
        let wanted = splitCredits(artist)
        guard !wanted.isEmpty, credits.count >= wanted.count else { return false }
        return (0...(credits.count - wanted.count)).contains { i in
            Array(credits[i..<(i + wanted.count)]) == wanted
        }
    }

    /// True when a row's subtitle credits `artist` first: its credits, split
    /// as in `subtitleNamesArtist`, start with the artist's own. A track's
    /// subtitle lists performers before composers, so "Mariah Carey, Walter
    /// Afanasieff" leads with Mariah Carey and "Jonas Kaufmann, …, Mariah
    /// Carey" (her song, his recording) does not. "Bruce Springsteen & The E
    /// Street Band" leads with Bruce Springsteen; "Simon & Garfunkel" leads
    /// with Simon & Garfunkel, not with Garfunkel. Use it to tell whether a
    /// match's lead artist is the one asked for.
    public static func subtitleLeadsWithArtist(_ subtitle: String?, _ artist: String) -> Bool {
        guard let subtitle else { return false }
        let credits = splitCredits(strippingLinks(subtitle))
        let wanted = splitCredits(artist)
        return !wanted.isEmpty && credits.starts(with: wanted)
    }

    /// Roon's `[[id|Name]]` link markup, reduced to the names.
    private static func strippingLinks(_ s: String) -> String {
        s.replacingOccurrences(of: #"\[\[[^|\]]*\|"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "]]", with: "")
    }

    private static func splitCredits(_ s: String) -> [String] {
        s.lowercased()
            .replacingOccurrences(of: #",(?= )| (?:/|&|and|feat\.|ft\.|with)(?= )"#,
                                  with: "\u{1F}", options: .regularExpression)
            .split(separator: "\u{1F}")
            .map { normalized(String($0)) }
            .filter { !$0.isEmpty }
    }

    /// Resets `session` to a new search for `query` and loads its top level.
    /// The keys in the result are valid until the session moves.
    private func anchorSearch(query: String, session: String) async throws -> BrowseLoadResponse {
        _ = try await browse(BrowseRequest(
            hierarchy: "search",
            input: query,
            popAll: true,
            multiSessionKey: session
        ))
        return try await load(hierarchy: "search", multiSessionKey: session)
    }

    /// Opens the category header `name` (Artists, Albums, Tracks) of `top`,
    /// which must be the session's current load, and returns its rows
    /// without headers or stubs. Nil when `top` has no such header with
    /// results and a key. With `keepZeroRows`, rows whose subtitle starts
    /// "0 " stay: Roon labels every streaming-only artist "0 Albums".
    private func openSearchCategory(
        _ name: String, in top: BrowseLoadResponse, session: String, keepZeroRows: Bool = false
    ) async throws -> [BrowseItem]? {
        guard let header = top.items.first(where: { $0.title == name && hasResults($0) }),
              let key = header.itemKey else { return nil }
        _ = try await browse(BrowseRequest(
            hierarchy: "search",
            itemKey: key,
            multiSessionKey: session
        ))
        let loaded = try await load(hierarchy: "search", multiSessionKey: session)
        return loaded.items.filter { $0.hint != .header && (keepZeroRows || !isStub($0)) }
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

    /// Minimum time between two Roon requests during `walkLibrary`
    /// (100 ms ⇒ at most 10 requests a second). Tests set it to zero.
    private var walkRequestInterval: Duration = .milliseconds(100)

    func setWalkRequestInterval(_ interval: Duration) {
        walkRequestInterval = interval
    }

    /// A walk's own browse session: where it is in the stack, its pacing and its counts.
    private struct WalkState {
        let session: String
        /// Level of the session's current list, as Roon last reported it.
        var level = 0
        var lastRequest: ContinuousClock.Instant?
        var artists = 0
        var albums = 0
        var tracks = 0
        var failures = 0
        /// Artists that couldn't be opened or read, a subset of `failures`.
        var artistFailures = 0

        init(session: String) { self.session = session }

        func progress(_ at: String, complete: Bool = false) -> LibraryWalkProgress {
            LibraryWalkProgress(
                artistsUpserted: artists, albumsUpserted: albums, tracksUpserted: tracks,
                failures: failures, currentlyAt: at, isComplete: complete)
        }
    }

    /// A drill Roon answered without opening a list.
    private struct WalkDrillNotAList: Error {}

    /// Walks Roon's `browse` hierarchy: Library → Artists → each artist's
    /// albums → each album's tracks, and hands the sink names (never item
    /// keys: those only mean something inside this walk's browse session).
    ///
    /// Item keys are only valid in the list they came from, so the walk goes
    /// by position. For artist `i` it pops back to the Artists list, reads
    /// the row at offset `i` again for a fresh key, opens it and pages the
    /// artist's albums. For album `j` it pops back to that album list, reads
    /// row `j` again, opens it and pages the tracks. A row whose title no
    /// longer matches (the library changed under the walk) is skipped.
    ///
    /// Roon answering one artist's or album's drill with an error, not with
    /// a list, or with a list under another title counts in `failures`, and
    /// the walk moves on without saving anything under that item. (Titles
    /// are compared trimmed and ignoring case.) If every artist's drill
    /// failed the walk throws `LibraryWalkError.everyDrillFailed` instead of
    /// completing. A transport
    /// error (closed socket, timeout), a sink error or a cancellation ends
    /// the walk with that error, without `setWalkCompleted`: the walk is
    /// complete only when it reached the end.
    ///
    /// Requests are paced at most 10 a second. The walk uses its own
    /// `multi_session_key`, so it never disturbs other browse sessions.
    public func walkLibrary(
        into sink: any LibraryWalkSink,
        progress: @escaping @Sendable (LibraryWalkProgress) -> Void = { _ in }
    ) async throws {
        var st = WalkState(session: "roonkit-walk-\(UUID().uuidString)")

        // 1. Anchor at the top of the browse hierarchy.
        let top = try await walkBrowse(BrowseRequest(hierarchy: "browse", popAll: true, multiSessionKey: st.session), &st)
        st.level = top.list?.level ?? 0
        var libraryItems = try await walkPage(&st)

        // 2. Open Library when there is one (some Cores list its contents at the top).
        if let library = libraryItems.first(where: { $0.item.title.lowercased() == "library" }),
           let key = library.item.itemKey {
            try await walkDrill(key, &st)
            libraryItems = try await walkPage(&st)
        }

        // 3. Open Artists. Without one there is nothing to walk, and an empty
        //    walk must not read as complete (a client would prune its cache).
        guard let artistsNode = libraryItems.first(where: { $0.item.title.lowercased() == "artists" }),
              let artistsKey = artistsNode.item.itemKey else {
            throw BrowseError.protocolViolation("walk: no Artists list in the browse hierarchy")
        }
        try await walkDrill(artistsKey, &st)
        let artistsLevel = st.level

        // 4. Page the artists and save them.
        let artists = try await walkPage(&st).filter { Self.isWalkEntry($0.item) }
        for artist in artists {
            try await sink.upsertWalkArtist(name: artist.item.title, imageKey: artist.item.imageKey)
            st.artists += 1
        }
        progress(st.progress("indexed \(st.artists) artists"))

        // 5. Each artist's albums and tracks.
        for (index, artist) in artists.enumerated() {
            do {
                try await walkPop(to: artistsLevel, &st)
                let key = try await walkFreshKey(at: artist.offset, title: artist.item.title, &st)
                try await walkDrill(key, expecting: artist.item.title, &st)
                try await walkArtist(named: artist.item.title, into: sink, &st)
            } catch where Self.isSkippableWalkFailure(error) {
                // The artist itself (its drill, re-read or page); album
                // failures are counted inside walkArtist and don't reach here.
                st.failures += 1
                st.artistFailures += 1
            }
            progress(st.progress("artist \(index + 1) of \(artists.count)"))
        }

        // Every artist failing is a Core refusing the walk, not a library
        // with no albums: reporting that complete would let a client prune
        // everything it has.
        if !artists.isEmpty && st.artistFailures == artists.count {
            throw LibraryWalkError.everyDrillFailed(artists: artists.count)
        }
        try await sink.setWalkCompleted(at: Date())
        progress(st.progress("complete", complete: true))
    }

    /// Reads an opened artist: its albums (directly, or under an "Albums"
    /// row) and each album's tracks. Album drill failures are counted here.
    private func walkArtist(named artistName: String, into sink: any LibraryWalkSink, _ st: inout WalkState) async throws {
        var rows = try await walkPage(&st)
        if let section = rows.first(where: { $0.item.title.lowercased() == "albums" && $0.item.hint == .list }),
           let key = section.item.itemKey {
            try await walkDrill(key, expecting: section.item.title, &st)
            rows = try await walkPage(&st)
        }
        let albumsLevel = st.level
        let albums = rows.filter { Self.isWalkEntry($0.item) && $0.item.hint != .actionList }

        for album in albums {
            try await sink.upsertWalkAlbum(
                title: album.item.title, artistName: artistName,
                year: parseYear(album.item.subtitle), imageKey: album.item.imageKey)
            st.albums += 1
            do {
                try await walkPop(to: albumsLevel, &st)
                let key = try await walkFreshKey(at: album.offset, title: album.item.title, &st)
                try await walkDrill(key, expecting: album.item.title, &st)
                let tracks = try await walkPage(&st).filter { Self.isWalkEntry($0.item) && $0.item.hint != .action }
                for track in tracks {
                    try await sink.upsertWalkTrack(
                        title: Self.stripTrackNumber(track.item.title), albumTitle: album.item.title,
                        artistName: artistName, lengthSec: parseTrackLength(track.item.subtitle),
                        imageKey: track.item.imageKey)
                    st.tracks += 1
                }
            } catch where Self.isSkippableWalkFailure(error) {
                st.failures += 1
            }
        }
    }

    /// Titles equal after trimming whitespace, ignoring case.
    private static func sameTitle(_ a: String, _ b: String) -> Bool {
        a.trimmingCharacters(in: .whitespacesAndNewlines)
            .caseInsensitiveCompare(b.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
    }

    /// Rows a walk saves: not headers, not "Play Artist"/"Play Album", and
    /// with a key to open.
    private static func isWalkEntry(_ item: BrowseItem) -> Bool {
        item.hint != .header && item.itemKey != nil
            && !BrowseAction.playNow.titleKeywords.contains(item.title.lowercased())
    }

    /// Roon refused or didn't open one item: count it and go on. Everything
    /// else (transport errors, cancellation, sink errors) ends the walk.
    private static func isSkippableWalkFailure(_ error: Error) -> Bool {
        if case MOOTransport.TransportError.completedNonSuccess = error { return true }
        return error is WalkDrillNotAList || error is DecodingError
    }

    /// Waits until the next request may go out, then marks it sent.
    private func walkPace(_ st: inout WalkState) async throws {
        try Task.checkCancellation()
        let clock = ContinuousClock()
        if let last = st.lastRequest {
            let next = last.advanced(by: walkRequestInterval)
            if clock.now < next { try await Task.sleep(until: next, clock: clock) }
        }
        st.lastRequest = clock.now
    }

    private func walkBrowse(_ request: BrowseRequest, _ st: inout WalkState) async throws -> BrowseResponse {
        try await walkPace(&st)
        return try await browse(request)
    }

    private func walkLoad(offset: Int, count: Int, _ st: inout WalkState) async throws -> BrowseLoadResponse {
        try await walkPace(&st)
        return try await load(offset: offset, count: count, hierarchy: "browse", multiSessionKey: st.session)
    }

    /// Opens `key` from the current list. With `expecting`, the opened list
    /// must carry that title when Roon reports one; otherwise Roon opened
    /// something else and the drill throws `WalkDrillNotAList`.
    private func walkDrill(_ key: String, expecting title: String? = nil, _ st: inout WalkState) async throws {
        let r = try await walkBrowse(BrowseRequest(hierarchy: "browse", itemKey: key, multiSessionKey: st.session), &st)
        guard r.isError != true, r.action == "list" else { throw WalkDrillNotAList() }
        if let title, let opened = r.list?.title, !Self.sameTitle(opened, title) {
            // The stack did move: record where, so the next pop is right.
            st.level = r.list?.level ?? st.level + 1
            throw WalkDrillNotAList()
        }
        st.level = r.list?.level ?? st.level + 1
    }

    /// Pops back up to `level`; a no-op when already there.
    private func walkPop(to level: Int, _ st: inout WalkState) async throws {
        guard st.level > level else { return }
        let r = try await walkBrowse(BrowseRequest(
            hierarchy: "browse", popLevels: st.level - level, multiSessionKey: st.session), &st)
        st.level = r.list?.level ?? level
        guard st.level == level else {
            throw BrowseError.protocolViolation("walk: popped to level \(st.level), wanted \(level)")
        }
    }

    /// Re-reads the row at `offset` of the current list for a key that is
    /// valid now. Throws `WalkDrillNotAList` when the row is gone or renamed.
    private func walkFreshKey(at offset: Int, title: String, _ st: inout WalkState) async throws -> String {
        let page = try await walkLoad(offset: offset, count: 1, &st)
        guard let row = page.items.first, row.title == title, let key = row.itemKey else {
            throw WalkDrillNotAList()
        }
        return key
    }

    /// Pages the current list to its end; each row keeps its offset in the list.
    private func walkPage(_ st: inout WalkState) async throws -> [(offset: Int, item: BrowseItem)] {
        let pageSize = 100
        var rows: [(offset: Int, item: BrowseItem)] = []
        while true {
            let page = try await walkLoad(offset: rows.count, count: pageSize, &st)
            let start = rows.count
            rows.append(contentsOf: page.items.enumerated().map { (start + $0.offset, $0.element) })
            if page.items.count < pageSize { break }
            if let total = page.list?.count, rows.count >= total { break }
        }
        return rows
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
        hierarchy: String = "search",
        strict: Bool = false
    ) async throws -> PlayResult? {
        guard depth < Self.maxDrillDepth, let key = item.itemKey else { return nil }

        _ = try await browse(BrowseRequest(
            hierarchy: hierarchy,
            itemKey: key,
            multiSessionKey: session
        ))
        let loaded = try await load(hierarchy: hierarchy, multiSessionKey: session)
        let items = loaded.items

        // Strict (a `PlayMatch`): Roon can put an intermediate level under
        // the matched row, a page whose only row is the same item again
        // (same title, and same image when the row has one), as a `list`
        // (Roon 2.75 albums) or an `action_list` (tracks). Descend through
        // it, still strictly, within `maxDrillDepth`. This runs before the
        // action check: the wrapper's title is the item's, and a title like
        // "Radio City" would otherwise be taken for an action.
        if strict, let wrapper = sameItemWrapper(in: items, of: item) {
            return try await drillForAction(
                from: wrapper,
                session: session,
                action: action,
                zone: zone,
                depth: depth + 1,
                originalQuery: originalQuery,
                alternatesPool: alternatesPool,
                topMatched: topMatched,
                hierarchy: hierarchy,
                strict: true
            )
        }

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
            // Only an `action_list` row ("Play Artist", "Play Album") opens
            // a sub-list of actions to press. After a real `action`, a
            // `list` reply means Roon stepped back a level: the press took.
            if triggerResponse.action == "list" && chosenItem.hint == .actionList {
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

        // Strict (a `PlayMatch`): the matched row's page may only open its
        // own Albums / Top albums bucket, never "Appears On" or the like.
        // The bucket holds the row's own albums, so inside it the usual
        // pick applies.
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
        if strict { return nil }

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

    /// The page's only row when it is `item` again: the same title (trimmed,
    /// case-insensitive) and, when `item` has an image, the same image,
    /// with a key and a `list` or `action_list` hint.
    private func sameItemWrapper(in page: [BrowseItem], of item: BrowseItem) -> BrowseItem? {
        let rows = page.filter { $0.hint != .header }
        guard rows.count == 1, let only = rows.first, only.itemKey != nil,
              only.hint == .list || only.hint == .actionList,
              Self.normalized(only.title) == Self.normalized(item.title) else { return nil }
        if let image = item.imageKey, only.imageKey != image { return nil }
        return only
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

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
