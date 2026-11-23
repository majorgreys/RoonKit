import XCTest
@testable import RoonKit

final class SOODTests: XCTestCase {
    func test_decodesResponse_fromCapturedFixture() throws {
        let url = Bundle.module.url(forResource: "sood_response", withExtension: "bin", subdirectory: "Fixtures")!
        let bytes = try Data(contentsOf: url)
        let resp = try SOODResponse.decode(bytes)
        XCTAssertEqual(resp.uniqueId, "1f6a9c2e3f4d8b1a0e9c5b7d3a2f1e0d")
        XCTAssertEqual(resp.displayName, "Core")
        XCTAssertEqual(resp.tcpPort, 9332)
    }

    func test_discover_skipsWithoutCore() async throws {
        guard ProcessInfo.processInfo.environment["ROON_CORE_HOST"] != nil else {
            throw XCTSkip("Set ROON_CORE_HOST to run discovery integration test")
        }
        let cores = await SOOD.discover(timeout: 3)
        XCTAssertFalse(cores.isEmpty)
    }
}
