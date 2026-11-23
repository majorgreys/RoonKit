import XCTest
@testable import RoonKit

/// Returns scripted results in order, repeating the last; tracks overlap.
private actor ScriptedProbe: CoreProbing {
    private var script: [ProbeResult]
    private(set) var callCount = 0
    private(set) var maxConcurrent = 0
    private var inFlight = 0
    private let delay: Duration

    init(_ script: [ProbeResult], delay: Duration = .zero) {
        self.script = script
        self.delay = delay
    }

    func probe(_ core: DiscoveredCore, expectedCoreId: String?) async -> ProbeResult {
        callCount += 1
        inFlight += 1
        maxConcurrent = max(maxConcurrent, inFlight)
        let result = script.count > 1 ? script.removeFirst() : script[0]
        if delay != .zero { try? await Task.sleep(for: delay) }
        inFlight -= 1
        return result
    }
}

private actor Collector {
    private(set) var values: [Reachability] = []
    func append(_ v: Reachability) { values.append(v) }
}

final class ReachabilityMonitorTests: XCTestCase {
    private let core = DiscoveredCore(host: "10.0.0.2", port: 9330, displayName: "Core", coreId: "core-1")
    private let long = Duration.seconds(3600)

    private func collect(_ monitor: ReachabilityMonitor) async -> (Collector, Task<Void, Never>) {
        let collector = Collector()
        let stream = await monitor.updates
        let task = Task { for await v in stream { await collector.append(v) } }
        return (collector, task)
    }

    private func waitUntil(_ timeout: TimeInterval = 3, _ cond: @escaping () async -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await cond() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    func testDecideTable() {
        typealias M = ReachabilityMonitor
        XCTAssertEqual(M.decide(.reachable(coreId: "a"), hasPairedBefore: false, pathSatisfied: false), .reachable)
        XCTAssertEqual(M.decide(.wrongCore(coreId: "b"), hasPairedBefore: true, pathSatisfied: true), .away)
        XCTAssertEqual(M.decide(.unreachable, hasPairedBefore: true, pathSatisfied: true), .away)
        XCTAssertEqual(M.decide(.localNetworkDenied, hasPairedBefore: true, pathSatisfied: true), .localNetworkDenied)
        XCTAssertEqual(M.decide(.localNetworkDenied, hasPairedBefore: false, pathSatisfied: true), .away)
        XCTAssertEqual(M.decide(.localNetworkDenied, hasPairedBefore: true, pathSatisfied: false), .away)
        XCTAssertEqual(M.decide(.localNetworkDenied, hasPairedBefore: false, pathSatisfied: false), .away)
    }

    func testNeverReachedNeverReportsDenied() async {
        let monitor = ReachabilityMonitor(
            core: core, probe: ScriptedProbe([.localNetworkDenied]),
            expectedCoreId: { nil }, interval: long, pathChanges: AsyncStream { _ in })
        let state = await monitor.checkNow()
        XCTAssertEqual(state, .away)
    }

    func testReachableThenAwayOnPathChange() async {
        let probe = ScriptedProbe([.reachable(coreId: "core-1"), .unreachable])
        let (paths, pathCont) = AsyncStream<Bool>.makeStream()
        let monitor = ReachabilityMonitor(
            core: core, probe: probe, expectedCoreId: { "core-1" },
            interval: long, pathChanges: paths)
        let (collector, task) = await collect(monitor)
        await monitor.start()
        let first = await waitUntil { await collector.values == [.reachable] }
        XCTAssertTrue(first)
        pathCont.yield(false)
        let second = await waitUntil { await collector.values == [.reachable, .away] }
        XCTAssertTrue(second)
        await monitor.stop()
        task.cancel()
    }

    func testRepeatedSameStateIsNotReEmitted() async {
        let probe = ScriptedProbe([.unreachable])
        let monitor = ReachabilityMonitor(
            core: core, probe: probe, expectedCoreId: { "core-1" },
            interval: .milliseconds(30), pathChanges: AsyncStream { _ in })
        let (collector, task) = await collect(monitor)
        await monitor.start()
        let enough = await waitUntil { await probe.callCount >= 3 }
        XCTAssertTrue(enough)
        let values = await collector.values
        XCTAssertEqual(values, [.away])
        await monitor.stop()
        task.cancel()
    }

    func testPathChangeDuringProbeNeverOverlapsButIsNotLost() async {
        let probe = ScriptedProbe([.unreachable, .reachable(coreId: "core-1")], delay: .milliseconds(150))
        let (paths, pathCont) = AsyncStream<Bool>.makeStream()
        let monitor = ReachabilityMonitor(
            core: core, probe: probe, expectedCoreId: { "core-1" },
            interval: long, pathChanges: paths)
        let (collector, task) = await collect(monitor)
        await monitor.start()
        _ = await waitUntil { await probe.callCount >= 1 }  // first probe in flight
        pathCont.yield(true)
        let done = await waitUntil { await collector.values == [.away, .reachable] }
        XCTAssertTrue(done)
        let maxConcurrent = await probe.maxConcurrent
        XCTAssertEqual(maxConcurrent, 1)
        await monitor.stop()
        task.cancel()
    }

    func testStopFinishesUpdatesStream() async {
        let monitor = ReachabilityMonitor(
            core: core, probe: ScriptedProbe([.unreachable]),
            expectedCoreId: { nil }, interval: long, pathChanges: AsyncStream { _ in })
        let stream = await monitor.updates
        await monitor.start()
        await monitor.stop()
        var it = stream.makeAsyncIterator()
        // Either the single emitted value or nil, then the stream must end.
        _ = await it.next()
        let end = await it.next()
        XCTAssertNil(end)
    }

    func testExpectedCoreIdReadBeforeEveryProbe() async {
        actor Ids { var n = 0; func next() -> String? { n += 1; return n == 1 ? nil : "core-1" } }
        let ids = Ids()
        let monitor = ReachabilityMonitor(
            core: core, probe: ScriptedProbe([.localNetworkDenied]),
            expectedCoreId: { await ids.next() }, interval: long, pathChanges: AsyncStream { _ in })
        let first = await monitor.checkNow()
        let second = await monitor.checkNow()
        XCTAssertEqual(first, .away)               // not paired yet
        XCTAssertEqual(second, .localNetworkDenied) // paired mid-session
    }
}
