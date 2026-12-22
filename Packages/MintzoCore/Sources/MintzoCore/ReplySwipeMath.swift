import Foundation

/// The arithmetic behind the swipe-to-reply gesture, kept apart from UIKit so it can be tested on Linux.
///
/// `leadingSign` is the horizontal direction of the leading edge: `-1` in a left-to-right language (swiping left),
/// `+1` in a right-to-left one. The opposite direction is the swipe iOS uses to go back, which this gesture leaves alone.
public enum ReplySwipeMath {
    /// How far the row has to be pulled before letting go sends the reply.
    public static let threshold: Double = 60
    /// The row never moves further than this.
    public static let limit: Double = 72
    /// Share of the finger movement that still moves the row once the threshold is passed.
    public static let resistance: Double = 0.25
    /// Finger movement after which the gesture decides whether it is a swipe or a scroll.
    public static let decisionDistance: Double = 6
    /// A swipe has to be at least this many times longer sideways than vertically.
    public static let axisRatio: Double = 1.5

    public enum Verdict: Sendable, Equatable {
        /// The finger has not moved far enough to tell.
        case undecided
        /// Mostly sideways toward the leading edge: the gesture takes over.
        case swipe
        /// Anything else (a vertical scroll, a swipe the other way): the gesture steps aside for good.
        case scroll
    }

    /// Classifies the movement since the touch began. Called on every move until it stops answering `undecided`.
    public static func verdict(dx: Double, dy: Double, leadingSign: Double) -> Verdict {
        guard (dx * dx + dy * dy).squareRoot() >= decisionDistance else { return .undecided }
        let sideways = abs(dx) > abs(dy) * axisRatio && dx * leadingSign > 0
        return sideways ? .swipe : .scroll
    }

    /// How far the finger has gone toward the leading edge, never negative.
    public static func pull(dx: Double, leadingSign: Double) -> Double {
        max(0, dx * leadingSign)
    }

    /// How far the row moves for a given pull: it follows the finger up to the threshold and tires after it.
    public static func travel(pull: Double) -> Double {
        let resisted = pull < threshold ? pull : threshold + (pull - threshold) * resistance
        return min(max(resisted, 0), limit)
    }

    /// 0...1, how close the pull is to the threshold; drives the arrow icon.
    public static func progress(pull: Double) -> Double {
        min(max(pull / threshold, 0), 1)
    }

    /// Whether letting go now would reply.
    public static func isArmed(pull: Double) -> Bool {
        pull >= threshold
    }
}
