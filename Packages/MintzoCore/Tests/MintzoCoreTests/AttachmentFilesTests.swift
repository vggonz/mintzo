import XCTest
@testable import MintzoCore

final class AttachmentFilesTests: XCTestCase {
    private let files = AttachmentFiles(directory: URL(fileURLWithPath: "/var/mintzo/Attachments"))

    func testNamesAreUniqueAndKeepOnlyAPlainExtension() {
        let first = files.newName(pathExtension: "JPG")
        XCTAssertTrue(first.hasSuffix(".jpg"))
        XCTAssertNotEqual(first, files.newName(pathExtension: "JPG"))
        XCTAssertFalse(files.newName(pathExtension: "../x/y").contains("/"))
        XCTAssertFalse(files.newName(pathExtension: nil).contains("."))
        XCTAssertFalse(files.newName(pathExtension: "").contains("."))
    }

    func testAStoredNameCanNeverLeaveTheDirectory() {
        XCTAssertEqual(files.url(for: "a.png").path, "/var/mintzo/Attachments/a.png")
        XCTAssertEqual(files.url(for: "../../etc/passwd").path, "/var/mintzo/Attachments/passwd")
    }

    func testFilesNobodyRefersToAreSweptButNewOnesAndReferencedOnesStay() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let real = AttachmentFiles(directory: directory)
        try real.prepare()
        defer { try? FileManager.default.removeItem(at: directory) }
        for name in ["kept.bin", "orphan.bin", "fresh.bin"] { try Data(count: 1).write(to: real.url(for: name)) }
        let old = Date().addingTimeInterval(-7200)
        for name in ["kept.bin", "orphan.bin"] {
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: real.url(for: name).path)
        }

        XCTAssertEqual(real.removeUnreferenced(keeping: ["kept.bin"]), 1)
        XCTAssertTrue(real.exists("kept.bin"))
        XCTAssertFalse(real.exists("orphan.bin"))
        XCTAssertTrue(real.exists("fresh.bin"), "a file that just arrived may still be about to be attached")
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
