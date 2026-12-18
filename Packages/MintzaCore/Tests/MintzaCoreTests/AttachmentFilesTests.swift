import XCTest
@testable import MintzaCore

final class AttachmentFilesTests: XCTestCase {
    private let files = AttachmentFiles(directory: URL(fileURLWithPath: "/var/mintza/Attachments"))

    func testNamesAreUniqueAndKeepOnlyAPlainExtension() {
        let first = files.newName(pathExtension: "JPG")
        XCTAssertTrue(first.hasSuffix(".jpg"))
        XCTAssertNotEqual(first, files.newName(pathExtension: "JPG"))
        XCTAssertFalse(files.newName(pathExtension: "../x/y").contains("/"))
        XCTAssertFalse(files.newName(pathExtension: nil).contains("."))
        XCTAssertFalse(files.newName(pathExtension: "").contains("."))
    }

    func testAStoredNameCanNeverLeaveTheDirectory() {
        XCTAssertEqual(files.url(for: "a.png").path, "/var/mintza/Attachments/a.png")
        XCTAssertEqual(files.url(for: "../../etc/passwd").path, "/var/mintza/Attachments/passwd")
    }

    func testStoredFilesAreFoundByName() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let real = AttachmentFiles(directory: directory)
        try real.prepare()
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertFalse(real.exists("a.bin"))
        try Data(count: 5).write(to: real.url(for: "a.bin"))
        XCTAssertTrue(real.exists("a.bin"))
        XCTAssertEqual(real.size(of: "a.bin"), 5)
        real.remove("a.bin")
        XCTAssertFalse(real.exists("a.bin"))
    }
}
