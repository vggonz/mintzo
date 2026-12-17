import MintzaCore
import SwiftUI

struct RootView: View {
    let model: AppModel
    let launch: AppLaunch

    var body: some View {
        TabView {
            Tab("Chats", systemImage: "bubble.left.and.bubble.right.fill") {
                ChatListView(model: model)
            }
            .badge(model.unreadTotal)

            Tab("Calls", systemImage: "phone.fill") {
                CallsView()
            }

            Tab("Contacts", systemImage: "person.2.fill") {
                ContactsView(model: model)
            }

            Tab("Settings", systemImage: "gearshape.fill") {
                SettingsView(model: model, launch: launch)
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
