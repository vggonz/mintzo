import MintzoCore
import MintzoXMPP
import Observation
import SwiftUI

@MainActor
@Observable
final class ChatViewModel {
    private static let pageSize = 100
    private static let typingPause: Duration = .seconds(5)
    private static let draftSaveDelay: Duration = .milliseconds(600)

    let model: AppModel
    /// The conversation as it was when the chat was opened; `conversation` follows later changes.
    private let opened: Conversation
    private(set) var entries: [TimelineEntry] = []
    /// Whether the stored messages have been read once, so the view can show the chat already in place.
    private(set) var hasLoaded = false
    private(set) var isLoadingEarlier = false
    /// Whether the contact can receive OMEMO messages; `nil` until known or when it doesn't apply.
    private(set) var peerEncryption: OMEMOPeerStatus?
    /// How many of the newest messages are shown; raised when the user asks for older ones.
    private(set) var visibleLimit = ChatViewModel.pageSize
    var draft = ""
    /// A position found and waiting for the user to confirm sharing it.
    var pendingLocation: GeoURI?
    private(set) var isLocating = false
    /// Pictures and videos pasted into the composer, waiting for the user to confirm sending them.
    private(set) var pastedFiles: [PickedFile] = []
    private(set) var pastedSkippedSome = false
    private(set) var isPreparingPaste = false
    let recorder = VoiceRecorder()
    /// The message whose text is being changed in the composer, if any.
    private(set) var editing: MessageRow?
    /// The message the next text answers, if any.
    private(set) var replyingTo: MessageRow?
    /// A message the view should scroll to once it is on screen (a search hit, the message a reply answers).
    var scrollTarget: Int64?
    /// How many messages were unread when the chat was opened; reading them clears the count, so it is kept here.
    let unreadAtOpen: Int
    /// The entry the chat opens on: the "new messages" separator. Fixed when the messages are first read.
    private(set) var landingEntryId: String?
    /// The only message that offers Edit: the last one we sent.
    private(set) var editableMessageId: Int64?

    /// The oldest message that was unread when the chat was opened, the one the separator goes before. Messages that
    /// arrive while the chat is open are being read as they come and get no separator.
    @ObservationIgnored private var firstUnreadMessageId: Int64?
    @ObservationIgnored private var hasResolvedUnread = false
    @ObservationIgnored private var lastMarkedReadMessageId: Int64?
    @ObservationIgnored private var stashedDraft = ""
    @ObservationIgnored private var loadedRows = 0
    @ObservationIgnored private var archiveHasMore = true
    @ObservationIgnored private var isComposing = false
    @ObservationIgnored private var typingTimer: Task<Void, Never>?
    @ObservationIgnored private var draftSaver: Task<Void, Never>?
    /// Raised when the chat is left, so a paste that is still being read doesn't leave files behind.
    @ObservationIgnored private var pasteGeneration = 0

    init(model: AppModel, conversation: Conversation) {
        self.model = model
        self.opened = conversation
        self.unreadAtOpen = conversation.unreadCount
        draft = conversation.draft ?? ""
        // Enough messages are loaded to reach the oldest unread one.
        visibleLimit = FirstUnread.windowSize(unread: conversation.unreadCount, base: Self.pageSize)
    }

    /// Settings changed elsewhere (a contact's first encrypted message, the options menu) arrive through the list.
    var conversation: Conversation {
        model.conversations.first { $0.conversation.id == opened.id }?.conversation ?? opened
    }
    var isGroup: Bool { conversation.kind == .groupchat }
    /// Live state of the group; `nil` for one-to-one chats and in demo mode.
    var roomInfo: RoomInfo? { isGroup ? model.roomInfo(for: conversation.jid) : nil }
    /// The nicknames of the people in the group, offered when the user types `@`.
    var mentionNames: [String] { roomInfo?.occupants.map(\.nickname) ?? [] }
    /// What marks a mention in the messages of the group: the user's own nickname and everyone else's.
    var mentionHighlight: MentionHighlight {
        guard let info = roomInfo, let own = info.nickname else { return .none }
        return MentionHighlight(own: own, others: info.occupants.map(\.nickname).filter { $0 != own })
    }
    /// Messages cannot be sent to a group the server turned us away from, nor to a contact we blocked.
    var canCompose: Bool {
        if isBlocked { return false }
        if case .failed = roomInfo?.phase { return false }
        return true
    }
    /// The server drops what a blocked contact sends and what we send to them (XEP-0191).
    var isBlocked: Bool { !isGroup && model.isBlocked(conversation.jid) }
    var canBlock: Bool { !isGroup && !isSelfChat && !model.isDemo && model.supportsBlocking }
    /// The conversation with our own address: notes shared between our devices.
    var isSelfChat: Bool { !isGroup && model.isSelf(conversation.jid) }

    func block() {
        let jid = conversation.jid
        Task { await model.block(jid: jid) }
    }

    func unblock() {
        let jid = conversation.jid
        Task { await model.unblock(jid: jid) }
    }

    /// The encryption switch of a group is offered when the group can be encrypted, or when it is on and has to be
    /// switched off (the group changed).
    var canToggleGroupEncryption: Bool {
        peerEncryption == .available || conversation.omemoEnabled
    }
    var isPeerTyping: Bool { model.typingJids.contains(conversation.jid) }
    /// Older messages are either still stored on the device or can be fetched from the server archive.
    var canLoadEarlier: Bool { loadedRows >= visibleLimit || (archiveHasMore && model.canLoadEarlier) }

    /// A line above the composer when the contact or group cannot receive encrypted messages, or when part of a
    /// group would not be able to read them.
    var encryptionNotice: LocalizedStringKey? {
        if isGroup {
            if peerEncryption == .unavailable {
                return conversation.omemoEnabled
                    ? "This group can't be encrypted: it must be private and show who is in it. Turn encryption off in the menu to send messages."
                    : "This group can't be encrypted: it must be private and show who is in it. Messages are sent unencrypted."
            }
            let unreachable = unreachableMemberNames
            guard conversation.omemoEnabled, !unreachable.isEmpty else { return nil }
            let names = unreachable.prefix(3).joined(separator: ", ")
            return unreachable.count > 3
                ? "\(names) and \(unreachable.count - 3) more can't read your encrypted messages. They have no OMEMO keys."
                : "\(names) can't read your encrypted messages. They have no OMEMO keys."
        }
        guard peerEncryption == .unavailable else { return nil }
        return conversation.omemoEnabled
            ? "This contact doesn't seem to support OMEMO. Turn encryption off in the menu to send messages."
            : "This contact doesn't support OMEMO. Messages are sent unencrypted."
    }

    /// Names of the group members the last encrypted message could not be written for.
    private var unreachableMemberNames: [String] {
        guard let info = roomInfo else { return [] }
        return info.encryptionGaps.map { address in
            info.occupants.first { $0.realJid == address }?.nickname ?? JID(address)?.local ?? address
        }
    }

    /// Changes when something that decides whether encryption is possible becomes known: the connection, joining
    /// a group, and the group telling what it is like.
    struct EncryptionKey: Equatable {
        var connected: Bool
        var joined: Bool
        var discovered: Bool
    }

    var encryptionKey: EncryptionKey {
        EncryptionKey(
            connected: model.connectionStatus == .connected, joined: roomInfo?.isJoined ?? false,
            discovered: roomInfo?.features.isDiscovered ?? false)
    }

    /// Asks which encryption the contact supports and switches OMEMO on when the user hasn't chosen otherwise.
    func resolveEncryption() async {
        peerEncryption = await model.resolveEncryption(for: conversation)
    }

    /// The preview of each message that has a link, kept here and not in its row so that a list that reuses its rows
    /// doesn't lose it. Created as the rows are drawn, which is not a change the view has to react to.
    @ObservationIgnored private var linkPreviewModels: [Int64: LinkPreviewModel] = [:]

    func linkPreviewModel(for messageId: Int64) -> LinkPreviewModel {
        if let model = linkPreviewModels[messageId] { return model }
        let model = LinkPreviewModel()
        linkPreviewModels[messageId] = model
        return model
    }

    /// Reads into memory what the cache keeps about the links of the newest messages, so that the cards of the first
    /// rows are drawn with the rows and the chat doesn't change size under the reader as they are looked up.
    private func warmLinkPreviews(in rows: [MessageRow]) async {
        guard Preferences.showsLinkPreviews else { return }
        var seen = Set<URL>()
        for row in rows.reversed() where row.attachments.isEmpty {
            guard let url = LinkPreviewPolicy.eligibleURL(in: row.message.body), seen.insert(url).inserted else { continue }
            await model.linkPreviews.warm(url)
            if seen.count >= 40 { break }
        }
    }

    /// Follows the message stream until the view disappears or the limit changes (cancelled by `.task(id:)`).
    func observe() async {
        guard let conversationId = conversation.id else { return }
        do {
            try await StoreObservation.follow({
                model.store.messageRowsStream(conversationId: conversationId, limit: visibleLimit, myKey: model.myJid)
            }) { rows in
                loadedRows = rows.count
                if !hasResolvedUnread, !rows.isEmpty {
                    hasResolvedUnread = true
                    firstUnreadMessageId = FirstUnread.messageId(in: rows, unreadCount: unreadAtOpen)
                }
                if !hasLoaded { await warmLinkPreviews(in: rows) }
                entries = MessageTimeline.build(rows: rows, isGroup: isGroup, unreadFrom: firstUnreadMessageId)
                if !hasLoaded, entries.contains(.unreadSeparator) { landingEntryId = TimelineEntry.unreadSeparatorId }
                hasLoaded = true
                editableMessageId = MessageRow.editableMessageId(in: rows)
                if let editing, !rows.contains(where: { $0.id == editing.id && $0.canEdit }) { cancelEdit() }
                if let replyingTo {
                    // Follow the stored row (its server id may have arrived) and drop a reply to a message that can't be answered any more.
                    if let current = rows.first(where: { $0.id == replyingTo.id }), current.replyId(inGroup: isGroup) != nil {
                        self.replyingTo = current
                    } else {
                        self.replyingTo = nil
                    }
                }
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
            hasLoaded = true
            model.errorMessage = error.localizedDescription
        }
    }

    /// The longest message among those shown, when it is long enough to be shown in pieces: its size and how many
    /// pieces. A message this long is what the chat has left undrawn until it was scrolled.
    var longestMessage: (bytes: Int, segments: Int)? {
        var longest = ""
        for case .message(let item) in entries where item.row.message.body.utf8.count > longest.utf8.count {
            longest = item.row.message.body
        }
        guard MessageText.isLong(longest) else { return nil }
        return (longest.utf8.count, MessageText.displaySegments(of: longest).count)
    }

    var isConnected: Bool { model.connectionStatus == .connected }

    /// Asks the server archive for what this chat is missing; groups keep up with theirs on their own.
    func syncWithArchive() async {
        guard isConnected, !isGroup, !model.isDemo else { return }
        await model.syncChatArchive(jid: conversation.jid)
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
        if let editing {
            cancelEdit()
            guard let id = editing.message.id else { return }
            Task { await model.edit(messageId: id, text: text) }
            return
        }
        draft = ""
        let conversation = conversation
        let answered = replyingTo
        replyingTo = nil
        Task { await model.send(text, to: conversation, replyingTo: answered) }
    }

    // MARK: Replying

    /// Whether the message can be answered with a reply the other side can resolve.
    func canReply(to row: MessageRow) -> Bool {
        canCompose && !isEditing && row.replyId(inGroup: isGroup) != nil
    }

    func beginReply(_ row: MessageRow) {
        guard canReply(to: row) else { return }
        replyingTo = row
    }

    func cancelReply() { replyingTo = nil }

    /// Makes sure the message is within the messages shown, then asks the view to scroll to it. The request lapses
    /// when the message never shows up (it was deleted meanwhile).
    func reveal(messageId: Int64) async {
        let depth = (try? await model.store.messageDepth(messageId: messageId)) ?? 0
        guard depth > 0 else { return }
        if depth > visibleLimit { visibleLimit = depth + Self.pageSize }
        scrollTarget = messageId
        try? await Task.sleep(for: .seconds(3))
        if scrollTarget == messageId { scrollTarget = nil }
    }

    /// Brings into view the message a quote comes from: one written into the text (lines starting with ">") or the
    /// quote of a reply whose message is not known by id (`source` says which, for the log). Nothing happens when
    /// that message can't be found; the diagnostics log says how it was looked for, never what the quote said.
    func revealQuote(_ quote: String, inMessage messageId: Int64, source: String = "quote") async {
        do {
            let lookup = try await model.store.lookUpQuote(messageId: messageId, quote: quote)
            ExtensionLog.detail("quotes: \(source) tap \(QuoteResolver.shape(of: quote)) -> \(lookup.summary)")
            guard let original = lookup.messageId else { return }
            await reveal(messageId: original)
        } catch {
            ExtensionLog.detail(
                "quotes: \(source) tap \(QuoteResolver.shape(of: quote)) -> lookup failed (\(type(of: error)))")
        }
    }

    /// What the composer banner shows about the message being answered.
    var composerReply: ComposerReply? {
        guard let row = replyingTo else { return nil }
        let text = row.quotableText
        return ComposerReply(
            author: model.authorName(of: row, in: conversation),
            text: text.isEmpty ? String(localized: "Message") : text)
    }

    // MARK: Editing and deleting

    var isEditing: Bool { editing != nil }

    /// Puts the text of the message in the composer; sending then replaces it instead of adding a message.
    func beginEdit(_ row: MessageRow) {
        guard row.canEdit else { return }
        stopComposing()
        replyingTo = nil
        if editing == nil { stashedDraft = draft }
        editing = row
        draft = row.message.body
    }

    /// Leaves the edit and gives back what was being typed before it started.
    func cancelEdit() {
        guard editing != nil else { return }
        editing = nil
        draft = stashedDraft
        stashedDraft = ""
    }

    func retract(_ row: MessageRow) {
        Task { await model.retract(row) }
    }

    func moderate(_ row: MessageRow) {
        let conversation = conversation
        Task { await model.moderate(row, in: conversation) }
    }

    func disappeared() {
        stopComposing()
        recorder.cancel()
        pasteGeneration += 1
        discardPasted()
        draftSaver?.cancel()
        Task { await saveDraft() }
    }

    /// Typed text is kept shortly after the user pauses, so leaving the chat or closing the app doesn't lose it.
    private func scheduleDraftSave() {
        draftSaver?.cancel()
        draftSaver = Task { [weak self] in
            try? await Task.sleep(for: Self.draftSaveDelay)
            guard !Task.isCancelled else { return }
            await self?.saveDraft()
        }
    }

    /// While a message is being edited the composer holds its text, so the draft is what was typed before.
    private func saveDraft() async {
        guard !model.isDemo, let id = conversation.id else { return }
        await model.saveDraft(isEditing ? stashedDraft : draft, conversationId: id)
    }

    // MARK: Files and voice messages

    /// Finds where the user is, then lets them confirm before anything is sent.
    func shareLocation() {
        guard !isLocating else { return }
        isLocating = true
        Task {
            defer { isLocating = false }
            do {
                pendingLocation = try await LocationProvider.current()
            } catch is CancellationError {
                return
            } catch LocationError.denied {
                model.errorMessage = String(localized: "Location access is off. Turn it on for Mintzo in Settings.")
            } catch {
                model.errorMessage = String(localized: "Your location couldn't be determined.")
            }
        }
    }

    func sendPendingLocation() {
        guard let place = pendingLocation else { return }
        pendingLocation = nil
        let conversation = conversation
        Task { await model.send(place.uri, to: conversation) }
    }

    func attach(_ choice: AttachmentChoice) {
        switch choice {
        case .voice: startRecording()
        case .location: shareLocation()
        case .library(let item): share { try await $0.libraryItem(item) }
        case .capture(let capture): share { try await $0.captured(capture) }
        case .document(let url): share { try await $0.document(at: url) }
        }
    }

    /// Prepares the file off the main thread, then queues it for upload and sending.
    private func share(_ prepare: @escaping (MediaImporter) async throws -> PickedFile) {
        let files = model.attachments.files
        let conversation = conversation
        Task {
            do {
                try files.prepare()
                let file = try await prepare(MediaImporter(files: files))
                await model.send(file, to: conversation)
            } catch is CancellationError {
                return
            } catch let error as MediaImportError {
                model.errorMessage = error.message
            } catch {
                model.errorMessage = MediaImportError.unreadable.message
            }
        }
    }

    // MARK: Pasting

    /// Pictures and videos taken from the pasteboard in one go.
    static let pasteLimit = 10

    /// Whether pasting a picture or a video is offered: not while the message can't be sent, while another message is
    /// being edited or while a voice message is recorded.
    var canPasteMedia: Bool { canCompose && !isEditing && !recorder.isRecording }

    /// Copies what was pasted into the attachments directory, then shows it for confirmation before sending.
    func paste(_ providers: [NSItemProvider]) {
        guard canPasteMedia, !isPreparingPaste, pastedFiles.isEmpty, !providers.isEmpty else { return }
        isPreparingPaste = true
        pasteGeneration += 1
        let generation = pasteGeneration
        let files = model.attachments.files
        let items = PastedProviders(providers: providers)
        Task {
            defer { isPreparingPaste = false }
            try? files.prepare()
            let batch = await MediaImporter(files: files).pasted(items, limit: Self.pasteLimit)
            guard generation == pasteGeneration else {
                for file in batch.files { files.remove(file.localPath) }
                return
            }
            if batch.files.isEmpty {
                model.errorMessage = batch.tooLarge > 0
                    ? MediaImportError.tooLarge.message : MediaImportError.unreadable.message
            } else {
                pastedSkippedSome = batch.unreadable + batch.tooLarge + batch.omitted > 0
                pastedFiles = batch.files
            }
        }
    }

    /// Sends each pasted file as a message of its own, the way a file picked from the library is sent.
    func sendPasted() {
        let files = pastedFiles
        pastedFiles = []
        pastedSkippedSome = false
        let conversation = conversation
        Task {
            for file in files { await model.send(file, to: conversation) }
        }
    }

    func discardPasted() {
        let files = model.attachments.files
        for file in pastedFiles { files.remove(file.localPath) }
        pastedFiles = []
        pastedSkippedSome = false
    }

    func startRecording() {
        let files = model.attachments.files
        recorder.onAutoStop = { [weak self] in self?.finishRecording() }
        Task {
            try? files.prepare()
            switch await recorder.start(files: files) {
            case .permissionDenied?:
                model.errorMessage = String(localized: "Microphone access is off. Turn it on for Mintzo in Settings.")
            case .unavailable?:
                model.errorMessage = String(localized: "The recording couldn't be started.")
            case nil:
                break
            }
        }
    }

    func finishRecording() {
        guard let recording = recorder.finish() else { return }
        let file = MediaImporter(files: model.attachments.files).voice(named: recording.name, durationMs: recording.durationMs)
        let conversation = conversation
        Task { await model.send(file, to: conversation) }
    }

    func cancelRecording() {
        recorder.cancel()
    }

    // MARK: Typing notifications

    /// Announces "typing" to the contact while the draft changes, and "paused" a few seconds after the last edit.
    func draftChanged() {
        guard !model.isDemo, editing == nil else { return }
        scheduleDraftSave()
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
        let pinned = !conversation.isPinned
        Task { await model.setPinned(pinned, conversationId: id) }
    }

    func setMuted(_ duration: MuteDuration?) {
        guard let id = conversation.id else { return }
        Task { await model.setMuted(duration, conversationId: id) }
    }

    func setEncryption(_ enabled: Bool) {
        guard let id = conversation.id else { return }
        Task { await model.setEncryption(enabled, conversationId: id) }
    }

    func retry(_ row: MessageRow, unencrypted: Bool = false) {
        let conversation = conversation
        Task { await model.retry(row.message, in: conversation, unencrypted: unencrypted) }
    }

    /// Tries again to enter a group whose join failed.
    func rejoin() {
        guard let rooms = model.rooms else { return }
        let jid = conversation.jid
        Task {
            do {
                try await rooms.rejoin(room: jid)
            } catch {
                model.errorMessage = groupErrorText(error)
            }
        }
    }
}
