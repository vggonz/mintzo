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

/// A floating capsule of glass with the four tabs, like the one iOS draws. The whole bar answers to the finger, and a
/// lens of glass follows it along the bar while it is down: the tab under the lens when the finger lifts is the one
/// that opens, so a tap and a drag are the same gesture.
private struct MintzoTabBar: View {
    let model: AppModel
    @Environment(MintzoTabSelection.self) private var selection
    @Environment(\.layoutDirection) private var layoutDirection
    /// Where the finger is on the row of tabs while it is down, from the left edge; `nil` when it is not.
    @GestureState private var fingerX: CGFloat? = nil
    @State private var width: CGFloat = 0

    private let tabs = Array(MintzoTab.allCases)

    private var isRightToLeft: Bool { layoutDirection == .rightToLeft }

    /// The tab shown as current: the one under the finger while it is down, the open one otherwise.
    private var highlighted: MintzoTab {
        fingerX.map { tab(atX: $0) } ?? selection.tab
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(tabs, id: \.self) { tab in
                item(tab)
            }
        }
        .background { indicator }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .contentShape(.rect)
        .gesture(
            DragGesture(minimumDistance: 0)
                .updating($fingerX) { value, state, _ in state = value.location.x }
                .onEnded { value in open(tab(atX: value.location.x)) })
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isTabBar)
        .padding(4)
        .glassEffect(.regular.interactive(), in: .capsule)
        .sensoryFeedback(.selection, trigger: highlighted)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 2)
    }

    /// The mark behind the open tab, and the lens that takes its place while the finger is down.
    private var indicator: some View {
        GeometryReader { proxy in
            let slotWidth = proxy.size.width / CGFloat(tabs.count)
            let middle = proxy.size.height / 2
            ZStack {
                Capsule()
                    .fill(Color.primary.opacity(0.1))
                    .frame(width: slotWidth, height: proxy.size.height)
                    .position(x: (CGFloat(slot(of: selection.tab)) + 0.5) * slotWidth, y: middle)
                    .opacity(fingerX == nil ? 1 : 0)
                    .animation(.bouncy(duration: 0.4), value: selection.tab)
                    .animation(.easeOut(duration: 0.15), value: fingerX == nil)
                if let fingerX {
                    Color.clear
                        .frame(width: slotWidth + 8, height: proxy.size.height + 4)
                        .glassEffect(.regular, in: .capsule)
                        .position(x: min(max(fingerX, slotWidth / 2), proxy.size.width - slotWidth / 2), y: middle)
                        .transition(.scale(scale: 0.85).combined(with: .opacity))
                }
            }
            .animation(.bouncy(duration: 0.3), value: fingerX != nil)
        }
        .allowsHitTesting(false)
    }

    /// Where a tab sits from the left edge, counting from 0: the order is mirrored in languages written right to left.
    private func slot(of tab: MintzoTab) -> Int {
        let index = tabs.firstIndex(of: tab) ?? 0
        return isRightToLeft ? tabs.count - 1 - index : index
    }

    private func tab(atX x: CGFloat) -> MintzoTab {
        guard width > 0 else { return selection.tab }
        let slot = min(max(Int(x / (width / CGFloat(tabs.count))), 0), tabs.count - 1)
        return tabs[isRightToLeft ? tabs.count - 1 - slot : slot]
    }

    private func open(_ tab: MintzoTab) {
        if selection.tab != tab { selection.tab = tab }
    }

    private func item(_ tab: MintzoTab) -> some View {
        let isSelected = selection.tab == tab
        let unread = tab == .chats ? model.unreadTotal : 0
        return VStack(spacing: 2) {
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
        .foregroundStyle(highlighted == tab ? Color.accentColor : Color.secondary)
        .frame(maxWidth: .infinity, minHeight: 54)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(tab.title))
        .accessibilityValue(unread > 0 ? Text(verbatim: "\(unread)") : Text(verbatim: ""))
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction { open(tab) }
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
