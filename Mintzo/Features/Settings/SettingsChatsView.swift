import SwiftUI

/// How conversations look and behave.
struct SettingsChatsView: View {
    let model: AppModel
    @AppStorage(Preferences.linkPreviewsKey) private var showsLinkPreviews = false
    @AppStorage(Preferences.savesMediaToLibraryKey) private var savesMedia = false

    var body: some View {
        Form {
            Section {
                NavigationLink("Reaction emojis") { ReactionEmojisView() }
                Toggle("Link previews", isOn: $showsLinkPreviews)
            } footer: {
                Text("A preview shows the title and picture of a linked page. To make one, this device contacts the site the link points to, which can see your address and the time. Previews load by themselves only in chats with your contacts and in groups; elsewhere you tap to load them.")
            }
            Section {
                SavesMediaToggle(isOn: $savesMedia)
            } footer: {
                Text("Photos and videos you receive are also copied to your Photos library, where Mintzo can no longer protect them and iCloud may back them up. Only files that reach this device while this is on are saved. Each chat can choose its own setting.")
            }
        }
        .navigationTitle("Chats")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: showsLinkPreviews) { if !showsLinkPreviews { Task { await model.linkPreviews.clear() } } }
    }
}
