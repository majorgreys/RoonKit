import XCTest
@testable import RoonKit

/// Mock LibraryLookup populated up-front via init. Drives the strategy-0
/// short-circuit in `BrowseService.searchAndPlay` without spinning up a
/// real library cache (which lives in the host app).
final class StubLibraryLookup: LibraryLookup, @unchecked Sendable {
    struct ArtistRow { let roonId: String; let name: String; let albumCount: Int }
    struct AlbumRow  { let roonId: String; let title: String; let artistId: String?; let trackCount: Int }

    private let artists: [ArtistRow]
    private let albums: [AlbumRow]

    init(artists: [ArtistRow] = [], albums: [AlbumRow] = []) {
        self.artists = artists
        self.albums  = albums
    }

    func lookupArtistExact(name: String) async throws -> (roonId: String, name: String)? {
        let needle = name.lowercased()
        guard let hit = artists.first(where: { $0.name.lowercased() == needle }) else { return nil }
        return (hit.roonId, hit.name)
    }
    func artistHasAlbums(roonId: String) async throws -> Bool {
        artists.first(where: { $0.roonId == roonId })?.albumCount ?? 0 > 0
    }
    func lookupAlbumExact(title: String) async throws -> (roonId: String, title: String, artistId: String?)? {
        let needle = title.lowercased()
        guard let hit = albums.first(where: { $0.title.lowercased() == needle }) else { return nil }
        return (hit.roonId, hit.title, hit.artistId)
    }
    func albumHasTracks(roonId: String) async throws -> Bool {
        albums.first(where: { $0.roonId == roonId })?.trackCount ?? 0 > 0
    }
}

final class BrowseLibraryFirstTests: XCTestCase {

    /// Roon's reply when drilling into the artist key — straight to an
    /// action_list with Play Artist. searchAndPlay should never hit /search
    /// when the cache has an exact-match artist.
    private let drillBrowseJSON = #"""
    { "action": "list", "list": { "title": "Big Thief", "count": 1, "level": 1, "subtitle": null, "image_key": null, "hint": "action_list" } }
    """#

    private let actionLoadJSON = #"""
    {
      "items": [
        { "title": "Play Artist", "subtitle": null, "image_key": null, "item_key": "k-playart", "hint": "action_list" }
      ],
      "offset": 0,
      "list": { "title": "Big Thief", "count": 1, "level": 1, "subtitle": null, "image_key": null, "hint": "action_list" }
    }
    """#

    private let triggerBrowseJSON = #"""
    { "action": "none" }
    """#

    func test_searchAndPlay_libraryFirstShortCircuitsRoonSearch() async throws {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock)
        try await transport.connect()
        let cache = StubLibraryLookup(artists: [
            .init(roonId: "test-artist-key", name: "Big Thief", albumCount: 5),
        ])
        let svc = BrowseService(transport: transport, library: cache)

        let scripter = MOOScripter(socket: mock)
        async let scriptDone: Void = scripter.run([
            // Strategy 0: drill into "test-artist-key" directly. No /search!
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(drillBrowseJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/load",   with: Data(actionLoadJSON.utf8)),
            // Trigger the action with the zone id.
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(triggerBrowseJSON.utf8)),
        ])

        let result = try await svc.searchAndPlay(
            query: "Big Thief",
            zone: ZoneID(rawValue: "z1")
        )
        try await scriptDone

        XCTAssertEqual(result.action, .playNow, "'Play Artist' resolves to .playNow")
        XCTAssertEqual(result.matchedItem?.itemKey, "test-artist-key")

        // No /search request — strategy 0 must zero-roundtrip the search tier.
        let searchReqs = scripter.observedRequests.filter { req in
            guard let body = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any] else { return false }
            return (body["hierarchy"] as? String) == "search" || body["input"] != nil
        }
        XCTAssertTrue(searchReqs.isEmpty, "library-first must not invoke Roon's search hierarchy when an exact-match artist is cached")

        // Trigger browse must carry the zone.
        let triggerReq = scripter.observedRequests.last(where: { $0.path == "com.roonlabs.browse:1/browse" })!
        let body = try JSONSerialization.jsonObject(with: triggerReq.body) as! [String: Any]
        XCTAssertEqual(body["item_key"] as? String, "k-playart")
        XCTAssertEqual(body["zone_or_output_ids"] as? [String], ["z1"])
    }

    func test_searchAndPlay_emptyCacheFallsThroughToRoonSearch() async throws {
        // Empty cache → strategy 0 is a no-op; the fixture exercises only
        // the existing Roon-search path. We assert that the FIRST request
        // emitted is hierarchy="search" — proving strategy 0 didn't fire.
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock)
        try await transport.connect()
        let cache = StubLibraryLookup()  // empty
        let svc = BrowseService(transport: transport, library: cache)

        let searchBrowse = #"""
        { "action": "list", "list": { "title": "Search", "count": 1, "level": 0, "subtitle": null, "image_key": null, "hint": null } }
        """#
        let searchLoad = #"""
        {
          "items": [
            { "title": "Big Thief", "subtitle": "Album by Big Thief", "image_key": null, "item_key": "k-album", "hint": "action_list" }
          ],
          "offset": 0,
          "list": { "title": "Search Results", "count": 1, "level": 1, "subtitle": null, "image_key": null, "hint": null }
        }
        """#
        let drillBrowse = #"""
        { "action": "list", "list": { "title": "Big Thief", "count": 1, "level": 2, "subtitle": null, "image_key": null, "hint": "action_list" } }
        """#
        let actionLoad = #"""
        { "items": [ { "title": "Play Now", "subtitle": null, "image_key": null, "item_key": "k-pn", "hint": "action" } ], "offset": 0, "list": null }
        """#
        let trigger = #"""
        { "action": "none" }
        """#

        let scripter = MOOScripter(socket: mock)
        async let scriptDone: Void = scripter.run([
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(searchBrowse.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/load",   with: Data(searchLoad.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(drillBrowse.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/load",   with: Data(actionLoad.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(trigger.utf8)),
        ])

        _ = try await svc.searchAndPlay(query: "Big Thief", zone: ZoneID(rawValue: "z1"))
        try await scriptDone

        // First request must be hierarchy=search (strategy 0 was a no-op).
        let first = scripter.observedRequests.first!
        let body = try JSONSerialization.jsonObject(with: first.body) as! [String: Any]
        XCTAssertEqual(body["hierarchy"] as? String, "search", "empty cache must fall through to Roon search")
    }
}
