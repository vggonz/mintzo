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

    var body: some View {
        Group {
            if let conversation {
                ChatView(model: model, conversation: conversation)
            } else {
                ProgressView()
            }
        }
        .toolbar(.hidden, for: .tabBar)
        .task {
            conversation = await model.openConversation(jid: jid, title: title, kind: kind)
        }
    }
}
