import SwiftUI

// Hiding the tab bar with `.toolbar(.hidden, for: .tabBar)` on a pushed screen brings it back only after the pop
// animation has finished, so it shows up half a second late. Here the flag lives at the navigation stack: pushed screens
// register while they are on screen and the root of the stack clears the flag as soon as it is back, so the bar returns
// with the transition. Whenever the root goes away again (a cancelled swipe-back) the flag is recomputed from the
// registered screens, so the result never depends on the order of the appear and disappear callbacks.

@MainActor
@Observable
final class TabBarVisibility {
    private(set) var hidden = false
    private var hiders: Set<UUID> = []

    func register(_ id: UUID) {
        hiders.insert(id)
        settle()
    }

    func unregister(_ id: UUID) {
        hiders.remove(id)
        settle()
    }

    func rootAppeared() { hidden = false }

    func settle() { hidden = !hiders.isEmpty }
}

extension EnvironmentValues {
    @Entry var tabBarVisibility: TabBarVisibility?
}

private struct TabBarHost: ViewModifier {
    @State private var visibility = TabBarVisibility()

    func body(content: Content) -> some View {
        content
            .environment(\.tabBarVisibility, visibility)
            .toolbar(visibility.hidden ? .hidden : .visible, for: .tabBar)
    }
}

private struct TabBarRoot: ViewModifier {
    @Environment(\.tabBarVisibility) private var visibility

    func body(content: Content) -> some View {
        content
            .onAppear { visibility?.rootAppeared() }
            .onDisappear { visibility?.settle() }
    }
}

private struct TabBarHider: ViewModifier {
    @Environment(\.tabBarVisibility) private var visibility
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear { visibility?.register(id) }
            .onDisappear { visibility?.unregister(id) }
    }
}

extension View {
    /// Goes on the `NavigationStack` of a tab: its screens can hide the tab bar with `hidesTabBarWhileShown()`.
    func tabBarHiddenByScreens() -> some View { modifier(TabBarHost()) }

    /// Goes on the root screen of that stack: the tab bar is back as soon as the root appears.
    func showsTabBarWhenRoot() -> some View { modifier(TabBarRoot()) }

    /// Goes on a pushed screen that wants the tab bar out of the way.
    func hidesTabBarWhileShown() -> some View { modifier(TabBarHider()) }
}
