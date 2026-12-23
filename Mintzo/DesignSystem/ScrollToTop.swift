import SwiftUI
import UIKit

extension View {
    /// Keeps a tap on the status bar, or on an empty part of the navigation bar, from sending the scroll view of this
    /// screen to its top. iOS does that for the scroll view of the screen that has `scrollsToTop` on; in a chat it is
    /// the conversation, and being thrown to its oldest message is not what a tap on the header is meant for.
    /// Apply it to the scroll view itself.
    func disablesScrollToTop() -> some View {
        background(ScrollToTopSwitch().frame(width: 0, height: 0).allowsHitTesting(false))
    }
}

/// An invisible view that finds the scroll views around the view it is attached to and turns `scrollsToTop` off.
/// SwiftUI owns the scroll view and its delegate, so nothing else about it is touched.
private struct ScrollToTopSwitch: UIViewRepresentable {
    func makeUIView(context: Context) -> Probe { Probe() }

    func updateUIView(_ probe: Probe, context: Context) { probe.apply() }

    final class Probe: UIView {
        private weak var known: UIScrollView?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            alpha = 0
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        // The scroll view may not be in the hierarchy yet when this view is, so the search is repeated once the
        // layout has settled.
        override func didMoveToWindow() {
            super.didMoveToWindow()
            Task { @MainActor [weak self] in self?.apply() }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            Task { @MainActor [weak self] in self?.apply() }
        }

        func apply() {
            guard window != nil else { return }
            if let known, known.window != nil {
                if known.scrollsToTop { known.scrollsToTop = false }
                return
            }
            var ancestor = superview
            for _ in 0..<8 {
                guard let view = ancestor else { return }
                let found = Self.scrollViews(below: view)
                if !found.isEmpty {
                    for scrollView in found { scrollView.scrollsToTop = false }
                    known = found.first
                    return
                }
                ancestor = view.superview
            }
        }

        /// The scroll views under `root`, breadth first, bounded in how many views are looked at.
        private static func scrollViews(below root: UIView) -> [UIScrollView] {
            var found: [UIScrollView] = []
            var queue = [root]
            var visited = 0
            while !queue.isEmpty, visited < 400 {
                let view = queue.removeFirst()
                visited += 1
                if let scrollView = view as? UIScrollView { found.append(scrollView) }
                queue.append(contentsOf: view.subviews)
            }
            return found
        }
    }
}
