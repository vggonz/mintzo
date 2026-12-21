import SwiftUI

extension View {
    /// Lets the row be swiped toward the leading edge to answer it; `nil` leaves the row as it is.
    func replySwipe(_ action: (() -> Void)?) -> some View {
        modifier(ReplySwipe(onReply: action))
    }
}

/// Swiping a message toward its leading edge (left, in a left-to-right language) answers it. That is the side opposite
/// to the swipe iOS uses to go back, so the two never compete. The row follows the finger with some resistance, an
/// arrow shows up behind it, and letting go past the threshold runs the action.
private struct ReplySwipe: ViewModifier {
    let onReply: (() -> Void)?

    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var drag = Drag()
    @State private var lock: Lock?

    /// What one gesture has done so far. It goes back to its initial value when the gesture ends or is cancelled.
    private struct Drag {
        var pull: CGFloat = 0
        var isActive = false
    }

    /// Decided by the first movement of a gesture, which `start` identifies: a mostly sideways one toward the leading
    /// edge belongs to this gesture, anything else (a vertical scroll) is left alone until it ends. Kept in `@State`
    /// because `onEnded` cannot read a `GestureState`, and so that a reply never fires for a row that did not move.
    private struct Lock {
        var start: CGPoint
        var isSideways: Bool
    }

    private let threshold: CGFloat = 60
    private let limit: CGFloat = 72
    private let iconSize: CGFloat = 28

    private var towardLeading: CGFloat { layoutDirection == .leftToRight ? -1 : 1 }

    /// How far the row has moved: it follows the finger up to the threshold and tires after it.
    private var travel: CGFloat {
        let pull = drag.pull
        let resisted = pull < threshold ? pull : threshold + (pull - threshold) * 0.25
        return min(resisted, limit)
    }

    private var progress: CGFloat { min(drag.pull / threshold, 1) }

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .trailing) {
                Image(systemName: "arrowshape.turn.up.left.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(drag.pull >= threshold ? Color.accentColor : Color.secondary)
                    .frame(width: iconSize, height: iconSize)
                    .background(Color.secondary.opacity(0.15), in: Circle())
                    .scaleEffect(reduceMotion ? 1 : 0.5 + 0.5 * progress)
                    .opacity(progress)
                    // Just outside the row, so it slides into view as the row moves away from it.
                    .offset(x: -towardLeading * (iconSize + 16))
                    .accessibilityHidden(true)
            }
            .offset(x: towardLeading * travel)
            .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.75), value: drag.isActive)
            // `.subviews` switches off only this gesture; `.none` would also disable the taps inside the row.
            .simultaneousGesture(swipe, including: onReply == nil ? .subviews : .all)
            .sensoryFeedback(trigger: drag.pull >= threshold) { _, crossed in
                crossed ? .impact(weight: .light) : nil
            }
            .accessibilityActions {
                if let onReply {
                    Button("Reply", action: onReply)
                }
            }
    }

    private func isSideways(_ value: DragGesture.Value) -> Bool {
        if let lock, lock.start == value.startLocation { return lock.isSideways }
        let dx = value.translation.width, dy = value.translation.height
        return abs(dx) > abs(dy) * 1.5 && dx * towardLeading > 0
    }

    private var swipe: some Gesture {
        DragGesture(minimumDistance: 12)
            .updating($drag) { value, state, _ in
                guard isSideways(value) else { return }
                state.pull = max(0, value.translation.width * towardLeading)
                state.isActive = true
            }
            .onChanged { value in
                if lock?.start != value.startLocation {
                    lock = Lock(start: value.startLocation, isSideways: isSideways(value))
                }
            }
            .onEnded { value in
                defer { lock = nil }
                guard let lock, lock.start == value.startLocation, lock.isSideways,
                    value.translation.width * towardLeading >= threshold
                else { return }
                onReply?()
            }
    }
}
