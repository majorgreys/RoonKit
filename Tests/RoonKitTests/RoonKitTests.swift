import XCTest
@testable import RoonKit

final class RoonKitTests: XCTestCase {
    func test_version_isNonEmpty() {
        XCTAssertFalse(RoonKit.version.isEmpty)
    }
}
