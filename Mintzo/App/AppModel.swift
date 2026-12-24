import Foundation
import MintzoCalls
import MintzoCore
import MintzoXMPP
import Observation

/// Root application state shared by all screens. It runs either on a live XMPP session or on demo data.
@MainActor
@Observable
final class AppModel {
    let store: ChatStore
    let account: Account
    /// `nil` in demo mode.
    let session: XMPPAccountSession?

    /// The conversations and contacts as they are shown: people the roster doesn't name carry the name they publish.
    private(set) var conversations: [ConversationListItem] = []
    private(set) var contacts: [Contact] = []
    /// The name we publish for ourselves (nickname or full name), if any. Titles the chat with ourselves.
    private(set) var ownName: String?
    /// Pending invitations to groups.
    private(set) var invitations: [RoomInvitation] = []
    var errorMessage: String?
    /// Set when a notification is tapped; the chat list consumes it and opens the conversation.
    var pendingChatJid: String?
    /// Set when an `xmpp:` link is opened; the chat list consumes it and asks what to do (see `LinkRouter`).
    var pendingLink: IncomingLink?
    /// The conversation currently on screen, so its messages don't raise notifications.
    private(set) var activeChatJid: String?
    private(set) var isAppActive = true

    @ObservationIgnored private var observationTasks: [Task<Void, Never>] = []
    /// The number last handed to the system; the list is observed on every change, the badge rarely changes.
    @ObservationIgnored private var shownBadge = -1
    @ObservationIgnored private var storedConversations: [ConversationListItem] = []
    /// Per conversation, the sends waiting for the one being queued; a conversation without an entry is idle.
    @ObservationIgnored private var sendLanes: [Int64: [CheckedContinuation<Void, Never>]] = [:]
    @ObservationIgnored private var storedContacts: [Contact] = []
    @ObservationIgnored private var publishedNames: [PeerNameRecord] = []
    @ObservationIgnored private let notifications: LocalNotifications?
    /// Files shared in conversations: where they are on this device and the downloads in progress.
    let attachments: AttachmentCoordinator
    /// The pictures people published for themselves.
    let avatars: AvatarStore
    /// Previews of the pages linked in messages (only used while the setting is on).
    let linkPreviews: LinkPreviews
    /// Voice and video calls; `nil` in demo mode.
    private(set) var calls: CallManager?

    init(
        store: ChatStore, account: Account, session: XMPPAccountSession?, attachments: AttachmentCoordinator,
        avatars: AvatarStore, notifications: LocalNotifications? = nil
    ) {
        self.store = store
        self.account = account
        self.session = session
        self.attachments = attachments
        self.avatars = avatars
        self.linkPreviews = LinkPreviews(store: store)
        self.notifications = notifications
        if let session {
            calls = CallManager(
                accountId: account.id ?? 0, signaling: session.calls, store: store,
                displayName: { [weak self] in self?.displayName(for: $0) ?? $0 })
        }
    }

    func displayName(for jid: String) -> String {
        if jid == myJid, let ownName { return ownName }
        return conversations.first { $0.conversation.jid == jid }?.conversation.displayTitle
            ?? contacts.first { $0.jid == jid }?.displayName
            ?? jid
    }

    func isSelf(_ jid: String) -> Bool { jid == myJid }

    var isDemo: Bool { session == nil }
    /// Group chats of the live session; `nil` in demo mode.
    var rooms: RoomService? { session?.rooms }
    func roomInfo(for jid: String) -> RoomInfo? { rooms?.info(for: jid) }
    var supportsEncryption: Bool { isDemo || session?.supportsOMEMO == true }
    var typingJids: Set<String> { session?.typingJids ?? [] }
    var canLoadEarlier: Bool {
        guard let session else { return false }
        return session.status == .connected && session.capabilities.supportsMAM
    }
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
        let store = ChatStore(database: try MintzoDatabase.inMemory())
        let account = try await DemoSeeder.seed(into: store)
        let files = AttachmentFiles(directory: FileManager.default.temporaryDirectory.appending(path: "MintzoDemo"))
        return AppModel(
            store: store, account: account, session: nil,
            attachments: AttachmentCoordinator(files: files, ownDomain: "", fetch: nil), avatars: AvatarStore(files: nil))
    }

    /// Starts the long-lived observation of the conversation list and the roster.
    func start() {
        guard observationTasks.isEmpty else { return }
        let store = store, accountId = accountId
        observationTasks = [
            observe({ store.conversationListStream(accountId: accountId) }) {
                $0.storedConversations = $1
                $0.applyNames()
                $0.updateBadge()
            },
            observe({ store.contactsStream(accountId: accountId) }) {
                $0.storedContacts = $1
                $0.applyNames()
            },
            observe({ store.peerNamesStream(accountId: accountId) }) {
                $0.publishedNames = $1
                $0.applyNames()
            },
            observe({ store.invitationsStream(accountId: accountId) }) { $0.invitations = $1 },
        ]
        avatars.start(store: store, accountId: accountId)
        guard let session, let notifications else { return }
        session.onIncomingMessage = { [weak self] in self?.handleIncoming($0) }
        calls?.onMissedCall = { [weak self] in self?.notifyMissedCall($0) }
        calls?.onFailedCall = { [weak self] record in
            // Wait for the call screen to go away; an alert can't be shown over it.
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(700))
                guard let self else { return }
                errorMessage = String(localized: "The call with \(displayName(for: record.peerJid)) couldn't be connected or was interrupted.")
            }
        }
        notifications.onOpenChat = { [weak self] in self?.pendingChatJid = $0 }
        notifications.activate()
        RemotePush.shared.onChange = { [weak self] in self?.applyPush() }
        applyPrivacy()
        applyProfileSettings()
        applyPush()
    }

    func stopObserving() {
        observationTasks.forEach { $0.cancel() }
        observationTasks = []
        avatars.stop()
        session?.onIncomingMessage = nil
        calls?.onMissedCall = nil
        calls?.onFailedCall = nil
        calls?.onActivityChange = nil
        calls?.hangUp()
        notifications?.onOpenChat = nil
        notifications?.setBadge(0)
        shownBadge = -1
        RemotePush.shared.onChange = nil
    }

    // MARK: Preferences and lifecycle

    /// Pushes the user's privacy choices (Settings) into the live session.
    func applyPrivacy() {
        session?.privacy = ChatPrivacy(
            sendsReadMarkers: Preferences.sendsReadMarkers, sendsTypingState: Preferences.sendsTypingState)
    }

    /// Tells the session whether the server should wake this device for new messages (Settings → Notifications).
    func applyPush() {
        session?.configurePush(RemotePush.shared.registration)
    }

    /// The Settings switch changed: ask iOS for a token if one is needed, and update the registration.
    func pushSwitchChanged() {
        RemotePush.shared.registerIfWanted()
        applyPush()
    }

    func setAppActive(_ active: Bool) {
        isAppActive = active
        // What arrived while the app was closed shows up in the chats; the generic alerts for it have done their job.
        if active {
            notifications?.clearRemote()
            if RemotePush.shared.token == nil { RemotePush.shared.registerIfWanted() }
        }
        guard active, let jid = activeChatJid else { return }
        notifications?.clear(jid: jid)
        if let item = conversations.first(where: { $0.conversation.jid == jid }), item.conversation.unreadCount > 0 {
            Task { await markRead(conversationId: item.id) }
        }
    }

    func chatDidAppear(jid: String) {
        activeChatJid = jid
        notifications?.clear(jid: jid)
    }

    func chatDidDisappear(jid: String) {
        if activeChatJid == jid { activeChatJid = nil }
    }

    private func updateBadge() {
        guard !isDemo, shownBadge != unreadTotal else { return }
        shownBadge = unreadTotal
        notifications?.setBadge(shownBadge)
    }

    /// Roster names win; for contacts without one, and for the conversations with them, the name they publish is shown.
    /// Nothing here is written back to the roster.
    private func applyNames() {
        var published = publishedNames
        if !published.contains(where: { $0.jid == myJid }),
            let name = account.displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty
        {
            published.append(PeerNameRecord(accountId: accountId, jid: myJid, name: name))
        }
        let own = published.first { $0.jid == myJid }?.name
        if own != ownName { ownName = own }
        let directory = PeerDirectory(contacts: storedContacts, published: published)
        let resolvedContacts = directory.resolving(storedContacts)
        if resolvedContacts != contacts { contacts = resolvedContacts }
        let resolvedConversations = directory.resolving(storedConversations)
        if resolvedConversations != conversations { conversations = resolvedConversations }
    }

    private func handleIncoming(_ notice: IncomingNotice) {
        let item = conversations.first { $0.conversation.jid == notice.conversationJid }
        if item?.conversation.isMuted() == true { return }
        if isAppActive, activeChatJid == notice.conversationJid { return }
        // The server wakes the phone for this message through push, so a local alert would be a second one.
        if !isAppActive, session?.pushStatus == .active { return }
        let title = item?.conversation.displayTitle
            ?? contacts.first { $0.jid == notice.conversationJid }?.displayName
            ?? notice.conversationJid
        let body = NotificationBody(
            text: notice.body, isUnreadable: notice.isUnreadable, attachmentKind: notice.attachmentKind,
            showsPreview: Preferences.showsNotificationPreviews)
        notifications?.post(
            title: title, body: PreviewText.notificationText(for: body, senderNick: notice.senderNick),
            jid: notice.conversationJid)
    }

    private func notifyMissedCall(_ record: CallRecord) {
        let body = record.media == .video ? String(localized: "Missed video call") : String(localized: "Missed call")
        notifications?.post(title: displayName(for: record.peerJid), body: body, jid: record.peerJid)
    }

    /// Follows a stream of stored values. When the database is suspended with the app (see `AppLaunch`), the stream
    /// ends with an interruption: it is simply started again once the app is back.
    private func observe<Value: Sendable>(
        _ makeStream: @escaping @Sendable () -> AsyncThrowingStream<Value, Error>,
        apply: @escaping @MainActor (AppModel, Value) -> Void
    ) -> Task<Void, Never> {
        Task { [weak self] in
            do {
                try await StoreObservation.follow(makeStream) { value in
                    guard let self else { return }
                    apply(self, value)
                }
            } catch {
                self?.errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: Conversation actions

    func markRead(conversationId: Int64) async {
        await perform {
            if let session {
                try await session.markRead(conversationId: conversationId)
            } else {
                try await store.markRead(conversationId: conversationId)
            }
        }
    }

    /// The list's "Mark as read": besides the read state it takes the chat's notifications off the lock screen, as
    /// opening the chat would.
    func markReadFromList(conversationId: Int64, jid: String) async {
        await markRead(conversationId: conversationId)
        notifications?.clear(jid: jid)
    }

    func setPinned(_ pinned: Bool, conversationId: Int64) async {
        await perform { try await store.setPinned(conversationId: conversationId, pinned) }
    }

    /// Mutes for the given time, or lifts the mute when `duration` is nil.
    func setMuted(_ duration: MuteDuration?, conversationId: Int64) async {
        let until = duration?.end()
        await perform { try await store.setMuted(conversationId: conversationId, until: until) }
    }

    /// Saved in the background as the user types, so a failure is not worth an alert.
    func saveDraft(_ text: String, conversationId: Int64) async {
        try? await store.setDraft(conversationId: conversationId, text)
    }

    func setEncryption(_ enabled: Bool, conversationId: Int64) async {
        await perform { try await store.setOMEMOEnabled(conversationId: conversationId, enabled) }
    }

    /// What is known about whether the contact (or a group) can receive OMEMO messages. For a conversation the user
    /// has not decided about, encryption is switched on as soon as it turns out to be possible. `nil` when not applicable.
    @discardableResult
    func resolveEncryption(for conversation: Conversation) async -> OMEMOPeerStatus? {
        guard let session, session.supportsOMEMO, let id = conversation.id else { return nil }
        let decided = conversation.omemoEnabled || conversation.omemoPinned || !Preferences.usesOMEMOByDefault
        switch conversation.kind {
        case .chat:
            if decided { return await session.omemoStatus(of: conversation.jid) }
            return await session.resolveEncryption(conversationId: id, jid: conversation.jid)
        case .groupchat:
            if decided { return session.groupEncryptionStatus(of: conversation.jid) }
            return await session.resolveGroupEncryption(conversationId: id, room: conversation.jid)
        }
    }

    func openConversation(jid: String, title: String?, kind: ConversationKind) async -> Conversation? {
        do {
            return try await DatabaseResume.retrying {
                try await store.conversation(accountId: accountId, jid: jid, kind: kind, title: title)
            }
        } catch is CancellationError {
            return nil
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    // MARK: Contacts

    var subscriptionRequests: [String] { session?.subscriptionRequests ?? [] }

    // MARK: Blocking

    var supportsBlocking: Bool { session?.capabilities.supportsBlocking == true }
    /// Addresses (or whole domains) the server blocks for us, sorted for display.
    var blockedAddresses: [String] { (session?.blockedJids ?? []).sorted() }

    /// Whether the server blocks this contact, either by address or because it blocks the whole domain.
    func isBlocked(_ jid: String) -> Bool {
        guard let blocked = session?.blockedJids, !blocked.isEmpty else { return false }
        let parsed = MintzoCore.JID(jid)
        return blocked.contains(jid) || parsed.map { blocked.contains($0.bareString) || blocked.contains($0.domain) } == true
    }

    func block(jid: String) async {
        guard let session else { return }
        await perform { try await session.block(jid: jid) }
    }

    func unblock(jid: String) async {
        guard let session else { return }
        await perform { try await session.unblock(jid: jid) }
    }

    /// Adds the address to the roster. Returns whether it worked; failures are shown to the user.
    @discardableResult
    func addContact(jid: String, name: String? = nil) async -> Bool {
        guard let session else { return false }
        var succeeded = false
        await perform {
            try await session.addContact(jid: jid, name: name)
            succeeded = true
        }
        return succeeded
    }

    func acceptSubscriptionRequest(from jid: String) async {
        guard let session else { return }
        await perform { try await session.acceptSubscriptionRequest(from: jid) }
    }

    func declineSubscriptionRequest(from jid: String) async {
        guard let session else { return }
        await perform { try await session.declineSubscriptionRequest(from: jid) }
    }

    func removeContact(jid: String) async {
        guard let session else { return }
        let removed = await perform { try await session.removeContact(jid: jid) }
        if removed { ConversationDonor.forget(jid: jid) }
    }

    // MARK: Calls

    func deleteCall(sid: String) async {
        await perform { try await store.deleteCall(accountId: accountId, sid: sid) }
    }

    func clearCallHistory() async {
        await perform { try await store.clearCalls(accountId: accountId) }
    }

    /// The contact book as the screens list it: the roster plus ourselves, so the chat with oneself is one more
    /// entry. We are never added to the roster; this entry only exists here.
    var addressBook: [Contact] {
        guard !isDemo else { return contacts }
        let own = Contact(accountId: accountId, jid: myJid, name: ownName, subscription: .both)
        return (contacts.filter { $0.jid != myJid } + [own]).sortedByName()
    }

    /// The name the user gave the contact, if any (what the roster holds, as opposed to what they publish).
    func rosterName(of jid: String) -> String? {
        let name = storedContacts.first { $0.jid == jid }?.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        return name?.isEmpty == false ? name : nil
    }

    func isRosterContact(_ jid: String) -> Bool {
        storedContacts.contains { $0.jid == jid }
    }

    /// Names the contact. A blank name goes back to the one they publish. Returns whether it worked; failures are
    /// shown to the user.
    @discardableResult
    func renameContact(jid: String, name: String?) async -> Bool {
        guard let session else { return false }
        do {
            try await session.setContactName(jid: jid, name: name)
            return true
        } catch is CancellationError {
        } catch {
            errorMessage = accountErrorText(error)
        }
        return false
    }

    /// The name the person publishes for themselves, asked of their server now.
    func publishedName(of jid: String) async -> String? {
        await session?.publishedName(of: jid)
    }

    // MARK: Encryption keys

    /// Takes one of our other devices off the encryption keys published for our account. Returns whether it worked;
    /// failures are shown to the user.
    func removeOwnOMEMODevice(deviceId: Int32) async -> Bool {
        guard let session else { return false }
        do {
            try await session.removeOwnOMEMODevice(deviceId: deviceId)
            return true
        } catch let failure as OMEMODeviceFailure {
            switch failure {
            case .thisDevice: errorMessage = String(localized: "This is the device you are using, so it can't be removed.")
            case .offline: errorMessage = String(localized: "You're not connected to the server. Try again once you are.")
            case .notConfirmed:
                errorMessage = String(localized: "The server didn't confirm the change. Try again in a moment.")
            }
        } catch is CancellationError {
        } catch {
            errorMessage = accountErrorText(error)
        }
        return false
    }

    /// Forgets the keys of a device that is no longer published.
    @discardableResult
    func forgetOMEMODevice(jid: String, deviceId: Int32) -> Bool {
        session?.forgetOMEMODevice(jid: jid, deviceId: deviceId) ?? false
    }

    // MARK: Messaging

    /// Messages of any conversation containing every word typed (the last as a prefix), newest first.
    func searchMessages(_ text: String) async -> [Message] {
        (try? await store.search(accountId: accountId, text: text, limit: 40)) ?? []
    }

    func send(_ text: String, to conversation: Conversation, replyingTo reply: MessageRow? = nil) async {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, let conversationId = conversation.id else { return }
        let stanzaId = UUID().uuidString
        let answered = reply.flatMap { replyDetails(for: $0, in: conversation) }
        await sendOutgoing(to: conversation, conversationId: conversationId, stanzaId: stanzaId) { encrypted in
            _ = try await store.queueOutgoing(
                accountId: accountId, conversationJid: conversation.jid, kind: conversation.kind, myJid: myJid,
                stanzaId: stanzaId, body: body, replyToStanzaId: answered?.id, replyToJid: answered?.author,
                replyQuote: answered?.quote, isEncrypted: encrypted)
        }
    }

    /// Queues one outgoing message and, once that worked, hands it on: to the session, or to the demo's pretend
    /// delivery. A message that could not be queued goes no further.
    private func sendOutgoing(
        to conversation: Conversation, conversationId: Int64, stanzaId: String,
        queue: (_ encrypted: Bool) async throws -> Void
    ) async {
        // One message at a time per conversation: working out whether to encrypt can take a while, and a message sent
        // later must not be queued before an earlier one.
        await enterSendLane(conversationId)
        let encrypted = await shouldEncrypt(conversation)
        let queued = await perform { try await queue(encrypted) }
        leaveSendLane(conversationId)
        guard queued else { return }
        if let session {
            session.sendQueuedMessages()
            donateSuggestion(for: conversation)
        } else {
            await simulateDelivery(conversationId: conversationId, stanzaId: stanzaId)
        }
    }

    private func enterSendLane(_ conversationId: Int64) async {
        guard sendLanes[conversationId] != nil else {
            sendLanes[conversationId] = []
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            sendLanes[conversationId]?.append(continuation)
        }
    }

    /// Lets the next message waiting in the conversation go on, in the order they arrived.
    private func leaveSendLane(_ conversationId: Int64) {
        guard var waiting = sendLanes[conversationId], !waiting.isEmpty else {
            sendLanes[conversationId] = nil
            return
        }
        let next = waiting.removeFirst()
        sendLanes[conversationId] = waiting
        next.resume()
    }

    /// The conversations the user writes to, people and groups, are offered as targets in the share sheet.
    private func donateSuggestion(for conversation: Conversation) {
        if conversation.kind == .groupchat {
            ConversationDonor.donate(
                jid: conversation.jid, title: conversation.displayTitle, avatarFile: avatars.fileURL(for: conversation.jid),
                isGroup: true)
            return
        }
        let title = isSelf(conversation.jid) ? String(localized: "Notes to yourself") : displayName(for: conversation.jid)
        ConversationDonor.donate(jid: conversation.jid, title: title, avatarFile: avatars.fileURL(for: conversation.jid))
    }

    /// How a message is named in a quote of it: by nickname in a group, by name in a chat.
    func authorName(of row: MessageRow, in conversation: Conversation) -> String {
        if row.message.direction == .outgoing {
            if conversation.kind == .groupchat { return roomInfo(for: conversation.jid)?.nickname ?? myJid }
            return ownName ?? myJid
        }
        if conversation.kind == .groupchat { return row.message.senderNick ?? row.message.senderJid }
        return displayName(for: conversation.jid)
    }

    /// What a reply to the message needs (XEP-0461): the id the other side knows it by, its author as the reply
    /// names them, and the quote for clients that do not know replies (XEP-0428).
    private func replyDetails(for row: MessageRow, in conversation: Conversation) -> (id: String, author: String?, quote: String)? {
        let isGroup = conversation.kind == .groupchat
        guard let id = row.replyId(inGroup: isGroup) else { return nil }
        let author: String?
        if isGroup {
            let nick = row.message.direction == .outgoing ? roomInfo(for: conversation.jid)?.nickname : row.message.senderNick
            author = nick.map { "\(conversation.jid)/\($0)" }
        } else {
            author = row.message.direction == .outgoing ? myJid : conversation.jid
        }
        let quote = ReplyFallback.quote(author: authorName(of: row, in: conversation), text: row.quotableText)
        return (id, author, quote)
    }

    /// Queues a file (already inside the attachments directory) for upload and sending.
    func send(_ file: PickedFile, to conversation: Conversation) async {
        guard let conversationId = conversation.id else {
            attachments.files.remove(file.localPath)
            return
        }
        let stanzaId = UUID().uuidString
        let draft = file.draft
        await sendOutgoing(to: conversation, conversationId: conversationId, stanzaId: stanzaId) { encrypted in
            _ = try await store.queueOutgoing(
                accountId: accountId, conversationJid: conversation.jid, kind: conversation.kind, myJid: myJid,
                stanzaId: stanzaId, body: "", isEncrypted: encrypted, attachments: [draft])
        }
    }

    /// Unknown (offline, slow server) counts as encrypted: a message must not go out in the clear by accident.
    private func shouldEncrypt(_ conversation: Conversation) async -> Bool {
        let usesByDefault = Preferences.usesOMEMOByDefault
        let needsPeer = EncryptionPolicy.needsPeerStatus(
            supportsOMEMO: supportsEncryption, omemoEnabled: conversation.omemoEnabled,
            omemoPinned: conversation.omemoPinned, usesByDefault: usesByDefault)
        let peer = needsPeer ? await resolveEncryption(for: conversation) : nil
        return EncryptionPolicy.shouldEncrypt(
            supportsOMEMO: supportsEncryption, omemoEnabled: conversation.omemoEnabled,
            omemoPinned: conversation.omemoPinned, usesByDefault: usesByDefault, peer: peer)
    }

    /// Queues a failed message again. `unencrypted` is the user's explicit choice to send it without OMEMO.
    func retry(_ message: Message, in conversation: Conversation, unencrypted: Bool = false) async {
        guard let conversationId = conversation.id else { return }
        await perform {
            if try await store.retryFailed(conversationId: conversationId, stanzaId: message.stanzaId, unencrypted: unencrypted) {
                session?.sendQueuedMessages()
            }
        }
    }

    /// Fetches older messages from the server archive. Returns whether there may be more.
    func loadEarlierMessages(jid: String) async -> Bool {
        await session?.loadEarlierMessages(with: jid) ?? false
    }

    /// Brings the archive of a chat that has just been opened up to date.
    func syncChatArchive(jid: String) async {
        await session?.syncChatArchive(with: jid)
    }

    // MARK: Editing, deleting and moderating

    /// Changes the text of a message we sent and tells the other side (XEP-0308).
    func edit(messageId: Int64, text: String) async {
        do {
            try await store.editOutgoing(messageId: messageId, body: text)
        } catch MessageActionError.emptyBody {
            return
        } catch MessageActionError.notAllowed {
            errorMessage = String(localized: "This message can't be edited.")
            return
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        session?.sendQueuedMessages()
    }

    /// Takes back a message we sent (XEP-0424). Its text is removed here at once and the files it carried are deleted.
    func retract(_ row: MessageRow) async {
        guard let id = row.message.id else { return }
        await perform {
            let files = try await store.retractOutgoing(messageId: id)
            for name in files { attachments.files.remove(name) }
        }
        session?.sendQueuedMessages()
    }

    /// Whether we are a moderator of the group and the room can take somebody else's message down for everyone.
    func canModerate(_ row: MessageRow, in conversation: Conversation) -> Bool {
        guard conversation.kind == .groupchat, row.message.direction == .incoming, !row.message.isRetracted,
            row.message.serverId != nil
        else { return false }
        return roomInfo(for: conversation.jid)?.canModerate ?? false
    }

    /// Takes down somebody else's message for everyone in the group (XEP-0425). The room's notice replaces the text.
    func moderate(_ row: MessageRow, in conversation: Conversation) async {
        guard let rooms, let serverId = row.message.serverId else { return }
        do {
            try await rooms.moderate(serverId: serverId, in: conversation.jid, reason: nil)
        } catch is CancellationError {
            return
        } catch {
            errorMessage = groupErrorText(error)
        }
    }

    func setComposing(_ composing: Bool, with jid: String) {
        session?.setComposing(composing, with: jid)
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
        if conversation.kind == .groupchat {
            guard let serverId = row.message.serverId else { return }
            target = .serverId(serverId)
        } else {
            target = .stanzaId(row.message.stanzaId)
        }
        if let session {
            // Sent first, so the screen never shows a reaction the other side did not get.
            let targetId: String
            switch target {
            case .serverId(let id), .stanzaId(let id): targetId = id
            }
            do {
                try await session.sendReactions(emojis, toMessage: targetId, in: conversation.jid, kind: conversation.kind)
            } catch is CancellationError {
                return
            } catch let error as ReactionError {
                errorMessage = switch error {
                case .offline: String(localized: "You're offline.")
                case .notInGroup: String(localized: "You're not in this group right now.")
                }
                return
            } catch {
                errorMessage = error.localizedDescription
                return
            }
        }
        await perform {
            _ = try await store.applyReactions(
                conversationId: conversationId, target: target, senderKey: myJid, emojis: emojis, at: Date())
        }
    }

    /// Whether the other side can know the message: queued or failed messages and unarchived room messages cannot be reacted to.
    func canReact(to row: MessageRow, in conversation: Conversation) -> Bool {
        if row.message.isRetracted { return false }
        if isDemo { return true }
        if conversation.kind == .groupchat, row.message.serverId == nil { return false }
        if row.message.direction == .outgoing { return row.message.status != .pending && row.message.status != .failed }
        return true
    }

    // MARK: Internals

    @discardableResult
    private func perform(_ work: () async throws -> Void) async -> Bool {
        do {
            try await DatabaseResume.retrying(work)
            return true
        } catch is CancellationError {
            return false
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    private func simulateDelivery(conversationId: Int64, stanzaId: String) async {
        for status in [MessageStatus.sent, .delivered, .displayed] {
            try? await Task.sleep(for: .milliseconds(700))
            _ = try? await store.updateStatus(conversationId: conversationId, stanzaId: stanzaId, to: status)
        }
    }
}
