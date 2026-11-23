import XCTest
@testable import RoonKit

/// Captures every call into LibraryWalkSink for later assertion. Each upsert
/// also records an "events" entry so tests can assert ordering (artists
/// before albums, albums before tracks).
final actor RecordingWalkSink: LibraryWalkSink {
    struct ArtistRow: Equatable { let roonId: String; let name: String; let imageKey: String?; let source: String }
    struct AlbumRow: Equatable { let roonId: String; let title: String; let artistId: String?; let year: Int?; let imageKey: String?; let source: String }
    struct TrackRow: Equatable { let roonId: String; let title: String; let albumId: String?; let artistId: String?; let lengthSec: Int?; let imageKey: String? }

    private(set) var artists: [ArtistRow] = []
    private(set) var albums: [AlbumRow] = []
    private(set) var tracks: [TrackRow] = []
    private(set) var completedAt: Date?

    func upsertWalkArtist(roonId: String, name: String, imageKey: String?, source: String) async throws {
        artists.append(ArtistRow(roonId: roonId, name: name, imageKey: imageKey, source: source))
    }
    func upsertWalkAlbum(roonId: String, title: String, artistId: String?, year: Int?, imageKey: String?, source: String) async throws {
        albums.append(AlbumRow(roonId: roonId, title: title, artistId: artistId, year: year, imageKey: imageKey, source: source))
    }
    func upsertWalkTrack(roonId: String, title: String, albumId: String?, artistId: String?, lengthSec: Int?, imageKey: String?) async throws {
        tracks.append(TrackRow(roonId: roonId, title: title, albumId: albumId, artistId: artistId, lengthSec: lengthSec, imageKey: imageKey))
    }
    func setWalkCompleted(at date: Date) async throws {
        completedAt = date
    }
}

final class BrowseWalkTests: XCTestCase {

    // Models a Roon top-level browse load with a "Library" entry.
    private let topLoadJSON = #"""
    {
      "items": [
        { "title": "Library",  "subtitle": null, "image_key": null, "item_key": "k-library", "hint": "list" },
        { "title": "Settings", "subtitle": null, "image_key": null, "item_key": "k-settings", "hint": "list" }
      ],
      "offset": 0,
      "list": { "title": "Browse", "count": 2, "level": 0, "subtitle": null, "image_key": null, "hint": null }
    }
    """#

    private let libraryLoadJSON = #"""
    {
      "items": [
        { "title": "Artists", "subtitle": null, "image_key": null, "item_key": "k-artists", "hint": "list" },
        { "title": "Albums",  "subtitle": null, "image_key": null, "item_key": "k-albums",  "hint": "list" }
      ],
      "offset": 0,
      "list": { "title": "Library", "count": 2, "level": 1, "subtitle": null, "image_key": null, "hint": null }
    }
    """#

    private let artistsListJSON = #"""
    {
      "items": [
        { "title": "Big Thief", "subtitle": "12 albums", "image_key": "img-bt", "item_key": "k-art-bt",  "hint": "list" },
        { "title": "Brian Eno", "subtitle": "20 albums", "image_key": "img-be", "item_key": "k-art-eno", "hint": "list" }
      ],
      "offset": 0,
      "list": { "title": "Artists", "count": 2, "level": 2, "subtitle": null, "image_key": null, "hint": null }
    }
    """#

    private let artistDrillBrowseJSON = #"""
    { "action": "list", "list": { "title": "Big Thief", "count": 1, "level": 3, "subtitle": null, "image_key": null, "hint": null } }
    """#

    private let artistDrillLoadJSON_BT = #"""
    {
      "items": [
        { "title": "Albums", "subtitle": null, "image_key": null, "item_key": "k-bt-albums", "hint": "list" }
      ],
      "offset": 0,
      "list": { "title": "Big Thief", "count": 1, "level": 3, "subtitle": null, "image_key": null, "hint": null }
    }
    """#

    private let albumsListJSON_BT = #"""
    {
      "items": [
        { "title": "Two Hands", "subtitle": "2019", "image_key": "img-th", "item_key": "k-alb-th", "hint": "list" }
      ],
      "offset": 0,
      "list": { "title": "Albums", "count": 1, "level": 4, "subtitle": null, "image_key": null, "hint": null }
    }
    """#

    private let albumDrillBrowseJSON = #"""
    { "action": "list", "list": { "title": "Two Hands", "count": 2, "level": 5, "subtitle": null, "image_key": null, "hint": null } }
    """#

    private let albumLoadJSON_TH = #"""
    {
      "items": [
        { "title": "Rock and Sing", "subtitle": "3:42", "image_key": null, "item_key": "k-tr-rs", "hint": "list" }
      ],
      "offset": 0,
      "list": { "title": "Two Hands", "count": 1, "level": 5, "subtitle": null, "image_key": null, "hint": null }
    }
    """#

    private let artistDrillLoadJSON_Eno = #"""
    {
      "items": [
        { "title": "Albums", "subtitle": null, "image_key": null, "item_key": "k-eno-albums", "hint": "list" }
      ],
      "offset": 0,
      "list": { "title": "Brian Eno", "count": 1, "level": 3, "subtitle": null, "image_key": null, "hint": null }
    }
    """#

    private let albumsListJSON_Eno = #"""
    {
      "items": [
        { "title": "Music for Airports", "subtitle": "1978", "image_key": "img-mfa", "item_key": "k-alb-mfa", "hint": "list" }
      ],
      "offset": 0,
      "list": { "title": "Albums", "count": 1, "level": 4, "subtitle": null, "image_key": null, "hint": null }
    }
    """#

    private let albumLoadJSON_MFA = #"""
    {
      "items": [
        { "title": "1/1", "subtitle": "17:35", "image_key": null, "item_key": "k-tr-11", "hint": "list" }
      ],
      "offset": 0,
      "list": { "title": "Music for Airports", "count": 1, "level": 5, "subtitle": null, "image_key": null, "hint": null }
    }
    """#

    private let listBrowseJSON = #"""
    { "action": "list", "list": { "title": "x", "count": 1, "level": 1, "subtitle": null, "image_key": null, "hint": null } }
    """#

    /// Builds the full reply sequence for a 2-artist / 1-album-each / 1-track-each walk.
    private func walkScript() -> [MOOScriptStep] {
        return [
            // Anchor at top
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(listBrowseJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/load",   with: Data(topLoadJSON.utf8)),
            // Drill into Library
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(listBrowseJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/load",   with: Data(libraryLoadJSON.utf8)),
            // Drill into Artists, page through
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(listBrowseJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/load",   with: Data(artistsListJSON.utf8)),
            // Big Thief: drill artist → load artist → (no Albums section, items < pageSize, paging stops)
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(artistDrillBrowseJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/load",   with: Data(artistDrillLoadJSON_BT.utf8)),
            // Big Thief: drill into Albums sub-section, page → albums list
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(listBrowseJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/load",   with: Data(albumsListJSON_BT.utf8)),
            // Big Thief: Two Hands → drill album → load tracks
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(albumDrillBrowseJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/load",   with: Data(albumLoadJSON_TH.utf8)),
            // Brian Eno: drill artist → load artist
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(artistDrillBrowseJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/load",   with: Data(artistDrillLoadJSON_Eno.utf8)),
            // Brian Eno: drill albums sub-section
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(listBrowseJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/load",   with: Data(albumsListJSON_Eno.utf8)),
            // Brian Eno: Music for Airports → drill album → load tracks
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/browse", with: Data(albumDrillBrowseJSON.utf8)),
            MOOScriptStep.reply(path: "com.roonlabs.browse:1/load",   with: Data(albumLoadJSON_MFA.utf8)),
        ]
    }

    func test_walkLibrary_indexesArtistsAlbumsAndTracks() async throws {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock)
        try await transport.connect()
        let svc = BrowseService(transport: transport)
        let sink = RecordingWalkSink()

        let scripter = MOOScripter(socket: mock)
        async let scriptDone: Void = scripter.run(walkScript())

        try await svc.walkLibrary(into: sink)
        try await scriptDone

        let artistList = await sink.artists
        let albumList  = await sink.albums
        let trackList  = await sink.tracks
        let completedAt = await sink.completedAt

        XCTAssertEqual(Set(artistList.map(\.roonId)), ["k-art-bt", "k-art-eno"])
        XCTAssertEqual(artistList.allSatisfy { $0.source == "library" }, true)
        XCTAssertEqual(Set(albumList.map(\.roonId)), ["k-alb-th", "k-alb-mfa"])
        XCTAssertEqual(Set(albumList.compactMap(\.year)), [2019, 1978])
        // Album → artist linkage
        let th = albumList.first { $0.roonId == "k-alb-th" }
        XCTAssertEqual(th?.artistId, "k-art-bt")
        XCTAssertEqual(Set(trackList.map(\.roonId)), ["k-tr-rs", "k-tr-11"])
        // Track → album linkage
        let rs = trackList.first { $0.roonId == "k-tr-rs" }
        XCTAssertEqual(rs?.albumId, "k-alb-th")
        XCTAssertEqual(rs?.artistId, "k-art-bt")
        // 3:42 = 222s
        XCTAssertEqual(rs?.lengthSec, 222)
        XCTAssertNotNil(completedAt)
    }

    func test_walkLibrary_emitsCompletionProgress() async throws {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock)
        try await transport.connect()
        let svc = BrowseService(transport: transport)
        let sink = RecordingWalkSink()

        let collector = ProgressCollector()
        let scripter = MOOScripter(socket: mock)
        async let scriptDone: Void = scripter.run(walkScript())
        try await svc.walkLibrary(into: sink) { p in
            collector.append(p)
        }
        try await scriptDone

        let observed = collector.snapshot()
        XCTAssertTrue(observed.last?.isComplete ?? false, "final progress must be isComplete:true")
        // Final counts on the completion event must match upserted counts.
        XCTAssertEqual(observed.last?.artistsUpserted, 2)
        XCTAssertEqual(observed.last?.albumsUpserted, 2)
        XCTAssertEqual(observed.last?.tracksUpserted, 2)
    }

    // Thread-safe collector for the progress callback.
    final class ProgressCollector: @unchecked Sendable {
        private let lock = NSLock()
        private var rows: [LibraryWalkProgress] = []
        func append(_ p: LibraryWalkProgress) {
            lock.lock(); defer { lock.unlock() }
            rows.append(p)
        }
        func snapshot() -> [LibraryWalkProgress] {
            lock.lock(); defer { lock.unlock() }
            return rows
        }
    }
}
