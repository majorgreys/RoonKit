import XCTest
@testable import RoonKit

/// A `LibraryLookup` that records what it was asked and answers from
/// closures, so a test can return a spelling other than the query's.
final class RecordingLibraryLookup: LibraryLookup, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [String] = []
    private let artist: @Sendable (String) -> String?
    private let album: @Sendable (String) -> (title: String, artistName: String?)?

    init(artist: @escaping @Sendable (String) -> String? = { _ in nil },
         album: @escaping @Sendable (String) -> (title: String, artistName: String?)? = { _ in nil }) {
        self.artist = artist
        self.album = album
    }

    var calls: [String] { lock.withLock { _calls } }

    func lookupArtistExact(name: String) async throws -> String? {
        lock.withLock { _calls.append("artist:\(name)") }
        return artist(name)
    }

    func lookupAlbumExact(title: String) async throws -> (title: String, artistName: String?)? {
        lock.withLock { _calls.append("album:\(title)") }
        return album(title)
    }
}

final class BrowsePlayMatchTests: XCTestCase {
    typealias Node = FakeBrowseServer.Node

    private let session = "test-session"
    private let zone = ZoneID(rawValue: "z1")

    // MARK: - Search trees

    private func actions() -> [Node] {
        [.init("Play Now", hint: "action"), .init("Add Next", hint: "action"),
         .init("Queue", hint: "action"), .init("Start Radio", hint: "action")]
    }

    private func artistRow(_ name: String, subtitle: String = "Artist") -> Node {
        .init(name, subtitle: subtitle, hint: "list", children: [
            .init("Play Artist", hint: "action_list", children: actions()),
            .init("Albums", hint: "list", children: []),
        ])
    }

    private func albumRow(_ title: String, subtitle: String) -> Node {
        .init(title, subtitle: subtitle, hint: "list", children: [
            .init("Play Album", hint: "action_list", children: actions()),
        ])
    }

    private func trackRow(_ title: String, subtitle: String) -> Node {
        .init(title, subtitle: subtitle, hint: "action_list", children: actions())
    }

    private func results(_ title: String, artists: [Node] = [], albums: [Node] = [], tracks: [Node] = []) -> Node {
        var rows: [Node] = []
        if !artists.isEmpty { rows.append(.init("Artists", subtitle: "\(artists.count) Results", hint: "list", children: artists)) }
        if !albums.isEmpty { rows.append(.init("Albums", subtitle: "\(albums.count) Results", hint: "list", children: albums)) }
        if !tracks.isEmpty { rows.append(.init("Tracks", subtitle: "\(tracks.count) Results", hint: "list", children: tracks)) }
        return .init(title, children: rows)
    }

    /// The White Rabbit shape: an artist and an album named "White Rabbit"
    /// by the artist "White Rabbit", and Jefferson Airplane's track.
    private func whiteRabbit(_ input: String) -> Node {
        results(input,
                artists: [artistRow("White Rabbit")],
                albums: [albumRow("White Rabbit", subtitle: "[[1|White Rabbit]]")],
                tracks: [trackRow("White Rabbit", subtitle: "Grace Slick, Jefferson Airplane")])
    }

    private func harness(_ search: [String: Node], library: (any LibraryLookup)? = nil) async throws -> (BrowseService, FakeBrowseServer) {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock, requestTimeout: 5)
        try await transport.connect()
        let svc = BrowseService(transport: transport, library: library)
        let server = FakeBrowseServer(socket: mock, browse: .library(artists: []), searchRoots: search)
        await server.start()
        return (svc, server)
    }

    private func pressedAny(_ server: FakeBrowseServer) async -> Bool {
        await server.requestLog.contains { $0.contains("zone_or_output_ids") }
    }

    // MARK: - Picking

    func test_matchTrack_picksTheArtistsTrackNotAnArtistNamedLikeTheTitle() async throws {
        let (svc, server) = try await harness([
            "White Rabbit": whiteRabbit("White Rabbit"),
            "White Rabbit Jefferson Airplane": whiteRabbit("White Rabbit Jefferson Airplane"),
        ])
        defer { Task { await server.stop() } }

        let result = try await svc.searchAndPlay(
            query: "White Rabbit", zone: zone, multiSessionKey: session,
            match: PlayMatch(kind: .track, artist: "Jefferson Airplane"))

        XCTAssertEqual(result.matchedItem?.title, "White Rabbit")
        XCTAssertEqual(result.matchedItem?.subtitle, "Grace Slick, Jefferson Airplane")
        XCTAssertEqual(result.action, .playNow)
        let opened = await server.openedTitles
        XCTAssertEqual(opened, ["Tracks", "White Rabbit", "Play Now"], "only the Tracks category is opened")
        let invalid = await server.invalidItemKeys
        XCTAssertEqual(invalid, [])
    }

    func test_matchAlbum_ignoresSubtitleContainingTheQuery() async throws {
        let tree = results("Music Box Mariah Carey", albums: [
            albumRow("Music Box Classics: Final Fantasy VII", subtitle: "[[2|Video Game Music Box]]"),
            albumRow("Music Box", subtitle: "[[3|Mariah Carey]]"),
        ])
        let (svc, server) = try await harness(["Music Box": tree, "Music Box Mariah Carey": tree])
        defer { Task { await server.stop() } }

        let result = try await svc.searchAndPlay(
            query: "Music Box", zone: zone, multiSessionKey: session,
            match: PlayMatch(kind: .album, artist: "Mariah Carey"))

        XCTAssertEqual(result.matchedItem?.title, "Music Box")
        XCTAssertEqual(result.matchedItem?.subtitle, "[[3|Mariah Carey]]")
        let opened = await server.openedTitles
        XCTAssertEqual(opened, ["Albums", "Music Box", "Play Album", "Play Now"])
    }

    func test_matchAlbum_allowsParentheticalSuffix() async throws {
        let tree = results("Fearless Taylor Swift", albums: [
            albumRow("Fearless Hearts", subtitle: "[[4|Taylor Swift]]"),
            albumRow("Fearless", subtitle: "[[5|Someone Else]]"),
            albumRow("Fearless (Taylor's Version)", subtitle: "[[6|Taylor Swift]]"),
        ])
        let (svc, server) = try await harness(["Fearless": tree, "Fearless Taylor Swift": tree])
        defer { Task { await server.stop() } }

        let result = try await svc.searchAndPlay(
            query: "Fearless", zone: zone, multiSessionKey: session,
            match: PlayMatch(kind: .album, artist: "Taylor Swift"))

        XCTAssertEqual(result.matchedItem?.title, "Fearless (Taylor's Version)",
                       "not a title that merely starts with the query, nor the exact title by someone else")
    }

    func test_matchNoCandidate_throwsAndPlaysNothing() async throws {
        let tree = results("Born in the U.S.A. Bruce Springsteen",
                           artists: [artistRow("Born In The U.S.A. / American Festivals")],
                           albums: [albumRow("Born in the U.S.A.", subtitle: "[[7|Born In The U.S.A. / American Festivals]]")])
        let (svc, server) = try await harness(["Born in the U.S.A.": tree, "Born in the U.S.A. Bruce Springsteen": tree])
        defer { Task { await server.stop() } }

        do {
            let r = try await svc.searchAndPlay(
                query: "Born in the U.S.A.", zone: zone, multiSessionKey: session,
                match: PlayMatch(kind: .album, artist: "Bruce Springsteen"))
            XCTFail("expected noMatchingItem, played \(String(describing: r.matchedItem))")
        } catch let e as BrowseError {
            XCTAssertEqual(e, .noMatchingItem(kind: .album, artist: "Bruce Springsteen"))
        }
        let pressed = await pressedAny(server)
        XCTAssertFalse(pressed, "no action was pressed")
    }

    func test_subtitleNamesArtist_credits() {
        let yes: [(String, String)] = [
            ("Grace Slick, Jefferson Airplane", "jefferson airplane"),
            ("[[91002|Jefferson Airplane]]", "Jefferson Airplane"),
            ("[[1|Mariah Carey]] / [[2|Boyz II Men]]", "Boyz II Men"),
            ("Jay-Z feat. Alicia Keys", "Alicia Keys"),
            ("Simon & Garfunkel", "Simon & Garfunkel"),
            ("Simon & Garfunkel", "Garfunkel"),
            ("Bruce Springsteen & The E Street Band", "Bruce Springsteen"),
            ("Lil Nas X ft. Billy Ray Cyrus", "Billy Ray Cyrus"),
            ("Santana with Rob Thomas", "Rob Thomas"),
        ]
        for (subtitle, artist) in yes {
            XCTAssertTrue(BrowseService.subtitleNamesArtist(subtitle, artist), "\(subtitle) names \(artist)")
        }
        let no: [(String?, String)] = [
            ("[[1|White Rabbit]]", "Jefferson Airplane"),
            ("[[2|Video Game Music Box]]", "Mariah Carey"),
            ("Taylor Swiftly", "Taylor Swift"),
            (nil, "Anyone"),
            ("Someone", " "),
            ("Jefferson Airplane Tribute Band", "Jefferson Airplane"),
            ("[[9|The Jefferson Airplane Experience]]", "Jefferson Airplane"),
        ]
        for (subtitle, artist) in no {
            XCTAssertFalse(BrowseService.subtitleNamesArtist(subtitle, artist), "\(subtitle ?? "nil") does not name \(artist)")
        }
    }

    // MARK: - Lead artist (performer before songwriter)

    /// Roon's Tracks rows for "All I Want for Christmas Is You Mariah Carey",
    /// in Roon's order. A track's subtitle lists performers, then composers.
    private let christmasRows: [(String, String)] = [
        ("All I Want For Christmas Is You (SuperFestive!) Duet with Mariah Carey (Album Version)",
         "Justin Bieber, Mariah Carey, Brad Dechter, Marc Shaiman, Walter Afanasieff, Adam Messinger, Nasri"),
        ("All I Want for Christmas Is You (Original Version)", "Mariah Carey, Walter Afanasieff"),
        ("All I Want For Christmas Is You (Magical Christmas Mix)",
         "Mariah Carey, Walter Afanasieff, Marc Shaiman, Douglas Romayne, Brad Dechter"),
        ("All I Want for Christmas Is You (as made famous by Mariah Carey)", "Christmas Music Players"),
        ("All I Want for Christmas Is You (Live at the Tokyo Dome)", "Mariah Carey, Walter Afanasieff"),
        ("Oh Santa! All I Want For Christmas Is You (Holiday Mashup)", "Mariah Carey"),
        ("All I Want For Christmas Is You", "Jonas Kaufmann, Cologne Studio Big Band, Mariah Carey, Walter Afanasieff"),
    ]

    private func christmas(_ rows: [Int]) async throws -> BrowseItem? {
        let input = "All I Want for Christmas Is You Mariah Carey"
        let tree = results(input, tracks: rows.map { trackRow(christmasRows[$0 - 1].0, subtitle: christmasRows[$0 - 1].1) })
        let (svc, server) = try await harness([input: tree, "All I Want for Christmas Is You": tree])
        defer { Task { await server.stop() } }
        return try await svc.searchAndPlay(
            query: "All I Want for Christmas Is You", zone: zone, multiSessionKey: session,
            match: PlayMatch(kind: .track, artist: "Mariah Carey")).matchedItem
    }

    func test_matchTrack_prefersThePerformerOverTheSongwriter() async throws {
        let item = try await christmas([1, 2, 3, 4, 5, 6, 7])
        XCTAssertEqual(item?.title, "All I Want for Christmas Is You (Original Version)",
                       "Mariah Carey leads row 2; in row 7 she is only a songwriter")
        XCTAssertEqual(item?.subtitle, "Mariah Carey, Walter Afanasieff")
    }

    func test_matchTrack_fallsBackToAnyCreditWhenTheArtistLeadsNoRow() async throws {
        // Neither row is led by Mariah Carey, so the any-credit rule decides:
        // for the title, an exact title before a suffixed one, so row 7.
        let item = try await christmas([1, 7])
        XCTAssertEqual(item?.title, "All I Want For Christmas Is You")
        XCTAssertEqual(item?.subtitle, "Jonas Kaufmann, Cologne Studio Big Band, Mariah Carey, Walter Afanasieff")
    }

    func test_matchTrack_artistNotCreditedIsNeverPicked() async throws {
        do {
            let item = try await christmas([4])
            XCTFail("Christmas Music Players is not Mariah Carey, played \(String(describing: item))")
        } catch let e as BrowseError {
            XCTAssertEqual(e, .noMatchingItem(kind: .track, artist: "Mariah Carey"))
        }
    }

    func test_matchAlbum_leadArtistBeatsAnEarlierCoCredit() async throws {
        let tree = results("Bookends Simon & Garfunkel", albums: [
            albumRow("Bookends", subtitle: "[[1|Various Artists]], [[2|Simon & Garfunkel]]"),
            albumRow("Bookends", subtitle: "[[2|Simon & Garfunkel]]"),
        ])
        let (svc, server) = try await harness(["Bookends Simon & Garfunkel": tree])
        defer { Task { await server.stop() } }

        let result = try await svc.searchAndPlay(
            query: "Bookends", zone: zone, multiSessionKey: session,
            match: PlayMatch(kind: .album, artist: "Simon & Garfunkel"))
        XCTAssertEqual(result.matchedItem?.subtitle, "[[2|Simon & Garfunkel]]")
    }

    func test_subtitleLeadsWithArtist() {
        let yes: [(String, String)] = [
            ("Mariah Carey, Walter Afanasieff", "Mariah Carey"),
            ("Mariah Carey", "mariah carey"),
            ("Simon & Garfunkel", "Simon & Garfunkel"),
            ("[[2|Simon & Garfunkel]], Paul Simon", "Simon & Garfunkel"),
            ("Bruce Springsteen & The E Street Band", "Bruce Springsteen"),
            ("[[10|Bruce Springsteen & The E Street Band]]", "Bruce Springsteen"),
            ("[[1|Mariah Carey]] / [[2|Boyz II Men]]", "Mariah Carey"),
            ("Lil Nas X ft. Billy Ray Cyrus", "Lil Nas X"),
        ]
        for (subtitle, artist) in yes {
            XCTAssertTrue(BrowseService.subtitleLeadsWithArtist(subtitle, artist), "\(subtitle) leads with \(artist)")
        }
        let no: [(String?, String)] = [
            ("Jonas Kaufmann, Cologne Studio Big Band, Mariah Carey, Walter Afanasieff", "Mariah Carey"),
            ("Justin Bieber, Mariah Carey, Brad Dechter", "Mariah Carey"),
            ("Christmas Music Players", "Mariah Carey"),
            ("Simon & Garfunkel", "Garfunkel"),
            ("[[1|Mariah Carey]] / [[2|Boyz II Men]]", "Boyz II Men"),
            ("Jefferson Airplane Tribute Band", "Jefferson Airplane"),
            ("Taylor Swiftly", "Taylor Swift"),
            (nil, "Anyone"),
            ("Someone", " "),
        ]
        for (subtitle, artist) in no {
            XCTAssertFalse(BrowseService.subtitleLeadsWithArtist(subtitle, artist), "\(subtitle ?? "nil") does not lead with \(artist)")
        }
    }

    func test_matchRejectsTributeArtistContainingTheName() async throws {
        let tree = results("White Rabbit Jefferson Airplane", tracks: [
            trackRow("White Rabbit", subtitle: "Jefferson Airplane Tribute Band"),
            trackRow("White Rabbit", subtitle: "[[9|The Jefferson Airplane Experience]]"),
        ])
        let (svc, server) = try await harness(["White Rabbit Jefferson Airplane": tree])
        defer { Task { await server.stop() } }

        do {
            let r = try await svc.searchAndPlay(
                query: "White Rabbit", zone: zone, multiSessionKey: session,
                match: PlayMatch(kind: .track, artist: "Jefferson Airplane"))
            XCTFail("a tribute act is not the artist, played \(String(describing: r.matchedItem))")
        } catch let e as BrowseError {
            XCTAssertEqual(e, .noMatchingItem(kind: .track, artist: "Jefferson Airplane"))
        }
        let pressed = await pressedAny(server)
        XCTAssertFalse(pressed)
    }

    func test_matchArtistWhoseNameEndsInX() async throws {
        let tree = results("Old Town Road Lil Nas X", tracks: [
            trackRow("Old Town Road - Remix", subtitle: "Lil Nas X ft. Billy Ray Cyrus"),
        ])
        let (svc, server) = try await harness(["Old Town Road Lil Nas X": tree])
        defer { Task { await server.stop() } }

        do {
            let result = try await svc.searchAndPlay(
                query: "Old Town Road", zone: zone, multiSessionKey: session,
                match: PlayMatch(kind: .track, artist: "Lil Nas X"))
            XCTAssertEqual(result.matchedItem?.subtitle, "Lil Nas X ft. Billy Ray Cyrus")
        } catch {
            XCTFail("Lil Nas X is credited, got \(error)")
        }
    }

    func test_matchAcceptsTheArtistsBand() async throws {
        let tree = results("Born to Run Bruce Springsteen", albums: [
            albumRow("Born to Run", subtitle: "[[10|Bruce Springsteen & The E Street Band]]"),
        ])
        let (svc, server) = try await harness(["Born to Run Bruce Springsteen": tree])
        defer { Task { await server.stop() } }

        let result = try await svc.searchAndPlay(
            query: "Born to Run", zone: zone, multiSessionKey: session,
            match: PlayMatch(kind: .album, artist: "Bruce Springsteen"))

        XCTAssertEqual(result.matchedItem?.subtitle, "[[10|Bruce Springsteen & The E Street Band]]")
    }

    func test_matchArtist_strictDrillNeverOpensAppearsOn() async throws {
        // The artist page has no action of its own and no Albums bucket,
        // only someone else's album the artist appears on.
        let queen = Node("Queen", subtitle: "Artist", hint: "list", children: [
            .init("Appears On", hint: "list", children: [albumRow("Somebody's Compilation", subtitle: "[[11|Various Artists]]")]),
        ])
        let (svc, server) = try await harness(["Queen": results("Queen", artists: [queen])])
        defer { Task { await server.stop() } }

        do {
            let r = try await svc.searchAndPlay(query: "Queen", zone: zone, multiSessionKey: session,
                                                match: PlayMatch(kind: .artist))
            XCTFail("only the artist's own action or albums may play, played via \(String(describing: r.matchedItem))")
        } catch let e as BrowseError {
            XCTAssertEqual(e, .noMatchingItem(kind: .artist, artist: nil))
        }
        let pressed = await pressedAny(server)
        XCTAssertFalse(pressed)
        let opened = await server.openedTitles
        XCTAssertFalse(opened.contains("Appears On"))
    }

    /// Roon 2.75's intermediate album level (live trace "DJ-Kicks: Djrum",
    /// see BrowseAlbumTracksTests): the album's page is one `list` row, the
    /// album again with the same title and image, and only its page has
    /// "Play Album".
    func test_matchAlbum_followsRoonsSameTitleWrapper() async throws {
        let page = Node("DJ-Kicks: Djrum", subtitle: "[[1488250|Djrum]]", imageKey: "b2756", hint: "list", children: [
            .init("Play Album", hint: "action_list", children: actions()),
            .init("1-1 Glastonbury Ocean Soundscape (Mixed)", subtitle: "Chris Watson"),
        ])
        let wrapped = Node("DJ-Kicks: Djrum", subtitle: "[[1488250|Djrum]]", imageKey: "b2756", hint: "list", children: [page])
        let tree = results("DJ-Kicks: Djrum Djrum", albums: [wrapped])
        let (svc, server) = try await harness(["DJ-Kicks: Djrum Djrum": tree])
        defer { Task { await server.stop() } }

        do {
            let result = try await svc.searchAndPlay(
                query: "DJ-Kicks: Djrum", zone: zone, multiSessionKey: session,
                match: PlayMatch(kind: .album, artist: "Djrum"))
            XCTAssertEqual(result.matchedItem?.title, "DJ-Kicks: Djrum")
            XCTAssertEqual(result.action, .playNow)
        } catch {
            XCTFail("the wrapper is the album again, got \(error)")
        }
        let opened = await server.openedTitles
        XCTAssertEqual(opened, ["Albums", "DJ-Kicks: Djrum", "DJ-Kicks: Djrum", "Play Album", "Play Now"])
    }

    /// The same wrapper shape on a track row.
    func test_matchTrack_followsSameTitleWrapper() async throws {
        let inner = Node("White Rabbit", subtitle: "Jefferson Airplane", imageKey: "t1", hint: "list", children: actions())
        let wrapped = Node("White Rabbit", subtitle: "Jefferson Airplane", imageKey: "t1", hint: "list", children: [inner])
        let tree = results("White Rabbit Jefferson Airplane", tracks: [wrapped])
        let (svc, server) = try await harness(["White Rabbit Jefferson Airplane": tree])
        defer { Task { await server.stop() } }

        do {
            let result = try await svc.searchAndPlay(
                query: "White Rabbit", zone: zone, multiSessionKey: session,
                match: PlayMatch(kind: .track, artist: "Jefferson Airplane"))
            XCTAssertEqual(result.action, .playNow)
        } catch {
            XCTFail("the wrapper is the track again, got \(error)")
        }
        let opened = await server.openedTitles
        XCTAssertEqual(opened, ["Tracks", "White Rabbit", "White Rabbit", "Play Now"])
    }

    /// Live trace (White Rabbit, addToQueue): opening the Tracks row loads
    /// exactly one row, the same track again as `action_list` with the same
    /// image; only that row opens the actions.
    func test_matchTrack_followsActionListWrapper() async throws {
        let sub = "Grace Slick, Jefferson Airplane"
        let inner = Node("White Rabbit", subtitle: sub, imageKey: "4e086", hint: "action_list", children: actions())
        let pick = Node("White Rabbit", subtitle: sub, imageKey: "4e086", hint: "action_list", children: [inner])
        let other = Node("White Rabbit", subtitle: sub, imageKey: "c5a7c", hint: "action_list", children: actions())
        let input = "White Rabbit Jefferson Airplane"
        let tree = Node(input, children: [
            .init("White Rabbit", subtitle: sub, imageKey: "4e086", hint: "action_list", children: [inner]),
            .init("Albums", subtitle: "6 Results", hint: "list", children: [albumRow("Surrealistic Pillow", subtitle: "[[1|Jefferson Airplane]]")]),
            .init("Tracks", subtitle: "14 Results", hint: "list", children: [pick, other]),
        ])
        let (svc, server) = try await harness([input: tree])
        defer { Task { await server.stop() } }

        do {
            let result = try await svc.searchAndPlay(
                query: "White Rabbit", zone: zone, action: .addToQueue, multiSessionKey: session,
                match: PlayMatch(kind: .track, artist: "Jefferson Airplane"))
            XCTAssertEqual(result.action, .addToQueue)
            XCTAssertEqual(result.matchedItem?.imageKey, "4e086")
        } catch {
            XCTFail("the action_list wrapper is the track again, got \(error)")
        }
        let opened = await server.openedTitles
        XCTAssertEqual(opened, ["Tracks", "White Rabbit", "White Rabbit", "Queue"])
        let invalid = await server.invalidItemKeys
        XCTAssertEqual(invalid, [])
    }

    /// The wrapper row carries the track's title, which can contain an
    /// action keyword ("Radio"). It is the track again, not an action.
    func test_matchTrack_wrapperTitledLikeAnActionIsNotPressed() async throws {
        let inner = Node("Radio Ga Ga", subtitle: "Queen", imageKey: "q1", hint: "action_list", children: actions())
        let pick = Node("Radio Ga Ga", subtitle: "Queen", imageKey: "q1", hint: "action_list", children: [inner])
        let (svc, server) = try await harness(["Radio Ga Ga Queen": results("Radio Ga Ga Queen", tracks: [pick])])
        defer { Task { await server.stop() } }

        do {
            let result = try await svc.searchAndPlay(
                query: "Radio Ga Ga", zone: zone, action: .addToQueue, multiSessionKey: session,
                match: PlayMatch(kind: .track, artist: "Queen"))
            XCTAssertEqual(result.action, .addToQueue)
        } catch {
            XCTFail("got \(error)")
        }
        let opened = await server.openedTitles
        XCTAssertEqual(opened, ["Tracks", "Radio Ga Ga", "Radio Ga Ga", "Queue"])
    }

    /// An album titled like an action ("Radio City") behind Roon's list
    /// wrapper: the wrapper is the album again, not an action to press.
    func test_matchAlbum_actionWordWrapperIsFollowed() async throws {
        let page = Node("Radio City", subtitle: "[[13|Big Star]]", imageKey: "rc", hint: "list", children: [
            .init("Play Album", hint: "action_list", children: actions()),
            .init("1. O My Soul", subtitle: "Big Star"),
        ])
        let wrapped = Node("Radio City", subtitle: "[[13|Big Star]]", imageKey: "rc", hint: "list", children: [page])
        let tree = results("Radio City Big Star", albums: [wrapped])

        for (action, pressed) in [(BrowseAction.addToQueue, "Queue"), (.playNow, "Play Now")] {
            let (svc, server) = try await harness(["Radio City Big Star": tree])
            do {
                let result = try await svc.searchAndPlay(
                    query: "Radio City", zone: zone, action: action, multiSessionKey: session,
                    match: PlayMatch(kind: .album, artist: "Big Star"))
                XCTAssertEqual(result.action, action)
            } catch {
                XCTFail("\(action): the wrapper is the album again, got \(error)")
            }
            let opened = await server.openedTitles
            XCTAssertEqual(opened, ["Albums", "Radio City", "Radio City", "Play Album", pressed], "\(action)")
            await server.stop()
        }
    }

    /// Live check 2: after Queue (an `action`) is pressed with the zone,
    /// Roon steps back a level and answers `list`. The press succeeded:
    /// nothing more is loaded or pressed. With a match and without.
    func test_queuePressThatStepsBackIsSuccess() async throws {
        let sub = "Rhythim Is Rhythim"
        let wrapper = Node("Strings of Life", subtitle: sub, imageKey: "s1", hint: "action_list", children: actions())
        let track = Node("Strings of Life", subtitle: sub, imageKey: "s1", hint: "action_list", children: [wrapper])
        let plainTrack = Node("Strings of Life", subtitle: sub, imageKey: "s1", hint: "action_list", children: actions())
        let cases: [(String, Node, PlayMatch?)] = [
            ("Strings of Life Rhythim Is Rhythim", results("Strings of Life Rhythim Is Rhythim", tracks: [track]),
             PlayMatch(kind: .track, artist: sub)),
            ("Strings of Life", Node("Strings of Life", children: [plainTrack]), nil),
        ]
        for (input, tree, match) in cases {
            let label = match == nil ? "no match" : "match"
            let (svc, server) = try await harness([input: tree])
            await server.stepBackAfterActionPress()
            do {
                let result = try await svc.searchAndPlay(
                    query: "Strings of Life", zone: zone, action: .addToQueue, multiSessionKey: session, match: match)
                XCTAssertEqual(result.action, .addToQueue, label)
                XCTAssertEqual(result.matchedItem?.title, "Strings of Life", label)
            } catch {
                XCTFail("\(label): the queue press succeeded, got \(error)")
            }
            let log = await server.requestLog
            XCTAssertEqual(log.filter { $0.contains("zone_or_output_ids") }.count, 1, "\(label): one press")
            XCTAssertTrue(log.last?.contains(#""zone_or_output_ids""#) == true,
                          "\(label): nothing is loaded after the press, got \(log.last ?? "nil")")
            let opened = await server.openedTitles
            XCTAssertEqual(opened.last, "Queue", label)
            await server.stop()
        }
    }

    /// Live trace (Model 500, addToQueue): Roon labels streaming-only
    /// artists "0 Albums", in the top level and in Artists. They are real.
    func test_matchArtist_zeroAlbumsRowIsARealArtist() async throws {
        let model500 = Node("Model 500", subtitle: "0 Albums", imageKey: "62ce0", hint: "list", children: [
            .init("Play Artist", hint: "action_list", children: actions()),
            albumRow("Sonic Sunset", subtitle: "[[12|Model 500]]"),
        ])
        let tree = Node("Model 500", children: [
            model500,
            .init("Artists", subtitle: "2 Results", hint: "list", children: [
                model500,
                .init("Model 500 & 3MB", subtitle: "0 Albums", hint: "list", children: [
                    .init("Play Artist", hint: "action_list", children: actions()),
                ]),
            ]),
            .init("Albums", subtitle: "5 Results", hint: "list", children: [albumRow("Sonic Sunset", subtitle: "[[12|Model 500]]")]),
            .init("Composers", subtitle: "2 Results", hint: "list", children: []),
            .init("Tracks", subtitle: "24 Results", hint: "list", children: [trackRow("No UFOs", subtitle: "Model 500")]),
            .init("Works", subtitle: "1 Result", hint: "list", children: []),
        ])
        let (svc, server) = try await harness(["Model 500": tree])
        defer { Task { await server.stop() } }

        do {
            let result = try await svc.searchAndPlay(
                query: "Model 500", zone: zone, action: .addToQueue, multiSessionKey: session,
                match: PlayMatch(kind: .artist))
            XCTAssertEqual(result.matchedItem?.title, "Model 500")
            XCTAssertEqual(result.action, .addToQueue)
        } catch {
            XCTFail("a 0 Albums artist is real, got \(error)")
        }
        let opened = await server.openedTitles
        XCTAssertEqual(opened, ["Artists", "Model 500", "Play Artist", "Queue"])
    }

    /// A single row with another title is not a wrapper.
    func test_matchAlbum_singleRowWithAnotherTitleIsNotAWrapper() async throws {
        let other = albumRow("Somebody's Compilation", subtitle: "[[11|Various Artists]]")
        let page = Node("Music Box", subtitle: "[[3|Mariah Carey]]", hint: "list", children: [other])
        let (svc, server) = try await harness(["Music Box Mariah Carey": results("Music Box Mariah Carey", albums: [page])])
        defer { Task { await server.stop() } }

        do {
            let r = try await svc.searchAndPlay(
                query: "Music Box", zone: zone, multiSessionKey: session,
                match: PlayMatch(kind: .album, artist: "Mariah Carey"))
            XCTFail("played \(String(describing: r.matchedItem))")
        } catch let e as BrowseError {
            XCTAssertEqual(e, .noMatchingItem(kind: .album, artist: "Mariah Carey"))
        }
        let pressed = await pressedAny(server)
        XCTAssertFalse(pressed)
    }

    func test_matchRetriesWithTheQueryAlone() async throws {
        // "Let It Be The Beatles" finds nothing; "Let It Be" finds a cover
        // first, then the Beatles' track.
        let (svc, server) = try await harness(["Let It Be": results("Let It Be", tracks: [
            trackRow("Let It Be", subtitle: "Someone Else"),
            trackRow("Let It Be", subtitle: "The Beatles"),
        ])])
        defer { Task { await server.stop() } }

        let result = try await svc.searchAndPlay(
            query: "Let It Be", zone: zone, multiSessionKey: session,
            match: PlayMatch(kind: .track, artist: "The Beatles"))

        XCTAssertEqual(result.matchedItem?.subtitle, "The Beatles", "the same artist filter on the retry")
        let inputs = await server.requestLog.filter { $0.contains(#""input""#) }
        XCTAssertEqual(inputs.count, 2, "one retry, with the query alone")
        XCTAssertTrue(inputs.last?.contains(#""input":"Let It Be""#) == true)
        let invalid = await server.invalidItemKeys
        XCTAssertEqual(invalid, [])
    }

    func test_matchArtist_requiresExactTitle() async throws {
        let (svc, server) = try await harness(["Queen": results("Queen", artists: [artistRow("Queen (Tribute)")])])
        defer { Task { await server.stop() } }

        do {
            let r = try await svc.searchAndPlay(query: "Queen", zone: zone, multiSessionKey: session,
                                                match: PlayMatch(kind: .artist))
            XCTFail("an artist needs the exact name, played \(String(describing: r.matchedItem))")
        } catch let e as BrowseError {
            XCTAssertEqual(e, .noMatchingItem(kind: .artist, artist: nil))
        }
        let pressed = await pressedAny(server)
        XCTAssertFalse(pressed)
    }

    func test_matchBlankArtistIsNoArtist() async throws {
        let (svc, server) = try await harness(["White Rabbit": whiteRabbit("White Rabbit")])
        defer { Task { await server.stop() } }

        do {
            let result = try await svc.searchAndPlay(
                query: "White Rabbit", zone: zone, multiSessionKey: session,
                match: PlayMatch(kind: .track, artist: "   "))
            XCTAssertEqual(result.matchedItem?.subtitle, "Grace Slick, Jefferson Airplane")
        } catch {
            XCTFail("a blank artist is no artist, got \(error)")
        }
        let first = await server.requestLog.first
        XCTAssertTrue(first?.contains(#""input":"White Rabbit""#) == true, "the query alone, got \(first ?? "nil")")
    }

    func test_matchCandidateWithNothingPlayableThrows() async throws {
        let (svc, server) = try await harness(["White Rabbit Jefferson Airplane": results("White Rabbit Jefferson Airplane", tracks: [
            .init("White Rabbit", subtitle: "Jefferson Airplane", hint: "action_list", children: []),
        ])])
        defer { Task { await server.stop() } }

        do {
            let r = try await svc.searchAndPlay(
                query: "White Rabbit", zone: zone, multiSessionKey: session,
                match: PlayMatch(kind: .track, artist: "Jefferson Airplane"))
            XCTFail("nothing playable, played \(String(describing: r.matchedItem))")
        } catch let e as BrowseError {
            XCTAssertEqual(e, .noMatchingItem(kind: .track, artist: "Jefferson Airplane"))
        }
        let opened = await server.openedTitles
        XCTAssertEqual(opened, ["Tracks", "White Rabbit"], "the candidate was opened, then nothing")
        let pressed = await pressedAny(server)
        XCTAssertFalse(pressed)
    }

    // MARK: - Library-first

    func test_matchTrack_skipsLibraryFirst() async throws {
        // The library has an artist named like the track: without the match,
        // library-first would play that artist.
        let lookup = RecordingLibraryLookup(artist: { $0.lowercased() == "white rabbit" ? "White Rabbit" : nil })
        let (svc, server) = try await harness([
            "White Rabbit": whiteRabbit("White Rabbit"),
            "White Rabbit Jefferson Airplane": whiteRabbit("White Rabbit Jefferson Airplane"),
        ], library: lookup)
        defer { Task { await server.stop() } }

        let result = try await svc.searchAndPlay(
            query: "White Rabbit", zone: zone, multiSessionKey: session,
            match: PlayMatch(kind: .track, artist: "Jefferson Airplane"))

        XCTAssertEqual(result.matchedItem?.subtitle, "Grace Slick, Jefferson Airplane")
        XCTAssertEqual(lookup.calls, [], "a track match never consults the library")
    }

    func test_matchArtist_usesLibraryFirst() async throws {
        // The library spells the artist "Björk"; the query and Roon's search
        // input are "Bjork". Only the library's spelling finds the row.
        let lookup = RecordingLibraryLookup(artist: { $0.lowercased() == "bjork" ? "Björk" : nil })
        let tree = results("Bjork", artists: [artistRow("Bjork Tribute Band"), artistRow("Björk")])
        let (svc, server) = try await harness(["Bjork": tree], library: lookup)
        defer { Task { await server.stop() } }

        let result = try await svc.searchAndPlay(
            query: "Bjork", zone: zone, multiSessionKey: session,
            match: PlayMatch(kind: .artist))

        XCTAssertEqual(result.matchedItem?.title, "Björk")
        XCTAssertEqual(lookup.calls, ["artist:Bjork"], "an artist match looks up only the artist")
        let opened = await server.openedTitles
        XCTAssertEqual(opened, ["Artists", "Björk", "Play Artist", "Play Now"])
    }

    // MARK: - Requests

    func test_matchSearchInputIncludesArtist() async throws {
        let (svc, server) = try await harness([
            "White Rabbit": whiteRabbit("White Rabbit"),
            "White Rabbit Jefferson Airplane": whiteRabbit("White Rabbit Jefferson Airplane"),
        ])
        defer { Task { await server.stop() } }

        _ = try await svc.searchAndPlay(
            query: "White Rabbit", zone: zone, multiSessionKey: session,
            match: PlayMatch(kind: .track, artist: "Jefferson Airplane"))
        let trackLog = await server.requestLog
        XCTAssertTrue(trackLog.first?.contains(#""input":"White Rabbit Jefferson Airplane""#) == true,
                      "track/album: query then artist, got \(trackLog.first ?? "nil")")
        XCTAssertFalse(trackLog.contains { $0.contains(#""input":"White Rabbit""#) }, "one search only")

        let (svc2, server2) = try await harness(["White Rabbit": whiteRabbit("White Rabbit")])
        defer { Task { await server2.stop() } }
        _ = try await svc2.searchAndPlay(
            query: "White Rabbit", zone: zone, multiSessionKey: session,
            match: PlayMatch(kind: .artist, artist: "Jefferson Airplane"))
        let artistLog = await server2.requestLog
        XCTAssertTrue(artistLog.first?.contains(#""input":"White Rabbit""#) == true,
                      "artist: the query alone, got \(artistLog.first ?? "nil")")
    }

    /// The request log of a 0.3.0 `searchAndPlay` (no match) on a Big Thief
    /// search, with and without a library hit, recorded before `match`
    /// existed. A nil match must send exactly these requests.
    func test_noMatch_requestSequenceUnchanged() async throws {
        let tree: [String: Node] = ["Big Thief": .init("Big Thief", children: [
            trackRow("Big Thief", subtitle: "Track by Someone Else"),
            .init("Artists", subtitle: "2 Results", hint: "list", children: [
                .init("Big Thief Tribute Band", subtitle: "Big Thief covers", hint: "list", children: [
                    .init("Play Artist", hint: "action_list", children: actions()),
                ]),
                artistRow("Big Thief"),
            ]),
            .init("Albums", subtitle: "1 Results", hint: "list", children: [
                albumRow("Two Hands", subtitle: "Big Thief"),
            ]),
        ])]

        let (plain, plainServer) = try await harness(tree)
        defer { Task { await plainServer.stop() } }
        _ = try await plain.searchAndPlay(query: "Big Thief", zone: zone, multiSessionKey: session, match: nil)
        let plainLog = await plainServer.requestLog
        XCTAssertEqual(plainLog, Self.goldenPlain)

        let (lib, libServer) = try await harness(tree, library: StubLibraryLookup(artists: ["Big Thief"]))
        defer { Task { await libServer.stop() } }
        _ = try await lib.searchAndPlay(query: "Big Thief", zone: zone, multiSessionKey: session, match: nil)
        let libLog = await libServer.requestLog
        XCTAssertEqual(libLog, Self.goldenLibrary)
    }

    private static let goldenPlain: [String] = [
        #"browse {"hierarchy":"search","input":"Big Thief","multi_session_key":"test-session","pop_all":true}"#,
        #"load {"count":100,"hierarchy":"search","multi_session_key":"test-session","offset":0}"#,
        #"browse {"hierarchy":"search","item_key":"2:0","multi_session_key":"test-session"}"#,
        #"load {"count":100,"hierarchy":"search","multi_session_key":"test-session","offset":0}"#,
        #"browse {"hierarchy":"search","item_key":"3:0","multi_session_key":"test-session","zone_or_output_id":"z1","zone_or_output_ids":["z1"]}"#,
    ]

    private static let goldenLibrary: [String] = [
        #"browse {"hierarchy":"search","input":"Big Thief","multi_session_key":"test-session","pop_all":true}"#,
        #"load {"count":100,"hierarchy":"search","multi_session_key":"test-session","offset":0}"#,
        #"browse {"hierarchy":"search","item_key":"2:1","multi_session_key":"test-session"}"#,
        #"load {"count":100,"hierarchy":"search","multi_session_key":"test-session","offset":0}"#,
        #"browse {"hierarchy":"search","item_key":"3:1","multi_session_key":"test-session"}"#,
        #"load {"count":100,"hierarchy":"search","multi_session_key":"test-session","offset":0}"#,
        #"browse {"hierarchy":"search","item_key":"4:0","multi_session_key":"test-session","zone_or_output_id":"z1","zone_or_output_ids":["z1"]}"#,
        #"load {"count":100,"hierarchy":"search","multi_session_key":"test-session","offset":0}"#,
        #"browse {"hierarchy":"search","item_key":"5:0","multi_session_key":"test-session","zone_or_output_id":"z1","zone_or_output_ids":["z1"]}"#,
    ]
}
