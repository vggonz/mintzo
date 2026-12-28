import XCTest

@testable import MintzoCore

final class StreamResumptionTests: XCTestCase {
    private func temporaryURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("stream-\(UUID().uuidString).json")
    }

    func testTheRecordSurvivesTheFileAndOnlyASuspendedSessionWithAnIdentifierCanBeResumed() throws {
        let store = StreamResumptionStore(url: temporaryURL())
        defer { store.clear() }
        XCTAssertNil(store.load())

        let record = StreamResumptionRecord(
            phase: .suspended, id: "abc", boundJid: "me@example.org/Mintzo-1", h: 41, maxSeconds: 600,
            updatedAt: Date(timeIntervalSince1970: 1_000))
        store.save(record)
        XCTAssertEqual(store.load(), record)
        XCTAssertTrue(record.isResumable)

        let address = "me@example.org/Mintzo-1"
        XCTAssertFalse(StreamResumptionRecord(phase: .live, id: "abc", boundJid: address, h: 1).isResumable)
        XCTAssertFalse(StreamResumptionRecord(phase: .suspended, id: nil, boundJid: address, h: 1).isResumable)
        XCTAssertFalse(StreamResumptionRecord(phase: .suspended, id: "", boundJid: address, h: 1).isResumable)
        XCTAssertFalse(StreamResumptionRecord(phase: .suspended, id: "abc", boundJid: nil, h: 1).isResumable)
    }

    func testARecordWrittenBeforeTheExtensionTookPartStillReads() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let old = #"{"phase":"suspended","id":"abc","boundJid":"me@example.org/Mintzo-1","h":7,"maxSeconds":600,"updatedAt":1000}"#
        try Data(old.utf8).write(to: url)

        let record = try XCTUnwrap(StreamResumptionStore(url: url).load())
        XCTAssertEqual(record.h, 7)
        XCTAssertEqual(record.generation, 0)
        XCTAssertFalse(record.staleForApp)
        XCTAssertTrue(record.isResumable)
    }

    func testWhatTheExtensionLeavesSurvivesTheFileAndCanBeResumedAfterIt() {
        let store = StreamResumptionStore(url: temporaryURL())
        defer { store.clear() }
        let held = StreamResumptionRecord(
            phase: .extensionHeld, id: "abc", boundJid: "me@example.org/Mintzo-1", h: 12, maxSeconds: 600,
            updatedAt: Date(timeIntervalSince1970: 1_000), generation: 3, staleForApp: true)
        store.save(held)
        XCTAssertEqual(store.load(), held)
        XCTAssertTrue(held.isResumable)
        XCTAssertFalse(StreamResumptionRecord(phase: .live, id: "abc", boundJid: "me@example.org/x", h: 1, generation: 3).isResumable)
    }

    func testAnUnreadableFileIsNoRecord() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("not json".utf8).write(to: url)
        XCTAssertNil(StreamResumptionStore(url: url).load())
    }

    func testARecordIsOnlyClearedWhileItIsTheOneThatWasRead() {
        let store = StreamResumptionStore(url: temporaryURL())
        defer { store.clear() }
        let read = StreamResumptionRecord(phase: .suspended, id: "abc", h: 3, updatedAt: Date(timeIntervalSince1970: 5))
        store.save(read)

        let newer = StreamResumptionRecord(phase: .live, id: nil, h: 0, updatedAt: Date(timeIntervalSince1970: 9))
        store.save(newer)
        store.clear(ifMatching: read)
        XCTAssertEqual(store.load(), newer)

        store.clear(ifMatching: newer)
        XCTAssertNil(store.load())
    }

    func testARecordStampedWithTheClockIsClearedWhileItIsTheOneThatWasRead() {
        let store = StreamResumptionStore(url: temporaryURL())
        defer { store.clear() }
        // About half of the instants of the clock do not come back unchanged from a time kept as seconds since 1970.
        for h in 0..<200 {
            let record = StreamResumptionRecord(
                phase: .extensionHeld, id: "abc", boundJid: "me@example.org/Mintzo-1", h: UInt32(h), updatedAt: Date())
            store.save(record)
            store.clear(ifMatching: record)
            XCTAssertNil(store.load(), "the record of round \(h) was left in place")
        }

        let other = StreamResumptionRecord(phase: .suspended, id: "abc", h: 1, updatedAt: Date())
        store.save(other)
        store.clear(ifMatching: StreamResumptionRecord(phase: .suspended, id: "abc", h: 2, updatedAt: other.updatedAt))
        XCTAssertEqual(store.load()?.h, 1)
    }
}
