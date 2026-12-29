import MintzoCalls
import MintzoCore
import SwiftUI

struct RootView: View {
    let model: AppModel
    let launch: AppLaunch
    @State private var selection = MintzoTabSelection()

    /// The `TabView` only switches between the tabs: its own bar is hidden (outside each tab's navigation stack, so it
    /// stays hidden on the screens pushed inside it) and every root screen draws `MintzoTabBar` instead.
    var body: some View {
        TabView(selection: $selection.tab) {
            Tab(MintzoTab.chats.title, systemImage: MintzoTab.chats.systemImage, value: MintzoTab.chats) {
                ChatListView(model: model)
                    .toolbarVisibility(.hidden, for: .tabBar)
            }

            Tab(MintzoTab.calls.title, systemImage: MintzoTab.calls.systemImage, value: MintzoTab.calls) {
                CallsView(model: model)
                    .toolbarVisibility(.hidden, for: .tabBar)
            }

            Tab(MintzoTab.contacts.title, systemImage: MintzoTab.contacts.systemImage, value: MintzoTab.contacts) {
                ContactsView(model: model)
                    .toolbarVisibility(.hidden, for: .tabBar)
            }

            Tab(MintzoTab.settings.title, systemImage: MintzoTab.settings.systemImage, value: MintzoTab.settings) {
                SettingsView(model: model, launch: launch)
                    .toolbarVisibility(.hidden, for: .tabBar)
            }
        }
        .environment(selection)
        .task { ScreenshotMode.show(in: model, selection: selection) }
        .onChange(of: model.pendingChatJid) { _, jid in
            if jid != nil { selection.tab = .chats }
        }
        .onChange(of: model.pendingLink) { _, link in
            if link != nil { selection.tab = .chats }
        }
        .fullScreenCover(item: Binding(get: { model.calls?.current }, set: { _ in })) { session in
            if let calls = model.calls {
                CallView(model: model, manager: calls, session: session)
            }
        }
        .alert(
            "Something went wrong",
            isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { if !$0 { model.errorMessage = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: model.errorMessage ?? "")
        }
    }
}
