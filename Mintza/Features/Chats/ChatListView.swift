import MintzaCore
import SwiftUI

struct ChatListView: View {
    let model: AppModel
    @State private var searchText = ""

    private var filtered: [ConversationListItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return model.conversations }
        return model.conversations.filter {
            $0.conversation.displayTitle.localizedCaseInsensitiveContains(query)
                || ($0.lastBody?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    var body: some View {
        NavigationStack {
            List(filtered) { item in
                NavigationLink(value: item.id) {
                    ConversationRow(item: item)
                }
                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                    if item.conversation.isPinned {
                        Button {
                            Task { await model.setPinned(false, conversationId: item.id) }
                        } label: {
                            Label("Unpin", systemImage: "pin.slash.fill")
                        }
                        .tint(.orange)
                    } else {
                        Button {
                            Task { await model.setPinned(true, conversationId: item.id) }
                        } label: {
                            Label("Pin", systemImage: "pin.fill")
                        }
                        .tint(.orange)
                    }
                }
                .swipeActions(edge: .trailing) {
                    if item.conversation.isMuted() {
                        Button {
                            Task { await model.setMuted(false, conversationId: item.id) }
                        } label: {
                            Label("Unmute", systemImage: "bell.fill")
                        }
                        .tint(.indigo)
                    } else {
                        Button {
                            Task { await model.setMuted(true, conversationId: item.id) }
                        } label: {
                            Label("Mute", systemImage: "bell.slash.fill")
                        }
                        .tint(.indigo)
                    }
                }
            }
            .listStyle(.plain)
            .safeAreaInset(edge: .top, spacing: 0) { ConnectionBanner(model: model) }
            .navigationTitle("Chats")
            .searchable(text: $searchText, prompt: Text("Search chats"))
            .toolbar {
                if model.isDemo {
                    ToolbarItem(placement: .topBarLeading) { DemoBadge() }
                }
            }
            .navigationDestination(for: Int64.self) { id in
                if let item = model.conversations.first(where: { $0.id == id }) {
                    ChatView(model: model, conversation: item.conversation)
                }
            }
            .overlay {
                if model.conversations.isEmpty {
                    ContentUnavailableView(
                        "No conversations yet", systemImage: "bubble.left.and.bubble.right",
                        description: Text("Start a chat from Contacts."))
                }
            }
        }
    }
}
