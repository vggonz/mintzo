import MintzoCalls
import MintzoCore
import SwiftUI

struct RootView: View {
    private enum AppTab: Hashable {
        case chats, calls, contacts, settings
    }

    let model: AppModel
    let launch: AppLaunch
    @State private var selection = AppTab.chats

    var body: some View {
        TabView(selection: $selection) {
            Tab("Chats", systemImage: "bubble.left.and.bubble.right.fill", value: AppTab.chats) {
                ChatListView(model: model)
            }
            .badge(model.unreadTotal)

            Tab("Calls", systemImage: "phone.fill", value: AppTab.calls) {
                CallsView(model: model)
            }

            Tab("Contacts", systemImage: "person.2.fill", value: AppTab.contacts) {
                ContactsView(model: model)
            }

            Tab("Settings", systemImage: "gearshape.fill", value: AppTab.settings) {
                SettingsView(model: model, launch: launch)
            }
        }
        .onChange(of: model.pendingChatJid) { _, jid in
            if jid != nil { selection = .chats }
        }
        .onChange(of: model.pendingLink) { _, link in
            if link != nil { selection = .chats }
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
