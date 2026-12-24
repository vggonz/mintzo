import Foundation

/// Where each row of a vertical list sits, worked out from the heights of its rows. The conversation measures every row
/// before it is shown, so positions are exact and never estimated.
public struct ListGeometry: Equatable, Sendable {
    public let heights: [CGFloat]
    public let spacing: CGFloat
    public let topPadding: CGFloat
    public let bottomPadding: CGFloat
    public let tops: [CGFloat]
    public let contentHeight: CGFloat

    public init(heights: [CGFloat], spacing: CGFloat, topPadding: CGFloat = 0, bottomPadding: CGFloat = 0) {
        self.heights = heights
        self.spacing = spacing
        self.topPadding = topPadding
        self.bottomPadding = bottomPadding
        var tops: [CGFloat] = []
        tops.reserveCapacity(heights.count)
        var y = topPadding
        for height in heights {
            tops.append(y)
            y += height + spacing
        }
        self.tops = tops
        // The spacing after the last row is not part of the content.
        self.contentHeight = heights.isEmpty ? topPadding + bottomPadding : y - spacing + bottomPadding
    }

    public var count: Int { heights.count }

    public func top(of index: Int) -> CGFloat { tops[index] }

    public func bottom(of index: Int) -> CGFloat { tops[index] + heights[index] }

    /// The rows that overlap the band from `minY` up to `maxY`.
    public func indices(intersecting minY: CGFloat, _ maxY: CGFloat) -> Range<Int> {
        guard !heights.isEmpty, maxY > minY else { return 0..<0 }
        let first = firstIndex(endingAfter: minY)
        var end = first
        while end < heights.count, tops[end] < maxY { end += 1 }
        return first..<end
    }

    /// The first row whose bottom is below `y`: the one at `y`, or the next one when `y` is in a gap. The count when
    /// `y` is below every row.
    public func firstIndex(endingAfter y: CGFloat) -> Int {
        var low = 0
        var high = heights.count
        while low < high {
            let middle = (low + high) / 2
            if bottom(of: middle) > y { high = middle } else { low = middle + 1 }
        }
        return low
    }
}

/// A place in a list that survives changes of the rows around it: a row, and how far the top of what is visible is
/// below the top of that row.
public struct ListAnchor: Equatable, Sendable {
    public var id: String
    public var offset: CGFloat

    public init(id: String, offset: CGFloat) {
        self.id = id
        self.offset = offset
    }
}

/// Keeps a reader where they were while the rows of a list change height, appear above them or are removed.
public enum ListPlacement {
    /// The anchor for what is visible from `visibleTop`: the first row at or after `minimumIndex` that is at least
    /// partly visible (rows before it, such as a button above the messages, are never anchors; the offset is then
    /// negative while they are on screen). `nil` for an empty list or a list scrolled past its last row.
    public static func anchor(
        ids: [String], geometry: ListGeometry, visibleTop: CGFloat, minimumIndex: Int = 0
    ) -> ListAnchor? {
        guard ids.count == geometry.count else { return nil }
        let index = max(geometry.firstIndex(endingAfter: visibleTop), minimumIndex)
        guard index < ids.count else { return nil }
        return ListAnchor(id: ids[index], offset: visibleTop - geometry.top(of: index))
    }

    /// The top of what is visible that puts the anchor's row back at the same distance. `nil` when the row is gone.
    public static func visibleTop(for anchor: ListAnchor, ids: [String], geometry: ListGeometry) -> CGFloat? {
        guard ids.count == geometry.count, let index = ids.firstIndex(of: anchor.id) else { return nil }
        return geometry.top(of: index) + anchor.offset
    }

    /// The scroll offset closest to `offset` that stays within the content. `insetTop` and `insetBottom` are what
    /// covers the viewport at each end (bars, composer): the content can be scrolled until it clears them.
    public static func clamp(
        offset: CGFloat, contentHeight: CGFloat, viewportHeight: CGFloat, insetTop: CGFloat, insetBottom: CGFloat
    ) -> CGFloat {
        min(max(offset, -insetTop), endOffset(
            contentHeight: contentHeight, viewportHeight: viewportHeight, insetTop: insetTop, insetBottom: insetBottom))
    }

    /// The scroll offset that shows the end of the content, just above what covers the bottom of the viewport.
    public static func endOffset(
        contentHeight: CGFloat, viewportHeight: CGFloat, insetTop: CGFloat, insetBottom: CGFloat
    ) -> CGFloat {
        max(-insetTop, contentHeight + insetBottom - viewportHeight)
    }

    /// The space to leave above the first row so that content shorter than the viewport sits at its bottom, as a
    /// conversation with few messages does.
    public static func topPadding(
        heights: [CGFloat], spacing: CGFloat, padding: CGFloat, visibleHeight: CGFloat
    ) -> CGFloat {
        guard !heights.isEmpty else { return padding }
        let content = heights.reduce(0, +) + spacing * CGFloat(heights.count - 1) + 2 * padding
        return padding + max(0, visibleHeight - content)
    }

    /// The scroll offset that puts the row at `index` in the middle of the visible part of the viewport, within the
    /// content.
    public static func centeringOffset(
        of index: Int, geometry: ListGeometry, viewportHeight: CGFloat, insetTop: CGFloat, insetBottom: CGFloat
    ) -> CGFloat {
        let visibleHeight = viewportHeight - insetTop - insetBottom
        let middle = geometry.top(of: index) + geometry.heights[index] / 2
        let offset = middle - visibleHeight / 2 - insetTop
        return clamp(
            offset: offset, contentHeight: geometry.contentHeight, viewportHeight: viewportHeight,
            insetTop: insetTop, insetBottom: insetBottom)
    }
}
