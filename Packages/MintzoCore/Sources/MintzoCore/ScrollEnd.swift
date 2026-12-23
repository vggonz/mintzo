import Foundation

/// Rules for keeping a conversation at its end: whoever was reading the newest message stays on it, and the content
/// never ends above the bottom edge of the viewport.
public enum ScrollEnd {
    /// How far from the end still counts as being at it.
    public static let tolerance: CGFloat = 24

    /// Whether the reader is at the end. `distanceFromBottom` is the content height minus the bottom edge of what is
    /// visible, so it is negative when the scroll has gone past the end.
    public static func isAtEnd(distanceFromBottom: CGFloat) -> Bool {
        distanceFromBottom <= tolerance
    }

    /// The empty space shown under the last row. Content that fits the viewport is anchored to the bottom by the scroll
    /// view, so it never counts; taller content has space under it only when the scroll has gone past its end.
    public static func emptySpaceBelow(contentHeight: CGFloat, viewportHeight: CGFloat, distanceFromBottom: CGFloat) -> CGFloat {
        guard contentHeight > viewportHeight else { return 0 }
        return max(0, -distanceFromBottom)
    }

    /// Whether the end should be taken again after a layout change or a scroll.
    public static func needsCorrection(
        contentHeight: CGFloat, viewportHeight: CGFloat, distanceFromBottom: CGFloat, wasAtEnd: Bool
    ) -> Bool {
        if emptySpaceBelow(contentHeight: contentHeight, viewportHeight: viewportHeight, distanceFromBottom: distanceFromBottom)
            > tolerance
        {
            return true
        }
        return wasAtEnd && contentHeight > viewportHeight && abs(distanceFromBottom) > 1
    }
}
