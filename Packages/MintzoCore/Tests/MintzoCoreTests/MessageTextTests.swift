import XCTest

@testable import MintzoCore

final class MessageTextTests: XCTestCase {
    func testActionMessageIsRecognisedOnlyWithTheExactPrefix() {
        XCTAssertEqual(MessageText.action(in: "/me waves"), "waves")
        XCTAssertEqual(MessageText.action(in: "/me   waves  "), "waves")
        XCTAssertNil(MessageText.action(in: "/me"))
        XCTAssertNil(MessageText.action(in: "/me "))
        XCTAssertNil(MessageText.action(in: "/meow"))
        XCTAssertNil(MessageText.action(in: "hello /me waves"))
        XCTAssertNil(MessageText.action(in: "/ME waves"))
    }

    private func addresses(_ text: String) -> [String] { MessageText.links(in: text).map { String(text[$0.range]) } }

    func testWebAddressesAreFoundWithoutTheirSurroundingPunctuation() {
        XCTAssertEqual(addresses("see https://example.org/a?b=1."), ["https://example.org/a?b=1"])
        XCTAssertEqual(addresses("(http://example.org/path)"), ["http://example.org/path"])
        XCTAssertEqual(addresses("<https://example.org>, and www.example.com!"), ["https://example.org", "www.example.com"])
        XCTAssertEqual(addresses("https://example.org/wiki/Mint_(plant)"), ["https://example.org/wiki/Mint_(plant)"])
        XCTAssertEqual(addresses("a\nhttps://one.example\nhttps://two.example"), ["https://one.example", "https://two.example"])
    }

    func testAnAddressWithoutAWebSchemeIsNotALink() {
        XCTAssertTrue(addresses("javascript:alert(1) file:///etc/passwd tel:123 mailto:a@b.org xmppfoo:a@b.org").isEmpty)
        XCTAssertTrue(addresses("example.org and https:// and http://nodot and wwwfoo.bar").isEmpty)
        XCTAssertTrue(addresses("").isEmpty)
    }

    func testXmppLinksAreLinkedOnlyWhenTheyAreWellFormed() {
        XCTAssertEqual(
            addresses("join xmpp:room@conference.example.org?join; or (xmpp:ana@example.org)."),
            ["xmpp:room@conference.example.org?join", "xmpp:ana@example.org"])
        XCTAssertEqual(MessageText.links(in: "XMPP:ana@example.org").map(\.isWeb), [false])
        XCTAssertTrue(addresses("xmpp: and xmpp:@example.org and xmpp:a b@c.org and xmpp://example.org").isEmpty)
    }

    func testAddressWithoutSchemeGetsHttps() {
        let links = MessageText.links(in: "go to WWW.Example.com/x")
        XCTAssertEqual(links.map(\.url.absoluteString), ["https://WWW.Example.com/x"])
    }

    func testHostileLongWordsAreRejectedQuickly() {
        let started = Date()
        XCTAssertTrue(MessageText.links(in: String(repeating: ")", count: 200_000)).isEmpty)
        XCTAssertTrue(MessageText.links(in: "https://example.org/" + String(repeating: "a", count: 5_000)).isEmpty)
        XCTAssertEqual(addresses("https://example.org/a" + String(repeating: ")", count: 500)), ["https://example.org/a"])
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    // MARK: Quotes

    func testAQuoteIsSeparatedFromTheReply() {
        XCTAssertEqual(
            MessageText.blocks(in: "> We should bake a cake\n\nGood idea"),
            [.quote(author: nil, text: "We should bake a cake"), .text("Good idea")])
        XCTAssertEqual(
            MessageText.blocks(in: "> Anna wrote:\n> first line\n> second line\nand my answer"),
            [.quote(author: "Anna", text: "first line\nsecond line"), .text("and my answer")])
        XCTAssertEqual(
            MessageText.blocks(in: "before\n> quoted\nafter"),
            [.text("before"), .quote(author: nil, text: "quoted"), .text("after")])
        XCTAssertEqual(MessageText.blocks(in: ">no space\r\n>\r\n> next"), [.quote(author: nil, text: "no space\n\nnext")])
    }

    func testOnlyTheFirstLevelOfQuotesIsKept() {
        XCTAssertEqual(
            MessageText.blocks(in: "> > older\n> Anna wrote:\n> recent\nreply"),
            [.quote(author: "Anna", text: "recent"), .text("reply")])
        XCTAssertEqual(
            MessageText.blocks(in: ">> older\n>>> oldest\n> recent\n\nreply"),
            [.quote(author: nil, text: "recent"), .text("reply")])
        XCTAssertEqual(MessageText.blocks(in: "> one\n>> deep\n> two"), [.quote(author: nil, text: "one\ntwo")])
    }

    func testAMessageOfOnlyDeepQuotesIsNotLeftBlank() {
        XCTAssertEqual(MessageText.blocks(in: ">> older\n>> older still"), [.quote(author: nil, text: "older\nolder still")])
    }

    func testTextWithoutQuoteLinesIsReturnedUntouched() {
        XCTAssertEqual(MessageText.blocks(in: "a > b and 3 > 2"), [.text("a > b and 3 > 2")])
        XCTAssertEqual(MessageText.blocks(in: " > indented\n\nplain  "), [.text(" > indented\n\nplain  ")])
        XCTAssertEqual(MessageText.blocks(in: ""), [.text("")])
    }

    func testPreviewsDropTheQuotes() {
        XCTAssertEqual(MessageText.withoutQuotes("> Anna wrote:\n> hi\n\nhello back"), "hello back")
        XCTAssertEqual(MessageText.withoutQuotes("> only a quote"), "only a quote")
        XCTAssertEqual(MessageText.withoutQuotes("> > older\n> recent\nreply"), "reply")
        XCTAssertEqual(MessageText.withoutQuotes("plain"), "plain")
    }

    func testALineOfThreeBackticksStartsACodeBlock() {
        XCTAssertEqual(
            MessageText.blocks(in: "look:\n```swift\nlet a = 1 > 0\n> not a quote\n```\ndone"),
            [.text("look:"), .preformatted("let a = 1 > 0\n> not a quote"), .text("done")])
        XCTAssertEqual(MessageText.blocks(in: "```\nno end\n\nstill code"), [.preformatted("no end\n\nstill code")])
        XCTAssertEqual(MessageText.blocks(in: "> quoted\n```\ncode\n```\n>> deep"), [.quote(author: nil, text: "quoted"), .preformatted("code")])
    }

    func testBackticksThatDoNotMakeABlockStayText() {
        XCTAssertEqual(MessageText.blocks(in: "```inline```"), [.text("```inline```")])
        XCTAssertEqual(MessageText.blocks(in: "a ``` b"), [.text("a ``` b")])
        XCTAssertEqual(MessageText.blocks(in: "x\n ```\ny"), [.text("x\n ```\ny")])
    }

    func testTheSummaryHasNoQuotesAndNoDirectives() {
        XCTAssertEqual(MessageText.summary("> Anna wrote:\n> *hi*\n\nI _agree_"), "I agree")
        XCTAssertEqual(MessageText.summary("> only *a* quote"), "only a quote")
        XCTAssertEqual(MessageText.summary("run `ls`\n```\na *b* c\n```"), "run ls\na *b* c")
        XCTAssertEqual(MessageText.withoutQuotes("run `ls`\n```\ncode\n```"), "run `ls`\ncode")
        XCTAssertEqual(MessageText.summary("plain"), "plain")
    }

    func testHostileQuoteBodiesAreHandledQuickly() {
        let started = Date()
        XCTAssertEqual(MessageText.blocks(in: String(repeating: ">", count: 90_000)).count, 1)
        _ = MessageText.blocks(in: String(repeating: "> a\n", count: 20_000))
        _ = MessageText.blocks(in: String(repeating: "```\na\n", count: 15_000))
        let long = String(repeating: "x", count: 200_000) + "\n> q"
        XCTAssertEqual(MessageText.blocks(in: long), [.text(long)])
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }
}
