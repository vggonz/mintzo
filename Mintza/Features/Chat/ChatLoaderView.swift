import MintzaCore
import SwiftUI

/// Navigation value for a one-to-one chat that is opened by address (new chat, notification tap).
struct ChatRoute: Hashable {
    let jid: String
}

/// Opens (creating it if needed) the one-to-one conversation with an address.
struct ChatLoaderView: View {
    let model: AppModel
    let jid: String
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
        .task {
            conversation = await model.openConversation(jid: jid, title: title, kind: .chat)
        }
    }
}
