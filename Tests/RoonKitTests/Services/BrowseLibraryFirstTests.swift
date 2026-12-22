import XCTest
@testable import RoonKit

/// Mock LibraryLookup populated up-front via init. Drives the library-first
/// step of `BrowseService.searchAndPlay` without a real library cache
/// (which lives in the host app). It knows names only: there is no stored
/// id it could hand to Roon.
final class StubLibraryLookup: LibraryLookup, @unchecked Sendable {
    struct AlbumRow { let title: String; let artistName: String? }

    private let artists: [String]
    private let albums: [AlbumRow]

    init(artists: [String] = [], albums: [AlbumRow] = []) {
        self.artists = artists
        self.albums  = albums
    }

    func lookupArtistExact(name: String) async throws -> String? {
        artists.first { $0.lowercased() == name.lowercased() }
    }
    func lookupAlbumExact(title: String) async throws -> (title: String, artistName: String?)? {
        albums.first { $0.title.lowercased() == title.lowercased() }.map { ($0.title, $0.artistName) }
    }
}

final class BrowseLibraryFirstTests: XCTestCase {
    typealias Node = FakeBrowseServer.Node

    private let session = "test-session"

    // MARK: - Search trees

    /// Roon's action list behind "Play Artist" / "Play Album" / a track row.
    private func actions() -> [Node] {
        [.init("Play Now", hint: "action"), .init("Add Next", hint: "action"),
         .init("Queue", hint: "action"), .init("Start Radio", hint: "action")]
    }

    private func artistPage(_ name: String) -> Node {
        .init(name, subtitle: "Artist", hint: "list", children: [
            .init("Play Artist", hint: "action_list", children: actions()),
            .init("Albums", hint: "list", children: []),
        ])
    }

    private func albumPage(_ title: String, by artist: String) -> Node {
        .init(title, subtitle: artist, hint: "list", children: [
            .init("Play Album", hint: "action_list", children: actions()),
        ])
    }

    /// Search "Big Thief": a track titled "Big Thief" ranks first, then the
    /// category headers. In Artists a tribute band whose subtitle names Big
    /// Thief comes before the real artist, so only an exact-title pick gets
    /// it right.
    private func bigThiefSearch(artists: [Node]? = nil) -> [String: Node] {
        ["Big Thief": .init("Big Thief", children: [
            .init("Big Thief", subtitle: "Track by Someone Else", hint: "action_list", children: actions()),
            .init("Artists", subtitle: "2 Results", hint: "list", children: artists ?? [
                .init("Big Thief Tribute Band", subtitle: "Big Thief covers", hint: "list", children: [
                    .init("Play Artist", hint: "action_list", children: actions()),
                ]),
                artistPage("Big Thief"),
            ]),
            .init("Albums", subtitle: "1 Results", hint: "list", children: [
                albumPage("Two Hands", by: "Big Thief"),
            ]),
        ])]
    }

    /// Search "Two Hands": a track titled "Two Hands" first; in Albums an
    /// album of that title by someone else comes before Big Thief's.
    private func twoHandsSearch() -> [String: Node] {
        ["Two Hands": .init("Two Hands", children: [
            .init("Two Hands", subtitle: "Track by Someone Else", hint: "action_list", children: actions()),
            .init("Artists", subtitle: "1 Results", hint: "list", children: [artistPage("Two Hands Band")]),
            .init("Albums", subtitle: "2 Results", hint: "list", children: [
                albumPage("Two Hands", by: "Someone Else"),
                albumPage("Two Hands", by: "Big Thief"),
            ]),
        ])]
    }

    private func harness(_ search: [String: Node], library: (any LibraryLookup)?) async throws -> (BrowseService, FakeBrowseServer) {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock, requestTimeout: 5)
        try await transport.connect()
        let svc = BrowseService(transport: transport, library: library)
        let server = FakeBrowseServer(socket: mock, browse: .library(artists: []), searchRoots: search)
        await server.start()
        return (svc, server)
    }

    // MARK: - Library hit

    func test_libraryFirst_artistHitGoesToArtistsCategory() async throws {
        let (svc, server) = try await harness(bigThiefSearch(), library: StubLibraryLookup(artists: ["Big Thief"]))
        defer { Task { await server.stop() } }

        let result = try await svc.searchAndPlay(query: "big thief", zone: ZoneID(rawValue: "z1"), multiSessionKey: session)

        let opened = await server.openedTitles
        XCTAssertEqual(opened, ["Artists", "Big Thief", "Play Artist", "Play Now"],
                       "into Artists, the exact-title artist, then its Play Now")
        XCTAssertEqual(result.matchedItem?.title, "Big Thief")
        XCTAssertEqual(result.matchedItem?.subtitle, "Artist", "the artist, not the track of that name")
        XCTAssertEqual(result.action, .playNow)
        let invalid = await server.invalidItemKeys
        XCTAssertEqual(invalid, [], "every key came from the load just before it")
    }

    func test_libraryFirst_albumHitGoesToAlbumsCategory() async throws {
        let (svc, server) = try await harness(twoHandsSearch(), library: StubLibraryLookup(albums: [
            .init(title: "Two Hands", artistName: "Big Thief"),
        ]))
        defer { Task { await server.stop() } }

        let result = try await svc.searchAndPlay(query: "Two Hands", zone: ZoneID(rawValue: "z1"), multiSessionKey: session)

        let opened = await server.openedTitles
        XCTAssertEqual(opened, ["Albums", "Two Hands", "Play Album", "Play Now"])
        XCTAssertEqual(result.matchedItem?.title, "Two Hands")
        XCTAssertEqual(result.matchedItem?.subtitle, "Big Thief", "the library's album, by its artist")
        XCTAssertEqual(result.action, .playNow)
        let invalid = await server.invalidItemKeys
        XCTAssertEqual(invalid, [])
    }

    func test_libraryFirst_noExactHitUsesUsualStrategies() async throws {
        let (plainSvc, plain) = try await harness(bigThiefSearch(), library: nil)
        defer { Task { await plain.stop() } }
        let expected = try await plainSvc.searchAndPlay(query: "Big Thief", zone: ZoneID(rawValue: "z1"), multiSessionKey: session)

        let (svc, server) = try await harness(bigThiefSearch(), library: StubLibraryLookup(artists: ["Adrianne Lenker"]))
        defer { Task { await server.stop() } }
        let result = try await svc.searchAndPlay(query: "Big Thief", zone: ZoneID(rawValue: "z1"), multiSessionKey: session)

        let expectedLog = await plain.requestLog
        let log = await server.requestLog
        XCTAssertEqual(log, expectedLog, "no library hit: the same requests as without a library")
        XCTAssertEqual(result, expected)
    }

    func test_libraryFirst_noPlayableCategoryHitFallsThrough() async throws {
        // The library knows "Big Thief", but Roon's Artists list has only the
        // tribute band: no exact title, so the usual strategies run, in the
        // same session, with keys from a fresh search.
        let search = bigThiefSearch(artists: [
            .init("Big Thief Tribute Band", subtitle: "Big Thief covers", hint: "list", children: [
                .init("Play Artist", hint: "action_list", children: actions()),
            ]),
        ])
        let (svc, server) = try await harness(search, library: StubLibraryLookup(artists: ["Big Thief"]))
        defer { Task { await server.stop() } }

        let result = try await svc.searchAndPlay(query: "Big Thief", zone: ZoneID(rawValue: "z1"), multiSessionKey: session)

        XCTAssertEqual(result.matchedItem?.subtitle, "Track by Someone Else", "Strategy 1's direct match")
        XCTAssertFalse(result.alternates.contains { $0.itemKey == result.matchedItem?.itemKey })
        XCTAssertEqual(result.alternates.map(\.title), ["Artists", "Albums"], "alternates exclude the pick")
        let invalid = await server.invalidItemKeys
        XCTAssertEqual(invalid, [])
        let sessions = await server.sessionKeys
        XCTAssertEqual(Set(sessions), [session])
    }

    func test_libraryFirst_neverSendsAStoredId() async throws {
        for (search, lookup, query) in [
            (bigThiefSearch(), StubLibraryLookup(artists: ["Big Thief"]), "Big Thief"),
            (twoHandsSearch(), StubLibraryLookup(albums: [.init(title: "Two Hands", artistName: "Big Thief")]), "Two Hands"),
        ] {
            let (svc, server) = try await harness(search, library: lookup)
            _ = try await svc.searchAndPlay(query: query, zone: ZoneID(rawValue: "z1"), multiSessionKey: session)

            let sent = await server.sentItemKeys
            let unissued = await server.unissuedItemKeys
            XCTAssertFalse(sent.isEmpty)
            XCTAssertEqual(unissued, [], "\(query): every item_key sent came from an earlier load")
            await server.stop()
        }
    }

    // MARK: - No library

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
