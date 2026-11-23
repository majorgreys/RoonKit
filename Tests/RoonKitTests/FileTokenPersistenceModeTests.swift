import XCTest
@testable import RoonKit

final class FileTokenPersistenceModeTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("roonkit-tokentest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func mode(_ url: URL) throws -> Int {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs[.posixPermissions] as! NSNumber).intValue
    }

    func testStoreWritesMode0600() async throws {
        let file = root.appendingPathComponent("token")
        let store = FileTokenPersistence(path: file)
        await store.storeCoreId("t")
        XCTAssertEqual(try mode(file), 0o600)
    }

    func testOverwriteTightensExistingFileTo0600() async throws {
        let file = root.appendingPathComponent("token")
        try Data("old".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        let store = FileTokenPersistence(path: file)
        await store.storeCoreId("t")
        XCTAssertEqual(try mode(file), 0o600)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "t")
    }

    func testCreatesMissingDirectoryWith0700() async throws {
        let dir = root.appendingPathComponent("sub", isDirectory: true)
        let file = dir.appendingPathComponent("token")
        let store = FileTokenPersistence(path: file)
        await store.storeCoreId("t")
        XCTAssertEqual(try mode(dir), 0o700)
    }

    func testExistingDirectoryModeLeftAlone() async throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        let store = FileTokenPersistence(path: root.appendingPathComponent("token"))
        await store.storeCoreId("t")
        XCTAssertEqual(try mode(root), 0o755)
    }

    func testRoundTripAndClear() async throws {
        let file = root.appendingPathComponent("token")
        let store = FileTokenPersistence(path: file)
        await store.storeCoreId("abc")
        let loaded = await store.loadCoreId()
        XCTAssertEqual(loaded, "abc")
        await store.clear()
        let after = await store.loadCoreId()
        XCTAssertNil(after)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }
}
