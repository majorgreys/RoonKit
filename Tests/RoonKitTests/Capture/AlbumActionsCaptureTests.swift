import XCTest
@testable import RoonKit

/// Hermetic tests for `ReadOnlyBrowseRecorder`, plus the gated live capture
/// that records an album's per-track action lists into a fixture. The capture
/// only ever opens and loads; it never presses an action.
final class AlbumActionsCaptureTests: XCTestCase {

    private let browsePath = "com.roonlabs.browse:1/browse"
    private let loadPath = "com.roonlabs.browse:1/load"

    private func data(_ s: String) -> Data { Data(s.utf8) }
    private let listBrowse = #"{ "action": "list", "list": { "title": "x", "count": 1, "level": 1 } }"#

    private func load(_ items: [String]) -> Data {
        data(#"{ "items": [\#(items.joined(separator: ","))], "offset": 0, "list": { "title": "x", "count": \#(items.count), "level": 1 } }"#)
    }

    private func item(_ title: String, key: String, hint: String) -> String {
        #"{ "title": "\#(title)", "item_key": "\#(key)", "hint": "\#(hint)" }"#
    }

    private func makeRecorder(zone: ZoneID? = ZoneID(rawValue: "z1")) async throws -> (ReadOnlyBrowseRecorder, MockMOOSocket) {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock)
        try await transport.connect()
        let service = BrowseService(transport: transport)
        return (ReadOnlyBrowseRecorder(service: service, session: "s1", zone: zone), mock)
    }

    private func bodies(_ scripter: MOOScripter, path: String) throws -> [[String: Any]] {
        try scripter.observedRequests.filter { $0.path == path }.map {
            try JSONSerialization.jsonObject(with: $0.body) as! [String: Any]
        }
    }

    func test_recorder_refusesActionItem_sendsNothing() async throws {
        let (recorder, mock) = try await makeRecorder()
        let before = await mock.allSent().count
        do {
            _ = try await recorder.open(BrowseItem(title: "Play Now", itemKey: "4:0", hint: .action))
            XCTFail("expected refusal")
        } catch {
            XCTAssertEqual(error as? CaptureRefusal, .actionItem(title: "Play Now"))
        }
        let after = await mock.allSent().count
        XCTAssertEqual(after, before)
    }

    func test_recorder_refusesUnknownStaticHeaderAndNoHint_sendsNothing() async throws {
        let (recorder, mock) = try await makeRecorder()
        let before = await mock.allSent().count
        let refused: [BrowseItem] = [
            BrowseItem(title: "Mystery", itemKey: "1:0", hint: .unknown),
            BrowseItem(title: "Info", itemKey: "1:1", hint: .static),
            BrowseItem(title: "Head", itemKey: "1:2", hint: .header),
            BrowseItem(title: "Bare", itemKey: "1:3", hint: nil),
        ]
        for item in refused {
            do {
                _ = try await recorder.open(item)
                XCTFail("expected refusal for \(item.title)")
            } catch {
                XCTAssertEqual(error as? CaptureRefusal, .actionItem(title: item.title))
            }
        }
        let after = await mock.allSent().count
        XCTAssertEqual(after, before)
    }

    func test_sanitizer_replacesImageKeysConsistently_keepsItemKeys() throws {
        let raw = data(#"{"album":{"image_key":"abc123"},"items":[{"image_key":"abc123","item_key":"4:1"},{"image_key":"zzz","item_key":"4:2"}]}"#)
        let out = try FixtureSanitizer.sanitize(raw, forbidden: [])
        let text = String(decoding: out, as: UTF8.self)
        XCTAssertFalse(text.contains("abc123"))
        XCTAssertFalse(text.contains("zzz"))
        XCTAssertEqual(text.components(separatedBy: "<image-1>").count - 1, 2)
        XCTAssertEqual(text.components(separatedBy: "<image-2>").count - 1, 1)
        XCTAssertTrue(text.contains("4:1") && text.contains("4:2"))
    }

    func test_sanitizer_refusesOutputContainingZoneSessionOrHost() throws {
        let forbidden = ["Living Room", "zone-id-77", "roonkit-capture-ABC", "10.1.2.3", "9330"]
        for leak in forbidden {
            let raw = data(#"{"items":[{"title":"x \#(leak) y","image_key":"k"}]}"#)
            XCTAssertThrowsError(try FixtureSanitizer.sanitize(raw, forbidden: forbidden)) {
                XCTAssertEqual($0 as? FixtureSanitizer.Leak, FixtureSanitizer.Leak(found: leak))
            }
        }
        let clean = data(#"{"items":[{"title":"Feel","image_key":"k"}]}"#)
        XCTAssertNoThrow(try FixtureSanitizer.sanitize(clean, forbidden: forbidden))
    }

    func test_recorder_sendsZoneOnlyForActionList() async throws {
        let (recorder, mock) = try await makeRecorder()
        let scripter = MOOScripter(socket: mock)
        let steps: [MOOScriptStep] = [
            .reply(path: browsePath, with: data(listBrowse)),
            .reply(path: loadPath, with: load([item("T", key: "5:0", hint: "action_list")])),
            .reply(path: browsePath, with: data(listBrowse)),
            .reply(path: loadPath, with: load([item("Play Now", key: "6:0", hint: "action")])),
        ]
        async let done: Void = scripter.run(steps)
        _ = try await recorder.open(BrowseItem(title: "Album", itemKey: "4:0", hint: .list))
        _ = try await recorder.open(BrowseItem(title: "Track", itemKey: "5:0", hint: .actionList))
        try await done

        let browses = try bodies(scripter, path: browsePath)
        XCTAssertEqual(browses.count, 2)
        XCTAssertNil(browses[0]["zone_or_output_id"])
        XCTAssertNil(browses[0]["zone_or_output_ids"])
        XCTAssertEqual(browses[1]["zone_or_output_ids"] as? [String], ["z1"])
        for body in try bodies(scripter, path: loadPath) {
            XCTAssertNil(body["zone_or_output_id"])
            XCTAssertNil(body["zone_or_output_ids"])
        }
    }

    func test_recorder_recordsExchangesInOrder() async throws {
        let (recorder, mock) = try await makeRecorder()
        let scripter = MOOScripter(socket: mock)
        let steps: [MOOScriptStep] = [
            .reply(path: browsePath, with: data(listBrowse)),
            .reply(path: loadPath, with: load([item("Albums", key: "1:1", hint: "list")])),
            .reply(path: browsePath, with: data(listBrowse)),
            .reply(path: loadPath, with: load([item("Mr. Hyde", key: "2:0", hint: "list")])),
        ]
        async let done: Void = scripter.run(steps)
        let top = try await recorder.search("A")
        _ = try await recorder.open(top.items[0])
        try await done

        let exchanges = await recorder.exchanges
        XCTAssertEqual(exchanges.count, 2)
        let first = try JSONSerialization.jsonObject(with: exchanges[0].request) as! [String: Any]
        XCTAssertEqual(first["input"] as? String, "A")
        XCTAssertEqual(first["pop_all"] as? Bool, true)
        XCTAssertEqual(exchanges[1].load.items.first?.title, "Mr. Hyde")
    }

    // MARK: - Live capture (gated, read-only)

    private struct TrackActionList: Encodable {
        let position: Int
        let browse: BrowseResponse?
        let load: BrowseLoadResponse
    }

    private struct AlbumInfo: Encodable {
        let title: String
        let artist: String?
        let imageKey: String?
    }

    private struct ActionsFixture: Encodable {
        let captured: String
        let roonVersion: String?
        let album: AlbumInfo
        let zoneState: String
        let searchTopLoad: BrowseLoadResponse
        let albumsCategoryLoad: BrowseLoadResponse
        let albumPageBrowse: BrowseResponse?
        let albumPageLoad: BrowseLoadResponse
        let albumPageReopenedLoad: BrowseLoadResponse
        let trackActionLists: [TrackActionList]

        enum CodingKeys: String, CodingKey {
            case captured, roonVersion, album, zoneState, searchTopLoad, albumsCategoryLoad
            case albumPageBrowse, albumPageLoad, albumPageReopenedLoad, trackActionLists
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(captured, forKey: .captured)
            try c.encode(roonVersion, forKey: .roonVersion)   // explicit null when unknown
            try c.encode(album, forKey: .album)
            try c.encode(zoneState, forKey: .zoneState)
            try c.encode(searchTopLoad, forKey: .searchTopLoad)
            try c.encode(albumsCategoryLoad, forKey: .albumsCategoryLoad)
            try c.encode(albumPageBrowse, forKey: .albumPageBrowse)
            try c.encode(albumPageLoad, forKey: .albumPageLoad)
            try c.encode(albumPageReopenedLoad, forKey: .albumPageReopenedLoad)
            try c.encode(trackActionLists, forKey: .trackActionLists)
        }
    }

    private struct LookupFailure: Error { let message: String }

    private struct AlbumPage {
        let top: BrowseLoadResponse
        let category: BrowseLoadResponse
        let album: BrowseItem
        let browse: BrowseResponse?
        let page: BrowseLoadResponse
    }

    /// search -> Albums -> the album -> its page (through a single-row wrapper).
    /// Opens only `list` rows; throws on anything unexpected.
    private func openAlbumPage(
        _ recorder: ReadOnlyBrowseRecorder, album: String, artist: String?
    ) async throws -> AlbumPage {
        let top = try await recorder.search(album)
        guard let albumsRow = top.items.first(where: { $0.title == "Albums" && $0.itemKey != nil }) else {
            throw LookupFailure(message: "search for \"\(album)\" has no Albums section")
        }
        let category = try await recorder.open(albumsRow)
        let wanted = album.lowercased()
        let candidates = category.items.filter { item in
            guard item.hint != .header, item.itemKey != nil, item.title.lowercased() == wanted else { return false }
            guard let artist else { return true }
            return (item.subtitle ?? "").lowercased().contains(artist.lowercased())
        }
        guard let match = candidates.first else {
            throw LookupFailure(message: "album \"\(album)\" not found in the Albums list")
        }
        var page = try await recorder.open(match)
        var browse = await recorder.exchanges.last?.browse
        for _ in 0..<2 {
            let rows = page.items.filter { $0.hint != .header }
            guard rows.count == 1, let only = rows.first, only.hint == .list,
                  only.title.lowercased() == match.title.lowercased() else { break }
            page = try await recorder.open(only)
            browse = await recorder.exchanges.last?.browse
        }
        return AlbumPage(top: top, category: category, album: match, browse: browse, page: page)
    }

    /// The first zones emission that has any zones, or a timeout error.
    private static func firstNonEmptyZones(_ client: RoonClient, timeout: Duration) async throws -> [Zone] {
        try await withThrowingTaskGroup(of: [Zone].self) { group in
            group.addTask {
                for await zones in client.zones where !zones.isEmpty { return zones }
                throw LookupFailure(message: "zones stream ended without any zones")
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw LookupFailure(message: "no zones within \(timeout)")
            }
            defer { group.cancelAll() }
            return try await group.next() ?? []
        }
    }

    private func trackRows(_ page: BrowseLoadResponse) -> [BrowseItem] {
        page.items.filter { $0.hint == .actionList && $0.title.lowercased() != "play album" }
    }

    /// Reads and navigates only; never presses an action. Writes the fixture
    /// that the queueing tests replay. Needs a reachable Core and a zone.
    func test_captureAlbumTrackActions_live() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let host = env["ROON_CORE_HOST"], let albumName = env["ROONKIT_CAPTURE_ALBUM"] else {
            throw XCTSkip("Set ROON_CORE_HOST=<ip>:9330 and ROONKIT_CAPTURE_ALBUM=<title> to capture")
        }
        let artist = env["ROONKIT_CAPTURE_ARTIST"]
        guard let zoneName = env["ROONKIT_CAPTURE_ZONE"] else {
            throw XCTSkip("Set ROONKIT_CAPTURE_ZONE=<zone display name> to capture")
        }
        guard let core = DiscoveredCore(hostPort: host) else {
            return XCTFail("invalid ROON_CORE_HOST")
        }
        let outURL = env["ROONKIT_CAPTURE_OUT"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Fixtures/album_track_actions_live.json")

        let persistence: any PairingPersistence = env["ROONKIT_CAPTURE_TOKEN"]
            .map { FileTokenPersistence(path: URL(fileURLWithPath: $0)) } ?? InMemoryPairingPersistence()
        let info = ExtensionInfo(
            displayName: "RoonKit capture", displayVersion: "0.1", publisher: "RoonKit",
            email: "roonkit@example.com", website: nil,
            extensionId: "io.github.majorgreys.roonkit.capture",
            requiredServices: [RoonService.transport, RoonService.browse],
            providedServices: [RoonService.ping])
        let client = RoonClient(extension: info, persistence: persistence)
        try await client.connect(core)
        do {
            let zones = try await Self.firstNonEmptyZones(client, timeout: .seconds(10))
            guard let zone = zones.first(where: { $0.displayName == zoneName }) else {
                XCTFail("zone \"\(zoneName)\" not found; zones: \(zones.map(\.displayName))")
                await client.disconnect()
                return
            }
            guard let service = await client.browseServiceForTesting() else {
                XCTFail("not connected"); await client.disconnect(); return
            }
            let recorderSession = "roonkit-capture-\(UUID().uuidString)"
            let recorder = ReadOnlyBrowseRecorder(service: service, session: recorderSession, zone: zone.id)

            let first = try await openAlbumPage(recorder, album: albumName, artist: artist)
            let tracks = trackRows(first.page)
            XCTAssertFalse(tracks.isEmpty, "album page has no track rows")

            var reopened: BrowseLoadResponse?
            var lists: [TrackActionList] = []
            for index in tracks.indices {
                let fresh = try await openAlbumPage(recorder, album: albumName, artist: artist)
                if reopened == nil { reopened = fresh.page }
                let rows = trackRows(fresh.page)
                guard rows.indices.contains(index) else {
                    XCTFail("album page changed between lookups"); break
                }
                // Opens the track's action list only; its rows are never opened.
                let actions = try await recorder.open(rows[index])
                lists.append(TrackActionList(
                    position: index + 1, browse: await recorder.exchanges.last?.browse, load: actions))
            }

            func keepHeaders(_ r: BrowseLoadResponse, plus keep: (BrowseItem) -> Bool) -> BrowseLoadResponse {
                BrowseLoadResponse(
                    items: r.items.filter { $0.hint == .header || keep($0) }, offset: r.offset, list: r.list)
            }
            let matchedKey = first.album.itemKey
            let day = ISO8601DateFormatter().string(from: Date()).prefix(10)
            let fixture = ActionsFixture(
                captured: String(day),
                roonVersion: nil,
                album: AlbumInfo(title: first.album.title, artist: artist, imageKey: first.album.imageKey),
                zoneState: zone.state.rawValue,
                searchTopLoad: keepHeaders(first.top) { $0.title == "Albums" },
                albumsCategoryLoad: keepHeaders(first.category) { $0.itemKey == matchedKey },
                albumPageBrowse: first.browse,
                albumPageLoad: first.page,
                albumPageReopenedLoad: reopened ?? first.page,
                trackActionLists: lists)
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            // Scrub image keys, then refuse to write if anything private survived.
            let forbidden = [zoneName, zone.id.rawValue, recorderSession, core.host, String(core.port)]
                + zone.outputs.map(\.displayName)
            let clean = try FixtureSanitizer.sanitize(try encoder.encode(fixture), forbidden: forbidden)
            try FileManager.default.createDirectory(
                at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try clean.write(to: outURL)
        } catch {
            await client.disconnect()
            throw error
        }
        await client.disconnect()
    }
}
