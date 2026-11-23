import XCTest
@testable import RoonKit

final class BrowseAlbumTracksTests: XCTestCase {

    private let browsePath = "com.roonlabs.browse:1/browse"
    private let loadPath = "com.roonlabs.browse:1/load"

    private func data(_ s: String) -> Data { Data(s.utf8) }

    private let listBrowse = #"{ "action": "list", "list": { "title": "x", "count": 1, "level": 1 } }"#
    private let noneBrowse = #"{ "action": "none" }"#

    private func load(_ items: [String], offset: Int = 0) -> Data {
        data(#"{ "items": [\#(items.joined(separator: ","))], "offset": \#(offset), "list": { "title": "x", "count": \#(items.count), "level": 1 } }"#)
    }

    private func item(_ title: String, key: String? = nil, image: String? = nil, subtitle: String? = nil, hint: String = "list") -> String {
        let k = key.map { "\"\($0)\"" } ?? "null"
        let i = image.map { "\"\($0)\"" } ?? "null"
        let s = subtitle.map { "\"\($0)\"" } ?? "null"
        return #"{ "title": "\#(title)", "subtitle": \#(s), "image_key": \#(i), "item_key": \#(k), "hint": "\#(hint)" }"#
    }

    private var topWithAlbums: Data {
        load([item("Artists", key: "1:0", subtitle: "3 Results"),
              item("Albums", key: "1:1", subtitle: "2 Results")])
    }

    private func makeService() async throws -> (BrowseService, MockMOOSocket) {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock)
        try await transport.connect()
        return (BrowseService(transport: transport), mock)
    }

    private func lookupSteps(albums: [String]) -> [MOOScriptStep] {
        [
            .reply(path: browsePath, with: data(listBrowse)),
            .reply(path: loadPath, with: topWithAlbums),
            .reply(path: browsePath, with: data(listBrowse)),
            .reply(path: loadPath, with: load(albums)),
        ]
    }

    private let matchingAlbum = "Mr. Hyde"

    func test_albumTracks_matchesByImageKey_andStripsNumbers() async throws {
        let (svc, mock) = try await makeService()
        let scripter = MOOScripter(socket: mock)
        let steps = lookupSteps(albums: [
            item("Other", key: "2:0", image: "img-other"),
            item("Mr. Hyde", key: "2:1", image: "img-hit"),
        ]) + [
            .reply(path: browsePath, with: data(listBrowse)),
            .reply(path: loadPath, with: load([
                item("Play Album", key: "3:0", hint: "action_list"),
                item("1. Feel", key: "3:1", subtitle: "Elbow", hint: "action_list"),
                item("2. The Ballad Of El Goodo", key: "3:2", hint: "action_list"),
                item("10. Try Again", key: "3:3", hint: "action_list"),
            ])),
        ]
        async let done: Void = scripter.run(steps)
        let result = try await svc.albumTracks(title: "Mr. Hyde", artist: nil, imageKey: ImageKey(rawValue: "img-hit"))
        try await done

        XCTAssertEqual(result?.title, "Mr. Hyde")
        XCTAssertEqual(result?.tracks, [
            AlbumTrack(position: 1, title: "Feel"),
            AlbumTrack(position: 2, title: "The Ballad Of El Goodo"),
            AlbumTrack(position: 3, title: "Try Again"),
        ])
        // Lookup is on its own session, and the album drill used the matched key.
        let browses = scripter.observedRequests.filter { $0.path == browsePath }
        var sessions = Set<String>()
        for r in scripter.observedRequests {
            let body = try JSONSerialization.jsonObject(with: r.body) as! [String: Any]
            sessions.insert(body["multi_session_key"] as? String ?? "")
        }
        XCTAssertEqual(sessions.count, 1)
        XCTAssertTrue(sessions.first!.hasPrefix("roonkit-album-"))
        let last = try JSONSerialization.jsonObject(with: browses.last!.body) as! [String: Any]
        XCTAssertEqual(last["item_key"] as? String, "2:1")
    }

    func test_albumTracks_keepsTitleThatStartsWithDigits() async throws {
        let (svc, mock) = try await makeService()
        let scripter = MOOScripter(socket: mock)
        let steps = lookupSteps(albums: [item("A", key: "2:0", image: "img")]) + [
            .reply(path: browsePath, with: data(listBrowse)),
            .reply(path: loadPath, with: load([
                item("Play Album", key: "3:0", hint: "action_list"),
                item("3. 1979", key: "3:1", hint: "action_list"),
                item("Untitled", key: "3:2", hint: "action_list"),
            ])),
        ]
        async let done: Void = scripter.run(steps)
        let result = try await svc.albumTracks(title: "A", artist: nil, imageKey: ImageKey(rawValue: "img"))
        try await done
        XCTAssertEqual(result?.tracks.map(\.title), ["1979", "Untitled"])
    }

    func test_albumTracks_returnsNil_whenNoAlbumMatches() async throws {
        let (svc, mock) = try await makeService()
        let scripter = MOOScripter(socket: mock)
        async let done: Void = scripter.run(lookupSteps(albums: [
            item("One", key: "2:0", image: "a"),
            item("Two", key: "2:1", image: "b"),
        ]))
        let result = try await svc.albumTracks(title: "One", artist: nil, imageKey: ImageKey(rawValue: "zzz"))
        try await done
        XCTAssertNil(result)
    }

    func test_albumTracks_returnsNil_whenNoAlbumsCategory() async throws {
        let (svc, mock) = try await makeService()
        let scripter = MOOScripter(socket: mock)
        async let done: Void = scripter.run([
            .reply(path: browsePath, with: data(listBrowse)),
            .reply(path: loadPath, with: load([item("Artists", key: "1:0", subtitle: "3 Results")])),
        ])
        let result = try await svc.albumTracks(title: "One", artist: nil, imageKey: ImageKey(rawValue: "a"))
        try await done
        XCTAssertNil(result)
    }

    func test_albumTracks_matchesByTitleAndArtist_withoutImageKey() async throws {
        let (svc, mock) = try await makeService()
        let scripter = MOOScripter(socket: mock)
        let steps = lookupSteps(albums: [
            item("Live", key: "2:0", subtitle: "Someone Else"),
            item("live", key: "2:1", subtitle: "[[12|The Artist]]"),
        ]) + [
            .reply(path: browsePath, with: data(listBrowse)),
            .reply(path: loadPath, with: load([item("1. Song", key: "3:1", hint: "action_list")])),
        ]
        async let done: Void = scripter.run(steps)
        let result = try await svc.albumTracks(title: "Live", artist: "the artist", imageKey: nil)
        try await done
        XCTAssertEqual(result?.tracks.map(\.title), ["Song"])
        let last = scripter.observedRequests.filter { $0.path == browsePath }.last!
        let body = try JSONSerialization.jsonObject(with: last.body) as! [String: Any]
        XCTAssertEqual(body["item_key"] as? String, "2:1")
    }

    func test_albumTracks_pagesPast100() async throws {
        let (svc, mock) = try await makeService()
        let scripter = MOOScripter(socket: mock)
        let rows = (1...130).map { item("\($0). Track \($0)", key: "3:\($0)", hint: "action_list") }
        let steps = lookupSteps(albums: [item("Big", key: "2:0", image: "img")]) + [
            .reply(path: browsePath, with: data(listBrowse)),
            .reply(path: loadPath, with: load(Array(rows[0..<100]), offset: 0)),
            .reply(path: loadPath, with: load(Array(rows[100...]), offset: 100)),
        ]
        async let done: Void = scripter.run(steps)
        let result = try await svc.albumTracks(title: "Big", artist: nil, imageKey: ImageKey(rawValue: "img"))
        try await done
        XCTAssertEqual(result?.tracks.count, 130)
        XCTAssertEqual(result?.tracks.last, AlbumTrack(position: 130, title: "Track 130"))
        let loads = scripter.observedRequests.filter { $0.path == loadPath }
        let offsets = try loads.suffix(2).map { (try JSONSerialization.jsonObject(with: $0.body) as! [String: Any])["offset"] as? Int }
        XCTAssertEqual(offsets, [0, 100])
    }

    func test_playAlbum_triggersPlayAlbumThenPlayNow_withZone() async throws {
        let (svc, mock) = try await makeService()
        let scripter = MOOScripter(socket: mock)
        let steps = lookupSteps(albums: [item("A", key: "2:0", image: "img")]) + [
            // drill into the album
            .reply(path: browsePath, with: data(listBrowse)),
            .reply(path: loadPath, with: load([
                item("Play Album", key: "3:0", hint: "action_list"),
                item("1. Feel", key: "3:1", hint: "action_list"),
            ])),
            // trigger Play Album -> list of actions
            .reply(path: browsePath, with: data(listBrowse)),
            .reply(path: loadPath, with: load([
                item("Play Now", key: "4:0", hint: "action"),
                item("Queue", key: "4:1", hint: "action"),
            ])),
            // trigger Play Now
            .reply(path: browsePath, with: data(noneBrowse)),
        ]
        async let done: Void = scripter.run(steps)
        try await svc.playAlbum(title: "A", artist: nil, imageKey: ImageKey(rawValue: "img"), zone: ZoneID(rawValue: "z1"))
        try await done

        let browses = scripter.observedRequests.filter { $0.path == browsePath }
        let bodies = try browses.map { try JSONSerialization.jsonObject(with: $0.body) as! [String: Any] }
        let playAlbum = bodies[bodies.count - 2]
        let playNow = bodies[bodies.count - 1]
        XCTAssertEqual(playAlbum["item_key"] as? String, "3:0")
        XCTAssertEqual(playAlbum["zone_or_output_ids"] as? [String], ["z1"])
        XCTAssertEqual(playNow["item_key"] as? String, "4:0")
        XCTAssertEqual(playNow["zone_or_output_ids"] as? [String], ["z1"])
    }

    // MARK: Fix round 1

    private func sessionKeys(_ scripter: MOOScripter) throws -> [String] {
        try scripter.observedRequests.map {
            (try JSONSerialization.jsonObject(with: $0.body) as! [String: Any])["multi_session_key"] as! String
        }
    }

    private let errorBrowse = #"{ "action": "message", "message": "InvalidItemKey", "is_error": true }"#

    private func noAlbumsSteps() -> [MOOScriptStep] {
        [.reply(path: browsePath, with: data(listBrowse)),
         .reply(path: loadPath, with: load([item("Artists", key: "1:0", subtitle: "3 Results")]))]
    }

    func test_albumTracks_usesDistinctSessionKeyPerCall() async throws {
        let (svc, mock) = try await makeService()
        let scripter = MOOScripter(socket: mock)
        async let done: Void = scripter.run(noAlbumsSteps() + noAlbumsSteps())
        _ = try await svc.albumTracks(title: "A", artist: nil, imageKey: ImageKey(rawValue: "a"))
        _ = try await svc.albumTracks(title: "B", artist: nil, imageKey: ImageKey(rawValue: "b"))
        try await done
        let keys = try sessionKeys(scripter)
        XCTAssertEqual(Set(keys[0..<2]).count, 1)
        XCTAssertEqual(Set(keys[2..<4]).count, 1)
        XCTAssertNotEqual(keys[0], keys[2])
    }

    func test_albumTracks_returnsNil_whenBrowseReportsError() async throws {
        let (svc, mock) = try await makeService()
        let scripter = MOOScripter(socket: mock)
        async let done: Void = scripter.run([.reply(path: browsePath, with: data(errorBrowse))])
        let result = try await svc.albumTracks(title: "A", artist: nil, imageKey: ImageKey(rawValue: "a"))
        try await done
        XCTAssertNil(result)
    }

    func test_albumTracks_returnsNil_whenAlbumDrillReportsError() async throws {
        let (svc, mock) = try await makeService()
        let scripter = MOOScripter(socket: mock)
        let steps = lookupSteps(albums: [item("A", key: "2:0", image: "img")]) + [
            .reply(path: browsePath, with: data(errorBrowse)),
        ]
        async let done: Void = scripter.run(steps)
        let result = try await svc.albumTracks(title: "A", artist: nil, imageKey: ImageKey(rawValue: "img"))
        try await done
        XCTAssertNil(result)
    }

    func test_albumTracks_findsAlbumPastFirstPageOfCategory() async throws {
        let (svc, mock) = try await makeService()
        let scripter = MOOScripter(socket: mock)
        let filler = (0..<100).map { item("Filler \($0)", key: "2:\($0)", image: "f\($0)") }
        let steps: [MOOScriptStep] = [
            .reply(path: browsePath, with: data(listBrowse)),
            .reply(path: loadPath, with: topWithAlbums),
            .reply(path: browsePath, with: data(listBrowse)),
            .reply(path: loadPath, with: load(filler, offset: 0)),
            .reply(path: loadPath, with: load([item("Target", key: "2:100", image: "target")], offset: 100)),
            .reply(path: browsePath, with: data(listBrowse)),
            .reply(path: loadPath, with: load([item("1. Only", key: "3:1", hint: "action_list")])),
        ]
        async let done: Void = scripter.run(steps)
        let result = try await svc.albumTracks(title: "Target", artist: nil, imageKey: ImageKey(rawValue: "target"))
        try await done
        XCTAssertEqual(result?.tracks.map(\.title), ["Only"])
        let last = scripter.observedRequests.filter { $0.path == browsePath }.last!
        XCTAssertEqual((try JSONSerialization.jsonObject(with: last.body) as! [String: Any])["item_key"] as? String, "2:100")
    }

    func test_albumTracks_exactly100Tracks_terminates() async throws {
        let (svc, mock) = try await makeService()
        let scripter = MOOScripter(socket: mock)
        let rows = (1...100).map { item("\($0). T\($0)", key: "3:\($0)", hint: "action_list") }
        let steps = lookupSteps(albums: [item("A", key: "2:0", image: "img")]) + [
            .reply(path: browsePath, with: data(listBrowse)),
            .reply(path: loadPath, with: load(rows, offset: 0)),
            .reply(path: loadPath, with: load([], offset: 100)),
        ]
        async let done: Void = scripter.run(steps)
        let result = try await svc.albumTracks(title: "A", artist: nil, imageKey: ImageKey(rawValue: "img"))
        try await done
        XCTAssertEqual(result?.tracks.count, 100)
    }

    func test_playAlbum_throwsNoResults_whenNoMatch() async throws {
        let (svc, mock) = try await makeService()
        let scripter = MOOScripter(socket: mock)
        async let done: Void = scripter.run(noAlbumsSteps())
        do {
            try await svc.playAlbum(title: "A", artist: nil, imageKey: ImageKey(rawValue: "a"), zone: ZoneID(rawValue: "z1"))
            XCTFail("expected throw")
        } catch let e as BrowseError {
            XCTAssertEqual(e, .noResults)
        }
        try await done
    }

    func test_playAlbum_withoutPlayAlbumRow_triggersNothing() async throws {
        let (svc, mock) = try await makeService()
        let scripter = MOOScripter(socket: mock)
        // A track titled like an action must not be picked as a fallback.
        let steps = lookupSteps(albums: [item("A", key: "2:0", image: "img")]) + [
            .reply(path: browsePath, with: data(listBrowse)),
            .reply(path: loadPath, with: load([
                item("1. Radio Song", key: "3:1", hint: "action_list"),
                item("2. Queue Up", key: "3:2", hint: "action_list"),
            ])),
        ]
        async let done: Void = scripter.run(steps)
        do {
            try await svc.playAlbum(title: "A", artist: nil, imageKey: ImageKey(rawValue: "img"), zone: ZoneID(rawValue: "z1"))
            XCTFail("expected throw")
        } catch is BrowseError {}
        try await done
        for r in scripter.observedRequests {
            let body = try JSONSerialization.jsonObject(with: r.body) as! [String: Any]
            XCTAssertNil(body["zone_or_output_ids"], "no action may be triggered")
        }
    }

    func test_playAlbum_withoutPlayNow_throwsWithoutTriggering() async throws {
        let (svc, mock) = try await makeService()
        let scripter = MOOScripter(socket: mock)
        let steps = lookupSteps(albums: [item("A", key: "2:0", image: "img")]) + [
            .reply(path: browsePath, with: data(listBrowse)),
            .reply(path: loadPath, with: load([item("Play Album", key: "3:0", hint: "action_list")])),
            .reply(path: browsePath, with: data(listBrowse)),
            .reply(path: loadPath, with: load([
                item("Queue", key: "4:0", hint: "action"),
                item("Start Radio", key: "4:1", hint: "action"),
            ])),
        ]
        async let done: Void = scripter.run(steps)
        do {
            try await svc.playAlbum(title: "A", artist: nil, imageKey: ImageKey(rawValue: "img"), zone: ZoneID(rawValue: "z1"))
            XCTFail("expected throw")
        } catch is BrowseError {}
        try await done
        let browses = try scripter.observedRequests.filter { $0.path == browsePath }
            .map { try JSONSerialization.jsonObject(with: $0.body) as! [String: Any] }
        XCTAssertEqual(browses.last?["item_key"] as? String, "3:0", "only Play Album was triggered")
        XCTAssertFalse(browses.contains { ($0["item_key"] as? String)?.hasPrefix("4:") == true })
    }

    func test_playAlbum_throws_whenPlayAlbumTriggerReportsError() async throws {
        let (svc, mock) = try await makeService()
        let scripter = MOOScripter(socket: mock)
        let steps = lookupSteps(albums: [item("A", key: "2:0", image: "img")]) + [
            .reply(path: browsePath, with: data(listBrowse)),
            .reply(path: loadPath, with: load([item("Play Album", key: "3:0", hint: "action_list")])),
            .reply(path: browsePath, with: data(errorBrowse)),
        ]
        async let done: Void = scripter.run(steps)
        do {
            try await svc.playAlbum(title: "A", artist: nil, imageKey: ImageKey(rawValue: "img"), zone: ZoneID(rawValue: "z1"))
            XCTFail("expected throw")
        } catch is BrowseError {}
        try await done
    }

    // MARK: Final "Play Now" reply (final-review I1)

    private func playNowSteps(finalReply: String) -> [MOOScriptStep] {
        lookupSteps(albums: [item("A", key: "2:0", image: "img")]) + [
            .reply(path: browsePath, with: data(listBrowse)),
            .reply(path: loadPath, with: load([item("Play Album", key: "3:0", hint: "action_list")])),
            .reply(path: browsePath, with: data(listBrowse)),
            .reply(path: loadPath, with: load([item("Play Now", key: "4:0", hint: "action")])),
            .reply(path: browsePath, with: data(finalReply)),
        ]
    }

    func test_playAlbum_succeeds_whenPlayNowRepliesWithNonErrorMessage() async throws {
        let (svc, mock) = try await makeService()
        let scripter = MOOScripter(socket: mock)
        async let done: Void = scripter.run(playNowSteps(
            finalReply: #"{ "action": "message", "message": "Playing album", "is_error": false }"#))
        try await svc.playAlbum(title: "A", artist: nil, imageKey: ImageKey(rawValue: "img"), zone: ZoneID(rawValue: "z1"))
        try await done
    }

    func test_playAlbum_succeeds_whenPlayNowRepliesWithMessageWithoutIsError() async throws {
        let (svc, mock) = try await makeService()
        let scripter = MOOScripter(socket: mock)
        async let done: Void = scripter.run(playNowSteps(
            finalReply: #"{ "action": "message", "message": "Playing album" }"#))
        try await svc.playAlbum(title: "A", artist: nil, imageKey: ImageKey(rawValue: "img"), zone: ZoneID(rawValue: "z1"))
        try await done
    }

    func test_playAlbum_throws_whenPlayNowRepliesWithErrorMessage() async throws {
        let (svc, mock) = try await makeService()
        let scripter = MOOScripter(socket: mock)
        async let done: Void = scripter.run(playNowSteps(finalReply: errorBrowse))
        do {
            try await svc.playAlbum(title: "A", artist: nil, imageKey: ImageKey(rawValue: "img"), zone: ZoneID(rawValue: "z1"))
            XCTFail("expected throw")
        } catch is BrowseError {}
        try await done
    }

    // MARK: Intermediate album level (Roon 2.75, live trace "DJ-Kicks: Djrum")

    /// Album page whose only row is the album again (hint list, same title
    /// and image), as Roon 2.75 returned for "DJ-Kicks: Djrum".
    private func wrapperPage(key: String) -> Data {
        load([item("DJ-Kicks: Djrum", key: key, image: "b2756", subtitle: "[[1488250|Djrum]]")])
    }

    private var djrumLookup: [MOOScriptStep] {
        [
            .reply(path: browsePath, with: data(listBrowse)),
            .reply(path: loadPath, with: load([
                item("DJ-Kicks: Djrum", key: "21:9", image: "b2756", subtitle: "[[1488250|Djrum]]"),
                item("Albums", key: "1:1", subtitle: "2 Results"),
                item("Tracks", key: "1:2", subtitle: "41 Results"),
            ])),
            .reply(path: browsePath, with: data(listBrowse)),
            .reply(path: loadPath, with: load([
                item("DJ-Kicks: Djrum", key: "21:0", image: "b2756", subtitle: "[[1488250|Djrum]]"),
                item("Psychic Video (DJ-Kicks)", key: "21:1", image: "b510f", subtitle: "[[1488250|Djrum]]"),
            ])),
        ]
    }

    private var djrumAlbumPage: Data {
        load([
            item("Play Album", key: "23:0", hint: "action_list"),
            item("1-1 Glastonbury Ocean Soundscape (Mixed)", key: "23:1", subtitle: "Chris Watson", hint: "action_list"),
            item("1-2 Turning (Mixed)", key: "23:2", hint: "action_list"),
            item("2-1 Glastonbury Ocean Soundscape", key: "23:3", hint: "action_list"),
        ])
    }

    private func browseBodies(_ scripter: MOOScripter) throws -> [[String: Any]] {
        try scripter.observedRequests.filter { $0.path == browsePath }
            .map { try JSONSerialization.jsonObject(with: $0.body) as! [String: Any] }
    }

    func test_albumTracks_descendsThroughIntermediateAlbumLevel() async throws {
        let (svc, mock) = try await makeService()
        let scripter = MOOScripter(socket: mock)
        let steps = djrumLookup + [
            .reply(path: browsePath, with: data(listBrowse)),
            .reply(path: loadPath, with: wrapperPage(key: "22:0")),
            .reply(path: browsePath, with: data(listBrowse)),
            .reply(path: loadPath, with: djrumAlbumPage),
        ]
        async let done: Void = scripter.run(steps)
        let result = try await svc.albumTracks(title: "DJ-Kicks: Djrum", artist: nil, imageKey: ImageKey(rawValue: "b2756"))
        try await done

        XCTAssertEqual(result?.title, "DJ-Kicks: Djrum")
        XCTAssertEqual(result?.tracks, [
            AlbumTrack(position: 1, title: "Glastonbury Ocean Soundscape (Mixed)"),
            AlbumTrack(position: 2, title: "Turning (Mixed)"),
            AlbumTrack(position: 3, title: "Glastonbury Ocean Soundscape"),
        ])
        let bodies = try browseBodies(scripter)
        XCTAssertEqual(bodies.suffix(2).map { $0["item_key"] as? String }, ["21:0", "22:0"])
        XCTAssertTrue(bodies.allSatisfy { $0["zone_or_output_ids"] == nil }, "lookup never triggers an action")
    }

    func test_albumTracks_wrapperDescentIsBounded() async throws {
        let (svc, mock) = try await makeService()
        let scripter = MOOScripter(socket: mock)
        // Three wrapper levels in a row: only two extra browses happen.
        let steps = djrumLookup + [
            .reply(path: browsePath, with: data(listBrowse)),
            .reply(path: loadPath, with: wrapperPage(key: "22:0")),
            .reply(path: browsePath, with: data(listBrowse)),
            .reply(path: loadPath, with: wrapperPage(key: "23:0")),
            .reply(path: browsePath, with: data(listBrowse)),
            .reply(path: loadPath, with: wrapperPage(key: "24:0")),
        ]
        async let done: Void = scripter.run(steps)
        let result = try await svc.albumTracks(title: "DJ-Kicks: Djrum", artist: nil, imageKey: ImageKey(rawValue: "b2756"))
        try await done
        XCTAssertNil(result, "a wrapper is never reported as a track")
        let keys = try browseBodies(scripter).compactMap { $0["item_key"] as? String }
        XCTAssertEqual(keys.suffix(3), ["21:0", "22:0", "23:0"])
        XCTAssertFalse(keys.contains("24:0"))
    }

    func test_albumTracks_doesNotDescend_whenSingleRowImageDiffers() async throws {
        let (svc, mock) = try await makeService()
        let scripter = MOOScripter(socket: mock)
        let steps = djrumLookup + [
            .reply(path: browsePath, with: data(listBrowse)),
            .reply(path: loadPath, with: load([item("DJ-Kicks: Djrum", key: "22:0", image: "other", hint: "list")])),
        ]
        async let done: Void = scripter.run(steps)
        _ = try await svc.albumTracks(title: "DJ-Kicks: Djrum", artist: nil, imageKey: ImageKey(rawValue: "b2756"))
        try await done
        let keys = try browseBodies(scripter).compactMap { $0["item_key"] as? String }
        XCTAssertEqual(keys.last, "21:0")
    }

    func test_albumTracks_doesNotDescend_intoSingleTrackAlbum() async throws {
        let (svc, mock) = try await makeService()
        let scripter = MOOScripter(socket: mock)
        // A one-track album whose track shares the album title is a real
        // album page (action_list rows), not a wrapper.
        let steps = lookupSteps(albums: [item("Solo", key: "2:0", image: "img")]) + [
            .reply(path: browsePath, with: data(listBrowse)),
            .reply(path: loadPath, with: load([item("1. Solo", key: "3:1", image: "img", hint: "action_list")])),
        ]
        async let done: Void = scripter.run(steps)
        let result = try await svc.albumTracks(title: "Solo", artist: nil, imageKey: ImageKey(rawValue: "img"))
        try await done
        XCTAssertEqual(result?.tracks, [AlbumTrack(position: 1, title: "Solo")])
    }

    func test_playAlbum_descendsThroughIntermediateAlbumLevel() async throws {
        let (svc, mock) = try await makeService()
        let scripter = MOOScripter(socket: mock)
        let steps = djrumLookup + [
            .reply(path: browsePath, with: data(listBrowse)),
            .reply(path: loadPath, with: wrapperPage(key: "22:0")),
            .reply(path: browsePath, with: data(listBrowse)),
            .reply(path: loadPath, with: djrumAlbumPage),
            // trigger Play Album -> list of actions
            .reply(path: browsePath, with: data(listBrowse)),
            .reply(path: loadPath, with: load([
                item("Play Now", key: "24:0", hint: "action"),
                item("Queue", key: "24:1", hint: "action"),
            ])),
            .reply(path: browsePath, with: data(noneBrowse)),
        ]
        async let done: Void = scripter.run(steps)
        try await svc.playAlbum(title: "DJ-Kicks: Djrum", artist: nil, imageKey: ImageKey(rawValue: "b2756"), zone: ZoneID(rawValue: "z1"))
        try await done

        let bodies = try browseBodies(scripter)
        XCTAssertEqual(bodies.suffix(4).map { $0["item_key"] as? String }, ["21:0", "22:0", "23:0", "24:0"])
        XCTAssertEqual(bodies.suffix(4).map { $0["zone_or_output_ids"] as? [String] }, [nil, nil, ["z1"], ["z1"]])
    }

    func test_stripTrackNumber_handlesDiscTrackPrefix() {
        XCTAssertEqual(BrowseService.stripTrackNumber("1-12 Voi Siete Qui (Mixed)"), "Voi Siete Qui (Mixed)")
        XCTAssertEqual(BrowseService.stripTrackNumber("10. Try Again"), "Try Again")
        XCTAssertEqual(BrowseService.stripTrackNumber("1979"), "1979")
        XCTAssertEqual(BrowseService.stripTrackNumber("2-3"), "2-3")
    }
}
