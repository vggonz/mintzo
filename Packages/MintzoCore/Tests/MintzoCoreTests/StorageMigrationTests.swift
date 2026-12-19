import XCTest

@testable import MintzoCore

final class StorageMigrationTests: XCTestCase {
    private var root: URL!
    private var legacy: URL { root.appending(path: "legacy/Mintzo", directoryHint: .isDirectory) }
    private var destination: URL { root.appending(path: "group/Mintzo", directoryHint: .isDirectory) }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "migration-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ name: String, in directory: URL, _ text: String = "x") throws {
        let file = directory.appending(path: name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    private func makeLegacy() throws {
        try FileManager.default.createDirectory(at: legacy.appending(path: "Attachments"), withIntermediateDirectories: true)
        try write("mintzo.sqlite", in: legacy, "db")
        try write("mintzo.sqlite-wal", in: legacy, "wal")
        try write("Attachments/a.jpg", in: legacy, "img")
    }

    func testWholeDirectoryMovesWithItsWriteAheadLog() throws {
        try makeLegacy()
        XCTAssertTrue(try StorageMigration.adopt(legacy: legacy, into: destination))
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path))
        XCTAssertEqual(try String(contentsOf: destination.appending(path: "mintzo.sqlite-wal"), encoding: .utf8), "wal")
        XCTAssertEqual(try String(contentsOf: destination.appending(path: "Attachments/a.jpg"), encoding: .utf8), "img")
    }

    func testNothingHappensWithoutALegacyDatabase() throws {
        XCTAssertFalse(try StorageMigration.adopt(legacy: legacy, into: destination))
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        XCTAssertFalse(try StorageMigration.adopt(legacy: legacy, into: destination))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testAnExistingDatabaseIsNeverOverwritten() throws {
        try makeLegacy()
        try write("mintzo.sqlite", in: destination, "newer")
        XCTAssertFalse(try StorageMigration.adopt(legacy: legacy, into: destination))
        XCTAssertEqual(try String(contentsOf: destination.appending(path: "mintzo.sqlite"), encoding: .utf8), "newer")
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacy.appending(path: "mintzo.sqlite").path))
    }

    func testEmptyFoldersOfAFirstStartAreReplaced() throws {
        try makeLegacy()
        try FileManager.default.createDirectory(at: destination.appending(path: "Avatars"), withIntermediateDirectories: true)
        XCTAssertTrue(try StorageMigration.adopt(legacy: legacy, into: destination))
        XCTAssertEqual(try String(contentsOf: destination.appending(path: "mintzo.sqlite"), encoding: .utf8), "db")
    }

    func testFilesAlreadyInTheDestinationAreKept() throws {
        try makeLegacy()
        try write("Avatars/b.png", in: destination, "keep")
        XCTAssertFalse(try StorageMigration.adopt(legacy: legacy, into: destination))
        XCTAssertEqual(try String(contentsOf: destination.appending(path: "Avatars/b.png"), encoding: .utf8), "keep")
    }
}
