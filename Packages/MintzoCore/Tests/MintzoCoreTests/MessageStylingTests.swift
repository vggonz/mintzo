import XCTest

@testable import MintzoCore

final class MessageStylingTests: XCTestCase {
    private typealias Style = MessageStyling.Style

    /// The styled stretches of `text` as readable pairs.
    private func styled(_ text: String) -> [String] {
        MessageStyling.runs(in: text).map { run in
            var names: [String] = []
            if run.style.contains(.strong) { names.append("strong") }
            if run.style.contains(.emphasis) { names.append("emphasis") }
            if run.style.contains(.strike) { names.append("strike") }
            if run.style.contains(.monospace) { names.append("mono") }
            return "\(text[run.range]):\(names.joined(separator: "+"))"
        }
    }

    func testEachDirectiveStylesItsText() {
        XCTAssertEqual(styled("*strong*"), ["*strong*:strong"])
        XCTAssertEqual(styled("_emphasis_"), ["_emphasis_:emphasis"])
        XCTAssertEqual(styled("~strike~"), ["~strike~:strike"])
        XCTAssertEqual(styled("`mono`"), ["`mono`:mono"])
        XCTAssertEqual(styled("a *b* c _d_"), ["*b*:strong", "_d_:emphasis"])
        XCTAssertEqual(styled("*two words*"), ["*two words*:strong"])
    }

    func testDirectivesThatBreakTheRulesStyleNothing() {
        for text in [
            "not strong*", "*not strong", "*not \n strong*", "*not *strong", "**", "***", "****", "* spaced *", "snake_case_name",
            "a*b*c", "2*3*4", "", "*",
        ] {
            XCTAssertEqual(styled(text), [], text)
        }
    }

    func testTheOpeningDirectiveCanFollowWhitespaceOrAnotherOpeningDirective() {
        XCTAssertEqual(styled("*strong*plain*"), ["*strong*:strong"])
        XCTAssertEqual(styled("* plain *strong*"), ["*strong*:strong"])
        XCTAssertEqual(styled("(*strong*)"), [])
        XCTAssertEqual(styled("line\n*next line*"), ["*next line*:strong"])
        XCTAssertEqual(styled("~*both*~"), ["~:strike", "*both*:strong+strike", "~:strike"])
        XCTAssertEqual(styled("~*not closed*"), ["*not closed*:strong"])
    }

    func testSpansNest() {
        XCTAssertEqual(styled("*_both_*"), ["*:strong", "_both_:strong+emphasis", "*:strong"])
        XCTAssertEqual(styled("*bold _and italic_ text*"), ["*bold :strong", "_and italic_:strong+emphasis", " text*:strong"])
        XCTAssertEqual(styled("_*a*_ ~b~"), ["_:emphasis", "*a*:strong+emphasis", "_:emphasis", "~b~:strike"])
    }

    func testMonospaceKeepsItsContentPlainButCanBeStyledFromOutside() {
        XCTAssertEqual(styled("`*mono*`"), ["`*mono*`:mono"])
        XCTAssertEqual(styled("*`mono bold`*"), ["*:strong", "`mono bold`:strong+mono", "*:strong"])
        XCTAssertEqual(styled("`a _b_ c`"), ["`a _b_ c`:mono"])
    }

    func testSpansDoNotCrossLines() {
        XCTAssertEqual(styled("*one\ntwo*"), [])
        XCTAssertEqual(styled("*one*\n*two*"), ["*one*:strong", "*two*:strong"])
        XCTAssertEqual(styled("_a_\r\n_b_"), ["_a_:emphasis", "_b_:emphasis"])
    }

    func testStylesFollowCharactersNotBytes() {
        XCTAssertEqual(styled("*héllo 👋*"), ["*héllo 👋*:strong"])
        XCTAssertEqual(styled("👍 _ok_"), ["_ok_:emphasis"])
    }

    func testTheDirectivesAreLeftOutOfPlainText() {
        XCTAssertEqual(MessageStyling.unstyled("a *b* _c_ ~d~ `e`"), "a b c d e")
        XCTAssertEqual(MessageStyling.unstyled("`*mono*` and *`bold`*"), "*mono* and bold")
        XCTAssertEqual(MessageStyling.unstyled("2*3*4 not strong*"), "2*3*4 not strong*")
        XCTAssertEqual(MessageStyling.unstyled("*one*\n_two_"), "one\ntwo")
    }

    func testAnAddressInsideASpanIsStillALink() {
        let text = "*https://example.org/a*"
        XCTAssertEqual(MessageText.links(in: text).map { String(text[$0.range]) }, ["https://example.org/a"])
        let tilde = "~www.example.org~ and _https://example.org/x_y_"
        XCTAssertEqual(
            MessageText.links(in: tilde).map { String(tilde[$0.range]) }, ["www.example.org", "https://example.org/x_y"])
    }

    func testHostileTextsAreHandledQuickly() {
        let started = Date()
        _ = MessageStyling.runs(in: String(repeating: "*_~` a", count: 3_000))
        _ = MessageStyling.runs(in: String(repeating: "*a ", count: 6_000))
        _ = MessageStyling.runs(in: String(repeating: "*", count: 19_000))
        _ = MessageStyling.unstyled(String(repeating: "*_~`", count: 4_000))
        XCTAssertEqual(MessageStyling.runs(in: "*a*" + String(repeating: "x", count: 30_000)), [])
        XCTAssertLessThan(Date().timeIntervalSince(started), 20)
    }
}
