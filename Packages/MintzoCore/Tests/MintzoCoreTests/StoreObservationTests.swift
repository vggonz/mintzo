import GRDB
import XCTest

@testable import MintzoCore

final class StoreObservationTests: XCTestCase {
    private struct Boom: Error {}

    private static func stream(_ values: [Int], then error: Error? = nil) -> AsyncThrowingStream<Int, Error> {
        AsyncThrowingStream { continuation in
            for value in values { continuation.yield(value) }
            continuation.finish(throwing: error)
        }
    }

    func testAStreamInterruptedBySuspensionIsStartedAgain() async throws {
        var starts = 0
        var seen: [Int] = []
        try await StoreObservation.follow(retryDelay: .milliseconds(1)) {
            starts += 1
            return starts == 1
                ? Self.stream([1, 2], then: DatabaseError(resultCode: .SQLITE_INTERRUPT))
                : Self.stream([3])
        } _: { seen.append($0) }
        XCTAssertEqual(seen, [1, 2, 3])
        XCTAssertEqual(starts, 2)
    }

    func testAnErrorThatIsNotASuspensionEndsTheObservation() async {
        var starts = 0
        do {
            try await StoreObservation.follow(retryDelay: .milliseconds(1)) {
                starts += 1
                return Self.stream([1], then: Boom())
            } _: { _ in }
            XCTFail("the error was swallowed")
        } catch {
            XCTAssertTrue(error is Boom)
            XCTAssertEqual(starts, 1)
        }
    }

    func testWorksFromTheMainActorLikeTheAppUsesIt() async throws {
        @MainActor final class Model {
            var seen: [Int] = []
            var starts = 0
            func observe() async throws {
                try await StoreObservation.follow(retryDelay: .milliseconds(1)) {
                    starts += 1
                    return AsyncThrowingStream<Int, Error> { continuation in
                        continuation.yield(starts)
                        continuation.finish(
                            throwing: starts == 1 ? DatabaseError(resultCode: .SQLITE_INTERRUPT) : nil)
                    }
                } _: { value in
                    seen.append(value)
                }
            }
        }
        let model = await Model()
        try await model.observe()
        let seen = await model.seen
        XCTAssertEqual(seen, [1, 2])
    }

    func testCancellationEndsTheObservationWithoutAnError() async throws {
        let (started, signal) = AsyncStream<Void>.makeStream()
        let task = Task {
            var starts = 0
            try await StoreObservation.follow(retryDelay: .seconds(60)) {
                starts += 1
                signal.yield()
                return StoreObservationTests.stream([], then: DatabaseError(resultCode: .SQLITE_ABORT))
            } _: { _ in }
            return starts
        }
        for await _ in started { break }
        task.cancel()
        let starts = try await task.value
        XCTAssertEqual(starts, 1)
    }
}
