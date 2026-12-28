import MintzoCore
import SwiftUI

/// What one chat alerts about: what Settings says, or a choice of its own.
struct ChatNotificationsView: View {
    let model: AppModel
    let conversation: Conversation
    @State private var usesDefaults: Bool
    @State private var kinds: NotificationKinds

    init(model: AppModel, conversation: Conversation) {
        self.model = model
        self.conversation = conversation
        _usesDefaults = State(initialValue: conversation.notificationKinds == nil)
        _kinds = State(initialValue: conversation.notificationKinds ?? Preferences.notificationKinds)
    }

    var body: some View {
        Form {
            Section {
                Toggle("Use default settings", isOn: $usesDefaults)
            }
            if !usesDefaults {
                NotificationKindsSection(kinds: $kinds, includesMentions: conversation.kind == .groupchat)
            }
        }
        .navigationTitle("Notifications")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: usesDefaults) { save() }
        .onChange(of: kinds) { save() }
    }

    private func save() {
        guard let id = conversation.id else { return }
        let chosen: NotificationKinds? = usesDefaults ? nil : kinds
        Task { await model.setNotificationKinds(chosen, conversationId: id) }
    }
}
