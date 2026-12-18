import MintzaCore
import Observation
import SwiftUI

@MainActor
@Observable
final class ChatViewModel {
    private static let pageSize = 100
    private static let typingPause: Duration = .seconds(5)

    let model: AppModel
    private(set) var conversation: Conversation
    private(set) var entries: [TimelineEntry] = []
    private(set) var isLoadingEarlier = false
    /// How many of the newest messages are shown; raised when the user asks for older ones.
    private(set) var visibleLimit = ChatViewModel.pageSize
    var draft = ""

    @ObservationIgnored private var lastMarkedReadMessageId: Int64?
    @ObservationIgnored private var loadedRows = 0
    @ObservationIgnored private var archiveHasMore = true
    @ObservationIgnored private var isComposing = false
    @ObservationIgnored private var typingTimer: Task<Void, Never>?

    init(model: AppModel, conversation: Conversation) {
        self.model = model
        self.conversation = conversation
    }

    var isGroup: Bool { conversation.kind == .groupchat }
    var isPeerTyping: Bool { model.typingJids.contains(conversation.jid) }
    /// Older messages are either still stored on the device or can be fetched from the server archive.
    var canLoadEarlier: Bool { loadedRows >= visibleLimit || (archiveHasMore && model.canLoadEarlier) }

    /// Follows the message stream until the view disappears or the limit changes (cancelled by `.task(id:)`).
    func observe() async {
        guard let conversationId = conversation.id else { return }
        do {
            for try await rows in model.store.messageRowsStream(
                conversationId: conversationId, limit: visibleLimit, myKey: model.myJid)
            {
                loadedRows = rows.count
                entries = MessageTimeline.build(rows: rows, isGroup: isGroup)
                if let last = rows.last, last.message.direction == .incoming, last.id != lastMarkedReadMessageId,
                    model.isAppActive
                {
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

    func loadEarlier() async {
        guard !isLoadingEarlier else { return }
        isLoadingEarlier = true
        defer { isLoadingEarlier = false }
        if loadedRows < visibleLimit {
            archiveHasMore = await model.loadEarlierMessages(jid: conversation.jid)
        }
        visibleLimit += Self.pageSize
    }

    func send() {
        let text = draft
        draft = ""
        let conversation = conversation
        Task { await model.send(text, to: conversation) }
    }

    func disappeared() {
        stopComposing()
    }

    // MARK: Typing notifications

    /// Announces "typing" to the contact while the draft changes, and "paused" a few seconds after the last edit.
    func draftChanged() {
        guard !model.isDemo else { return }
        if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            stopComposing()
            return
        }
        if !isComposing {
            isComposing = true
            model.setComposing(true, with: conversation.jid)
        }
        typingTimer?.cancel()
        typingTimer = Task { [weak self] in
            try? await Task.sleep(for: Self.typingPause)
            guard !Task.isCancelled else { return }
            self?.stopComposing()
        }
    }

    private func stopComposing() {
        typingTimer?.cancel()
        typingTimer = nil
        guard isComposing else { return }
        isComposing = false
        model.setComposing(false, with: conversation.jid)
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
