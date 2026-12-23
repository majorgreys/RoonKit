import Foundation
@testable import RoonKit

/// A stateful Roon browse service over `MockMOOSocket`, so a walk (or any
/// browse sequence) of any shape can run against a tree instead of a fixed
/// script.
///
/// It models what matters about Roon's item keys:
/// - every list that becomes current (a drill, a pop, `pop_all`) gets a fresh
///   level id from a counter that only grows, and its items are keyed
///   `"<levelId>:<index>"`;
/// - a `browse` with an `item_key` that isn't in the current list answers
///   `COMPLETE InvalidItemKey`, and is counted in `invalidItemKeys`;
/// - `load` honours `offset`/`count` on the current list;
/// - `pop_levels` and `pop_all` move up the stack (never above the root).
///
/// Each (hierarchy, `multi_session_key`) pair has its own stack, as on
/// Roon. `search` with an `input` opens `searchRoots[input]`, matched
/// ignoring case (an empty list when absent).
actor FakeBrowseServer {
    struct Node: Sendable {
        var title: String
        var subtitle: String?
        var imageKey: String?
        /// Hint reported on the item. Defaults to `list` for nodes with
        /// children and `action_list` for leaves (as Roon's track rows are).
        var hint: String?
        var children: [Node]?

        init(_ title: String, subtitle: String? = nil, imageKey: String? = nil,
             hint: String? = nil, children: [Node]? = nil) {
            self.title = title
            self.subtitle = subtitle
            self.imageKey = imageKey
            self.hint = hint
            self.children = children
        }

        var effectiveHint: String { hint ?? (children == nil ? "action_list" : "list") }
    }

    private struct Frame {
        let node: Node
        let levelId: Int
    }

    private let socket: MockMOOSocket
    private var browseRoot: Node
    private var searchRoots: [String: Node]
    private var stacks: [String: [Frame]] = [:]
    private var levelCounter = 0
    private var runner: Task<Void, Never>?

    /// Titles whose drill opens this node instead of the item's own list.
    private var misroutes: [String: Node] = [:]
    /// Every key handed out in a `load` reply.
    private var issuedKeys: Set<String> = []
    /// Titles whose drill answers `COMPLETE <failStatus>` instead of opening.
    private var failingDrills: Set<String> = []
    private let failStatus = "UnexpectedError"
    /// Close the socket instead of answering the Nth browse/load request (1-based).
    private var closeAtRequest: Int?
    /// Stop answering from the Nth browse/load request on (1-based), leaving the caller waiting.
    private var holdAtRequest: Int?
    private var stepsBackAfterPress = false

    private(set) var invalidItemKeys: [String] = []
    /// `item_key`s sent that no earlier `load` reply handed out.
    private(set) var unissuedItemKeys: [String] = []
    /// Titles of the items opened or pressed by `item_key`, in order.
    private(set) var openedTitles: [String] = []
    private var requests: [(path: String, body: [String: Any])] = []

    init(socket: MockMOOSocket, browse: Node, searchRoots: [String: Node] = [:]) {
        self.socket = socket
        self.browseRoot = browse
        self.searchRoots = searchRoots
    }

    func failDrill(of title: String) { failingDrills.insert(title) }
    /// Pressing an action (a leaf) with a zone steps back a level and answers
    /// `list`, as Roon does after Queue / Add Next on a track.
    func stepBackAfterActionPress() { stepsBackAfterPress = true }
    /// The drill of `title` opens `node` instead (Roon opened the wrong list).
    func misroute(drillOf title: String, to node: Node) { misroutes[title] = node }
    func closeSocket(atRequest n: Int) { closeAtRequest = n }
    func hold(atRequest n: Int) { holdAtRequest = n }
    var requestCount: Int { requests.count }
    /// The `multi_session_key` of every request, in order (nil when absent).
    var sessionKeys: [String?] { requests.map { $0.body["multi_session_key"] as? String } }
    /// The `item_key` of every `browse` request that carried one, in order.
    var sentItemKeys: [String] {
        requests.compactMap { $0.path.hasSuffix("/browse") ? $0.body["item_key"] as? String : nil }
    }
    /// Every request as "<method> <body as sorted JSON>", for comparing sequences.
    var requestLog: [String] {
        requests.map { r in
            let method = r.path.split(separator: "/").last.map(String.init) ?? r.path
            let json = (try? JSONSerialization.data(withJSONObject: r.body, options: [.sortedKeys]))
                .flatMap { String(data: $0, encoding: .utf8) } ?? "?"
            return "\(method) \(json)"
        }
    }

    func start() {
        runner = Task { [weak self] in await self?.serve() }
    }

    func stop() {
        runner?.cancel()
        runner = nil
    }

    // MARK: - Serving

    private func serve() async {
        var seen = 0
        while !Task.isCancelled {
            let sent = await socket.allSent()
            if seen < sent.count {
                for frame in sent[seen...] {
                    await handle(frame)
                }
                seen = sent.count
            } else {
                try? await Task.sleep(nanoseconds: 200_000)
            }
        }
    }

    private func handle(_ frame: Data) async {
        guard let msg = try? MOOMessage.parse(frame), msg.verb == .request,
              let id = msg.requestId else { return }
        let browsePath = "\(RoonService.browse)/browse"
        let loadPath = "\(RoonService.browse)/load"
        guard msg.path == browsePath || msg.path == loadPath else { return }
        let body = (try? JSONSerialization.jsonObject(with: msg.body)) as? [String: Any] ?? [:]
        requests.append((msg.path, body))
        let n = requests.count
        if let h = holdAtRequest, n >= h { return }
        if let c = closeAtRequest, n >= c {
            await socket.close()
            return
        }
        let (status, reply) = msg.path == browsePath ? doBrowse(body) : doLoad(body)
        await respond(id: id, status: status, body: reply)
    }

    private func respond(id: Int, status: String, body: [String: Any]?) async {
        let data = body.flatMap { try? JSONSerialization.data(withJSONObject: $0) } ?? Data()
        let reply = MOOMessage(verb: .complete, path: status, requestId: id,
                               contentType: body == nil ? nil : "application/json", body: data)
        await socket.deliver(reply.encode())
    }

    // MARK: - Browse model

    private func nextLevelId() -> Int {
        levelCounter += 1
        return levelCounter
    }

    private func stackKey(_ body: [String: Any]) -> String {
        "\(body["hierarchy"] as? String ?? "browse")|\(body["multi_session_key"] as? String ?? "")"
    }

    private func stack(_ hierarchy: String, _ key: String) -> [Frame] {
        if let s = stacks[key] { return s }
        let root = hierarchy == "search" ? Node("Search", children: []) : browseRoot
        return [Frame(node: root, levelId: nextLevelId())]
    }

    /// Re-keys the top frame: the list that just became current gets a new level id.
    private func rekeyTop(_ s: inout [Frame]) {
        let top = s.removeLast()
        s.append(Frame(node: top.node, levelId: nextLevelId()))
    }

    private func listJSON(_ s: [Frame]) -> [String: Any] {
        let top = s[s.count - 1]
        var d: [String: Any] = [
            "title": top.node.title,
            "count": top.node.children?.count ?? 0,
            "level": s.count - 1,
        ]
        if let sub = top.node.subtitle { d["subtitle"] = sub }
        if let img = top.node.imageKey { d["image_key"] = img }
        return d
    }

    private func doBrowse(_ body: [String: Any]) -> (String, [String: Any]?) {
        let hierarchy = body["hierarchy"] as? String ?? "browse"
        let sk = stackKey(body)
        var s = stack(hierarchy, sk)
        defer { stacks[sk] = s }

        if body["pop_all"] as? Bool == true {
            if hierarchy == "search", let input = body["input"] as? String {
                // Roon's search ignores case.
                let root = searchRoots.first { $0.key.lowercased() == input.lowercased() }?.value
                    ?? Node(input, children: [])
                s = [Frame(node: root, levelId: nextLevelId())]
            } else {
                s = [Frame(node: s[0].node, levelId: nextLevelId())]
            }
            return ("Success", ["action": "list", "list": listJSON(s)])
        }
        if let n = body["pop_levels"] as? Int {
            s.removeLast(min(n, s.count - 1))
            rekeyTop(&s)
            return ("Success", ["action": "list", "list": listJSON(s)])
        }
        if body["pop"] as? Bool == true {
            if s.count > 1 { s.removeLast() }
            rekeyTop(&s)
            return ("Success", ["action": "list", "list": listJSON(s)])
        }
        if let key = body["item_key"] as? String {
            if !issuedKeys.contains(key) { unissuedItemKeys.append(key) }
            let top = s[s.count - 1]
            let parts = key.split(separator: ":")
            guard parts.count == 2, Int(parts[0]) == top.levelId,
                  let index = Int(parts[1]), let children = top.node.children,
                  index >= 0, index < children.count else {
                invalidItemKeys.append(key)
                return ("InvalidItemKey", nil)
            }
            let child = children[index]
            openedTitles.append(child.title)
            if failingDrills.contains(child.title) { return (failStatus, nil) }
            guard child.children != nil else {
                if stepsBackAfterPress, body["zone_or_output_id"] != nil, s.count > 1 {
                    s.removeLast()
                    rekeyTop(&s)
                    return ("Success", ["action": "list", "list": listJSON(s)])
                }
                return ("Success", ["action": "none"])
            }
            s.append(Frame(node: misroutes[child.title] ?? child, levelId: nextLevelId()))
            return ("Success", ["action": "list", "list": listJSON(s)])
        }
        // A bare browse re-reports the current list.
        return ("Success", ["action": "list", "list": listJSON(s)])
    }

    private func doLoad(_ body: [String: Any]) -> (String, [String: Any]?) {
        let hierarchy = body["hierarchy"] as? String ?? "browse"
        let sk = stackKey(body)
        let s = stack(hierarchy, sk)
        stacks[sk] = s
        let top = s[s.count - 1]
        let children = top.node.children ?? []
        let offset = max(0, body["offset"] as? Int ?? 0)
        let count = max(0, body["count"] as? Int ?? 100)
        let end = min(children.count, offset + count)
        var items: [[String: Any]] = []
        if offset < end {
            for i in offset..<end {
                let c = children[i]
                var d: [String: Any] = [
                    "title": c.title,
                    "item_key": "\(top.levelId):\(i)",
                    "hint": c.effectiveHint,
                ]
                if let sub = c.subtitle { d["subtitle"] = sub }
                if let img = c.imageKey { d["image_key"] = img }
                issuedKeys.insert("\(top.levelId):\(i)")
                items.append(d)
            }
        }
        return ("Success", ["items": items, "offset": offset, "list": listJSON(s)])
    }
}

extension FakeBrowseServer.Node {
    /// Browse root → Library → Artists → `artists`, the shape Roon's
    /// `browse` hierarchy has.
    static func library(artists: [FakeBrowseServer.Node]) -> FakeBrowseServer.Node {
        .init("Explore", children: [
            .init("Library", children: [
                .init("Search"),
                .init("Artists", children: artists),
                .init("Albums", children: []),
            ]),
            .init("Settings", children: []),
        ])
    }

    /// An artist page as Roon shows it: a "Play Artist" row, then the albums.
    static func artist(_ name: String, albums: [FakeBrowseServer.Node]) -> FakeBrowseServer.Node {
        .init(name, imageKey: "img-\(name)", children:
            [.init("Play Artist", hint: "action_list", children: [])] + albums)
    }

    /// An album page as Roon shows it: a "Play Album" row, then numbered
    /// `action_list` track rows.
    static func album(_ title: String, artist: String, subtitle: String? = nil, tracks: [String]) -> FakeBrowseServer.Node {
        .init(title, subtitle: subtitle ?? artist, imageKey: "img-\(title)", children:
            [.init("Play Album", hint: "action_list", children: [])]
            + tracks.enumerated().map { .init("\($0.offset + 1). \($0.element)", subtitle: artist) })
    }
}
