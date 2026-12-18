import MintzaCore
import SwiftUI

struct ChatListView: View {
    let model: AppModel
    @State private var searchText = ""
    @State private var path = NavigationPath()
    @State private var showsNewChat = false

    /// Empty one-to-one conversations (opened but never used) stay out of the list.
    private var visible: [ConversationListItem] {
        model.conversations.filter { $0.conversation.lastMessageId != nil || $0.conversation.kind == .groupchat }
    }

    private var filtered: [ConversationListItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return visible }
        return visible.filter {
            $0.conversation.displayTitle.localizedCaseInsensitiveContains(query)
                || ($0.lastBody?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            List(filtered) { item in
                NavigationLink(value: item.id) {
                    ConversationRow(
                        item: item, isTyping: model.typingJids.contains(item.conversation.jid),
                        supportsEncryption: model.supportsEncryption)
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
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showsNewChat = true } label: { Image(systemName: "square.and.pencil") }
                        .accessibilityLabel(Text("New chat"))
                }
            }
            .navigationDestination(for: Int64.self) { id in
                if let item = model.conversations.first(where: { $0.id == id }) {
                    ChatView(model: model, conversation: item.conversation)
                }
            }
            .navigationDestination(for: ChatRoute.self) { route in
                ChatLoaderView(
                    model: model, jid: route.jid, title: model.contacts.first { $0.jid == route.jid }?.displayName)
            }
            .overlay {
                if visible.isEmpty {
                    ContentUnavailableView(
                        "No conversations yet", systemImage: "bubble.left.and.bubble.right",
                        description: Text("Tap the pencil to start a chat."))
                }
            }
            .sheet(isPresented: $showsNewChat) {
                NewChatSheet(model: model) { jid in open(jid) }
            }
            .task(id: model.pendingChatJid) {
                guard let jid = model.pendingChatJid else { return }
                model.pendingChatJid = nil
                open(jid)
            }
        }
    }

    private func open(_ jid: String) {
        path = NavigationPath()
        path.append(ChatRoute(jid: jid))
    }
}
