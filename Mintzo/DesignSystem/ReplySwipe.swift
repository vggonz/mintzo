import MintzoCore
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

extension View {
    /// Lets the row be swiped toward the leading edge to answer it; `nil` leaves the row as it is.
    func replySwipe(_ action: (() -> Void)?) -> some View {
        modifier(ReplySwipe(onReply: action))
    }
}

/// Swiping a message toward its leading edge (left, in a left-to-right language) answers it. That is the side opposite
/// to the swipe iOS uses to go back, so the two never compete. The row follows the finger with some resistance, an
/// arrow shows up behind it, and letting go past the threshold runs the action.
///
/// The gesture is a UIKit recognizer rather than a SwiftUI `DragGesture`: a drag gesture on every row of a scroll view
/// competes with the scroll view's own pan and makes vertical scrolling stutter. This recognizer looks at the first few
/// points of movement and, unless they are clearly sideways toward the leading edge, fails at once, leaving the touch
/// to the scroll view.
private struct ReplySwipe: ViewModifier {
    let onReply: (() -> Void)?

    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pull: CGFloat = 0

    private let iconSize: CGFloat = 28

    private var leadingSign: Double { layoutDirection == .leftToRight ? -1 : 1 }
    private var isArmed: Bool { ReplySwipeMath.isArmed(pull: pull) }
    private var progress: CGFloat { ReplySwipeMath.progress(pull: pull) }

    func body(content: Content) -> some View {
        content
            // The whole line answers to the swipe, not only the bubble: the spacers beside it are not hit-testable.
            .contentShape(Rectangle())
            .gesture(
                ReplySwipeGesture(
                    isEnabled: onReply != nil, leadingSign: leadingSign,
                    onPull: { pull = $0 }, onRelease: release))
            .overlay(alignment: .trailing) {
                Image(systemName: "arrowshape.turn.up.left.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(isArmed ? Color.accentColor : Color.secondary)
                    .frame(width: iconSize, height: iconSize)
                    .background(Color.secondary.opacity(0.15), in: Circle())
                    .scaleEffect(reduceMotion ? 1 : 0.5 + 0.5 * progress)
                    .opacity(progress)
                    // Just outside the row, so it slides into view as the row moves away from it.
                    .offset(x: -leadingSign * (iconSize + 16))
                    .accessibilityHidden(true)
            }
            .offset(x: leadingSign * ReplySwipeMath.travel(pull: pull))
            .sensoryFeedback(trigger: isArmed) { _, armed in
                armed ? .impact(weight: .light) : nil
            }
            .accessibilityActions {
                if let onReply {
                    Button("Reply", action: onReply)
                }
            }
    }

    private func release(armed: Bool) {
        withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.75)) { pull = 0 }
        if armed { onReply?() }
    }
}

private struct ReplySwipeGesture: UIGestureRecognizerRepresentable {
    let isEnabled: Bool
    let leadingSign: Double
    let onPull: (CGFloat) -> Void
    /// Called when the finger lifts or the gesture is cancelled; `armed` is true if the pull reached the threshold.
    let onRelease: (_ armed: Bool) -> Void

    func makeUIGestureRecognizer(context: Context) -> SwipeRecognizer {
        let recognizer = SwipeRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.leadingSign = leadingSign
        recognizer.isEnabled = isEnabled
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: SwipeRecognizer, context: Context) {
        recognizer.leadingSign = leadingSign
        recognizer.isEnabled = isEnabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: SwipeRecognizer, context: Context) {
        let pull = ReplySwipeMath.pull(dx: recognizer.windowTranslation.x, leadingSign: leadingSign)
        switch recognizer.state {
        case .began, .changed:
            onPull(pull)
        case .ended:
            onRelease(ReplySwipeMath.isArmed(pull: pull))
        default:
            onRelease(false)
        }
    }
}

/// A pan that decides in `touchesMoved`, before UIKit's own threshold, whether the touch is a sideways swipe toward the
/// leading edge. Anything else makes it fail immediately so the scroll view never has to wait for it.
private final class SwipeRecognizer: UIPanGestureRecognizer {
    var leadingSign: Double = -1
    private var start: CGPoint?
    private var isDecided = false

    /// Movement since the touch began, in window coordinates, so it stays steady while the row moves under the finger.
    var windowTranslation: CGPoint {
        guard let start else { return .zero }
        let now = location(in: nil)
        return CGPoint(x: now.x - start.x, y: now.y - start.y)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        if start == nil, let touch = touches.first {
            start = touch.location(in: nil)
            isDecided = false
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if !isDecided, let start, let touch = touches.first {
            let point = touch.location(in: nil)
            switch ReplySwipeMath.verdict(dx: point.x - start.x, dy: point.y - start.y, leadingSign: leadingSign) {
            case .undecided: break
            case .swipe: isDecided = true
            case .scroll:
                state = .failed
                return
            }
        }
        super.touchesMoved(touches, with: event)
    }

    override func reset() {
        super.reset()
        start = nil
        isDecided = false
    }
}
