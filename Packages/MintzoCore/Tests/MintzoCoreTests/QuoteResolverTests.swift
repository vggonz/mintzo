import XCTest
@testable import MintzoCore

final class QuoteResolverTests: XCTestCase {
    private func candidates(_ bodies: String...) -> [QuoteResolver.Candidate] {
        bodies.enumerated().map { QuoteResolver.Candidate(id: Int64($0.offset + 1), body: $0.element) }
    }

    func testExactMatchIgnoresCaseAndWhitespace() {
        let list = candidates("Something else", "We should   bake\na cake")
        XCTAssertEqual(QuoteResolver.match(quote: "we should bake a cake", candidates: list), 2)
    }

    func testExactMatchBeatsANewerMessageThatOnlyContainsTheText() {
        let list = candidates("I said we should bake a cake yesterday", "we should bake a cake")
        XCTAssertEqual(QuoteResolver.match(quote: "We should bake a cake", candidates: list), 2)
        let reversed = candidates("we should bake a cake", "I said we should bake a cake yesterday")
        XCTAssertEqual(QuoteResolver.match(quote: "We should bake a cake", candidates: reversed), 1)
    }

    func testTheNewestMatchWinsAmongEqualOnes() {
        let list = candidates("see you at ten", "unrelated", "see you at ten")
        XCTAssertEqual(QuoteResolver.match(quote: "see you at ten", candidates: list), 1)
    }

    func testContainedTextMatchesWhenNothingIsExact() {
        let list = candidates("Hello", "Let's meet at the station at ten tomorrow")
        XCTAssertEqual(QuoteResolver.match(quote: "meet at the station", candidates: list), 2)
    }

    func testAQuoteCutShortWithAnEllipsisMatchesTheStartOfAMessage() {
        let list = candidates("Say it again: see you at the station", "The station is far")
        XCTAssertEqual(QuoteResolver.match(quote: "Say it again…", candidates: list), 1)
    }

    func testShortQuotesOnlyMatchExactly() {
        let list = candidates("ok, see you", "ok")
        XCTAssertEqual(QuoteResolver.match(quote: "ok", candidates: list), 2)
        XCTAssertNil(QuoteResolver.match(quote: "ok", candidates: candidates("ok, see you", "book")))
        XCTAssertNil(QuoteResolver.match(quote: "ok", candidates: candidates("it is okay")))
    }

    func testTheOriginalMayCarryQuotesOfItsOwn() {
        let list = candidates("> Anna wrote:\n> older text\nThe answer is yes")
        XCTAssertEqual(QuoteResolver.match(quote: "The answer is yes", candidates: list), 1)
    }

    func testStylingMarksDoNotGetInTheWay() {
        let list = candidates("This is *really* important")
        XCTAssertEqual(QuoteResolver.match(quote: "This is really important", candidates: list), 1)
    }

    func testNothingMatchesWhenNoMessageSaysIt() {
        XCTAssertNil(QuoteResolver.match(quote: "never said", candidates: candidates("hello", "world")))
        XCTAssertNil(QuoteResolver.match(quote: "   ", candidates: candidates("hello")))
        XCTAssertNil(QuoteResolver.match(quote: "…", candidates: candidates("hello")))
        XCTAssertNil(QuoteResolver.match(quote: "hello", candidates: []))
    }

    func testAHostileQuoteIsHandledInBoundedTime() {
        let long = String(repeating: "a ", count: 200_000)
        let list = candidates(String(repeating: "b ", count: 5_000), long)
        XCTAssertNil(QuoteResolver.match(quote: long, candidates: Array(list.prefix(1))))
    }
}

final class FirstUnreadTests: XCTestCase {
    private func row(_ id: Int64, at minutes: Double, _ direction: MessageDirection = .incoming, retracted: Bool = false)
        -> MessageRow
    {
        MessageRow(message: Message(
            id: id, conversationId: 1, stanzaId: "m\(id)", senderJid: "bob@example.org", senderNick: nil,
            direction: direction, body: "hi", sentAt: Date(timeIntervalSince1970: 1_700_000_000 + minutes * 60),
            status: .delivered, isRetracted: retracted))
    }

    private func entries(_ rows: [MessageRow], isGroup: Bool = false) -> [TimelineEntry] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return MessageTimeline.build(rows: rows, isGroup: isGroup, calendar: calendar)
    }

    func testNothingUnreadMeansNoTarget() {
        XCTAssertNil(FirstUnread.entryId(in: entries([row(1, at: 0), row(2, at: 1)]), unreadCount: 0))
        XCTAssertNil(FirstUnread.entryId(in: [], unreadCount: 3))
    }

    func testOneUnreadIsTheNewestIncomingMessage() {
        let list = entries([row(1, at: 0), row(2, at: 1), row(3, at: 2)])
        XCTAssertEqual(FirstUnread.entryId(in: list, unreadCount: 1), "msg-3")
    }

    func testSeveralUnreadPointToTheOldestOfThem() {
        let list = entries([row(1, at: 0), row(2, at: 1), row(3, at: 2), row(4, at: 3)])
        XCTAssertEqual(FirstUnread.entryId(in: list, unreadCount: 3), "msg-2")
    }

    func testOutgoingAndTakenBackMessagesAreNotCounted() {
        let list = entries([
            row(1, at: 0), row(2, at: 1), row(3, at: 2, .outgoing), row(4, at: 3, retracted: true), row(5, at: 4),
        ])
        XCTAssertEqual(FirstUnread.entryId(in: list, unreadCount: 2), "msg-2")
    }

    func testMoreUnreadThanLoadedLandsOnTheOldestIncomingMessage() {
        let list = entries([row(1, at: 0, .outgoing), row(2, at: 1), row(3, at: 2)])
        XCTAssertEqual(FirstUnread.entryId(in: list, unreadCount: 50), "msg-2")
    }

    func testOnlyOutgoingMessagesLoadedMeansNoTarget() {
        XCTAssertNil(FirstUnread.entryId(in: entries([row(1, at: 0, .outgoing)]), unreadCount: 2))
    }

    func testDaySeparatorsAreSkipped() {
        let list = entries([row(1, at: 0), row(2, at: 60 * 24), row(3, at: 60 * 24 + 1)])
        XCTAssertEqual(FirstUnread.entryId(in: list, unreadCount: 2), "msg-2")
    }

    func testTheWindowGrowsToReachTheFirstUnreadMessageUpToACap() {
        XCTAssertEqual(FirstUnread.windowSize(unread: 0, base: 100), 100)
        XCTAssertEqual(FirstUnread.windowSize(unread: 30, base: 100), 100)
        XCTAssertEqual(FirstUnread.windowSize(unread: 250, base: 100), 270)
        XCTAssertEqual(FirstUnread.windowSize(unread: 5_000, base: 100), FirstUnread.maximumWindow)
    }
}
