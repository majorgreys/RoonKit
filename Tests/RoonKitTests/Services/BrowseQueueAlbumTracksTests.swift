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
}
