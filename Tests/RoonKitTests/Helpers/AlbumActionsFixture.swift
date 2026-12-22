import Foundation
@testable import RoonKit

/// `Fixtures/album_track_actions_live.json`: an album page and each track's
/// action list, captured read-only from a real Core. Builds the scripted
/// replies a `BrowseService` lookup and per-track action list would get.
struct AlbumActionsFixture: Decodable {
    struct Album: Decodable {
        let title: String
        let artist: String?
        let imageKey: String?
    }

    struct TrackActionList: Decodable {
        let position: Int
        let browse: BrowseResponse?
        let load: BrowseLoadResponse
    }

    let captured: String
    let roonVersion: String?
    let album: Album
    let zoneState: String
    let searchTopLoad: BrowseLoadResponse
    let albumsCategoryLoad: BrowseLoadResponse
    let albumPageBrowse: BrowseResponse?
    let albumPageLoad: BrowseLoadResponse
    let albumPageReopenedLoad: BrowseLoadResponse
    let trackActionLists: [TrackActionList]

    static let browsePath = "com.roonlabs.browse:1/browse"
    static let loadPath = "com.roonlabs.browse:1/load"

    static func load() throws -> AlbumActionsFixture {
        guard let url = Bundle.module.url(
            forResource: "album_track_actions_live", withExtension: "json", subdirectory: "Fixtures"
        ) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try RoonJSON.decoder.decode(AlbumActionsFixture.self, from: Data(contentsOf: url))
    }

    /// Stripped track titles in album order (no "Play Album", no headers).
    var trackTitles: [String] {
        albumPageLoad.items
            .filter { $0.hint != .header && $0.title.lowercased() != "play album" }
            .map { BrowseService.stripTrackNumber($0.title) }
    }

    /// Item key of the first `action` item in that track's list whose title,
    /// lowercased, is one of `labels`.
    func actionKey(position: Int, labels: [String]) -> String? {
        guard let list = trackActionLists.first(where: { $0.position == position }) else { return nil }
        return list.load.items.first { $0.hint == .action && labels.contains($0.title.lowercased()) }?.itemKey
    }

    /// search browse, top load, Albums browse, Albums load, album browse,
    /// album page load. `albumPage` replaces the captured page load.
    func lookupSteps(albumPage: BrowseLoadResponse? = nil) -> [MOOScriptStep] {
        let listReply = Self.listBrowse(title: "Search", level: 0, count: searchTopLoad.list?.count ?? searchTopLoad.items.count)
        let albumsReply = Self.listBrowse(title: "Albums", level: 1, count: albumsCategoryLoad.items.count)
        let albumReply = albumPageBrowse.map(Self.encode)
            ?? Self.listBrowse(title: album.title, level: 3, count: albumPageLoad.items.count)
        return [
            .reply(path: Self.browsePath, with: listReply),
            .reply(path: Self.loadPath, with: Self.encode(searchTopLoad)),
            .reply(path: Self.browsePath, with: albumsReply),
            .reply(path: Self.loadPath, with: Self.encode(albumsCategoryLoad)),
            .reply(path: Self.browsePath, with: albumReply),
            .reply(path: Self.loadPath, with: Self.encode(albumPage ?? albumPageLoad)),
        ]
    }

    /// Opening that track's action list: its browse reply, then its load.
    func trackActionSteps(position: Int) -> [MOOScriptStep] {
        guard let list = trackActionLists.first(where: { $0.position == position }) else { return [] }
        let browse = list.browse.map(Self.encode)
            ?? Self.listBrowse(title: "Track \(position)", level: 4, count: list.load.items.count)
        return [
            .reply(path: Self.browsePath, with: browse),
            .reply(path: Self.loadPath, with: Self.encode(list.load)),
        ]
    }

    /// The reply to pressing an action.
    static func pressStep(_ reply: String = #"{"action":"none"}"#) -> MOOScriptStep {
        .reply(path: browsePath, with: Data(reply.utf8))
    }

    private static func encode<T: Encodable>(_ value: T) -> Data {
        do {
            return try RoonJSON.encoder.encode(value)
        } catch {
            preconditionFailure("fixture encode failed: \(error)")
        }
    }

    private static func listBrowse(title: String, level: Int, count: Int) -> Data {
        Data(#"{"action":"list","list":{"title":"\#(title)","level":\#(level),"count":\#(count)}}"#.utf8)
    }
}
