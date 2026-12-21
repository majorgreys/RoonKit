import Foundation
@testable import RoonKit

/// Thrown instead of sending anything when the capture is asked to open an
/// item that would press a Roon action.
enum CaptureRefusal: Error, Equatable {
    case actionItem(title: String)
}

/// One browse request and what Roon answered, with the request body already
/// redacted (zone and session replaced by placeholders).
struct CapturedExchange {
    let request: Data
    let browse: BrowseResponse?
    let load: BrowseLoadResponse
}

/// Browses and loads, and records every exchange. It is read-only by
/// construction: `open` refuses any item whose hint is `action` before a
/// request is built, and a zone id is attached only to opening an
/// `action_list` item (to list that zone's actions), never to a load.
actor ReadOnlyBrowseRecorder {
    private let service: BrowseService
    private let session: String
    private let zone: ZoneID?
    private(set) var exchanges: [CapturedExchange] = []

    init(service: BrowseService, session: String, zone: ZoneID?) {
        self.service = service
        self.session = session
        self.zone = zone
    }

    /// Starts a fresh search (`pop_all`) and loads its top level.
    func search(_ text: String) async throws -> BrowseLoadResponse {
        try await perform(BrowseRequest(
            hierarchy: "search", input: text, popAll: true, multiSessionKey: session))
    }

    /// Opens a list or action list and loads what it shows. Throws
    /// `CaptureRefusal.actionItem` without sending anything for an `action`.
    func open(_ item: BrowseItem) async throws -> BrowseLoadResponse {
        if item.hint == .action { throw CaptureRefusal.actionItem(title: item.title) }
        let zoneIds: [String]? = (item.hint == .actionList) ? zone.map { [$0.rawValue] } : nil
        return try await perform(BrowseRequest(
            hierarchy: "search", itemKey: item.itemKey, zoneOrOutputIds: zoneIds, multiSessionKey: session))
    }

    private func perform(_ request: BrowseRequest) async throws -> BrowseLoadResponse {
        let response = try await service.browse(request)
        var items: [BrowseItem] = []
        var list: BrowseList?
        if response.action == "list" {
            var offset = 0
            while true {
                let page = try await service.load(
                    offset: offset, count: 100, hierarchy: "search", multiSessionKey: session)
                if offset == 0 { list = page.list }
                items += page.items
                if page.items.count < 100 { break }
                offset += page.items.count
            }
        }
        let merged = BrowseLoadResponse(items: items, offset: 0, list: list)
        exchanges.append(CapturedExchange(request: try redacted(request), browse: response, load: merged))
        return merged
    }

    private func redacted(_ request: BrowseRequest) throws -> Data {
        var body = request.bodyJSON()
        if body["multi_session_key"] != nil { body["multi_session_key"] = "<session>" }
        if body["zone_or_output_id"] != nil { body["zone_or_output_id"] = "<zone>" }
        if let ids = body["zone_or_output_ids"] as? [String] { body["zone_or_output_ids"] = ids.map { _ in "<zone>" } }
        return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }
}
