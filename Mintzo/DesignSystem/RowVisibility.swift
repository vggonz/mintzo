import SwiftUI

private struct DefersRowWorkKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Set by a list that builds all its rows at once instead of as they come into view: work a row starts when it is
    /// built (loading a thumbnail, downloading a file, asking for a link preview) then waits until the row has been on
    /// screen, so that opening a chat doesn't do it for every message loaded.
    var defersRowWork: Bool {
        get { self[DefersRowWorkKey.self] }
        set { self[DefersRowWorkKey.self] = newValue }
    }
}

extension View {
    /// Like `task(id:)`, but when the list builds all its rows at once (`defersRowWork`) the work waits until the row
    /// has been at least partly on screen, and then runs once, as it does for a row of a lazy list.
    func taskWhenVisible<ID: Equatable>(
        id: ID, _ action: @escaping @MainActor @Sendable () async -> Void
    ) -> some View {
        modifier(VisibleTask(id: id, action: action))
    }

    func taskWhenVisible(_ action: @escaping @MainActor @Sendable () async -> Void) -> some View {
        modifier(VisibleTask(id: 0, action: action))
    }
}

private struct VisibleTask<ID: Equatable>: ViewModifier {
    let id: ID
    let action: @MainActor @Sendable () async -> Void

    @Environment(\.defersRowWork) private var defers
    @State private var hasBeenVisible = false

    private struct Trigger: Equatable {
        let id: ID
        let isReady: Bool
    }

    private var isReady: Bool { !defers || hasBeenVisible }

    func body(content: Content) -> some View {
        content
            // A strip at the top of the row, so that a row taller than the screen counts as soon as it starts.
            .overlay(alignment: .top) {
                if !isReady {
                    Color.clear
                        .frame(height: 1)
                        .allowsHitTesting(false)
                        .onScrollVisibilityChange(threshold: 0.01) { visible in
                            if visible { hasBeenVisible = true }
                        }
                }
            }
            .task(id: Trigger(id: id, isReady: isReady)) {
                guard isReady else { return }
                await action()
            }
    }
}
