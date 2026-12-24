import XCTest

@testable import MintzoCore

final class ProcessLockTests: XCTestCase {
    private var url: URL!

    override func setUp() {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("lock-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: url)
    }

    func testSecondHolderWaitsUntilTheFirstReleases() {
        let first = ProcessLock(url: url)
        let second = ProcessLock(url: url)
        XCTAssertTrue(first.tryAcquire())
        XCTAssertFalse(second.tryAcquire())
        XCTAssertFalse(second.acquireBlocking(timeout: 0.1))
        first.release()
        XCTAssertTrue(second.tryAcquire())
        XCTAssertTrue(second.isHeld)
        XCTAssertFalse(first.isHeld)
    }

    func testAsyncAcquireGetsTheLockWhenItIsFreedInTime() async {
        let first = ProcessLock(url: url)
        let second = ProcessLock(url: url)
        XCTAssertTrue(first.tryAcquire())
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { first.release() }
        let acquired = await second.acquire(timeout: 3)
        XCTAssertTrue(acquired)
    }

    func testReleaseIsIdempotentAndAcquiringAgainIsHarmless() {
        let lock = ProcessLock(url: url)
        XCTAssertTrue(lock.tryAcquire())
        XCTAssertTrue(lock.tryAcquire())
        lock.release()
        lock.release()
        XCTAssertFalse(lock.isHeld)
        XCTAssertTrue(ProcessLock(url: url).tryAcquire())
    }

    func testUnusableLocationFailsInsteadOfBlocking() {
        let lock = ProcessLock(url: URL(fileURLWithPath: "/nonexistent-dir/lock"))
        XCTAssertFalse(lock.tryAcquire())
    }

    func testReleasingEverythingHeldFreesLocksThatWereNeverReleasedByTheirOwner() {
        let other = FileManager.default.temporaryDirectory.appendingPathComponent("lock-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: other) }
        let before = ProcessLock.heldCount
        let first = ProcessLock(url: url)
        let second = ProcessLock(url: other)
        XCTAssertTrue(first.tryAcquire())
        XCTAssertTrue(second.tryAcquire())
        XCTAssertEqual(ProcessLock.heldCount, before + 2)

        XCTAssertEqual(MintzoDatabase.suspendAll(), before + 2)
        XCTAssertFalse(first.isHeld)
        XCTAssertFalse(second.isHeld)
        XCTAssertEqual(ProcessLock.heldCount, 0)
        XCTAssertTrue(ProcessLock(url: url).tryAcquire())
        MintzoDatabase.resumeAll()
    }

    func testALockReleasedByItsOwnerOrDroppedIsNotCountedAsHeld() {
        let before = ProcessLock.heldCount
        let lock = ProcessLock(url: url)
        XCTAssertTrue(lock.tryAcquire())
        lock.release()
        XCTAssertEqual(ProcessLock.heldCount, before)
        do {
            let dropped = ProcessLock(url: url)
            XCTAssertTrue(dropped.tryAcquire())
            XCTAssertEqual(ProcessLock.heldCount, before + 1)
        }
        XCTAssertEqual(ProcessLock.heldCount, before)
        XCTAssertTrue(ProcessLock(url: url).tryAcquire())
    }
}
