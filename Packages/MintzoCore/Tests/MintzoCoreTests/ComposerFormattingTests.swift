import Foundation
import XCTest

@testable import MintzoCore

final class ComposerFormattingTests: XCTestCase {
    private func apply(_ mark: ComposerFormatting.Mark, to text: String, _ selected: String) -> (String, String)? {
        guard let found = text.range(of: selected),
            let edit = ComposerFormatting.toggle(mark, in: text, selection: NSRange(found, in: text)),
            let selection = Range(edit.selection, in: edit.text)
        else { return nil }
        return (edit.text, String(edit.text[selection]))
    }

    func testWrapsTheSelection() throws {
        let result = try XCTUnwrap(apply(.strong, to: "say hello now", "hello"))
        XCTAssertEqual(result.0, "say *hello* now")
        XCTAssertEqual(result.1, "*hello*")
        XCTAssertEqual(MessageStyling.unstyled(result.0), "say hello now")
    }

    func testLeavesTheBlanksOfTheSelectionOutsideTheDirectives() throws {
        let result = try XCTUnwrap(apply(.emphasis, to: "say hello now", " hello "))
        XCTAssertEqual(result.0, "say _hello_ now")
    }

    func testTakesTheDirectivesOffWhenTheSelectionHasThem() throws {
        let result = try XCTUnwrap(apply(.strong, to: "say *hello* now", "*hello*"))
        XCTAssertEqual(result.0, "say hello now")
        XCTAssertEqual(result.1, "hello")
    }

    func testTakesTheDirectivesOffWhenTheyAreRightOutsideTheSelection() throws {
        let result = try XCTUnwrap(apply(.strike, to: "say ~hello~ now", "hello"))
        XCTAssertEqual(result.0, "say hello now")
        XCTAssertEqual(result.1, "hello")
    }

    func testAnotherDirectiveIsAddedInsteadOfRemoved() throws {
        let result = try XCTUnwrap(apply(.emphasis, to: "say *hello* now", "*hello*"))
        XCTAssertEqual(result.0, "say _*hello*_ now")
        XCTAssertEqual(result.1, "_*hello*_")
    }

    func testEveryLineIsMarkedOnItsOwn() throws {
        let result = try XCTUnwrap(apply(.monospace, to: "a\n\nb c", "a\n\nb c"))
        XCTAssertEqual(result.0, "`a`\n\n`b c`")
        let undone = try XCTUnwrap(apply(.monospace, to: result.0, result.0))
        XCTAssertEqual(undone.0, "a\n\nb c")
    }

    func testSelectionsAreCountedInUTF16AfterEmoji() throws {
        let result = try XCTUnwrap(apply(.strong, to: "😀 hi", "hi"))
        XCTAssertEqual(result.0, "😀 *hi*")
        XCTAssertEqual(result.1, "*hi*")
    }

    func testADirectiveInsideAWordIsNotTakenOff() throws {
        let result = try XCTUnwrap(apply(.emphasis, to: "snake_case_name", "case"))
        XCTAssertEqual(result.0, "snake__case__name")
    }

    func testNothingToMark() {
        XCTAssertNil(ComposerFormatting.toggle(.strong, in: "hello", selection: NSRange(location: 2, length: 0)))
        XCTAssertNil(apply(.strong, to: "a   b", "   "))
    }
}
