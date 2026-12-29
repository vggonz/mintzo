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
    @ObservationIgnored private var badgeTask: Task<Void, Never>?
    @ObservationIgnored private var hasConversationList = false
    @ObservationIgnored private var storedConversations: [ConversationListItem] = []
    /// Per conversation, the sends waiting for the one being queued; a conversation without an entry is idle.
    @ObservationIgnored private var sendLanes: [Int64: [CheckedContinuation<Void, Never>]] = [:]
    @ObservationIgnored private(set) var storedContacts: [Contact] = []
    @ObservationIgnored private var publishedNames: [PeerNameRecord] = []
    @ObservationIgnored let notifications: LocalNotifications?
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
        let language = Locale.preferredLanguages.first ?? "en"
        let account = try await DemoSeeder.seed(into: store, language: language)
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
                $0.hasConversationList = true
                $0.applyNames()
                $0.markReactionsSeenInOpenChat()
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
        // No push comes while the app is in use, so only what is stored in the background can be what a push is about.
        session.onLiveMessageStored = { [weak self] in
            if self?.isAppActive == false { SharedSettings.alertLedger.record() }
        }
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
        session?.onLiveMessageStored = nil
        calls?.onMissedCall = nil
        calls?.onFailedCall = nil
        calls?.onActivityChange = nil
        calls?.hangUp()
        notifications?.onOpenChat = nil
        notifications?.setBadge(0)
        SharedSettings.badgeLedger.reset()
        shownBadge = -1
        hasConversationList = false
        badgeTask?.cancel()
        badgeTask = nil
        RemotePush.shared.onChange = nil
    }

    // MARK: Preferences and lifecycle

    /// Pushes the user's privacy choices (Settings) into the live session.
    func applyPrivacy() {
        session?.privacy = ChatPrivacy(
            sendsReadMarkers: Preferences.sendsReadMarkers, sendsTypingState: Preferences.sendsTypingState)
    }

    func setAppActive(_ active: Bool) {
        isAppActive = active
        // What arrived while the app was closed shows up in the chats; the generic alerts for it have done their job.
        if active {
            notifications?.clearRemote()
            if RemotePush.shared.token == nil { RemotePush.shared.registerIfWanted() }
            // The alerts the notification extension could not explain are in the chats now, and so is their count on the
            // icon; the extension sets the badge on its own, and `shownBadge` knows nothing of that: the icon is written
            // again from the real count.
            SharedSettings.badgeLedger.reset()
            if hasConversationList {
                shownBadge = -1
                updateBadge()
            }
        }
        guard let jid = activeChatJid, active else {
            // The count follows the kinds in Settings, which may have changed while the app was open.
            if !active, hasConversationList { updateBadge() }
            return
        }
        notifications?.clear(jid: jid)
        if let item = conversations.first(where: { $0.conversation.jid == jid }),
            item.conversation.unreadCount > 0 || item.conversation.unseenReactions > 0
        {
            Task { await markRead(conversationId: item.id) }
        }
    }

    func chatDidAppear(jid: String) {
        activeChatJid = jid
        notifications?.clear(jid: jid)
        markReactionsSeenInOpenChat()
    }

    /// The reactions on the icon are seen once their chat is open on screen, even when nothing in it is unread. Also
    /// asked whenever the list changes: what the extension stored while the app was away arrives after the app is
    /// active again.
    private func markReactionsSeenInOpenChat() {
        guard isAppActive, let jid = activeChatJid,
            let item = conversations.first(where: { $0.conversation.jid == jid }), item.conversation.unseenReactions > 0
        else { return }
        Task { await markRead(conversationId: item.id) }
    }

    func chatDidDisappear(jid: String) {
        if activeChatJid == jid { activeChatJid = nil }
    }

    /// The icon shows what the user subscribed to (`ChatStore.badgeCount`) and, while the app is in the background, the
    /// alerts the notification extension left as the server worded them (their messages are not in the database).
    private func updateBadge() {
        guard !isDemo else { return }
        badgeTask?.cancel()
        let store = store, accountId = accountId
        badgeTask = Task { [weak self] in
            let counted = try? await store.badgeCount(accountId: accountId, global: Preferences.notificationKinds)
            guard !Task.isCancelled, let self, let counted else { return }
            let ledger = SharedSettings.badgeLedger
            if self.isAppActive { ledger.reset() }
            let count = counted + ledger.genericAlerts
            guard self.shownBadge != count else { return }
            self.shownBadge = count
            self.notifications?.setBadge(count)
        }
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
        if resolvedConversations != conversations {
            conversations = resolvedConversations
            applyPush()
        }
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

    /// Chooses what a chat alerts about; `nil` goes back to what Settings says.
    func setNotificationKinds(_ kinds: NotificationKinds?, conversationId: Int64) async {
        await perform { try await store.setNotificationKinds(conversationId: conversationId, kinds) }
    }

    /// Chooses whether a chat copies what it receives to the photo library; `nil` goes back to what Settings says.
    func setSavesMedia(_ saves: Bool?, conversationId: Int64) async {
        await perform { try await store.setSavesMedia(conversationId: conversationId, saves) }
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
        } catch {
            present(error)
            return nil
        }
    }

    // MARK: Calls

    func deleteCall(sid: String) async {
        await perform { try await store.deleteCall(accountId: accountId, sid: sid) }
    }

    func clearCallHistory() async {
        await perform { try await store.clearCalls(accountId: accountId) }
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

    // MARK: Order of sends

    func enterSendLane(_ conversationId: Int64) async {
        guard sendLanes[conversationId] != nil else {
            sendLanes[conversationId] = []
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            sendLanes[conversationId]?.append(continuation)
        }
    }

    /// Lets the next message waiting in the conversation go on, in the order they arrived.
    func leaveSendLane(_ conversationId: Int64) {
        guard var waiting = sendLanes[conversationId], !waiting.isEmpty else {
            sendLanes[conversationId] = nil
            return
        }
        let next = waiting.removeFirst()
        sendLanes[conversationId] = waiting
        next.resume()
    }

    // MARK: Internals

    /// Shows the error to the user, unless it only says that the task was cancelled.
    func present(_ error: Error) {
        if error is CancellationError { return }
        errorMessage = error.localizedDescription
    }

    @discardableResult
    func perform(_ work: () async throws -> Void) async -> Bool {
        do {
            try await DatabaseResume.retrying(work)
            return true
        } catch {
            present(error)
            return false
        }
    }
}
