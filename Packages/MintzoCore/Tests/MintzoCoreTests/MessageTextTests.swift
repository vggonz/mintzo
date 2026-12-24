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

    func testOnlyTheSchemesOfTheTableAreLinks() {
        XCTAssertTrue(addresses("javascript:alert(1) file:///etc/passwd tel:123 sms:123 data:text/html,x xmppfoo:a@b.org mailtofoo:a@b.org").isEmpty)
        XCTAssertTrue(addresses("example.org and https:// and http://nodot and wwwfoo.bar and ana@example.org").isEmpty)
        XCTAssertTrue(addresses("").isEmpty)
    }

    func testMailtoLinksAreLinkedWithOnlyTheAddress() {
        XCTAssertEqual(addresses("write to mailto:ana@example.org, please"), ["mailto:ana@example.org"])
        XCTAssertEqual(addresses("(mailto:ana@example.org)."), ["mailto:ana@example.org"])
        XCTAssertEqual(addresses("Mail:mailto:ana@example.org"), ["mailto:ana@example.org"])
        XCTAssertEqual(addresses("a\nMAILTO:Ana@Example.org\nb"), ["MAILTO:Ana@Example.org"])
        let text = "see MAILTO:Ana@Example.org?subject=x&bcc=eve@evil.example now"
        let links = MessageText.links(in: text)
        XCTAssertEqual(links.map(\.url.absoluteString), ["mailto:Ana@example.org"])
        XCTAssertEqual(links.map(\.isWeb), [false])
        XCTAssertEqual(links.map { String(text[$0.range]) }, ["MAILTO:Ana@Example.org?subject=x&bcc=eve@evil.example"])
        XCTAssertNil(MessageText.xmppLinkDiagnosis(in: text))
    }

    func testAMailtoThatIsNotOneAddressStaysPlainText() {
        XCTAssertTrue(addresses("mailto: and mailto:ana and mailto:ana@example and mailto:a@b.org,c@d.org and fooMAILTO:a@b.org").isEmpty)
        XCTAssertEqual(addresses("https://example.org/?u=mailto:a@b.org"), ["https://example.org/?u=mailto:a@b.org"])
        XCTAssertEqual(
            addresses("mailto:ana@example.org and xmpp:room@conference.example.org?join"),
            ["mailto:ana@example.org", "xmpp:room@conference.example.org?join"])
    }

    func testXmppLinksAreLinkedOnlyWhenTheyAreWellFormed() {
        XCTAssertEqual(
            addresses("join xmpp:room@conference.example.org?join; or (xmpp:ana@example.org)."),
            ["xmpp:room@conference.example.org?join", "xmpp:ana@example.org"])
        XCTAssertEqual(MessageText.links(in: "XMPP:ana@example.org").map(\.isWeb), [false])
        XCTAssertTrue(addresses("xmpp: and xmpp:@example.org and xmpp:a b@c.org and xmpp://example.org").isEmpty)
    }

    func testLinksInsideMarkedSpansAreFoundWithoutTheMarks() {
        XCTAssertEqual(addresses("run `https://example.org/a` now"), ["https://example.org/a"])
        XCTAssertEqual(addresses("`https://example.org/a`, `www.example.com`."), ["https://example.org/a", "www.example.com"])
        XCTAssertEqual(addresses("`curl https://example.org/a`"), ["https://example.org/a"])
        XCTAssertEqual(addresses("(`https://example.org/a`)"), ["https://example.org/a"])
        XCTAssertEqual(
            addresses("`xmpp:room@conference.example.org?join` and `mailto:ana@example.org`"),
            ["xmpp:room@conference.example.org?join", "mailto:ana@example.org"])
        XCTAssertEqual(
            addresses("*https://example.org/a* ~https://example.org/b~ _https://example.org/c_"),
            ["https://example.org/a", "https://example.org/b", "https://example.org/c"])
    }

    func testTheLinkInAMonospaceSpanLiesInsideTheStyledRun() {
        let text = "run `https://example.org/a` now"
        let runs = MessageStyling.runs(in: text)
        XCTAssertEqual(runs.map(\.style), [.monospace])
        guard let link = MessageText.links(in: text).first else { return XCTFail("no link") }
        XCTAssertEqual(String(text[link.range]), "https://example.org/a")
        XCTAssertTrue(runs[0].range.lowerBound <= link.range.lowerBound && link.range.upperBound <= runs[0].range.upperBound)
    }

    func testLinksInAFencedBlockAreFound() {
        let blocks = MessageText.blocks(in: "see:\n```\ncurl https://example.org/a\nxmpp:room@conference.example.org?join\n```")
        guard case .preformatted(let code)? = blocks.last else { return XCTFail("no code block: \(blocks)") }
        XCTAssertEqual(addresses(code), ["https://example.org/a", "xmpp:room@conference.example.org?join"])
    }

    func testAnXmppLinkInAMessageIsFoundAsTypedAndBehindAnEmojiOrADirectionMark() {
        let link = "xmpp:discuss@conference.sopranica.example?join"
        XCTAssertEqual(addresses("Hola, entra aquí:\n\n\(link)\n"), [link])
        XCTAssertEqual(addresses("🙂\(link)"), [link])
        XCTAssertEqual(addresses("\u{200E}\(link)"), [link])
    }

    func testInvisibleCharactersDoNotStopAnXmppLinkFromBeingOne() {
        let plain = "xmpp:discuss@conference.sopranica.example?join"
        let withSoftHyphen = "xmpp:discuss@conference.so\u{00AD}pranica.example?join"
        let withZeroWidth = "\u{200B}xmpp:discuss@conference.sopranica.example?join\u{200B}"
        let afterQuery = "xmpp:discuss@conference.sopranica.example?\u{200B}join"
        let joiners = "see xmpp:disc\u{200C}uss@conference.so\u{200D}pranica.example?jo\u{2060}in\u{200C} now"
        for text in [withSoftHyphen, withZeroWidth, afterQuery, "see \(withSoftHyphen) now", joiners, " \u{200C}\(plain)"] {
            let links = MessageText.links(in: text)
            XCTAssertEqual(links.count, 1, text)
            XCTAssertEqual(links.first?.url.absoluteString, plain, text)
            let linked = links.first.map { String(text[$0.range]) } ?? ""
            XCTAssertTrue(linked.unicodeScalars.starts(with: "xmpp:disc".unicodeScalars), text)
            XCTAssertFalse(linked.contains(" "), text)
        }
    }

    func testAnXmppLinkTouchingOtherTextIsFound() {
        let link = "xmpp:room@conference.example.org?join"
        XCTAssertEqual(addresses("Room:\(link)"), [link])
        XCTAssertEqual(addresses("[room](\(link))"), [link])
        XCTAssertEqual(addresses("(\(link))"), [link])
        XCTAssertEqual(addresses("-\(link)"), [link])
        XCTAssertEqual(addresses("\(link)."), [link])
    }

    func testAnXmppLinkAfterALetterOrInsideAWebAddressIsNotFound() {
        XCTAssertTrue(addresses("fooxmpp:room@conference.example.org?join").isEmpty)
        XCTAssertTrue(addresses("see 2xmpp:ana@example.org").isEmpty)
        XCTAssertEqual(addresses("https://example.org/?u=xmpp:a@b.org"), ["https://example.org/?u=xmpp:a@b.org"])
        XCTAssertTrue(addresses("https://nodot/?u=xmpp:a@b.org").isEmpty)
        XCTAssertEqual(addresses("www.example.org/?u=xmpp:a@b.org"), ["www.example.org/?u=xmpp:a@b.org"])
    }

    func testAnXmppLinkWithoutALocalPartStaysPlainText() {
        XCTAssertTrue(addresses("xmpp:chat.example.org?register;preauth=ABC123").isEmpty)
        XCTAssertTrue(addresses("\u{200B}xmpp:chat.example.org?register;preauth=ABC123").isEmpty)
    }

    func testTheDiagnosisExplainsAMissedXmppLinkWithoutQuotingIt() throws {
        XCTAssertNil(MessageText.xmppLinkDiagnosis(in: "nothing to see: here"))
        XCTAssertNil(MessageText.xmppLinkDiagnosis(in: "xmpp:room@conference.example.org?join"))
        XCTAssertNil(MessageText.xmppLinkDiagnosis(in: "xmpp:chat.example.org?register;preauth=ABC123"))
        let glued = try XCTUnwrap(MessageText.xmppLinkDiagnosis(in: "see fooxmpp:room@conference.example.org?join"))
        XCTAssertTrue(glued.contains("touchesLetter=true"), glued)
        XCTAssertFalse(glued.contains("conference"), glued)
        let odd = try XCTUnwrap(MessageText.xmppLinkDiagnosis(in: "xmpp:room@conferéncia.example.org\u{FFFC}?join"))
        XCTAssertTrue(odd.contains("parsed=false"), odd)
        XCTAssertTrue(odd.contains("U+00E9@"), odd)
        XCTAssertTrue(odd.contains("U+FFFC@"), odd)
        XCTAssertFalse(odd.contains("room"), odd)
    }

    func testTheLinkInTheReportedMessageIsFoundInEveryDress() {
        let link = "xmpp:discuss@conference.soprani.ca?join"
        let message = "That's a cheogram question, isn't it? Their chat is \(link)"
        XCTAssertEqual(addresses(message), [link])
        XCTAssertEqual(addresses("Their chat is `\(link)`"), [link])
        XCTAssertEqual(addresses("Their chat is <\(link)>."), [link])
        XCTAssertEqual(addresses("Their chat is (\(link))"), [link])
        XCTAssertEqual(addresses("Their chat is\n\(link)\n"), [link])
        XCTAssertEqual(addresses("Their chat is xmpp://discuss@conference.soprani.ca?join"), ["xmpp://discuss@conference.soprani.ca?join"])
        XCTAssertEqual(addresses("Their chat is xmpp:xmpp:discuss@conference.soprani.ca?join."), ["xmpp:xmpp:discuss@conference.soprani.ca?join"])
        XCTAssertNil(MessageText.xmppLinkDiagnosis(in: message))
        XCTAssertEqual(addresses("> \(message)\n> and more\n\nreply"), [link])
        XCTAssertEqual(addresses(link), [link])
        XCTAssertEqual(MessageText.links(in: link).map(\.url.absoluteString), [link])
        XCTAssertEqual(XMPPLink.parse(link)?.action, .join(password: nil))
        XCTAssertNil(MessageText.xmppLinkDiagnosis(in: link))
    }

    func testControlCharactersInsideALinkAreLeftOut() {
        for control in ["\u{0}", "\u{8}", "\u{1B}", "\u{7F}"] {
            let text = "see xmpp:disc\(control)uss@conference.soprani.ca?join now"
            let found = MessageText.links(in: text)
            XCTAssertEqual(found.map(\.url.absoluteString), ["xmpp:discuss@conference.soprani.ca?join"], control.debugDescription)
        }
    }

    func testTheDiagnosisGivesTheFailingStepAndTheShapeButNotTheAddress() throws {
        let port = try XCTUnwrap(MessageText.xmppLinkDiagnosis(in: "xmpp:room@conference.example.org:5222?join"))
        XCTAssertTrue(port.contains("failure=bad-domain"), port)
        XCTAssertTrue(port.contains("shape=L4:L4@L10.L7.L3:D4?L4"), port)
        XCTAssertFalse(port.contains("conference"), port)
        XCTAssertTrue(port.hasPrefix("xmpp: "), port)
        XCTAssertTrue(port.contains("user=L4 domain=L10.L7.L3:D4 query=L4"), port)
        XCTAssertTrue(port.contains("rejected=U+003A@22 in=domain"), port)
        XCTAssertFalse(port.contains("room"), port)
        let mail = try XCTUnwrap(MessageText.xmppLinkDiagnosis(in: "write mailto:ana@example now"))
        XCTAssertTrue(mail.hasPrefix("mailto: "), mail)
        XCTAssertTrue(mail.contains("failure=bad-domain"), mail)
        XCTAssertFalse(mail.contains("ana"), mail)
        let escape = try XCTUnwrap(MessageText.xmppLinkDiagnosis(in: "xmpp:ro%om@example.org\u{1C}x"))
        XCTAssertTrue(escape.contains("unusual=[U+001C@"), escape)
        XCTAssertEqual(MessageText.shape(of: "xmpp:a@b1.org\u{200B}"), "L4:L1@L1D1.L3<200B>")
        XCTAssertEqual(MessageText.shape(of: String(repeating: "a.", count: 100), limit: 12).count, 13)
    }

    // MARK: Segments of a long text

    private func rebuilt(_ segments: [MessageText.Segment]) -> String {
        segments.map { $0.text + $0.separator }.joined()
    }

    func testAShortTextIsASingleSegment() {
        XCTAssertEqual(MessageText.segments(of: "hello\nthere"), [.init(text: "hello\nthere")])
        XCTAssertEqual(MessageText.segments(of: ""), [.init(text: "")])
        let emoji = String(repeating: "👨‍👩‍👧‍👦", count: 400)
        XCTAssertEqual(MessageText.segments(of: emoji).count, 1)
    }

    func testALongTextIsCutAtLineBreaksAndPutsBackTogether() {
        let text = (1...250).map { "line \($0)" }.joined(separator: "\n")
        let segments = MessageText.segments(of: text)
        XCTAssertEqual(rebuilt(segments), text)
        XCTAssertGreaterThan(segments.count, 5)
        for segment in segments {
            XCTAssertLessThanOrEqual(segment.text.split(separator: "\n", omittingEmptySubsequences: false).count, 40)
            XCTAssertFalse(segment.text.last?.isWhitespace ?? false)
        }
        XCTAssertTrue(segments.dropLast().allSatisfy { $0.separator == "\n" })
        XCTAssertEqual(segments.last?.separator, "")
    }

    func testALongMessageIsShownInStretchesOfALimitedSizeAndAMediumOneWhole() {
        let medium = (1...30).map { "line \($0) of a message that is long but not too long" }.joined(separator: "\n")
        XCTAssertFalse(MessageText.isLong(medium))
        XCTAssertEqual(MessageText.displaySegments(of: medium), [.init(text: medium)])

        let log = (1...900).map {
            $0 % 7 == 0 ? "12:09:\($0 % 60) chat: placed offset=31481 content=32233 viewport=844 fromBottom=-92" : "line \($0): ok"
        }.joined(separator: "\n")
        XCTAssertTrue(MessageText.isLong(log))
        let stretches = MessageText.displaySegments(of: log)
        XCTAssertEqual(rebuilt(stretches), log)
        XCTAssertGreaterThan(stretches.count, MessageText.segments(of: log).count)
        for stretch in stretches {
            XCTAssertLessThanOrEqual(stretch.text.count, MessageText.displayLength)
            XCTAssertLessThanOrEqual(
                stretch.text.split(separator: "\n", omittingEmptySubsequences: false).count, MessageText.displayLines)
        }
    }

    func testABlankLineStartsTheNextSegmentInsteadOfEndingTheLast() {
        let segments = MessageText.segments(of: "a\nb\nc\n\nd\ne\nf", maxLength: 100, maxLines: 4)
        XCTAssertEqual(segments, [.init(text: "a\nb\nc", separator: "\n"), .init(text: "\nd\ne\nf")])
    }

    func testALongLineIsCutAfterASpaceAndAWordLongerThanTheLimitBetweenCharacters() {
        let prose = String(repeating: "word ", count: 5_000)
        let pieces = MessageText.segments(of: prose)
        XCTAssertEqual(rebuilt(pieces), prose)
        XCTAssertTrue(pieces.allSatisfy { $0.text.count <= 2_000 && $0.text.hasSuffix(" ") || $0.text == pieces.last?.text })

        let word = String(repeating: "x", count: 100_000)
        let started = Date()
        let chunks = MessageText.segments(of: word)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        XCTAssertEqual(rebuilt(chunks), word)
        XCTAssertEqual(chunks.count, 50)
    }

    func testACutNeverSplitsACharacterOrLeavesALineOfOnlySpaces() {
        let family = String(repeating: "👨‍👩‍👧‍👦", count: 3_000)
        let combining = String(repeating: "e\u{301}", count: 3_000)
        for text in [family, combining] {
            let pieces = MessageText.segments(of: text)
            XCTAssertEqual(rebuilt(pieces), text)
            XCTAssertGreaterThan(pieces.count, 1)
            XCTAssertTrue(pieces.allSatisfy { $0.text.count <= 2_000 })
            XCTAssertTrue(pieces.allSatisfy { piece in piece.text.unicodeScalars.count % (text == family ? 7 : 2) == 0 })
        }
        let indented = "   " + String(repeating: "x", count: 3_000)
        XCTAssertTrue(MessageText.segments(of: indented).first?.text.hasPrefix("   x") ?? false)
        let text = (1...120).map { $0 % 10 == 0 ? "" : "paragraph \($0)" }.joined(separator: "\n")
        let pieces = MessageText.segments(of: text)
        XCTAssertEqual(rebuilt(pieces), text)
        XCTAssertTrue(pieces.allSatisfy { $0.text.contains { !$0.isWhitespace } })
    }

    func testHostileTextWithXmppIsRejectedQuickly() {
        let started = Date()
        XCTAssertTrue(MessageText.links(in: String(repeating: "xmpp:", count: 40_000)).isEmpty)
        XCTAssertEqual(addresses(String(repeating: "\u{200B}", count: 200_000) + "xmpp:a@b.org"), ["xmpp:a@b.org"])
        XCTAssertTrue(MessageText.links(in: Array(repeating: "x:xmpp:a@b", count: 20_000).joined(separator: " ")).count <= 20_000)
        XCTAssertNil(MessageText.xmppLinkDiagnosis(in: String(repeating: "xmpp:", count: 40_000) + "é"))
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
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
