import XCTest
@testable import RoonKit

final class BrowseServiceTests: XCTestCase {

    // MARK: Fixtures

    /// browse search response — pushes a search level (no items in this body;
    /// items come from the subsequent /load).
    private let searchBrowseJSON = #"""
    {
      "action": "list",
      "list": {
        "title": "Search",
        "count": 1,
        "level": 0,
        "subtitle": null,
        "image_key": null,
        "hint": null
      }
    }
    """#

    /// load response after the initial search browse: a header + an album +
    /// an artist. The album should be picked because it matches the query
    /// exactly and is an action_list.
    private let searchLoadJSON = #"""
    {
      "items": [
        { "title": "Albums",   "subtitle": null, "image_key": null, "item_key": null,    "hint": "header" },
        { "title": "Big Thief", "subtitle": "Album by Big Thief", "image_key": "img-album", "item_key": "k-album", "hint": "action_list" },
        { "title": "Big Thief", "subtitle": "Artist", "image_key": "img-artist", "item_key": "k-artist", "hint": "action_list" }
      ],
      "offset": 0,
      "list": {
        "title": "Search Results",
        "count": 3,
        "level": 1,
        "subtitle": null,
        "image_key": null,
        "hint": null
      }
    }
    """#

    /// browse drill-in response after picking the album.
    private let drillBrowseJSON = #"""
    {
      "action": "list",
      "list": {
        "title": "Big Thief",
        "count": 4,
        "level": 2,
        "subtitle": null,
        "image_key": "img-album",
        "hint": "action_list"
      }
    }
    """#

    /// load response with the action list.
    private let actionLoadJSON = #"""
    {
      "items": [
        { "title": "Play Now",       "subtitle": null, "image_key": null, "item_key": "k-playnow",   "hint": "action" },
        { "title": "Queue Next",     "subtitle": null, "image_key": null, "item_key": "k-queuenext", "hint": "action" },
        { "title": "Add to Queue",   "subtitle": null, "image_key": null, "item_key": "k-addqueue",  "hint": "action" },
        { "title": "Start Radio",    "subtitle": null, "image_key": null, "item_key": "k-radio",     "hint": "action" }
      ],
      "offset": 0,
      "list": {
        "title": "Big Thief",
        "count": 4,
        "level": 2,
        "subtitle": null,
        "image_key": null,
        "hint": "action_list"
      }
    }
    """#

    /// browse response after triggering the action — Roon returns
    /// action: "none" once playback is invoked.
    private let triggerBrowseJSON = #"""
    { "action": "none" }
    """#

    // MARK: Real-world fallback — top-level stub, drill via Artists

    /// Models the live Roon shape captured against a live Core when querying
    /// "Big Thief" against a library with no local Big Thief but Qobuz
    /// connected: the top-level result has a stub artist (subtitle "0 Albums")
    /// followed by category headers (Artists / Albums / Tracks with N
    /// Results from streaming sources). The orchestrator must skip the stub,
    /// drill into the Artists header, pick the best matching artist, drill
    /// in to find a play action.
    func test_searchAndPlay_skipsStubAndFallsBackToArtistsCategory() async throws {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock)
        try await transport.connect()
        let svc = BrowseService(transport: transport)

        let stubTopLoad = #"""
        {
          "items": [
            { "title": "Big Thief", "subtitle": "0 Albums", "image_key": "stub", "item_key": "5:0", "hint": "list" },
            { "title": "Artists",   "subtitle": "2 Results", "image_key": null, "item_key": "5:1", "hint": "list" },
            { "title": "Albums",    "subtitle": "28 Results", "image_key": null, "item_key": "5:2", "hint": "list" },
            { "title": "Tracks",    "subtitle": "47 Results", "image_key": null, "item_key": "5:4", "hint": "list" }
          ],
          "offset": 0,
          "list": { "title": "Search", "count": 4, "level": 0, "subtitle": "Big Thief", "image_key": null, "hint": null }
        }
        """#

        let artistsList = #"""
        {
          "items": [
            { "title": "Big Thief", "subtitle": "Indie folk band", "image_key": "img-bt", "item_key": "6:0", "hint": "list" }
          ],
          "offset": 0,
          "list": { "title": "Artists", "count": 1, "level": 1, "subtitle": null, "image_key": null, "hint": null }
        }
        """#

        let playArtistAction = #"""
        {
          "items": [
            { "title": "Play Artist", "subtitle": null, "image_key": null, "item_key": "7:0", "hint": "action_list" }
          ],
          "offset": 0,
          "list": { "title": "Big Thief", "count": 1, "level": 2, "subtitle": null, "image_key": "img-bt", "hint": "action_list" }
        }
        """#

        let scripter = MOOScripter(socket: mock)
        async let scriptDone: Void = scripter.run([
            // Strategy 1 attempt: search → load top
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(searchBrowseJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/load",   with: Data(stubTopLoad.utf8)),
            // pickDirectMatch returns nil (only viable was the stub).
            // Strategy 2 attempt: re-anchor (pop_all+search) → load → drill into Artists header → load
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(searchBrowseJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/load",   with: Data(stubTopLoad.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(searchBrowseJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/load",   with: Data(artistsList.utf8)),
            // pick "Big Thief" artist, drill in
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(searchBrowseJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/load",   with: Data(playArtistAction.utf8)),
            // trigger Play Artist with zone
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(triggerBrowseJSON.utf8)),
        ])

        let result = try await svc.searchAndPlay(
            query: "Big Thief",
            zone: ZoneID(rawValue: "z1"),
            action: .playNow
        )
        try await scriptDone

        XCTAssertEqual(result.action, .playNow, "'Play Artist' resolves to .playNow")
        XCTAssertEqual(result.matchedItem?.itemKey, "6:0", "matched item should be the artist from the Artists drill")

        // Verify the action-trigger browse carried the zone id.
        let triggerReq = scripter.observedRequests.last(where: { $0.path == "com.roonlabs.browse:1/browse" })!
        let body = try JSONSerialization.jsonObject(with: triggerReq.body) as! [String: Any]
        XCTAssertEqual(body["item_key"] as? String, "7:0")
        XCTAssertEqual(body["zone_or_output_ids"] as? [String], ["z1"])
    }

    // MARK: Orchestrator happy path

    func test_searchAndPlay_walksFullSequenceAndPicksRequestedAction() async throws {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock)
        try await transport.connect()
        let svc = BrowseService(transport: transport)

        let scripter = MOOScripter(socket: mock)
        async let scriptDone: Void = scripter.run([
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(searchBrowseJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/load",   with: Data(searchLoadJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(drillBrowseJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/load",   with: Data(actionLoadJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(triggerBrowseJSON.utf8)),
        ])

        let result = try await svc.searchAndPlay(
            query: "Big Thief",
            zone: ZoneID(rawValue: "z1"),
            action: .playNow
        )
        try await scriptDone

        XCTAssertEqual(result.action, .playNow)
        XCTAssertEqual(result.matchedItem?.itemKey, "k-album")
        XCTAssertEqual(result.matchedItem?.title, "Big Thief")
        // The "artist" hit (and any other non-picked candidate) should appear
        // in alternates, header excluded.
        XCTAssertTrue(result.alternates.contains(where: { $0.itemKey == "k-artist" }))
        XCTAssertFalse(result.alternates.contains(where: { $0.hint == .header }))

        // Verify the final browse carries the zone id and the play_now item_key.
        let finalReq = scripter.observedRequests.last(where: { $0.path == "com.roonlabs.browse:1/browse" })!
        let body = try JSONSerialization.jsonObject(with: finalReq.body) as! [String: Any]
        XCTAssertEqual(body["item_key"] as? String, "k-playnow")
        let zones = body["zone_or_output_ids"] as? [String]
        XCTAssertEqual(zones, ["z1"])
    }

    // MARK: Heuristic — multi_session_key is set

    func test_searchAndPlay_attachesMultiSessionKeyToAllRequests() async throws {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock)
        try await transport.connect()
        let svc = BrowseService(transport: transport)

        let scripter = MOOScripter(socket: mock)
        async let scriptDone: Void = scripter.run([
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(searchBrowseJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/load",   with: Data(searchLoadJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(drillBrowseJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/load",   with: Data(actionLoadJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(triggerBrowseJSON.utf8)),
        ])

        _ = try await svc.searchAndPlay(
            query: "Big Thief",
            zone: ZoneID(rawValue: "z1"),
            multiSessionKey: "test-session"
        )
        try await scriptDone

        let browseReqs = scripter.observedRequests.filter { $0.path.hasSuffix("/browse") }
        for req in browseReqs {
            let body = try JSONSerialization.jsonObject(with: req.body) as! [String: Any]
            XCTAssertEqual(body["multi_session_key"] as? String, "test-session", "browse req missing multi_session_key")
        }
        let loadReqs = scripter.observedRequests.filter { $0.path.hasSuffix("/load") }
        for req in loadReqs {
            let body = try JSONSerialization.jsonObject(with: req.body) as! [String: Any]
            XCTAssertEqual(body["multi_session_key"] as? String, "test-session", "load req missing multi_session_key")
        }
    }

    // MARK: Error path — no results

    func test_searchAndPlay_throwsNoResultsWhenLoadIsEmpty() async throws {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock)
        try await transport.connect()
        let svc = BrowseService(transport: transport)

        let emptyLoad = #"""
        { "items": [], "offset": 0, "list": null }
        """#

        let scripter = MOOScripter(socket: mock)
        async let scriptDone: Void = scripter.run([
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(searchBrowseJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/load",   with: Data(emptyLoad.utf8)),
        ])

        do {
            _ = try await svc.searchAndPlay(
                query: "nonexistent",
                zone: ZoneID(rawValue: "z1")
            )
            XCTFail("expected BrowseError.noResults")
        } catch BrowseError.noResults {
            // expected
        } catch {
            XCTFail("expected noResults, got \(error)")
        }
        try await scriptDone
    }

    // MARK: Error path — only headers (no playable match)

    func test_searchAndPlay_throwsNoPlayableMatchWhenOnlyHeadersReturned() async throws {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock)
        try await transport.connect()
        let svc = BrowseService(transport: transport)

        let headersOnly = #"""
        {
          "items": [
            { "title": "Albums", "subtitle": null, "image_key": null, "item_key": null, "hint": "header" }
          ],
          "offset": 0,
          "list": null
        }
        """#

        let scripter = MOOScripter(socket: mock)
        async let scriptDone: Void = scripter.run([
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(searchBrowseJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/load",   with: Data(headersOnly.utf8)),
        ])

        do {
            _ = try await svc.searchAndPlay(query: "x", zone: ZoneID(rawValue: "z1"))
            XCTFail("expected noResults")
        } catch BrowseError.noResults {
            // expected — empty after filtering headers
        } catch {
            XCTFail("expected noResults, got \(error)")
        }
        try await scriptDone
    }

    // MARK: Error path — requested action missing, fallback used

    func test_searchAndPlay_fallsBackToAvailableActionWhenRequestedMissing() async throws {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock)
        try await transport.connect()
        let svc = BrowseService(transport: transport)

        // Action list with only "Add to Queue" — Play Now is absent.
        let limitedActions = #"""
        {
          "items": [
            { "title": "Add to Queue", "subtitle": null, "image_key": null, "item_key": "k-addqueue", "hint": "action" }
          ],
          "offset": 0,
          "list": null
        }
        """#

        let scripter = MOOScripter(socket: mock)
        async let scriptDone: Void = scripter.run([
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(searchBrowseJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/load",   with: Data(searchLoadJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(drillBrowseJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/load",   with: Data(limitedActions.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(triggerBrowseJSON.utf8)),
        ])

        let result = try await svc.searchAndPlay(
            query: "Big Thief",
            zone: ZoneID(rawValue: "z1"),
            action: .playNow
        )
        try await scriptDone

        XCTAssertEqual(result.action, .addToQueue, "should fall back to the only available action")
    }

    // MARK: Roon emits level-specific play action titles

    /// Verified live against a Core: searching "Big Thief" → drilling into the
    /// matched artist returns "Play Artist" rather than "Play Now". Same
    /// pattern at album/track levels. The orchestrator must accept these
    /// variants as `.playNow`, otherwise it errors with `actionNotAvailable`.
    func test_searchAndPlay_recognizesPlayArtistAsPlayNow() async throws {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock)
        try await transport.connect()
        let svc = BrowseService(transport: transport)

        let playArtistOnly = #"""
        {
          "items": [
            { "title": "Play Artist", "subtitle": null, "image_key": null, "item_key": "k-playartist", "hint": "action_list" }
          ],
          "offset": 0,
          "list": null
        }
        """#

        let scripter = MOOScripter(socket: mock)
        async let scriptDone: Void = scripter.run([
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(searchBrowseJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/load",   with: Data(searchLoadJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(drillBrowseJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/load",   with: Data(playArtistOnly.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(triggerBrowseJSON.utf8)),
        ])

        let result = try await svc.searchAndPlay(
            query: "Big Thief",
            zone: ZoneID(rawValue: "z1"),
            action: .playNow
        )
        try await scriptDone

        XCTAssertEqual(result.action, .playNow, "'Play Artist' should match .playNow")
    }

    // MARK: Queue requests on an artist (Roon's "Play Artist" submenu)

    /// An artist page offers only "Play Artist" (an action_list); opening it
    /// with a zone lists Roon's real actions. Verified live 2026-12-22: a
    /// queue request there pressed Play Now and replaced what was playing.
    private let playArtistOnlyJSON = #"""
    {
      "items": [
        { "title": "Play Artist", "subtitle": null, "image_key": null, "item_key": "k-playartist", "hint": "action_list" }
      ],
      "offset": 0,
      "list": null
    }
    """#

    private let submenuBrowseJSON = #"""
    { "action": "list", "list": { "title": "Play Artist", "count": 4, "level": 3, "subtitle": null, "image_key": null, "hint": "action_list" } }
    """#

    private let submenuLoadJSON = #"""
    {
      "items": [
        { "title": "Play Now",    "subtitle": null, "image_key": null, "item_key": "k-pn", "hint": "action" },
        { "title": "Add Next",    "subtitle": null, "image_key": null, "item_key": "k-an", "hint": "action" },
        { "title": "Queue",       "subtitle": null, "image_key": null, "item_key": "k-q",  "hint": "action" },
        { "title": "Start Radio", "subtitle": null, "image_key": null, "item_key": "k-sr", "hint": "action" }
      ],
      "offset": 0,
      "list": null
    }
    """#

    private func runArtistSubmenu(_ action: BrowseAction) async throws -> (PlayResult, String?) {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock)
        try await transport.connect()
        let svc = BrowseService(transport: transport)
        let scripter = MOOScripter(socket: mock)
        async let scriptDone: Void = scripter.run([
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(searchBrowseJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/load",   with: Data(searchLoadJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(drillBrowseJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/load",   with: Data(playArtistOnlyJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(submenuBrowseJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/load",   with: Data(submenuLoadJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(triggerBrowseJSON.utf8)),
        ])
        let result = try await svc.searchAndPlay(query: "Big Thief", zone: ZoneID(rawValue: "z1"), action: action)
        try await scriptDone
        let last = scripter.observedRequests.last(where: { $0.path == "com.roonlabs.browse:1/browse" })!
        let body = try JSONSerialization.jsonObject(with: last.body) as! [String: Any]
        return (result, body["item_key"] as? String)
    }

    func test_searchAndPlay_addToQueueOnArtistPressesQueueInSubmenu() async throws {
        let (result, pressed) = try await runArtistSubmenu(.addToQueue)
        XCTAssertEqual(pressed, "k-q")
        XCTAssertEqual(result.action, .addToQueue)
    }

    func test_searchAndPlay_queueNextOnArtistPressesAddNextInSubmenu() async throws {
        let (result, pressed) = try await runArtistSubmenu(.queueNext)
        XCTAssertEqual(pressed, "k-an")
        XCTAssertEqual(result.action, .queueNext)
    }

    func test_searchAndPlay_playNowOnArtistStillPressesPlayNow() async throws {
        let (result, pressed) = try await runArtistSubmenu(.playNow)
        XCTAssertEqual(pressed, "k-pn")
        XCTAssertEqual(result.action, .playNow)
    }

    /// A queue request must never replace what's playing: with only Play Now
    /// on offer it fails, and nothing is pressed.
    func test_searchAndPlay_queueRequestNeverFallsBackToPlayNow() async throws {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock)
        try await transport.connect()
        let svc = BrowseService(transport: transport)
        let playNowOnly = #"""
        { "items": [ { "title": "Play Now", "subtitle": null, "image_key": null, "item_key": "k-pn", "hint": "action" } ], "offset": 0, "list": null }
        """#
        let scripter = MOOScripter(socket: mock)
        async let scriptDone: Void = scripter.run([
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(searchBrowseJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/load",   with: Data(searchLoadJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(drillBrowseJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/load",   with: Data(playNowOnly.utf8)),
        ])
        do {
            _ = try await svc.searchAndPlay(query: "Big Thief", zone: ZoneID(rawValue: "z1"), action: .addToQueue)
            XCTFail("expected actionNotAvailable")
        } catch let BrowseError.actionNotAvailable(requested, available) {
            XCTAssertEqual(requested, .addToQueue)
            XCTAssertEqual(available, [.playNow])
        }
        try await scriptDone
        let zoned = scripter.observedRequests.filter {
            guard let b = try? JSONSerialization.jsonObject(with: $0.body) as? [String: Any] else { return false }
            return b["zone_or_output_ids"] != nil
        }
        XCTAssertTrue(zoned.isEmpty, "nothing may be pressed with the zone")
    }

    /// `/load` requires the same `hierarchy` that was pushed via `/browse`.
    /// Roon rejects loads without it as InvalidRequest. Verifies the
    /// orchestrator forwards the search hierarchy on every load call.
    func test_searchAndPlay_includesHierarchyOnEveryLoad() async throws {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock)
        try await transport.connect()
        let svc = BrowseService(transport: transport)

        let scripter = MOOScripter(socket: mock)
        async let scriptDone: Void = scripter.run([
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(searchBrowseJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/load",   with: Data(searchLoadJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(drillBrowseJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/load",   with: Data(actionLoadJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(triggerBrowseJSON.utf8)),
        ])

        _ = try await svc.searchAndPlay(query: "Big Thief", zone: ZoneID(rawValue: "z1"))
        try await scriptDone

        let loadReqs = scripter.observedRequests.filter { $0.path.hasSuffix("/load") }
        XCTAssertEqual(loadReqs.count, 2, "expected exactly two /load calls (search + actions)")
        for req in loadReqs {
            let body = try JSONSerialization.jsonObject(with: req.body) as! [String: Any]
            XCTAssertEqual(body["hierarchy"] as? String, "search", "load missing hierarchy field")
        }
    }

    // MARK: Error path — no recognized actions

    /// When the action_list returned by drilling has only items with hints
    /// `action`/`action_list` but none match a recognized action title, the
    /// orchestrator can't drill further (those hints aren't navigation
    /// lists). Strategy 1 returns nil; the category-header strategies in
    /// `searchLoadJSON` have null item_keys (header rows), so they're
    /// skipped without issuing further requests. Final state: `noPlayableMatch`.
    func test_searchAndPlay_throwsNoPlayableMatchWhenAllStrategiesDeadEnd() async throws {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock)
        try await transport.connect()
        let svc = BrowseService(transport: transport)

        // Items with hint=action but unrecognized titles. Drillable filter
        // (hint=list only) excludes these, so drillForAction returns nil
        // without issuing further requests.
        let unrecognizedActions = #"""
        {
          "items": [
            { "title": "Some Other Thing", "subtitle": null, "image_key": null, "item_key": "k-x", "hint": "action" }
          ],
          "offset": 0,
          "list": null
        }
        """#

        let scripter = MOOScripter(socket: mock)
        async let scriptDone: Void = scripter.run([
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(searchBrowseJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/load",   with: Data(searchLoadJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(drillBrowseJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/load",   with: Data(unrecognizedActions.utf8)),
        ])

        do {
            _ = try await svc.searchAndPlay(
                query: "Big Thief",
                zone: ZoneID(rawValue: "z1"),
                action: .playNow
            )
            XCTFail("expected noPlayableMatch")
        } catch BrowseError.noPlayableMatch {
            // expected — strategy 1 dead-ended, no other strategies viable
            // because the searchLoadJSON headers carry null item_keys.
        } catch {
            XCTFail("expected noPlayableMatch, got \(error)")
        }
        try await scriptDone
    }

    // MARK: Low-level browse() shape

    func test_browse_sendsCorrectPathAndBody() async throws {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock)
        try await transport.connect()
        let svc = BrowseService(transport: transport)

        let task = Task {
            try await svc.browse(BrowseRequest(
                hierarchy: "albums",
                itemKey: "k1",
                input: nil,
                zoneOrOutputIds: ["z1"],
                multiSessionKey: "sess"
            ))
        }
        defer { task.cancel() }

        let sent = await mock.firstSentFrame()
        let parsed = try MOOMessage.parse(sent)
        XCTAssertEqual(parsed.path, "com.roonlabs.browse:1/browse")
        let body = try JSONSerialization.jsonObject(with: parsed.body) as! [String: Any]
        XCTAssertEqual(body["hierarchy"] as? String, "albums")
        XCTAssertEqual(body["item_key"] as? String, "k1")
        XCTAssertEqual(body["zone_or_output_ids"] as? [String], ["z1"])
        XCTAssertEqual(body["multi_session_key"] as? String, "sess")

        let resp = MOOMessage(
            verb: .complete,
            path: "Success",
            requestId: parsed.requestId!,
            contentType: "application/json",
            body: Data("{\"action\":\"none\"}".utf8)
        )
        await mock.deliver(resp.encode())
        _ = try await task.value
    }
}
