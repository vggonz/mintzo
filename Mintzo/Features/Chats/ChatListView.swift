import MintzoCore
import SwiftUI

struct ChatListView: View {
    let model: AppModel
    @State private var searchText = ""
    @State private var messageHits: [Message] = []
    /// The query `messageHits` answers; until it matches what is typed, "no results" is not claimed.
    @State private var searchedQuery = ""
    @State private var path = NavigationPath()
    @State private var sheet: ListSheet?
    @State private var busyInvitation: String?
    @State private var muteTargetId: Int64?
    @State private var filter = ConversationFilter.all

    private enum ListSheet: Identifiable {
        case newChat, newGroup, newChannel, joinGroup
        var id: Self { self }
    }

    /// Opens a conversation scrolled to one of its messages.
    private struct MessageRoute: Hashable {
        let conversationId: Int64
        let messageId: Int64
    }

    /// Empty one-to-one conversations (opened but never used) stay out of the list.
    private var visible: [ConversationListItem] {
        model.conversations.filter { $0.conversation.lastMessageId != nil || $0.conversation.kind == .groupchat }
    }

    /// Telling chats, groups and channels apart only helps once there is a room to tell them from.
    private var hasRooms: Bool { visible.contains { $0.conversation.kind == .groupchat } }

    private var activeFilter: ConversationFilter { hasRooms ? filter : .all }

    private var invitations: [RoomInvitation] { model.rooms == nil ? [] : model.invitations }

    private var query: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The conversations of the chosen part of the list; a search looks through all of them.
    private var filtered: [ConversationListItem] {
        guard !query.isEmpty else { return visible.filter { $0.isShown(by: activeFilter) } }
        return visible.filter {
            $0.conversation.displayTitle.localizedCaseInsensitiveContains(query)
                || ($0.lastBody?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    /// Messages found by the search, with the conversation each belongs to.
    private var hits: [(message: Message, conversation: Conversation)] {
        messageHits.compactMap { message in
            model.conversations.first { $0.id == message.conversationId }.map { (message, $0.conversation) }
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if !invitations.isEmpty {
                    Section("Invitations") {
                        ForEach(invitations) { invitation in
                            InvitationRow(
                                invitation: invitation, isBusy: busyInvitation == invitation.id,
                                onAccept: { accept(invitation) }, onDecline: { decline(invitation) })
                        }
                    }
                }
                Section {
                    ForEach(filtered) { item in
                        row(for: item)
                    }
                }
                if !hits.isEmpty {
                    Section("Messages") {
                        ForEach(hits, id: \.message.id) { hit in
                            NavigationLink(value: MessageRoute(
                                conversationId: hit.conversation.id ?? 0, messageId: hit.message.id ?? 0)
                            ) {
                                MessageHitRow(message: hit.message, conversation: hit.conversation)
                            }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .connectionStatusBar(model: model, title: "Chats")
            .searchable(text: $searchText, prompt: Text("Search chats and messages"))
            .task(id: query) {
                guard !query.isEmpty else {
                    messageHits = []
                    searchedQuery = ""
                    return
                }
                let text = query
                // A new keystroke cancels this task, so only a pause in typing reaches the database.
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                messageHits = await model.searchMessages(text)
                searchedQuery = text
            }
            .toolbar {
                if model.isDemo {
                    ToolbarItem(placement: .topBarLeading) { DemoBadge() }
                }
                if hasRooms {
                    ToolbarItem(placement: .topBarLeading) { filterMenu }
                }
                ToolbarItem(placement: .topBarTrailing) { newMenu }
            }
            .navigationDestination(for: Int64.self) { id in
                if let item = model.conversations.first(where: { $0.id == id }) {
                    ChatView(model: model, conversation: item.conversation)
                }
            }
            .navigationDestination(for: MessageRoute.self) { route in
                if let item = model.conversations.first(where: { $0.id == route.conversationId }) {
                    ChatView(model: model, conversation: item.conversation, focusMessageId: route.messageId)
                }
            }
            .navigationDestination(for: ChatRoute.self) { route in
                ChatLoaderView(
                    model: model, jid: route.jid, kind: route.kind,
                    title: model.addressBook.first { $0.jid == route.jid }?.displayName)
            }
            .overlay {
                if visible.isEmpty && invitations.isEmpty {
                    ContentUnavailableView(
                        "No conversations yet", systemImage: "bubble.left.and.bubble.right",
                        description: Text("Tap the pencil to start a chat."))
                } else if query.isEmpty && filtered.isEmpty && invitations.isEmpty {
                    ContentUnavailableView(
                        "Nothing in this filter", systemImage: "line.3.horizontal.decrease.circle",
                        description: Text("Choose another filter to see the rest."))
                } else if !query.isEmpty && searchedQuery == query && filtered.isEmpty && hits.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
            .sheet(item: $sheet) { sheet in
                switch sheet {
                case .newChat:
                    NewChatSheet(model: model) { jid in open(jid) }
                case .newGroup:
                    NewGroupSheet(model: model) { jid in open(jid, kind: .groupchat) }
                case .newChannel:
                    NewGroupSheet(model: model, kind: .channel) { jid in open(jid, kind: .groupchat) }
                case .joinGroup:
                    JoinGroupSheet(model: model) { jid in open(jid, kind: .groupchat) }
                }
            }
            .confirmationDialog(
                "Mute notifications", isPresented: Binding(
                    get: { muteTargetId != nil }, set: { if !$0 { muteTargetId = nil } }),
                titleVisibility: .visible, presenting: muteTargetId
            ) { id in
                MuteChoices(isMuted: false) { duration in
                    Task { await model.setMuted(duration, conversationId: id) }
                }
            }
            .task(id: model.pendingChatJid) {
                guard let jid = model.pendingChatJid else { return }
                model.pendingChatJid = nil
                open(jid)
            }
        }
    }

    private var filterMenu: some View {
        Menu {
            Picker("Filter conversations", selection: $filter) {
                ForEach(ConversationFilter.allCases) { part in
                    Text(part.title).tag(part)
                }
            }
        } label: {
            Image(systemName: activeFilter == .all
                ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
        }
        .accessibilityLabel(Text("Filter conversations"))
    }

    private var newMenu: some View {
        Menu {
            Button { sheet = .newChat } label: { Label("New chat", systemImage: "person") }
            if !model.isDemo {
                Button { sheet = .newGroup } label: { Label("New group", systemImage: "person.3") }
                Button { sheet = .newChannel } label: { Label("New channel", systemImage: "number") }
                Button { sheet = .joinGroup } label: { Label("Join a group or channel", systemImage: "arrow.right.circle") }
            }
        } label: {
            Image(systemName: "square.and.pencil")
        }
        .accessibilityLabel(Text("New chat"))
    }

    private func row(for item: ConversationListItem) -> some View {
        NavigationLink(value: item.id) {
            ConversationRow(
                item: item, isTyping: model.typingJids.contains(item.conversation.jid),
                supportsEncryption: model.supportsEncryption)
        }
        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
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
                    Task { await model.setMuted(nil, conversationId: item.id) }
                } label: {
                    Label("Unmute", systemImage: "bell.fill")
                }
                .tint(.indigo)
            } else {
                Button {
                    muteTargetId = item.id
                } label: {
                    Label("Mute", systemImage: "bell.slash.fill")
                }
                .tint(.indigo)
            }
        }
    }

    private func accept(_ invitation: RoomInvitation) {
        guard let rooms = model.rooms else { return }
        busyInvitation = invitation.id
        Task {
            defer { busyInvitation = nil }
            do {
                try await rooms.accept(invitation, nickname: rooms.suggestedNickname)
                open(invitation.roomJid, kind: .groupchat)
            } catch {
                model.errorMessage = groupErrorText(error)
            }
        }
    }

    private func decline(_ invitation: RoomInvitation) {
        guard let rooms = model.rooms else { return }
        Task {
            do {
                try await rooms.decline(invitation)
            } catch {
                model.errorMessage = error.localizedDescription
            }
        }
    }

    private func open(_ jid: String, kind: ConversationKind = .chat) {
        path = NavigationPath()
        path.append(ChatRoute(jid: jid, kind: kind))
    }
}

extension ConversationFilter {
    var title: LocalizedStringKey {
        switch self {
        case .all: "All"
        case .chats: "Chats"
        case .groups: "Groups"
        case .channels: "Channels"
        }
    }
}
