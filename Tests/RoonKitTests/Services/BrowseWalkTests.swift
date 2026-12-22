import XCTest
@testable import RoonKit

/// Captures every call into LibraryWalkSink for later assertion.
final actor RecordingWalkSink: LibraryWalkSink {
    struct ArtistRow: Equatable, Hashable { let name: String; let imageKey: String? }
    struct AlbumRow: Equatable, Hashable { let title: String; let artistName: String; let year: Int?; let imageKey: String? }
    struct TrackRow: Equatable, Hashable { let title: String; let albumTitle: String; let artistName: String; let lengthSec: Int?; let imageKey: String? }

    private(set) var artists: [ArtistRow] = []
    private(set) var albums: [AlbumRow] = []
    private(set) var tracks: [TrackRow] = []
    private(set) var completedAt: Date?

    func upsertWalkArtist(name: String, imageKey: String?) async throws {
        artists.append(ArtistRow(name: name, imageKey: imageKey))
    }
    func upsertWalkAlbum(title: String, artistName: String, year: Int?, imageKey: String?) async throws {
        albums.append(AlbumRow(title: title, artistName: artistName, year: year, imageKey: imageKey))
    }
    func upsertWalkTrack(title: String, albumTitle: String, artistName: String, lengthSec: Int?, imageKey: String?) async throws {
        tracks.append(TrackRow(title: title, albumTitle: albumTitle, artistName: artistName, lengthSec: lengthSec, imageKey: imageKey))
    }
    func setWalkCompleted(at date: Date) async throws {
        completedAt = date
    }
}

final class BrowseWalkTests: XCTestCase {
    typealias Node = FakeBrowseServer.Node

    private struct Harness {
        let mock: MockMOOSocket
        let svc: BrowseService
        let server: FakeBrowseServer
        let sink: RecordingWalkSink
    }

    private func harness(_ root: Node, paced: Bool = false) async throws -> Harness {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock, requestTimeout: 5)
        try await transport.connect()
        let svc = BrowseService(transport: transport)
        if !paced { await svc.setWalkRequestInterval(.zero) }
        let server = FakeBrowseServer(socket: mock, browse: root)
        await server.start()
        return Harness(mock: mock, svc: svc, server: server, sink: RecordingWalkSink())
    }

    /// Two artists, each with two albums of two tracks.
    private func twoByTwoByTwo() -> Node {
        .library(artists: [
            .artist("Big Thief", albums: [
                .album("Two Hands", artist: "Big Thief", tracks: ["Rock and Sing", "Forgotten Eyes"]),
                .album("U.F.O.F.", artist: "Big Thief", tracks: ["Contact", "UFOF"]),
            ]),
            .artist("Brian Eno", albums: [
                .album("Music for Airports", artist: "Brian Eno", tracks: ["1/1", "2/1"]),
                .album("Another Green World", artist: "Brian Eno", tracks: ["Sky Saw", "Over Fire Island"]),
            ]),
        ])
    }

    // MARK: - Walk shape

    func test_walk_savesEveryAlbumsTracks() async throws {
        let h = try await harness(twoByTwoByTwo())
        defer { Task { await h.server.stop() } }

        try await h.svc.walkLibrary(into: h.sink)

        let artists = await h.sink.artists
        let albums = await h.sink.albums
        let tracks = await h.sink.tracks
        XCTAssertEqual(artists.map(\.name).sorted(), ["Big Thief", "Brian Eno"])
        XCTAssertEqual(Set(albums.map { "\($0.artistName)|\($0.title)" }), [
            "Big Thief|Two Hands", "Big Thief|U.F.O.F.",
            "Brian Eno|Music for Airports", "Brian Eno|Another Green World",
        ])
        XCTAssertEqual(albums.count, 4)
        XCTAssertEqual(Set(tracks.map { "\($0.artistName)|\($0.albumTitle)|\($0.title)" }), [
            "Big Thief|Two Hands|Rock and Sing", "Big Thief|Two Hands|Forgotten Eyes",
            "Big Thief|U.F.O.F.|Contact", "Big Thief|U.F.O.F.|UFOF",
            "Brian Eno|Music for Airports|1/1", "Brian Eno|Music for Airports|2/1",
            "Brian Eno|Another Green World|Sky Saw", "Brian Eno|Another Green World|Over Fire Island",
        ])
        XCTAssertEqual(tracks.count, 8)
        let completedAt = await h.sink.completedAt
        XCTAssertNotNil(completedAt)
    }

    func test_walk_usesOneSessionThroughout() async throws {
        let h = try await harness(twoByTwoByTwo())
        defer { Task { await h.server.stop() } }

        try await h.svc.walkLibrary(into: h.sink)

        let sessions = await h.server.sessionKeys
        XCTAssertFalse(sessions.isEmpty)
        XCTAssertFalse(sessions.contains(nil), "every walk request carries a multi_session_key")
        XCTAssertEqual(Set(sessions.compactMap { $0 }).count, 1, "the walk used one browse session")
    }

    func test_walk_neverReusesAKeyFromAnotherLevel() async throws {
        let h = try await harness(twoByTwoByTwo())
        defer { Task { await h.server.stop() } }

        try await h.svc.walkLibrary(into: h.sink)

        let invalid = await h.server.invalidItemKeys
        XCTAssertEqual(invalid.count, 0, "walk sent stale keys: \(invalid)")
    }

    func test_walk_pagesArtistsAfterPoppingBack() async throws {
        let artists: [Node] = (0..<150).map { i in
            let name = String(format: "Artist %03d", i)
            return .artist(name, albums: [.album("Album \(i)", artist: name, tracks: ["Track \(i)"])])
        }
        let h = try await harness(.library(artists: artists))
        defer { Task { await h.server.stop() } }

        try await h.svc.walkLibrary(into: h.sink)

        let savedArtists = await h.sink.artists
        let savedAlbums = await h.sink.albums
        let savedTracks = await h.sink.tracks
        XCTAssertEqual(Set(savedArtists.map(\.name)).count, 150)
        XCTAssertEqual(savedAlbums.count, 150)
        XCTAssertEqual(Set(savedAlbums.map(\.title)).count, 150)
        XCTAssertEqual(savedTracks.count, 150)
        XCTAssertTrue(savedAlbums.allSatisfy { a in a.title == "Album \(Int(a.artistName.dropFirst(7))!)" })
        let invalid = await h.server.invalidItemKeys
        XCTAssertEqual(invalid, [])
    }

    func test_walk_pacesRequestsAtMostTenASecond() async throws {
        let h = try await harness(.library(artists: [
            .artist("Big Thief", albums: [.album("Two Hands", artist: "Big Thief", tracks: ["Rock and Sing"])]),
        ]), paced: true)
        defer { Task { await h.server.stop() } }

        let started = ContinuousClock.now
        try await h.svc.walkLibrary(into: h.sink)
        let elapsed = ContinuousClock.now - started

        let requests = await h.server.requestCount
        XCTAssertGreaterThan(requests, 5)
        XCTAssertGreaterThanOrEqual(elapsed, .milliseconds(100 * (requests - 1)))
    }

    // MARK: - Errors

    func test_walk_countsFailedDrillAndContinues() async throws {
        let h = try await harness(twoByTwoByTwo())
        defer { Task { await h.server.stop() } }
        await h.server.failDrill(of: "U.F.O.F.")
        let collector = ProgressCollector()

        try await h.svc.walkLibrary(into: h.sink) { collector.append($0) }

        let tracks = await h.sink.tracks
        XCTAssertEqual(Set(tracks.map(\.albumTitle)), ["Two Hands", "Music for Airports", "Another Green World"])
        XCTAssertEqual(tracks.count, 6)
        let last = collector.snapshot().last
        XCTAssertEqual(last?.failures, 1)
        XCTAssertEqual(last?.isComplete, true)
        let completedAt = await h.sink.completedAt
        XCTAssertNotNil(completedAt)
        let invalid = await h.server.invalidItemKeys
        XCTAssertEqual(invalid, [])
    }

    func test_walk_wrongListOpenedCountsAsFailure() async throws {
        let h = try await harness(twoByTwoByTwo())
        defer { Task { await h.server.stop() } }
        await h.server.misroute(drillOf: "Big Thief", to: .artist("Someone Else", albums: [
            .album("Wrong Album", artist: "Someone Else", tracks: ["Wrong Track"]),
        ]))
        let collector = ProgressCollector()

        try await h.svc.walkLibrary(into: h.sink) { collector.append($0) }

        let albums = await h.sink.albums
        let tracks = await h.sink.tracks
        XCTAssertFalse(albums.contains { $0.artistName == "Big Thief" }, "nothing saved under the misrouted artist")
        XCTAssertFalse(albums.contains { $0.title == "Wrong Album" })
        XCTAssertFalse(tracks.contains { $0.artistName == "Big Thief" || $0.title == "Wrong Track" })
        XCTAssertEqual(Set(albums.map(\.title)), ["Music for Airports", "Another Green World"])
        XCTAssertEqual(tracks.count, 4)
        let last = collector.snapshot().last
        XCTAssertEqual(last?.failures, 1)
        XCTAssertEqual(last?.isComplete, true)
    }

    func test_walk_titleCheckIgnoresCaseAndWhitespace() async throws {
        let albums: [Node] = [.album("Ninety", artist: "808 State", tracks: ["Pacific 202"])]
        let h = try await harness(.library(artists: [.artist("808 State", albums: albums)]))
        defer { Task { await h.server.stop() } }
        await h.server.misroute(drillOf: "808 State", to: .artist("808 state ", albums: albums))
        let collector = ProgressCollector()

        try await h.svc.walkLibrary(into: h.sink) { collector.append($0) }

        let saved = await h.sink.albums
        XCTAssertEqual(saved.map { "\($0.artistName)|\($0.title)" }, ["808 State|Ninety"])
        let tracks = await h.sink.tracks
        XCTAssertEqual(tracks.count, 1)
        XCTAssertEqual(collector.snapshot().last?.failures, 0)
    }

    func test_walk_everyArtistFailingIsNotComplete() async throws {
        let h = try await harness(twoByTwoByTwo())
        defer { Task { await h.server.stop() } }
        await h.server.failDrill(of: "Big Thief")
        await h.server.failDrill(of: "Brian Eno")
        let collector = ProgressCollector()

        do {
            try await h.svc.walkLibrary(into: h.sink) { collector.append($0) }
            XCTFail("a walk whose every artist failed must not complete")
        } catch {
            XCTAssertEqual(error as? LibraryWalkError, .everyDrillFailed(artists: 2))
        }
        let completedAt = await h.sink.completedAt
        XCTAssertNil(completedAt)
        XCTAssertFalse(collector.snapshot().contains { $0.isComplete })
    }

    func test_walk_lostConnectionEndsWithoutCompletion() async throws {
        let h = try await harness(twoByTwoByTwo())
        defer { Task { await h.server.stop() } }
        await h.server.closeSocket(atRequest: 14)
        let collector = ProgressCollector()

        do {
            try await h.svc.walkLibrary(into: h.sink) { collector.append($0) }
            XCTFail("walk should throw when the connection is lost")
        } catch {
            XCTAssertEqual(error as? MOOTransport.TransportError, .closed)
        }
        let completedAt = await h.sink.completedAt
        XCTAssertNil(completedAt)
        XCTAssertFalse(collector.snapshot().contains { $0.isComplete })
    }

    func test_walk_cancelledEndsWithoutCompletion() async throws {
        let h = try await harness(twoByTwoByTwo())
        defer { Task { await h.server.stop() } }
        await h.server.hold(atRequest: 14)

        let svc = h.svc, sink = h.sink
        let walk = Task { try await svc.walkLibrary(into: sink) }
        let deadline = Date().addingTimeInterval(5)
        while await h.server.requestCount < 14, Date() < deadline {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        walk.cancel()

        do {
            try await walk.value
            XCTFail("walk should throw when cancelled")
        } catch {
            XCTAssertTrue(error is CancellationError, "got \(error)")
        }
        let completedAt = await sink.completedAt
        XCTAssertNil(completedAt)
    }

    // MARK: - Names and metadata

    /// An artist page with an "Albums" sub-section, album subtitles that
    /// carry a year and track subtitles that carry a length.
    private func albumsSectionTree() -> Node {
        Node.library(artists: [
            Node("Big Thief", imageKey: "img-bt", children: [
                Node("Albums", children: [
                    .album("Two Hands", artist: "Big Thief", subtitle: "2019", tracks: []),
                ]),
            ]),
            Node("Brian Eno", imageKey: "img-be", children: [
                Node("Albums", children: [
                    .album("Music for Airports", artist: "Brian Eno", subtitle: "1978", tracks: []),
                ]),
            ]),
        ])
        .withTracks([
            "Two Hands": [Node("1. Rock and Sing", subtitle: "3:42")],
            "Music for Airports": [Node("1. 1/1", subtitle: "17:35")],
        ])
    }

    func test_walkLibrary_indexesArtistsAlbumsAndTracks() async throws {
        let h = try await harness(albumsSectionTree())
        defer { Task { await h.server.stop() } }

        try await h.svc.walkLibrary(into: h.sink)

        let artistList = await h.sink.artists
        let albumList = await h.sink.albums
        let trackList = await h.sink.tracks
        let completedAt = await h.sink.completedAt

        XCTAssertEqual(Set(artistList), [
            .init(name: "Big Thief", imageKey: "img-bt"),
            .init(name: "Brian Eno", imageKey: "img-be"),
        ])
        XCTAssertEqual(Set(albumList.map(\.title)), ["Two Hands", "Music for Airports"])
        XCTAssertEqual(Set(albumList.compactMap(\.year)), [2019, 1978])
        XCTAssertEqual(albumList.first { $0.title == "Two Hands" }?.artistName, "Big Thief")
        XCTAssertEqual(Set(trackList.map(\.title)), ["Rock and Sing", "1/1"])
        let rs = trackList.first { $0.title == "Rock and Sing" }
        XCTAssertEqual(rs?.albumTitle, "Two Hands")
        XCTAssertEqual(rs?.artistName, "Big Thief")
        XCTAssertEqual(rs?.lengthSec, 222)  // 3:42
        XCTAssertNotNil(completedAt)
        let invalid = await h.server.invalidItemKeys
        XCTAssertEqual(invalid, [])
    }

    func test_walkLibrary_emitsCompletionProgress() async throws {
        let h = try await harness(albumsSectionTree())
        defer { Task { await h.server.stop() } }
        let collector = ProgressCollector()

        try await h.svc.walkLibrary(into: h.sink) { collector.append($0) }

        let observed = collector.snapshot()
        XCTAssertTrue(observed.last?.isComplete ?? false, "final progress must be isComplete:true")
        XCTAssertEqual(observed.last?.artistsUpserted, 2)
        XCTAssertEqual(observed.last?.albumsUpserted, 2)
        XCTAssertEqual(observed.last?.tracksUpserted, 2)
        XCTAssertEqual(observed.last?.failures, 0)
        XCTAssertEqual(observed.filter(\.isComplete).count, 1)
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

private extension FakeBrowseServer.Node {
    /// Replaces the rows after "Play Album" of every album named in `tracks`.
    func withTracks(_ tracks: [String: [FakeBrowseServer.Node]]) -> FakeBrowseServer.Node {
        var copy = self
        if let rows = tracks[title], let first = children?.first {
            copy.children = [first] + rows
        } else {
            copy.children = children?.map { $0.withTracks(tracks) }
        }
        return copy
    }
}
