import Foundation
import XCTest

@testable import MintzoCore

final class MentionsTests: XCTestCase {
    private func query(_ text: String, caret: Int? = nil) -> Mentions.Query? {
        Mentions.query(in: text, caret: caret ?? text.utf16.count)
    }

    func testQueryFindsTheMentionBeingTyped() {
        XCTAssertEqual(query("@")?.text, "")
        XCTAssertEqual(query("hi @An")?.text, "An")
        XCTAssertEqual(query("hi @An")?.range, NSRange(location: 3, length: 3))
        XCTAssertEqual(query("(@An")?.text, "An")
        XCTAssertEqual(query("hi @An there", caret: 6)?.text, "An")
    }

    func testQueryIgnoresWhatIsNotAMentionInTheMaking() {
        XCTAssertNil(query("anna@example.org"))
        XCTAssertNil(query("hi @Anna "))
        XCTAssertNil(query("hi @An there"))
        XCTAssertNil(query("no at sign"))
        XCTAssertNil(query("@" + String(repeating: "a", count: 60)))
    }

    func testQueryCountsInUTF16AfterEmoji() {
        let text = "😀 @Jo"
        let found = query(text)
        XCTAssertEqual(found?.range, NSRange(location: 3, length: 3))
        XCTAssertEqual(found?.text, "Jo")
    }

    func testCompleteReplacesTheQueryAndPutsTheCaretAfterIt() throws {
        let text = "hi @An"
        let result = Mentions.complete(try XCTUnwrap(query(text)), with: "Anna Smith", in: text)
        XCTAssertEqual(result.text, "hi @Anna Smith ")
        XCTAssertEqual(result.caret, result.text.utf16.count)
    }

    func testCompleteDoesNotAddASecondSpace() throws {
        let text = "hi @An there"
        let result = Mentions.complete(try XCTUnwrap(query(text, caret: 6)), with: "Anna", in: text)
        XCTAssertEqual(result.text, "hi @Anna there")
        XCTAssertEqual(result.caret, "hi @Anna ".utf16.count)
    }

    func testCompleteBeforeALineBreakKeepsTheCaretOnItsLine() throws {
        let text = "hi @An\nnext"
        let result = Mentions.complete(try XCTUnwrap(query(text, caret: 6)), with: "Anna", in: text)
        XCTAssertEqual(result.text, "hi @Anna\nnext")
        XCTAssertEqual(result.caret, "hi @Anna".utf16.count)
    }

    func testNoMentionIsBeingTypedInTheMiddleOfAWord() {
        XCTAssertNil(Mentions.query(in: "hi @alice", caret: 6))
        XCTAssertEqual(Mentions.query(in: "hi @al, bye", caret: 6)?.text, "al")
    }

    func testCandidatesPutPrefixesFirstIgnoringCaseAndAccents() {
        let names = ["Beatriz", "Álvaro", "alba", "Gabriela", "Me"]
        XCTAssertEqual(Mentions.candidates(matching: "al", among: names), ["alba", "Álvaro"])
        XCTAssertEqual(Mentions.candidates(matching: "ri", among: names), ["Beatriz", "Gabriela"])
        XCTAssertEqual(Mentions.candidates(matching: "", among: names, excluding: "me", limit: 2), ["alba", "Álvaro"])
    }

    func testRangesFindAtMentionsWithWordBoundaries() {
        let text = "Hello @Anna, and @Annabel. @anna!"
        let found = Mentions.ranges(of: ["Anna"], in: text).map { String(text[$0]) }
        XCTAssertEqual(found, ["@Anna", "@anna"])
    }

    func testRangesPreferTheLongestNickname() {
        let text = "@Anna Smith wrote"
        let found = Mentions.ranges(of: ["Anna", "Anna Smith"], in: text).map { String(text[$0]) }
        XCTAssertEqual(found, ["@Anna Smith"])
    }

    func testBareNicknameCountsOnlyWhenAllowedAndLongEnough() {
        XCTAssertTrue(Mentions.isMentioned("denibol", in: "denibol: are you there?"))
        XCTAssertFalse(Mentions.isMentioned("denibol", in: "denibolito is here"))
        XCTAssertFalse(Mentions.isMentioned("Al", in: "Al is here"))
        XCTAssertTrue(Mentions.isMentioned("Al", in: "ping @Al"))
        XCTAssertTrue(Mentions.ranges(of: ["denibol"], in: "denibol").isEmpty)
    }

    func testAnAddressIsNotAMention() {
        XCTAssertFalse(Mentions.isMentioned("anna", in: "write to bob@anna.example"))
    }
}
