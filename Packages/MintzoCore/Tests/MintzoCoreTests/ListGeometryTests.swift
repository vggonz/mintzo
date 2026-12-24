import XCTest
@testable import MintzoCore

final class ListGeometryTests: XCTestCase {
    private let ids = ["a", "b", "c", "d"]

    private func geometry(_ heights: [CGFloat] = [100, 40, 60, 80]) -> ListGeometry {
        ListGeometry(heights: heights, spacing: 2, topPadding: 8, bottomPadding: 8)
    }

    func testRowsAreStackedWithSpacingAndPadding() {
        let list = geometry()
        XCTAssertEqual(list.tops, [8, 110, 152, 214])
        XCTAssertEqual(list.contentHeight, 8 + 100 + 2 + 40 + 2 + 60 + 2 + 80 + 8)
        XCTAssertEqual(ListGeometry(heights: [], spacing: 2, topPadding: 8, bottomPadding: 8).contentHeight, 16)
    }

    func testTheRowsInABandAreTheOnesThatOverlapIt() {
        let list = geometry()
        XCTAssertEqual(list.indices(intersecting: 0, 50), 0..<1)
        XCTAssertEqual(list.indices(intersecting: 100, 160), 0..<3)
        // The gap between two rows belongs to neither.
        XCTAssertEqual(list.indices(intersecting: 108.5, 109.5), 1..<1)
        XCTAssertEqual(list.indices(intersecting: 1_000, 1_200), 4..<4)
        XCTAssertEqual(list.indices(intersecting: 50, 50), 0..<0)
    }

    func testTheReaderStaysOnTheSameLineWhenARowAboveGrows() {
        let before = geometry()
        // The top of what is visible is 30 points into "b".
        let anchor = ListPlacement.anchor(ids: ids, geometry: before, visibleTop: before.top(of: 1) + 30)
        XCTAssertEqual(anchor, ListAnchor(id: "b", offset: 30))
        let after = geometry([350, 40, 60, 80])
        XCTAssertEqual(ListPlacement.visibleTop(for: anchor!, ids: ids, geometry: after), after.top(of: 1) + 30)
        XCTAssertEqual(after.top(of: 1) - before.top(of: 1), 250)
    }

    func testTheReaderStaysPutWhenRowsAreAddedAbove() {
        let before = geometry()
        let anchor = ListPlacement.anchor(ids: ids, geometry: before, visibleTop: 120)!
        let newIds = ["x", "y"] + ids
        let after = geometry([30, 500, 100, 40, 60, 80])
        let top = ListPlacement.visibleTop(for: anchor, ids: newIds, geometry: after)!
        // "b" is now the 4th row: what was at 120 in "b" is still at the same distance from it.
        XCTAssertEqual(top - after.top(of: 3), 120 - before.top(of: 1))
    }

    func testAnchorOnAGapTakesTheNextRowAndARemovedRowHasNoPlace() {
        let list = geometry()
        let gap = ListPlacement.anchor(ids: ids, geometry: list, visibleTop: 109)!
        XCTAssertEqual(gap, ListAnchor(id: "b", offset: -1))
        XCTAssertNil(ListPlacement.visibleTop(for: gap, ids: ["a", "c", "d"], geometry: geometry([100, 60, 80])))
        XCTAssertNil(ListPlacement.anchor(ids: ids, geometry: list, visibleTop: list.contentHeight + 50))
        XCTAssertNil(ListPlacement.anchor(ids: [], geometry: geometry([]), visibleTop: 0))
    }

    func testARowAboveTheMessagesIsNeverTheAnchor() {
        // "a" is a button above the messages; the reader is looking at it and, under it, at the start of "b".
        let before = geometry()
        let anchor = ListPlacement.anchor(ids: ids, geometry: before, visibleTop: 40, minimumIndex: 1)!
        XCTAssertEqual(anchor, ListAnchor(id: "b", offset: 40 - before.top(of: 1)))
        // Messages arrive between the button and "b": "b" stays where it was on screen.
        let newIds = ["a", "x", "y", "b", "c", "d"]
        let after = geometry([100, 500, 300, 40, 60, 80])
        let top = ListPlacement.visibleTop(for: anchor, ids: newIds, geometry: after)!
        XCTAssertEqual(top - after.top(of: 3), 40 - before.top(of: 1))
        XCTAssertEqual(ListPlacement.anchor(ids: ids, geometry: before, visibleTop: 40)?.id, "a")
    }

    func testTheOffsetStaysWithinTheContent() {
        // 400 points of content in a 300 point viewport with a 50 point bar above and a 70 point composer below.
        func clamp(_ offset: CGFloat) -> CGFloat {
            ListPlacement.clamp(
                offset: offset, contentHeight: 400, viewportHeight: 300, insetTop: 50, insetBottom: 70)
        }
        XCTAssertEqual(clamp(-500), -50)
        XCTAssertEqual(clamp(10), 10)
        XCTAssertEqual(clamp(900), 170)
        XCTAssertEqual(
            ListPlacement.endOffset(contentHeight: 400, viewportHeight: 300, insetTop: 50, insetBottom: 70), 170)
        // Content that fits has nowhere to scroll.
        XCTAssertEqual(
            ListPlacement.endOffset(contentHeight: 100, viewportHeight: 300, insetTop: 50, insetBottom: 70), -50)
    }

    func testShortContentSitsAtTheBottomOfTheViewport() {
        // 220 points of rows, spacing and padding in a 600 point band: 380 points of space go above.
        let heights: [CGFloat] = [100, 40, 60]
        let padding = ListPlacement.topPadding(heights: heights, spacing: 2, padding: 8, visibleHeight: 600)
        XCTAssertEqual(padding, 8 + (600 - (100 + 40 + 60 + 4 + 16)))
        let list = ListGeometry(heights: heights, spacing: 2, topPadding: padding, bottomPadding: 8)
        XCTAssertEqual(list.contentHeight, 600)
        // Content taller than the band is not moved.
        XCTAssertEqual(ListPlacement.topPadding(heights: [900], spacing: 2, padding: 8, visibleHeight: 600), 8)
        XCTAssertEqual(ListPlacement.topPadding(heights: [], spacing: 2, padding: 8, visibleHeight: 600), 8)
    }

    func testARowIsCenteredInTheVisiblePartWithinTheContent() {
        let list = ListGeometry(heights: Array(repeating: 100, count: 20), spacing: 0, topPadding: 0, bottomPadding: 0)
        func offset(of index: Int) -> CGFloat {
            ListPlacement.centeringOffset(
                of: index, geometry: list, viewportHeight: 700, insetTop: 100, insetBottom: 100)
        }
        // The visible band is 500 points high: row 10 (1000...1100) is centered when the band starts at 800.
        XCTAssertEqual(offset(of: 10), 800 - 100)
        // The first and the last rows can't be centered: the offset stops at the ends.
        XCTAssertEqual(offset(of: 0), -100)
        XCTAssertEqual(offset(of: 19), 2_000 + 100 - 700)
    }
}
