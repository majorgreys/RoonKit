import XCTest
@testable import RoonKit

final class MOOMessageTests: XCTestCase {
    func test_parsesRequestHeaders_fromCapturedFixture() throws {
        let url = Bundle.module.url(forResource: "subscribe_zones_request", withExtension: "bin", subdirectory: "Fixtures")!
        let bytes = try Data(contentsOf: url)
        let msg = try MOOMessage.parse(bytes)

        XCTAssertEqual(msg.verb, .request)
        XCTAssertEqual(msg.path, "com.roonlabs.transport:2/subscribe_zones")
        XCTAssertNotNil(msg.requestId)
        XCTAssertEqual(msg.contentType, "application/json")
    }

    func test_encodesRequest_withJSONBody() throws {
        let json = "{\"foo\":\"bar\"}".data(using: .utf8)!
        let msg = MOOMessage.request(
            path: "com.roonlabs.transport:2/control",
            requestId: 42,
            contentType: "application/json",
            body: json
        )
        let bytes = msg.encode()
        let s = String(data: bytes, encoding: .utf8)!
        XCTAssertTrue(s.hasPrefix("MOO/1 REQUEST com.roonlabs.transport:2/control\n"))
        XCTAssertTrue(s.contains("Request-Id: 42\n"))
        XCTAssertTrue(s.contains("Content-Type: application/json\n"))
        XCTAssertTrue(s.contains("Content-Length: \(json.count)\n"))
        XCTAssertTrue(s.hasSuffix("\n\n{\"foo\":\"bar\"}"))
    }

    func test_roundtrip_continue_fixture() throws {
        let url = Bundle.module.url(forResource: "subscribe_zones_continue", withExtension: "bin", subdirectory: "Fixtures")!
        let original = try Data(contentsOf: url)
        let msg = try MOOMessage.parse(original)
        let reencoded = msg.encode()
        // Header order may differ, so re-parse and assert structural equivalence
        let reparsed = try MOOMessage.parse(reencoded)
        XCTAssertEqual(msg, reparsed)
    }
}
