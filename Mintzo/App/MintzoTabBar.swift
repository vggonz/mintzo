import SwiftUI

enum MintzoTab: Hashable, CaseIterable {
    case chats, calls, contacts, settings

    var title: LocalizedStringKey {
        switch self {
        case .chats: "Chats"
        case .calls: "Calls"
        case .contacts: "Contacts"
        case .settings: "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .chats: "bubble.left.and.bubble.right.fill"
        case .calls: "phone.fill"
        case .contacts: "person.2.fill"
        case .settings: "gearshape.fill"
        }
    }
}

/// The tab that is shown, owned by `RootView` and read by the bar that every tab draws at the bottom of its root screen.
@MainActor
@Observable
final class MintzoTabSelection {
    var tab = MintzoTab.chats
}

extension View {
    /// Draws the tab bar at the bottom of this screen. Apply it to the root screen of each tab, inside its
    /// `NavigationStack` and before `.searchable`: the bar then belongs to that screen, slides with it when a screen is
    /// pushed on top, and is already there, behind the screen being dismissed, when the user goes back. The system tab
    /// bar is hidden for the whole `TabView`, which is why it cannot do this: it sits above the navigation stacks, so
    /// it can only be hidden and shown again, and it comes back late.
    func mintzoTabBar(model: AppModel) -> some View {
        modifier(TabBarInset(model: model))
    }
}

private struct TabBarInset: ViewModifier {
    let model: AppModel
    @Environment(\.isSearching) private var isSearching

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Group {
                    if !isSearching {
                        MintzoTabBar(model: model)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(.easeOut(duration: 0.2), value: isSearching)
            }
    }
}

/// A floating capsule of glass with the four tabs, like the one iOS draws.
private struct MintzoTabBar: View {
    let model: AppModel
    @Environment(MintzoTabSelection.self) private var selection
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        HStack(spacing: 0) {
            ForEach(MintzoTab.allCases, id: \.self) { tab in
                item(tab)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isTabBar)
        .padding(4)
        .glassEffect(.regular, in: .capsule)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 2)
    }

    private func item(_ tab: MintzoTab) -> some View {
        let isSelected = selection.tab == tab
        let unread = tab == .chats ? model.unreadTotal : 0
        return Button {
            selection.tab = tab
        } label: {
            VStack(spacing: 2) {
                Image(systemName: tab.systemImage)
                    .font(.title3)
                    .frame(height: 26)
                    .overlay(alignment: .topTrailing) { badge(unread) }
                    .accessibilityHidden(true)
                Text(tab.title)
                    .font(.caption2.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background {
                if isSelected { Capsule().fill(Color.primary.opacity(0.1)) }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(tab.title))
        .accessibilityValue(unread > 0 ? Text(verbatim: "\(unread)") : Text(verbatim: ""))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private func badge(_ count: Int) -> some View {
        if count > 0 {
            Text(verbatim: count > 99 ? "99+" : "\(count)")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .frame(minWidth: 18, minHeight: 18)
                .background(Color.red, in: .capsule)
                .fixedSize()
                .offset(x: layoutDirection == .rightToLeft ? -12 : 12, y: -6)
        }
    }
}
