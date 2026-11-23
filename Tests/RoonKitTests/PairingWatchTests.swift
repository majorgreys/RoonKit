import XCTest
@testable import RoonKit

final class PairingWatchTests: XCTestCase {

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func bump() { lock.withLock { value += 1 } }
        var count: Int { lock.withLock { value } }
    }

    private let core = PairedCore(coreId: "core-1", displayName: "Core")

    func test_awaitingPairing_firesHintOnce_thenReturnsPairedCore() async {
        let (states, cont) = AsyncStream<RoonClient.ConnectionState>.makeStream()
        for s: RoonClient.ConnectionState in [.disconnected, .awaitingPairing, .awaitingPairing, .connected(core)] {
            cont.yield(s)
        }
        let hints = Counter()
        let paired = await PairingWatch.firstPairedCore(in: states) { hints.bump() }
        XCTAssertEqual(paired, core)
        XCTAssertEqual(hints.count, 1)
    }

    func test_savedToken_noAwaitingPairing_noHint() async {
        let (states, cont) = AsyncStream<RoonClient.ConnectionState>.makeStream()
        cont.yield(.disconnected)
        cont.yield(.connected(core))
        let hints = Counter()
        let paired = await PairingWatch.firstPairedCore(in: states) { hints.bump() }
        XCTAssertEqual(paired, core)
        XCTAssertEqual(hints.count, 0)
    }

    func test_streamEndsBeforeConnected_returnsNil() async {
        let (states, cont) = AsyncStream<RoonClient.ConnectionState>.makeStream()
        cont.yield(.awaitingPairing)
        cont.finish()
        let hints = Counter()
        let paired = await PairingWatch.firstPairedCore(in: states) { hints.bump() }
        XCTAssertNil(paired)
        XCTAssertEqual(hints.count, 1)
    }

    func test_cancellation_endsTheWatch() async {
        let (states, _) = AsyncStream<RoonClient.ConnectionState>.makeStream()
        let watch = Task { await PairingWatch.firstPairedCore(in: states) {} }
        watch.cancel()
        let paired = await watch.value
        XCTAssertNil(paired)
    }

    func test_hintText_namesTheExtension() {
        let hint = PairingWatch.hint(extensionName: "my-extension (cli)")
        XCTAssertTrue(hint.contains("\"my-extension (cli)\""))
        XCTAssertTrue(hint.contains("Settings → Extensions"))
        XCTAssertTrue(hint.contains("Enable"))
    }
}
