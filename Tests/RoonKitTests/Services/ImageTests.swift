import XCTest
@testable import RoonKit

final class ImageServiceTests: XCTestCase {
    func test_image_fetches_realArt() async throws {
        guard let host = ProcessInfo.processInfo.environment["ROON_CORE_HOST"],
              let key = ProcessInfo.processInfo.environment["ROON_TEST_IMAGE_KEY"] else {
            throw XCTSkip("Set ROON_CORE_HOST=<core-ip>:9330 and ROON_TEST_IMAGE_KEY=<an image_key from the live Core> to run this integration test")
        }
        // ROON_CORE_HOST is host:port pointing at the WebSocket port; the HTTP image port
        // can differ. For this v1 integration test we accept the same host/port as a probe;
        // the real RoonClient (T18) wires the SOOD-discovered http_port through.
        let parts = host.split(separator: ":")
        let endpoint = URL(string: "http://\(parts[0]):\(parts.count > 1 ? String(parts[1]) : "9100")")!
        let svc = ImageService(httpEndpoint: endpoint)
        let data = try await svc.get(ImageKey(rawValue: key))
        XCTAssertGreaterThan(data.count, 1_000)
    }
}
