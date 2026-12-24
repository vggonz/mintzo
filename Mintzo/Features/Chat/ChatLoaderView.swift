import MintzoCore
import SwiftUI

/// Navigation value for a conversation that is opened by address (new chat, joined group, notification tap).
struct ChatRoute: Hashable {
    let jid: String
    var kind: ConversationKind = .chat
}

/// Opens (creating it if needed) the conversation with an address.
struct ChatLoaderView: View {
    let model: AppModel
    let jid: String
    var kind: ConversationKind = .chat
    let title: String?
    @State private var conversation: Conversation?
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        Group {
            if let conversation {
                ChatView(model: model, conversation: conversation)
            } else if failed {
                ContentUnavailableView {
                    Label("Something went wrong", systemImage: "exclamationmark.bubble")
                } actions: {
                    Button("Try again") { attempt += 1 }
                }
            } else {
                ProgressView()
            }
        }
        .task(id: attempt) {
            failed = false
            let opened = await model.openConversation(jid: jid, title: title, kind: kind)
            guard !Task.isCancelled else { return }
            conversation = opened
            failed = opened == nil
        }
    }
}
