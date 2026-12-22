import XCTest
@testable import RoonKit

final class BrowseQueueAlbumTracksTests: XCTestCase {
    func test_fixture_everyTrackHasBothLabels() throws {
        let fixture = try AlbumActionsFixture.load()
        XCTAssertFalse(fixture.trackActionLists.isEmpty)
        XCTAssertEqual(fixture.trackTitles.count, fixture.trackActionLists.count)
        for list in fixture.trackActionLists {
            XCTAssertNotNil(
                fixture.actionKey(position: list.position, labels: AlbumQueueLabels.append),
                "track \(list.position) has no append action")
            XCTAssertNotNil(
                fixture.actionKey(position: list.position, labels: AlbumQueueLabels.addNext),
                "track \(list.position) has no add-next action")
        }
        XCTAssertEqual(fixture.lookupSteps().count, 6)
        XCTAssertEqual(fixture.trackActionSteps(position: 1).count, 2)
    }

    // MARK: - Helpers

    private let browsePath = AlbumActionsFixture.browsePath
    private let loadPath = AlbumActionsFixture.loadPath
    private let zone = ZoneID(rawValue: "z1")

    private let nothingFollows: @Sendable () async throws -> ZoneQueueState = {
        ZoneQueueState(currentQueueItemId: 1, hasItemsAfterCurrent: false)
    }

    private func makeService() async throws -> (BrowseService, MOOScripter) {
        let mock = MockMOOSocket()
        let transport = MOOTransport(socket: mock)
        try await transport.connect()
        return (BrowseService(transport: transport), MOOScripter(socket: mock))
    }

    /// Bodies of every browse request, in send order.
    private func browseBodies(_ s: MOOScripter) throws -> [[String: Any]] {
        try s.observedRequests.filter { $0.path == browsePath }.map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: $0.body) as? [String: Any])
        }
    }

    /// Browse bodies that carry a zone (track-row opens and presses).
    private func zoneBodies(_ s: MOOScripter) throws -> [[String: Any]] {
        try browseBodies(s).filter { $0["zone_or_output_ids"] != nil }
    }

    /// Every `action` item key in the fixture's track action lists.
    private func allActionKeys(_ f: AlbumActionsFixture) -> Set<String> {
        Set(f.trackActionLists.flatMap { $0.load.items.filter { $0.hint == .action }.compactMap(\.itemKey) })
    }

    /// Browse bodies whose item key is an action (the presses), in send order.
    private func pressBodies(_ f: AlbumActionsFixture, _ s: MOOScripter) throws -> [[String: Any]] {
        let keys = allActionKeys(f)
        return try browseBodies(s).filter { ($0["item_key"] as? String).map(keys.contains) ?? false }
    }

    private func track(_ f: AlbumActionsFixture, _ position: Int) -> AlbumTrack {
        AlbumTrack(position: position, title: f.trackTitles[position - 1])
    }

    /// Steps for queueing `positions` in that order: the first track uses the
    /// captured page, later ones the re-opened page.
    private func queueSteps(
        _ f: AlbumActionsFixture, _ positions: [Int],
        reopened: BrowseLoadResponse? = nil,
        press: (Int) -> String = { _ in #"{"action":"none"}"# }
    ) -> [MOOScriptStep] {
        var steps: [MOOScriptStep] = []
        for (i, p) in positions.enumerated() {
            steps += f.lookupSteps(albumPage: i == 0 ? nil : (reopened ?? f.albumPageReopenedLoad))
            steps += f.trackActionSteps(position: p)
            steps.append(AlbumActionsFixture.pressStep(press(p)))
        }
        return steps
    }

    /// Runs `queueAlbumTracks` against `steps`, which must be consumed exactly.
    private func run(
        _ f: AlbumActionsFixture, from: Int, steps: [MOOScriptStep],
        mode: AlbumQueueMode = .appendInOrder,
        queueState: (@Sendable () async throws -> ZoneQueueState)? = nil,
        file: StaticString = #filePath, line: UInt = #line
    ) async throws -> (Result<AlbumQueueResult, Error>, MOOScripter) {
        let (svc, scripter) = try await makeService()
        let state = queueState ?? nothingFollows
        async let script: Void = scripter.run(steps)
        let outcome: Result<AlbumQueueResult, Error>
        do {
            outcome = .success(try await svc.queueAlbumTracks(
                title: f.album.title, artist: f.album.artist,
                imageKey: f.album.imageKey.map(ImageKey.init(rawValue:)),
                from: from, zone: zone, mode: mode, queueState: state))
        } catch {
            outcome = .failure(error)
        }
        do { try await script } catch { XCTFail("script not consumed: \(error)", file: file, line: line) }
        return (outcome, scripter)
    }

    private func queueError(_ r: Result<AlbumQueueResult, Error>) -> AlbumQueueError? {
        if case .failure(let e) = r { return e as? AlbumQueueError }
        return nil
    }

    // MARK: - Append in order

    func test_queue_append_fromTwo_pressesAppendForTracksTwoToEnd_inOrder() async throws {
        let f = try AlbumActionsFixture.load()
        let n = f.trackTitles.count
        let (outcome, scripter) = try await run(f, from: 2, steps: queueSteps(f, Array(2...n)))
        let result = try outcome.get()
        XCTAssertEqual(result.queued.map(\.position), Array(2...n))
        XCTAssertEqual(result.queued, (2...n).map { track(f, $0) })
        XCTAssertEqual(result.mode, .appendInOrder)
        XCTAssertEqual(result.album, f.album.title)
        let presses = try pressBodies(f, scripter)
        XCTAssertEqual(
            presses.compactMap { $0["item_key"] as? String },
            try (2...n).map { try XCTUnwrap(f.actionKey(position: $0, labels: AlbumQueueLabels.append)) })
        for body in presses {
            XCTAssertEqual(body["zone_or_output_ids"] as? [String], ["z1"])
        }
    }

    func test_queue_reopensAlbumBetweenTracks() async throws {
        let f = try AlbumActionsFixture.load()
        let n = f.trackTitles.count
        let (outcome, scripter) = try await run(f, from: 2, steps: queueSteps(f, Array(2...n)))
        _ = try outcome.get()
        XCTAssertEqual(try browseBodies(scripter).filter { $0["input"] != nil }.count, n - 1)
    }

    func test_queue_neverPressesOtherActions() async throws {
        let f = try AlbumActionsFixture.load()
        let n = f.trackTitles.count
        let (outcome, scripter) = try await run(f, from: 1, steps: queueSteps(f, Array(1...n)))
        _ = try outcome.get()
        let allowed = Set((1...n).compactMap { f.actionKey(position: $0, labels: AlbumQueueLabels.append) })
        let presses = try pressBodies(f, scripter)
        XCTAssertEqual(presses.count, n)
        for body in presses {
            let key = body["item_key"] as? String ?? ""
            XCTAssertTrue(allowed.contains(key), "pressed non-append action \(key)")
        }
    }

    func test_queue_startOutOfRange_throwsWithoutPressing() async throws {
        let f = try AlbumActionsFixture.load()
        let n = f.trackTitles.count
        for from in [0, n + 1] {
            let (outcome, scripter) = try await run(f, from: from, steps: f.lookupSteps())
            XCTAssertEqual(queueError(outcome), .startOutOfRange(from: from, trackCount: n))
            XCTAssertTrue(try zoneBodies(scripter).isEmpty)
        }
    }

    func test_queue_albumNotFound() async throws {
        let f = try AlbumActionsFixture.load()
        let steps: [MOOScriptStep] = [
            .reply(path: browsePath, with: Data(#"{"action":"list","list":{"title":"Search","level":0,"count":1}}"#.utf8)),
            .reply(path: loadPath, with: Data(#"{"items":[{"title":"Artists","item_key":"1:0","hint":"list","subtitle":"3 Results"}],"offset":0,"list":{"title":"Search","count":1,"level":0}}"#.utf8)),
        ]
        let (outcome, scripter) = try await run(f, from: 1, steps: steps)
        XCTAssertEqual(queueError(outcome), .albumNotFound)
        XCTAssertTrue(try zoneBodies(scripter).isEmpty)
    }

    func test_queue_albumPageChanged_stopsBeforePressing() async throws {
        let f = try AlbumActionsFixture.load()
        let reopened = f.albumPageReopenedLoad
        let changedItems = reopened.items.map { item in
            BrowseService.stripTrackNumber(item.title) == f.trackTitles[2]
                ? BrowseItem(title: "3. Something Else", subtitle: item.subtitle, imageKey: item.imageKey,
                             itemKey: item.itemKey, hint: item.hint)
                : item
        }
        let changed = BrowseLoadResponse(items: changedItems, offset: reopened.offset, list: reopened.list)
        let steps = f.lookupSteps() + f.trackActionSteps(position: 1) + [AlbumActionsFixture.pressStep()]
            + f.lookupSteps(albumPage: changed)
        let (outcome, scripter) = try await run(f, from: 1, steps: steps)
        XCTAssertEqual(queueError(outcome), .albumPageChanged(queued: [track(f, 1)]))
        XCTAssertEqual(try pressBodies(f, scripter).count, 1)
    }

    func test_queue_actionMissing_midRun_reportsQueued() async throws {
        let f = try AlbumActionsFixture.load()
        let list = try XCTUnwrap(f.trackActionLists.first { $0.position == 2 })
        let kept = list.load.items.filter { !AlbumQueueLabels.append.contains($0.title.lowercased()) }
        let trimmed = BrowseLoadResponse(items: kept, offset: 0, list: list.load.list)
        let steps = f.lookupSteps() + f.trackActionSteps(position: 1) + [AlbumActionsFixture.pressStep()]
            + f.lookupSteps(albumPage: f.albumPageReopenedLoad)
            + [
                .reply(path: browsePath, with: try RoonJSON.encoder.encode(try XCTUnwrap(list.browse))),
                .reply(path: loadPath, with: try RoonJSON.encoder.encode(trimmed)),
            ]
        let (outcome, scripter) = try await run(f, from: 1, steps: steps)
        XCTAssertEqual(queueError(outcome), .actionNotFound(
            track: track(f, 2), wanted: AlbumQueueLabels.append,
            available: kept.map(\.title), queued: [track(f, 1)]))
        XCTAssertEqual(try pressBodies(f, scripter).count, 1)
    }

    func test_queue_pressRejected_reportsQueued() async throws {
        let f = try AlbumActionsFixture.load()
        let rejected = #"{"action":"message","message":"InvalidItemKey","is_error":true}"#
        let steps = queueSteps(f, [1, 2]) { $0 == 2 ? rejected : #"{"action":"none"}"# }
        let (outcome, scripter) = try await run(f, from: 1, steps: steps)
        XCTAssertEqual(queueError(outcome), .actionRejected(
            track: track(f, 2), message: "InvalidItemKey", queued: [track(f, 1)]))
        XCTAssertEqual(queueError(outcome)?.queued, [track(f, 1)])
        XCTAssertEqual(try pressBodies(f, scripter).count, 2)
    }

    func test_queue_pressListReply_isRejected_notQueued() async throws {
        let f = try AlbumActionsFixture.load()
        let list = #"{"action":"list","list":{"title":"Queue","count":2,"level":3}}"#
        let steps = queueSteps(f, [1, 2]) { $0 == 2 ? list : #"{"action":"none"}"# }
        let (outcome, scripter) = try await run(f, from: 1, steps: steps)
        XCTAssertEqual(queueError(outcome), .actionRejected(
            track: track(f, 2), message: nil, queued: [track(f, 1)]))
        XCTAssertEqual(queueError(outcome)?.queued, [track(f, 1)])
        XCTAssertEqual(try pressBodies(f, scripter).count, 2)
    }

    func test_queue_pressNonErrorMessage_countsAsQueued() async throws {
        let f = try AlbumActionsFixture.load()
        let n = f.trackTitles.count
        let steps = queueSteps(f, Array(1...n)) { _ in #"{"action":"message","message":"Added to queue"}"# }
        let (outcome, _) = try await run(f, from: 1, steps: steps)
        XCTAssertEqual(try outcome.get().queued, (1...n).map { track(f, $0) })
    }

    // MARK: - Unsafe rows and failures

    /// `page` with the row for `position` replaced by `transform(row)`.
    private func page(_ page: BrowseLoadResponse, position: Int, _ transform: (BrowseItem) -> BrowseItem) -> BrowseLoadResponse {
        var rowIndex = 0
        let items = page.items.map { item -> BrowseItem in
            guard item.hint != .header, item.title.lowercased() != "play album" else { return item }
            rowIndex += 1
            return rowIndex == position ? transform(item) : item
        }
        return BrowseLoadResponse(items: items, offset: page.offset, list: page.list)
    }

    private func withHint(_ hint: BrowseHint?) -> (BrowseItem) -> BrowseItem {
        { BrowseItem(title: $0.title, subtitle: $0.subtitle, imageKey: $0.imageKey, itemKey: $0.itemKey, hint: hint) }
    }

    private let failed = Data(#"{"message":"boom"}"#.utf8)

    func test_queue_targetRowIsAction_neverOpensItWithZone() async throws {
        let f = try AlbumActionsFixture.load()
        let actionRow = page(f.albumPageLoad, position: 1, withHint(.action))
        let (outcome, scripter) = try await run(f, from: 1, steps: f.lookupSteps(albumPage: actionRow))
        XCTAssertEqual(queueError(outcome), .actionNotFound(
            track: track(f, 1), wanted: AlbumQueueLabels.append, available: [], queued: []))
        XCTAssertTrue(try zoneBodies(scripter).isEmpty)
    }

    func test_queue_laterRowIsAction_stopsWithQueued() async throws {
        let f = try AlbumActionsFixture.load()
        let reopened = page(f.albumPageReopenedLoad, position: 2, withHint(.action))
        let steps = f.lookupSteps() + f.trackActionSteps(position: 1) + [AlbumActionsFixture.pressStep()]
            + f.lookupSteps(albumPage: reopened)
        let (outcome, scripter) = try await run(f, from: 1, steps: steps)
        XCTAssertEqual(queueError(outcome), .actionNotFound(
            track: track(f, 2), wanted: AlbumQueueLabels.append, available: [], queued: [track(f, 1)]))
        XCTAssertEqual(try zoneBodies(scripter).count, 2) // track 1's row open and press only
    }

    func test_queue_rowWithoutItemKey_throwsWithoutZone() async throws {
        let f = try AlbumActionsFixture.load()
        let keyless = page(f.albumPageLoad, position: 1) {
            BrowseItem(title: $0.title, subtitle: $0.subtitle, imageKey: $0.imageKey, itemKey: nil, hint: $0.hint)
        }
        let (outcome, scripter) = try await run(f, from: 1, steps: f.lookupSteps(albumPage: keyless))
        XCTAssertEqual(queueError(outcome), .actionNotFound(
            track: track(f, 1), wanted: AlbumQueueLabels.append, available: [], queued: []))
        XCTAssertTrue(try zoneBodies(scripter).isEmpty)
    }

    func test_queue_trackRowRoonErrorReply_reportsActionNotFound() async throws {
        let f = try AlbumActionsFixture.load()
        let steps = f.lookupSteps() + f.trackActionSteps(position: 1) + [AlbumActionsFixture.pressStep()]
            + f.lookupSteps(albumPage: f.albumPageReopenedLoad)
            + [AlbumActionsFixture.pressStep(#"{"action":"message","message":"Nope","is_error":true}"#)]
        let (outcome, scripter) = try await run(f, from: 1, steps: steps)
        XCTAssertEqual(queueError(outcome), .actionNotFound(
            track: track(f, 2), wanted: AlbumQueueLabels.append, available: [], queued: [track(f, 1)]))
        XCTAssertEqual(try pressBodies(f, scripter).count, 1)
    }

    func test_queue_transportErrorBeforeFirstPress_propagates() async throws {
        let f = try AlbumActionsFixture.load()
        let steps = f.lookupSteps() + [.reply(path: browsePath, with: failed, status: "InvalidRequest")]
        let (outcome, _) = try await run(f, from: 1, steps: steps)
        guard case .failure(let error) = outcome else { return XCTFail("expected failure") }
        XCTAssertNil(error as? AlbumQueueError, "got \(error)")
    }

    func test_queue_transportErrorOnRelookup_isInterrupted_noUncertain() async throws {
        let f = try AlbumActionsFixture.load()
        let steps = f.lookupSteps() + f.trackActionSteps(position: 1) + [AlbumActionsFixture.pressStep()]
            + [.reply(path: browsePath, with: failed, status: "InvalidRequest")]
        let (outcome, _) = try await run(f, from: 1, steps: steps)
        guard case .interrupted(let reason, let queued, let uncertain)? = queueError(outcome) else {
            return XCTFail("expected interrupted, got \(outcome)")
        }
        XCTAssertFalse(reason.isEmpty)
        XCTAssertEqual(queued, [track(f, 1)])
        XCTAssertNil(uncertain)
        XCTAssertEqual(queueError(outcome)?.queued, [track(f, 1)])
    }

    func test_queue_transportErrorOnPress_isInterrupted_withUncertainTrack() async throws {
        let f = try AlbumActionsFixture.load()
        let steps = f.lookupSteps() + f.trackActionSteps(position: 1) + [AlbumActionsFixture.pressStep()]
            + f.lookupSteps(albumPage: f.albumPageReopenedLoad) + f.trackActionSteps(position: 2)
            + [.reply(path: browsePath, with: failed, status: "InvalidRequest")]
        let (outcome, scripter) = try await run(f, from: 1, steps: steps)
        guard case .interrupted(_, let queued, let uncertain)? = queueError(outcome) else {
            return XCTFail("expected interrupted, got \(outcome)")
        }
        XCTAssertEqual(queued, [track(f, 1)])
        XCTAssertEqual(uncertain, track(f, 2))
        XCTAssertEqual(try pressBodies(f, scripter).count, 2)
    }

    // MARK: - Add Next in reverse, auto, and the current-track check

    private func qs(_ id: Int?, _ follows: Bool) -> ZoneQueueState {
        ZoneQueueState(currentQueueItemId: id, hasItemsAfterCurrent: follows)
    }

    private func addNextKeys(_ f: AlbumActionsFixture, _ positions: [Int]) throws -> [String] {
        try positions.map { try XCTUnwrap(f.actionKey(position: $0, labels: AlbumQueueLabels.addNext)) }
    }

    func test_auto_appendsWhenNothingFollows() async throws {
        let f = try AlbumActionsFixture.load()
        let n = f.trackTitles.count
        let states = QueueStateScript([qs(1, false)])
        let (outcome, scripter) = try await run(
            f, from: 2, steps: queueSteps(f, Array(2...n)), mode: .auto,
            queueState: { try await states.next() })
        let result = try outcome.get()
        XCTAssertEqual(result.mode, .appendInOrder)
        XCTAssertEqual(result.queued.map(\.position), Array(2...n))
        XCTAssertEqual(
            try pressBodies(f, scripter).compactMap { $0["item_key"] as? String },
            try (2...n).map { try XCTUnwrap(f.actionKey(position: $0, labels: AlbumQueueLabels.append)) })
        let calls = await states.calls
        XCTAssertEqual(calls, 1)
    }

    func test_auto_emptyQueue_appends() async throws {
        let f = try AlbumActionsFixture.load()
        let n = f.trackTitles.count
        let states = QueueStateScript([qs(nil, false)])
        let (outcome, scripter) = try await run(
            f, from: 1, steps: queueSteps(f, Array(1...n)), mode: .auto,
            queueState: { try await states.next() })
        let result = try outcome.get()
        XCTAssertEqual(result.mode, .appendInOrder)
        XCTAssertEqual(result.queued.map(\.position), Array(1...n))
        XCTAssertEqual(try pressBodies(f, scripter).count, n)
        let calls = await states.calls
        XCTAssertEqual(calls, 1)
    }

    func test_auto_addsNextInReverseWhenTracksFollow() async throws {
        let f = try AlbumActionsFixture.load()
        let n = f.trackTitles.count
        let reversed = Array((2...n).reversed())
        let states = QueueStateScript([qs(1, true)])
        let (outcome, scripter) = try await run(
            f, from: 2, steps: queueSteps(f, reversed), mode: .auto,
            queueState: { try await states.next() })
        let result = try outcome.get()
        XCTAssertEqual(result.mode, .nextInReverse)
        XCTAssertEqual(result.queued.map(\.position), Array(2...n))
        XCTAssertEqual(result.queued, (2...n).map { track(f, $0) })
        let presses = try pressBodies(f, scripter)
        XCTAssertEqual(presses.compactMap { $0["item_key"] as? String }, try addNextKeys(f, reversed))
        for body in presses {
            XCTAssertEqual(body["zone_or_output_ids"] as? [String], ["z1"])
        }
        // The resolving read doubles as the start value: no extra read.
        let calls = await states.calls
        XCTAssertEqual(calls, 1 + (n - 1) + 1)
    }

    func test_nextInReverse_checksBeforeEachPressAndAfterLast() async throws {
        let f = try AlbumActionsFixture.load()
        let n = f.trackTitles.count
        let states = QueueStateScript([qs(1, false)])
        let (outcome, _) = try await run(
            f, from: 2, steps: queueSteps(f, Array((2...n).reversed())), mode: .nextInReverse,
            queueState: { try await states.next() })
        XCTAssertEqual(try outcome.get().mode, .nextInReverse)
        let calls = await states.calls
        XCTAssertEqual(calls, 1 + (n - 1) + 1)
    }

    func test_nextInReverse_stopsWhenCurrentTrackChanges() async throws {
        let f = try AlbumActionsFixture.load()
        let n = f.trackTitles.count
        let states = QueueStateScript([qs(1, true), qs(1, true), qs(2, true)])
        // Track N is pressed; track N-1 is found and opened, then the check
        // before its press sees the change.
        let steps = queueSteps(f, [n]) + f.lookupSteps(albumPage: f.albumPageReopenedLoad)
            + f.trackActionSteps(position: n - 1)
        let (outcome, scripter) = try await run(
            f, from: 1, steps: steps, mode: .auto, queueState: { try await states.next() })
        XCTAssertEqual(queueError(outcome), .currentTrackChanged(queued: [track(f, n)]))
        XCTAssertEqual(try pressBodies(f, scripter).count, 1)
        let calls = await states.calls
        XCTAssertEqual(calls, 3)
    }

    func test_nextInReverse_finalCheckCatchesChange() async throws {
        let f = try AlbumActionsFixture.load()
        let n = f.trackTitles.count
        // Start read + one before each of the N-1 presses, then the final check.
        let states = QueueStateScript(Array(repeating: qs(1, true), count: n) + [qs(2, true)])
        let (outcome, scripter) = try await run(
            f, from: 2, steps: queueSteps(f, Array((2...n).reversed())), mode: .nextInReverse,
            queueState: { try await states.next() })
        XCTAssertEqual(queueError(outcome), .currentTrackChanged(queued: (2...n).map { track(f, $0) }))
        XCTAssertEqual(try pressBodies(f, scripter).count, n - 1)
    }

    func test_appendInOrder_neverReadsQueue() async throws {
        let f = try AlbumActionsFixture.load()
        let n = f.trackTitles.count
        let states = QueueStateScript([qs(1, true)])
        let (outcome, _) = try await run(
            f, from: 2, steps: queueSteps(f, Array(2...n)), mode: .appendInOrder,
            queueState: { try await states.next() })
        XCTAssertEqual(try outcome.get().mode, .appendInOrder)
        let calls = await states.calls
        XCTAssertEqual(calls, 0)
    }

    func test_queueStateFailure_pressesNothing() async throws {
        let f = try AlbumActionsFixture.load()
        for mode in [AlbumQueueMode.auto, .nextInReverse] {
            let mock = MockMOOSocket()
            let transport = MOOTransport(socket: mock)
            try await transport.connect()
            let svc = BrowseService(transport: transport)
            let sentBefore = await mock.allSent().count
            let states = QueueStateScript([], failingOnCall: 1)
            do {
                _ = try await svc.queueAlbumTracks(
                    title: f.album.title, artist: f.album.artist, imageKey: nil,
                    from: 1, zone: zone, mode: mode, queueState: { try await states.next() })
                XCTFail("expected an error")
            } catch {
                XCTAssertEqual(error as? TransportService.QueueError, .timeout, "\(mode): got \(error)")
            }
            let sentAfter = await mock.allSent().count
            XCTAssertEqual(sentAfter, sentBefore, "\(mode) sent a request")
        }
    }

    func test_nextInReverse_checkFailsBeforeFirstPress_propagatesWithoutPressing() async throws {
        let f = try AlbumActionsFixture.load()
        let n = f.trackTitles.count
        let states = QueueStateScript([qs(1, true)], failingOnCall: 2)
        let steps = f.lookupSteps() + f.trackActionSteps(position: n)
        let (outcome, scripter) = try await run(
            f, from: 1, steps: steps, mode: .nextInReverse, queueState: { try await states.next() })
        guard case .failure(let error) = outcome else { return XCTFail("expected failure") }
        XCTAssertEqual(error as? TransportService.QueueError, .timeout, "got \(error)")
        XCTAssertTrue(try pressBodies(f, scripter).isEmpty)
    }

    func test_nextInReverse_checkFailsAfterPress_isInterrupted_pressesNothingMore() async throws {
        let f = try AlbumActionsFixture.load()
        let n = f.trackTitles.count
        let states = QueueStateScript([qs(1, true)], failingOnCall: 3)
        let steps = queueSteps(f, [n]) + f.lookupSteps(albumPage: f.albumPageReopenedLoad)
            + f.trackActionSteps(position: n - 1)
        let (outcome, scripter) = try await run(
            f, from: 1, steps: steps, mode: .nextInReverse, queueState: { try await states.next() })
        guard case .interrupted(let reason, let queued, let uncertain)? = queueError(outcome) else {
            return XCTFail("expected interrupted, got \(outcome)")
        }
        XCTAssertFalse(reason.isEmpty)
        XCTAssertEqual(queued, [track(f, n)])
        XCTAssertNil(uncertain)
        XCTAssertEqual(try pressBodies(f, scripter).count, 1)
    }

    func test_nextInReverse_checkCancelledAfterPress_isInterrupted() async throws {
        let f = try AlbumActionsFixture.load()
        let n = f.trackTitles.count
        let states = QueueStateScript([qs(1, true)], failingOnCall: 3, error: CancellationError())
        let steps = queueSteps(f, [n]) + f.lookupSteps(albumPage: f.albumPageReopenedLoad)
            + f.trackActionSteps(position: n - 1)
        let (outcome, scripter) = try await run(
            f, from: 1, steps: steps, mode: .nextInReverse, queueState: { try await states.next() })
        guard case .interrupted(_, let queued, let uncertain)? = queueError(outcome) else {
            return XCTFail("expected interrupted, got \(outcome)")
        }
        XCTAssertEqual(queued, [track(f, n)])
        XCTAssertNil(uncertain)
        XCTAssertEqual(try pressBodies(f, scripter).count, 1)
    }

    func test_nextInReverse_finalCheckFails_isInterrupted_withEverythingQueued() async throws {
        let f = try AlbumActionsFixture.load()
        let n = f.trackTitles.count
        let states = QueueStateScript([qs(1, true)], failingOnCall: 1 + (n - 1) + 1)
        let (outcome, scripter) = try await run(
            f, from: 2, steps: queueSteps(f, Array((2...n).reversed())), mode: .nextInReverse,
            queueState: { try await states.next() })
        guard case .interrupted(_, let queued, let uncertain)? = queueError(outcome) else {
            return XCTFail("expected interrupted, got \(outcome)")
        }
        XCTAssertEqual(queued, (2...n).map { track(f, $0) })
        XCTAssertNil(uncertain)
        XCTAssertEqual(try pressBodies(f, scripter).count, n - 1)
    }

    func test_nextInReverse_emptyQueue_isAllowed() async throws {
        let f = try AlbumActionsFixture.load()
        let n = f.trackTitles.count
        let states = QueueStateScript([qs(nil, false)])
        let (outcome, scripter) = try await run(
            f, from: 2, steps: queueSteps(f, Array((2...n).reversed())), mode: .nextInReverse,
            queueState: { try await states.next() })
        XCTAssertEqual(try outcome.get().queued.map(\.position), Array(2...n))
        XCTAssertEqual(try pressBodies(f, scripter).count, n - 1)
    }

    func test_queue_trackRowTransportFailure_isInterrupted_noUncertain() async throws {
        let f = try AlbumActionsFixture.load()
        let steps = f.lookupSteps() + f.trackActionSteps(position: 1) + [AlbumActionsFixture.pressStep()]
            + f.lookupSteps(albumPage: f.albumPageReopenedLoad)
            + [.reply(path: browsePath, with: failed, status: "InvalidRequest")]
        let (outcome, scripter) = try await run(f, from: 1, steps: steps)
        guard case .interrupted(_, let queued, let uncertain)? = queueError(outcome) else {
            return XCTFail("expected interrupted, got \(outcome)")
        }
        XCTAssertEqual(queued, [track(f, 1)])
        XCTAssertNil(uncertain)
        XCTAssertEqual(try pressBodies(f, scripter).count, 1)
    }

    // MARK: - Multi-disc (synthetic page)

    private func item(_ title: String, key: String? = nil, image: String? = nil, subtitle: String? = nil, hint: String = "list") -> String {
        let k = key.map { "\"\($0)\"" } ?? "null"
        let i = image.map { "\"\($0)\"" } ?? "null"
        let s = subtitle.map { "\"\($0)\"" } ?? "null"
        return #"{ "title": "\#(title)", "subtitle": \#(s), "image_key": \#(i), "item_key": \#(k), "hint": "\#(hint)" }"#
    }

    private func load(_ items: [String]) -> Data {
        Data(#"{ "items": [\#(items.joined(separator: ","))], "offset": 0, "list": { "title": "x", "count": \#(items.count), "level": 1 } }"#.utf8)
    }

    func test_queue_multiDisc_positionsMatchAlbumTracks() async throws {
        let list = Data(#"{ "action": "list", "list": { "title": "x", "count": 1, "level": 1 } }"#.utf8)
        let steps: [MOOScriptStep] = [
            .reply(path: browsePath, with: list),
            .reply(path: loadPath, with: load([item("Albums", key: "1:1", subtitle: "1 Result")])),
            .reply(path: browsePath, with: list),
            .reply(path: loadPath, with: load([item("Discs", key: "2:1", image: "img")])),
            .reply(path: browsePath, with: list),
            .reply(path: loadPath, with: load([
                item("Play Album", key: "3:0", hint: "action_list"),
                item("Disc 1", hint: "header"),
                item("1-1 A", key: "3:1", hint: "action_list"),
                item("1-2 B", key: "3:2", hint: "action_list"),
                item("Disc 2", hint: "header"),
                item("2-1 C", key: "3:3", hint: "action_list"),
            ])),
            .reply(path: browsePath, with: list),
            .reply(path: loadPath, with: load([
                item("Play Now", key: "4:0", hint: "action"),
                item("Add Next", key: "4:1", hint: "action"),
                item("Queue", key: "4:2", hint: "action"),
            ])),
            AlbumActionsFixture.pressStep(),
        ]
        let (svc, scripter) = try await makeService()
        let state = nothingFollows
        async let script: Void = scripter.run(steps)
        let result = try await svc.queueAlbumTracks(
            title: "Discs", artist: nil, imageKey: ImageKey(rawValue: "img"), from: 3,
            zone: zone, mode: .appendInOrder, queueState: state)
        try await script
        XCTAssertEqual(result.queued, [AlbumTrack(position: 3, title: "C")])
        XCTAssertEqual(try zoneBodies(scripter).compactMap { $0["item_key"] as? String }, ["3:3", "4:2"])
    }
}

/// Scripted `queueState` replies: one per call, repeating the last; the call
/// numbered `failingOnCall` (1-based) throws `error` instead.
actor QueueStateScript {
    private let states: [ZoneQueueState]
    private let failingOnCall: Int?
    private let error: Error
    /// How many times `next()` was called.
    private(set) var calls = 0

    init(_ states: [ZoneQueueState], failingOnCall: Int? = nil,
         error: Error = TransportService.QueueError.timeout) {
        self.states = states
        self.failingOnCall = failingOnCall
        self.error = error
    }

    func next() throws -> ZoneQueueState {
        calls += 1
        if calls == failingOnCall { throw error }
        guard let last = states.last else { throw error }
        return calls <= states.count ? states[calls - 1] : last
    }
}
