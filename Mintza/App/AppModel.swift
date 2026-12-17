import Foundation
import MintzaCore
import MintzaXMPP
import Observation

/// Root application state shared by all screens. It runs either on a live XMPP session or on demo data.
@MainActor
@Observable
final class AppModel {
    let store: ChatStore
    let account: Account
    /// `nil` in demo mode.
    let session: XMPPAccountSession?

    private(set) var conversations: [ConversationListItem] = []
    private(set) var contacts: [Contact] = []
    var errorMessage: String?

    @ObservationIgnored private var observationTasks: [Task<Void, Never>] = []

    init(store: ChatStore, account: Account, session: XMPPAccountSession?) {
        self.store = store
        self.account = account
        self.session = session
    }

    var isDemo: Bool { session == nil }
    var myJid: String { account.jid }
    var accountId: Int64 { account.id ?? 0 }
    var unreadTotal: Int { conversations.filter { !$0.conversation.isMuted() }.reduce(0) { $0 + $1.conversation.unreadCount } }
    /// Presence is unknown while the stream is down (nobody is shown online); it is kept in the session so a resumed stream restores it.
    var onlineJids: Set<String> {
        guard let session else { return DemoSeeder.onlineJids }
        return session.status == .connected ? session.onlineJids : []
    }
    var connectionStatus: ConnectionStatus { session?.status ?? .connected }

    static func makeDemo() async throws -> AppModel {
        let store = ChatStore(database: try MintzaDatabase.inMemory())
        let account = try await DemoSeeder.seed(into: store)
        return AppModel(store: store, account: account, session: nil)
    }

    /// Starts the long-lived observation of the conversation list and the roster.
    func start() {
        guard observationTasks.isEmpty else { return }
        observationTasks = [
            observe(store.conversationListStream(accountId: accountId)) { $0.conversations = $1 },
            observe(store.contactsStream(accountId: accountId)) { $0.contacts = $1 },
        ]
    }

    func stopObserving() {
        observationTasks.forEach { $0.cancel() }
        observationTasks = []
    }

    private func observe<Value: Sendable>(
        _ stream: AsyncThrowingStream<Value, Error>, apply: @escaping @MainActor (AppModel, Value) -> Void
    ) -> Task<Void, Never> {
        Task { [weak self] in
            do {
                for try await value in stream {
                    guard let self else { return }
                    apply(self, value)
                }
            } catch is CancellationError {
                return
            } catch {
                self?.errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: Conversation actions

    func markRead(conversationId: Int64) async {
        await perform { try await store.markRead(conversationId: conversationId) }
    }

    func setPinned(_ pinned: Bool, conversationId: Int64) async {
        await perform { try await store.setPinned(conversationId: conversationId, pinned) }
    }

    func setMuted(_ muted: Bool, conversationId: Int64) async {
        let until = muted ? Date().addingTimeInterval(8 * 3600) : nil
        await perform { try await store.setMuted(conversationId: conversationId, until: until) }
    }

    func setEncryption(_ enabled: Bool, conversationId: Int64) async {
        await perform { try await store.setOMEMOEnabled(conversationId: conversationId, enabled) }
    }

    func openConversation(jid: String, title: String?, kind: ConversationKind) async -> Conversation? {
        do {
            return try await store.conversation(accountId: accountId, jid: jid, kind: kind, title: title)
        } catch is CancellationError {
            return nil
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    // MARK: Messaging

    func send(_ text: String, to conversation: Conversation) async {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, let conversationId = conversation.id else { return }
        let stanzaId = UUID().uuidString
        await perform {
            _ = try await store.queueOutgoing(
                accountId: accountId, conversationJid: conversation.jid, kind: conversation.kind, myJid: myJid,
                stanzaId: stanzaId, body: body, isEncrypted: conversation.omemoEnabled)
        }
        if isDemo { await simulateDelivery(conversationId: conversationId, stanzaId: stanzaId) }
    }

    /// Toggles one of my reactions on a message, sending the full updated set (XEP-0444 semantics).
    func toggleReaction(_ emoji: String, on row: MessageRow, in conversation: Conversation) async {
        guard let conversationId = conversation.id else { return }
        var emojis = row.reactions.filter(\.reactedByMe).map(\.emoji)
        if let index = emojis.firstIndex(of: emoji) {
            emojis.remove(at: index)
        } else {
            emojis.append(emoji)
        }
        let target: ReactionTarget
        if conversation.kind == .groupchat, let serverId = row.message.serverId {
            target = .serverId(serverId)
        } else {
            target = .stanzaId(row.message.stanzaId)
        }
        await perform {
            _ = try await store.applyReactions(
                conversationId: conversationId, target: target, senderKey: myJid, emojis: emojis, at: Date())
        }
    }

    // MARK: Internals

    private func perform(_ work: () async throws -> Void) async {
        do {
            try await work()
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func simulateDelivery(conversationId: Int64, stanzaId: String) async {
        for status in [MessageStatus.sent, .delivered, .displayed] {
            try? await Task.sleep(for: .milliseconds(700))
            _ = try? await store.updateStatus(conversationId: conversationId, stanzaId: stanzaId, to: status)
        }
    }
}
