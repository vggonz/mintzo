import MintzoCore
import SwiftUI

/// Whether one chat copies what it receives to the photo library: what Settings says, or a choice of its own.
struct ChatSavedMediaView: View {
    let model: AppModel
    let conversation: Conversation
    @State private var usesDefaults: Bool
    @State private var saves: Bool

    init(model: AppModel, conversation: Conversation) {
        self.model = model
        self.conversation = conversation
        _usesDefaults = State(initialValue: conversation.savesMedia == nil)
        _saves = State(initialValue: conversation.savesMedia ?? Preferences.savesMediaToLibrary)
    }

    var body: some View {
        Form {
            Section {
                Toggle("Use default settings", isOn: $usesDefaults)
            }
            if !usesDefaults {
                Section {
                    SavesMediaToggle(isOn: $saves)
                } footer: {
                    Text("Photos and videos received in this chat are also copied to your Photos library, where Mintzo can no longer protect them and iCloud may back them up.")
                }
            }
        }
        .navigationTitle("Save to Photos")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: usesDefaults) { save() }
        .onChange(of: saves) { save() }
    }

    private func save() {
        guard let id = conversation.id else { return }
        let chosen: Bool? = usesDefaults ? nil : saves
        Task { await model.setSavesMedia(chosen, conversationId: id) }
    }
}
