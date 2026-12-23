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

    // A phrase taken from the middle of a longer message, as another client writes it.
    private let original = "I looked at the details page and it works. Can we have that in the three dot menu too? "
        + "It would save a tap."
    private let phrase = "Can we have that in the three dot menu too?"

    func testAPhraseFromTheMiddleOfAMessageMatches() {
        let list = candidates("Unrelated", original)
        let match = QuoteResolver.resolve(quote: phrase, candidates: list)
        XCTAssertEqual(match, QuoteResolver.Match(id: 2, tier: .contained))
    }

    func testEllipsesAndQuotationMarksAroundTheQuoteAreIgnored() {
        let list = candidates("Unrelated", original)
        for quote in [
            "… \(phrase)", "...\(phrase)", "\(phrase)…", "\(phrase)...", "… \(phrase) …", "[...] \(phrase) [...]",
            "\"\(phrase)\"", "“\(phrase)”", "«\(phrase)»", "“… \(phrase)…”",
        ] {
            XCTAssertEqual(QuoteResolver.match(quote: quote, candidates: list), 2, quote)
        }
    }

    func testCutMarksPointToTheEndThatWasCut() {
        let list = candidates("one two three four five", "five four three two one")
        XCTAssertEqual(QuoteResolver.resolve(quote: "one two…", candidates: list)?.tier, .start)
        XCTAssertEqual(QuoteResolver.resolve(quote: "…four five", candidates: list)?.tier, .end)
        XCTAssertEqual(QuoteResolver.resolve(quote: "…four five", candidates: list)?.id, 1)
    }

    func testTypographyAccentsAndInvisibleCharactersDoNotGetInTheWay() {
        let list = candidates("Don’t panic — it’s only café talk, and it’s “fine” \u{00A0}really")
        XCTAssertEqual(QuoteResolver.match(quote: "Don't panic - it's only cafe talk", candidates: list), 1)
        XCTAssertEqual(QuoteResolver.match(quote: "it's \"fine\" really", candidates: list), 1)
        XCTAssertEqual(QuoteResolver.match(quote: "only caf\u{200B}é talk", candidates: list), 1)
    }

    func testAMultiLinePhraseMatchesAcrossLineBreaks() {
        let list = candidates("First line of it\nsecond line of it\nthird")
        XCTAssertEqual(QuoteResolver.match(quote: "line of it\nsecond line", candidates: list), 1)
    }

    func testPunctuationIsLeftOutOnlyAsALastResort() {
        let list = candidates("Well, it's fine; we'll see (maybe) tomorrow!")
        let loose = QuoteResolver.resolve(quote: "its fine well see maybe", candidates: list)
        XCTAssertEqual(loose, QuoteResolver.Match(id: 1, tier: .loose))
        XCTAssertEqual(QuoteResolver.resolve(quote: "we'll see", candidates: list)?.tier, .contained)
        XCTAssertNil(QuoteResolver.match(quote: "a, b", candidates: candidates("a b c d e f")))
    }

    func testAStricterTierWinsOverANewerLooserOne() {
        let list = candidates("It's fine really", "see: it's fine, really, ok")
        XCTAssertEqual(QuoteResolver.resolve(quote: "it's fine, really", candidates: list), .init(id: 2, tier: .contained))
    }

    func testSearchWordsSkipTheEdgesAndKeepWholeWords() {
        XCTAssertEqual(
            Set(QuoteResolver.searchWords(of: "… ave that in the three dot menu to")),
            ["that", "the", "three", "dot", "menu"])
        XCTAssertEqual(QuoteResolver.searchWords(of: "don't panic"), ["panic"])
        XCTAssertEqual(QuoteResolver.searchWords(of: "…"), [])
        XCTAssertEqual(QuoteResolver.searchWords(of: String(repeating: "word ", count: 100)).count, 8)
    }

    func testShapeDescribesTheQuoteWithoutRevealingIt() {
        let shape = QuoteResolver.shape(of: "“… secret text…”\n")
        XCTAssertEqual(shape, "len=17 lines=2 first=U+201C last=U+201D nonASCII=4 invisible=0")
        XCTAssertFalse(shape.contains("secret"))
        XCTAssertTrue(QuoteResolver.shape(of: "a\u{200B}b").hasSuffix("invisible=1"))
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

    func testNothingUnreadMeansNoTarget() {
        XCTAssertNil(FirstUnread.messageId(in: [row(1, at: 0), row(2, at: 1)], unreadCount: 0))
        XCTAssertNil(FirstUnread.messageId(in: [], unreadCount: 3))
    }

    func testOneUnreadIsTheNewestIncomingMessage() {
        let list = [row(1, at: 0), row(2, at: 1), row(3, at: 2)]
        XCTAssertEqual(FirstUnread.messageId(in: list, unreadCount: 1), 3)
    }

    func testSeveralUnreadPointToTheOldestOfThem() {
        let list = [row(1, at: 0), row(2, at: 1), row(3, at: 2), row(4, at: 3)]
        XCTAssertEqual(FirstUnread.messageId(in: list, unreadCount: 3), 2)
    }

    func testOutgoingAndTakenBackMessagesAreNotCounted() {
        let list = [
            row(1, at: 0), row(2, at: 1), row(3, at: 2, .outgoing), row(4, at: 3, retracted: true), row(5, at: 4),
        ]
        XCTAssertEqual(FirstUnread.messageId(in: list, unreadCount: 2), 2)
    }

    func testMoreUnreadThanLoadedLandsOnTheOldestIncomingMessage() {
        let list = [row(1, at: 0, .outgoing), row(2, at: 1), row(3, at: 2)]
        XCTAssertEqual(FirstUnread.messageId(in: list, unreadCount: 50), 2)
    }

    func testOnlyOutgoingMessagesLoadedMeansNoTarget() {
        XCTAssertNil(FirstUnread.messageId(in: [row(1, at: 0, .outgoing)], unreadCount: 2))
    }

    func testTheWindowGrowsToReachTheFirstUnreadMessageUpToACap() {
        XCTAssertEqual(FirstUnread.windowSize(unread: 0, base: 100), 100)
        XCTAssertEqual(FirstUnread.windowSize(unread: 30, base: 100), 100)
        XCTAssertEqual(FirstUnread.windowSize(unread: 250, base: 100), 270)
        XCTAssertEqual(FirstUnread.windowSize(unread: 5_000, base: 100), FirstUnread.maximumWindow)
    }
}
