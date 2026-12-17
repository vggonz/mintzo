import MintzaCore
import Observation
import SwiftUI

@MainActor
@Observable
final class ChatViewModel {
    let model: AppModel
    private(set) var conversation: Conversation
    private(set) var entries: [TimelineEntry] = []
    var draft = ""

    @ObservationIgnored private var lastMarkedReadMessageId: Int64?

    init(model: AppModel, conversation: Conversation) {
        self.model = model
        self.conversation = conversation
    }

    var isGroup: Bool { conversation.kind == .groupchat }

    /// Follows the message stream until the view disappears (cancelled by `.task`).
    func observe() async {
        guard let conversationId = conversation.id else { return }
        do {
            for try await rows in model.store.messageRowsStream(conversationId: conversationId, myKey: model.myJid) {
                entries = MessageTimeline.build(rows: rows, isGroup: isGroup)
                if let last = rows.last, last.message.direction == .incoming, last.id != lastMarkedReadMessageId {
                    lastMarkedReadMessageId = last.id
                    await model.markRead(conversationId: conversationId)
                }
            }
        } catch is CancellationError {
            return
        } catch {
            model.errorMessage = error.localizedDescription
        }
    }

    func send() {
        let text = draft
        draft = ""
        let conversation = conversation
        Task { await model.send(text, to: conversation) }
    }

    func react(_ emoji: String, to row: MessageRow) {
        let conversation = conversation
        Task { await model.toggleReaction(emoji, on: row, in: conversation) }
    }

    func togglePinned() {
        guard let id = conversation.id else { return }
        conversation.isPinned.toggle()
        let pinned = conversation.isPinned
        Task { await model.setPinned(pinned, conversationId: id) }
    }

    func toggleMuted() {
        guard let id = conversation.id else { return }
        let muted = !conversation.isMuted()
        conversation.mutedUntil = muted ? Date().addingTimeInterval(8 * 3600) : nil
        Task { await model.setMuted(muted, conversationId: id) }
    }

    func setEncryption(_ enabled: Bool) {
        guard let id = conversation.id else { return }
        conversation.omemoEnabled = enabled
        Task { await model.setEncryption(enabled, conversationId: id) }
    }
}
