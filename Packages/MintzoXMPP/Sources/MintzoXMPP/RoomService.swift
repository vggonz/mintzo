import Combine
import Foundation
import Martin
import MintzoCore
import Observation

/// What Martin tells us about a room's membership, reduced to plain values.
private enum MembershipEvent: Sendable {
    case joined
    case requested
    case left(RoomJoinFailure?)
    case destroyed
}

/// A bookmark change made on another device.
private enum BookmarkChange: Sendable {
    case published(RoomBookmark)
    case retracted(String)
}

/// Group chats of one account (XEP-0045): joining and leaving, creating, inviting, and keeping the list of rooms
/// in step with the server's bookmarks (XEP-0402).
@MainActor
@Observable
public final class RoomService {
    /// Live state of every room we know, by room address.
    public private(set) var infos: [String: RoomInfo] = [:]

    @ObservationIgnored var log: (String) -> Void = { _ in }
    /// Told what a room advertises as its picture (identifiers; none when it has none) each time the room has answered
    /// service discovery.
    @ObservationIgnored var onRoomPicture: (@MainActor (String, [String]) -> Void)?
    /// Told when a room is left for good, so what is kept for it can go.
    @ObservationIgnored var onRoomGone: (@MainActor (String) -> Void)?

    let accountId: Int64
    let store: MintzoCore.ChatStore
    let client: XMPPClient
    private let transport: ChatTransport
    private let bookmarks: MintzoBookmarksModule
    private let directory: RoomDirectory
    private let defaultNickname: String
    @ObservationIgnored var recipientCache: [String: (members: [String], date: Date)] = [:]
    @ObservationIgnored private var observers: [String: [AnyCancellable]] = [:]
    @ObservationIgnored private var joinTasks: [String: Task<RoomJoinOutcome, Error>] = [:]
    @ObservationIgnored private var bookmarkObserver: AnyCancellable?
    @ObservationIgnored private var reconcileTask: Task<Void, Never>?
    @ObservationIgnored private var cachedService: MUCService?

    init(
        accountId: Int64, ownJid: String, store: MintzoCore.ChatStore, client: XMPPClient, transport: ChatTransport,
        bookmarks: MintzoBookmarksModule, directory: RoomDirectory
    ) {
        self.accountId = accountId
        self.store = store
        self.client = client
        self.transport = transport
        self.bookmarks = bookmarks
        self.directory = directory
        self.defaultNickname = MintzoCore.JID(ownJid)?.local ?? ownJid
        bookmarkObserver = Self.observeBookmarks(client.module(.pubsub), own: BareJID(ownJid)) { [weak self] change in
            onMain { self?.bookmarkChanged(change) }
        }
    }

    func stop() {
        reconcileTask?.cancel()
        bookmarkObserver = nil
        observers.removeAll()
    }

    var isConnected: Bool {
        if case .connected = client.state { return true }
        return false
    }

    public func info(for room: String) -> RoomInfo {
        infos[room] ?? RoomInfo()
    }

    /// The nickname to propose in rooms: the local part of our address.
    public var suggestedNickname: String { defaultNickname }

    // MARK: Connection lifecycle

    func streamStarted(resumed: Bool) {
        reconcileTask?.cancel()
        reconcileTask = Task { [weak self] in await self?.reconcile() }
    }

    func streamEnded() {
        for (room, info) in infos where info.phase == .joined || info.phase == .joining {
            update(room) { $0.phase = .idle }
        }
    }

    /// Brings the rooms of this device and the server's bookmarks together, then joins every room that should be joined.
    private func reconcile() async {
        await directory.loadStored()
        do {
            let list = try await bookmarks.fetchAll()
            let result = try await store.syncBookmarks(
                accountId: accountId, bookmarks: list, isFullList: true, defaultNickname: defaultNickname)
            await forget(result.removed)
        } catch {
            // Without the list the rooms of this device still work.
            log("Bookmarks could not be read: \(error.localizedDescription)")
        }
        do {
            let rooms = try await store.rooms(accountId: accountId)
            for room in rooms where room.autojoin { launchJoin(room) }
        } catch {
            log("Could not read the rooms: \(error.localizedDescription)")
        }
    }

    private func launchJoin(_ room: RoomRecord) {
        Task { [weak self] in
            _ = try? await self?.join(room: room.jid, nickname: room.nickname, password: room.password)
        }
    }

    private func bookmarkChanged(_ change: BookmarkChange) {
        Task { [weak self] in
            guard let self else { return }
            do {
                let result: BookmarkSyncResult
                switch change {
                case .published(let bookmark):
                    result = try await store.syncBookmarks(
                        accountId: accountId, bookmarks: [bookmark], isFullList: false, defaultNickname: defaultNickname)
                case .retracted(let jid):
                    result = try await store.syncBookmarks(
                        accountId: accountId, bookmarks: [], isFullList: false, retracted: [jid],
                        defaultNickname: defaultNickname)
                }
                await forget(result.removed)
                for room in result.toJoin { launchJoin(room) }
            } catch {
                log("A bookmark change could not be applied: \(error.localizedDescription)")
            }
        }
    }

    /// Leaves rooms whose bookmark was removed on another device, and drops their history.
    private func forget(_ rooms: [RoomRecord]) async {
        for room in rooms {
            leaveSilently(room.jid)
            do {
                try await store.deleteRoom(accountId: accountId, jid: room.jid, deleteHistory: true)
            } catch {
                log("Could not remove \(room.jid): \(error.localizedDescription)")
            }
        }
    }

    // MARK: Joining

    /// Joins a room, remembers it and bookmarks it on the server. Concurrent calls for one room share the same attempt.
    @discardableResult
    public func join(room address: String, nickname: String, password: String? = nil) async throws -> RoomJoinOutcome {
        try await join(room: address, nickname: nickname, password: password, creating: false)
    }

    private func join(
        room address: String, nickname: String, password: String?, creating: Bool, requireNew: Bool = false
    ) async throws -> RoomJoinOutcome {
        let room = try Self.normalize(address)
        if let running = joinTasks[room] { return try await running.value }
        let task = Task {
            try await self.performJoin(
                room: room, nickname: nickname, password: password, creating: creating, requireNew: requireNew)
        }
        joinTasks[room] = task
        defer { if joinTasks[room] == task { joinTasks[room] = nil } }
        return try await task.value
    }

    /// Tries again to join a room we know, for example after a failure the user has dealt with.
    public func rejoin(room: String) async throws {
        guard let record = try await store.room(accountId: accountId, jid: room) else { throw RoomError.notJoined }
        try await join(room: record.jid, nickname: record.nickname, password: record.password)
    }

    /// Changes how we take part in a room we already know: another nickname or a new password.
    public func rejoin(room: String, nickname: String, password: String?) async throws {
        try await join(room: room, nickname: nickname, password: password)
    }

    /// With `requireNew` the join fails with `addressTaken` when the room already existed, before anything of it is
    /// remembered or bookmarked.
    private func performJoin(
        room: String, nickname: String, password: String?, creating: Bool, requireNew: Bool
    ) async throws -> RoomJoinOutcome {
        let nick = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !nick.isEmpty else { throw RoomError.invalidNickname }
        guard isConnected else { throw RoomError.offline }
        let secret = (password?.isEmpty ?? true) ? nil : password

        let known: RoomRecord?
        do {
            known = try await store.room(accountId: accountId, jid: room)
        } catch {
            log("Could not read a room before joining it: \(error.localizedDescription)")
            known = nil
        }
        let previousNickname = transport.roomNickname(of: room)
        update(room) { $0.phase = .joining; $0.nickname = nick }
        // From the moment the request goes out, what the room says about us has to be recognised as ours.
        transport.setRoomNickname(nick, for: room)

        let muc = client.module(.muc)
        var martinRoom: RoomProtocol?
        do {
            let features = await discoverFeatures(room)
            update(room) { $0.features = features }

            let bare = BareJID(room)
            var alreadyJoined = false
            if let existing = muc.roomManager.room(for: client, with: bare) {
                if existing.nickname == nick, existing.password == secret, existing.state == .joined {
                    alreadyJoined = true
                    martinRoom = existing
                } else {
                    // A room object keeps its nickname and password for good, so a different pair needs a new one.
                    stopObserving(room)
                    Self.closeMartinRoom(muc, existing)
                }
            }
            if martinRoom == nil {
                guard let created = muc.roomManager.createRoom(for: client, with: bare, nickname: nick, password: secret) else {
                    throw RoomError.failed("The room could not be set up.")
                }
                martinRoom = created
            }
            guard let martinRoom else { throw RoomError.notJoined }
            observe(room, martinRoom)

            var outcome = RoomJoinOutcome.joined
            if !alreadyJoined {
                let history = await historyRequest(for: room, features: features, creating: creating)
                let created = try await Self.joinRoom(muc: muc, room: martinRoom, history: history, timeout: 25)
                if requireNew, !created { throw RoomError.addressTaken }
                if created { outcome = .created }
            }

            try await remember(room, nickname: nick, password: secret, features: features, known: known)
            update(room) { $0.phase = .joined }
            if features.isDiscovered { onRoomPicture?(room, features.avatarHashes) }
            let version = features.archiveVersion.flatMap { MessageArchiveManagementModule.Version(rawValue: $0) }
            transport.roomJoined(room, archive: version)
            return outcome
        } catch {
            let failure = Self.failure(for: error)
            log("Could not join \(room): \(error.localizedDescription)")
            stopObserving(room)
            if let martinRoom { Self.closeMartinRoom(muc, martinRoom) }
            if known != nil {
                if let previousNickname { transport.setRoomNickname(previousNickname, for: room) }
                update(room) { $0.phase = .failed(failure) }
            } else {
                // Nothing of this room is kept when joining it for the first time did not work.
                transport.removeRoom(room)
                infos[room] = nil
            }
            if let roomError = error as? RoomError { throw roomError }
            throw RoomError.joinFailed(failure)
        }
    }

    /// Stores the room and, when needed, bookmarks it so that other devices of the user join it too.
    private func remember(
        _ room: String, nickname: String, password: String?, features: RoomFeatures, known: RoomRecord?
    ) async throws {
        var record = known ?? RoomRecord(accountId: accountId, jid: room, nickname: nickname)
        let changed = known == nil || record.nickname != nickname || record.password != password
        record.nickname = nickname
        record.password = password
        record.autojoin = true
        if let name = features.name, !name.isEmpty { record.name = name }
        if features.isDiscovered { record.kind = features.kind }
        try await store.saveRoom(record)
        if changed || !record.isBookmarked { publishBookmark(record) }
    }

    func publishBookmark(_ record: RoomRecord) {
        let bookmark = RoomBookmark(
            jid: record.jid, name: record.name, nickname: record.nickname, password: record.password, autojoin: true)
        Task { [weak self] in
            guard let self else { return }
            do {
                try await bookmarks.publish(bookmark)
                var saved = record
                saved.isBookmarked = true
                try await store.saveRoom(saved)
            } catch {
                log("Could not bookmark \(record.jid): \(error.localizedDescription)")
            }
        }
    }

    /// Joining asks the room for history only when it has no archive to read it from.
    private func historyRequest(for room: String, features: RoomFeatures, creating: Bool) async -> RoomHistoryFetch {
        if creating || features.supportsArchive { return .skip }
        if let date = try? await store.newestMessageDate(accountId: accountId, conversationJid: room) { return .from(date) }
        return .initial
    }

    private func discoverFeatures(_ room: String) async -> RoomFeatures {
        await freshFeatures(of: room) ?? infos[room]?.features ?? RoomFeatures()
    }

    /// What the room says about itself now, or `nil` when it did not answer.
    private func freshFeatures(of room: String) async -> RoomFeatures? {
        let known = infos[room]?.features ?? RoomFeatures()
        do {
            let result = try await Self.discover(client.module(.disco), room: Martin.JID(room), timeout: 8)
            var features = RoomFeatures()
            features.name = result.identities.first { $0.category == "conference" }?.name ?? known.name
            let advertised = Set(result.features)
            features.archiveVersion = ["urn:xmpp:mam:2", "urn:xmpp:mam:1"].first { advertised.contains($0) }
            features.isMembersOnly = advertised.contains("muc_membersonly")
            features.isNonAnonymous = advertised.contains("muc_nonanonymous")
            features.isPasswordProtected = advertised.contains("muc_passwordprotected")
            features.isPersistent = advertised.contains("muc_persistent")
            features.isListed = advertised.contains("muc_public")
            features.isDiscovered = true
            features.supportsModeration = advertised.contains("urn:xmpp:message-moderate:1")
            let pictureValues = result.form?.element.getChildren(name: "field")
                .filter { $0.getAttribute("var") == "muc#roominfo_avatarhash" }
                .flatMap { $0.getChildren(name: "value").compactMap(\.value) } ?? []
            features.avatarHashes = RoomAvatar.hashes(from: pictureValues)
            return features
        } catch {
            log("Could not read the features of \(room): \(error.localizedDescription)")
            return nil
        }
    }

    /// Asks the room again what it is like, for example after it was configured. Returns whether it answered.
    @discardableResult
    func refreshFeatures(of room: String) async -> Bool {
        guard isConnected, infos[room] != nil, let features = await freshFeatures(of: room), infos[room] != nil else {
            return false
        }
        update(room) { $0.features = features }
        recipientCache[room] = nil
        onRoomPicture?(room, features.avatarHashes)
        do {
            try await store.setRoomKind(accountId: accountId, jid: room, features.kind)
        } catch {
            log("Could not save the kind of a room: \(error.localizedDescription)")
        }
        return true
    }

    /// The room said its configuration changed (status 104), which is how it announces a new picture or name.
    func configurationChanged(_ room: String) {
        Task { [weak self] in await self?.refreshFeatures(of: room) }
    }

    // MARK: Encryption

    /// Whether messages to a room can be end-to-end encrypted. Everybody who may read them must be known by
    /// address, so only rooms that are private (members only) and show who is in them (not anonymous) qualify.
    public func encryptionSupport(of room: String) -> OMEMOPeerStatus {
        Self.encryptionSupport(of: info(for: room).features)
    }

    nonisolated static func encryptionSupport(of features: RoomFeatures) -> OMEMOPeerStatus {
        guard features.isDiscovered else { return .unknown }
        return features.isMembersOnly && features.isNonAnonymous ? .available : .unavailable
    }

    /// The addresses of everybody who should be able to read an encrypted message to the room: its members, which
    /// the server lists for people who are not present, and whoever is in the room now. Throws `OMEMOSendFailure`
    /// when the room can never be encrypted for, and other errors when asking again later may work.
    func omemoRecipients(of room: String) async throws -> [String] {
        if encryptionSupport(of: room) == .unknown { await refreshFeatures(of: room) }
        switch encryptionSupport(of: room) {
        case .available: break
        case .unavailable: throw OMEMOSendFailure.roomUnsupported
        case .unknown: throw XMPPError.remote_server_timeout
        }
        if let cached = recipientCache[room], Date().timeIntervalSince(cached.date) < 30 { return cached.members }
        let muc = client.module(.muc)
        guard let martinRoom = muc.roomManager.room(for: client, with: BareJID(room)), martinRoom.state == .joined else {
            throw RoomError.notJoined
        }

        async let owners = Self.listAffiliates(muc, room: martinRoom, affiliation: .owner, timeout: 8)
        async let admins = Self.listAffiliates(muc, room: martinRoom, affiliation: .admin, timeout: 8)
        async let plainMembers = Self.listAffiliates(muc, room: martinRoom, affiliation: .member, timeout: 8)
        let lists = await [owners, admins, plainMembers]

        var members = Set(info(for: room).occupants.compactMap(\.realJid).map(RoomDirectory.normalized))
        for list in lists.compactMap({ $0 }) { members.formUnion(list.map(RoomDirectory.normalized)) }
        directory.setMembers(members, of: room)
        // A list the room would not give leaves people out; ask again next time instead of remembering the gap.
        if !lists.contains(where: { $0 == nil }) { recipientCache[room] = (members.sorted(), Date()) }
        else { log("The members of \(room) could not all be listed; encrypting for those present and known.") }
        return members.sorted()
    }

    /// Records who the last encrypted message to a room could not be written for.
    func setEncryptionGaps(_ gaps: [String], in room: String) {
        update(room) { $0.encryptionGaps = gaps.sorted() }
    }

    // MARK: Observing Martin's room

    private func observe(_ room: String, _ martinRoom: RoomProtocol) {
        stopObserving(room)
        let membership = Self.membership(of: martinRoom)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] event in
                onMain { self?.membershipChanged(room, event) }
            }
        let occupants = Self.occupants(of: martinRoom)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] list in
                onMain { self?.update(room) { $0.occupants = list } }
            }
        // Not moved to the main queue, so the directory is as current as the room store; OMEMOService asks the room
        // itself when a message overtakes it.
        let addresses = Self.rememberAddresses(of: martinRoom, in: room, directory: directory)
        observers[room] = [membership, occupants, addresses]
    }

    private func stopObserving(_ room: String) {
        observers[room] = nil
    }

    /// Only what happens after we were in the room matters here; the outcome of joining is reported by the join itself.
    private func membershipChanged(_ room: String, _ event: MembershipEvent) {
        guard infos[room]?.phase == .joined else { return }
        switch event {
        case .joined, .requested:
            break
        case .left(let failure):
            transport.roomLeft(room)
            let phase: RoomPhase = failure.map { RoomPhase.failed($0) } ?? .idle
            update(room) { info in
                info.phase = phase
                info.occupants = []
            }
        case .destroyed:
            transport.roomLeft(room)
            update(room) { info in
                info.phase = .failed(.destroyed)
                info.occupants = []
            }
        }
    }

    // MARK: Leaving

    /// Leaves the room for good: other devices are told through the bookmarks, and the history here goes.
    public func leave(room address: String) async throws {
        let room = try Self.normalize(address)
        guard isConnected else { throw RoomError.offline }
        leaveSilently(room)
        do {
            try await bookmarks.retract(room: room)
        } catch {
            log("The bookmark of \(room) could not be removed: \(error.localizedDescription)")
        }
        try await store.deleteRoom(accountId: accountId, jid: room, deleteHistory: true)
    }

    func leaveSilently(_ room: String) {
        stopObserving(room)
        if let martinRoom = client.module(.muc).roomManager.room(for: client, with: BareJID(room)) {
            Self.closeMartinRoom(client.module(.muc), martinRoom)
        }
        transport.removeRoom(room)
        directory.forget(room: room)
        recipientCache[room] = nil
        infos[room] = nil
        onRoomGone?(room)
    }

    /// Sends our departure and closes Martin's room object. Kept synchronous: Martin also offers an `async` variant
    /// that would wait on the stream, and nothing here should block on a connection that may be gone. A synchronous
    /// function also makes sure an async caller gets the one that only sends our departure.
    nonisolated static func closeMartinRoom(_ muc: MucModule, _ room: RoomProtocol) {
        muc.leave(room: room)
    }

    // MARK: Creating and managing

    /// The server component that hosts rooms.
    public func findService() async throws -> MUCService {
        if let cachedService { return cachedService }
        guard isConnected else { throw RoomError.offline }
        let disco = client.module(.disco)
        let items = try await disco.items(for: Martin.JID(client.userBareJid.domain))
        for item in items.items {
            guard let info = try? await disco.info(for: item.jid) else { continue }
            if info.identities.contains(where: { $0.category == "conference" }) {
                let service = MUCService(jid: item.jid.bareJid.description, name: item.name)
                cachedService = service
                return service
            }
        }
        throw RoomError.noRoomService
    }

    /// Creates a room and invites `members`. A group (the default) is private: only invited people can join and
    /// everybody sees each other's address. A channel is open and listed, and only moderators see addresses.
    /// `localPart` is the chosen part of the address before the `@`; the app makes one up unless it is custom.
    /// A chosen address that is already in use throws `addressTaken` instead of entering somebody else's room.
    /// Returns the room's address.
    public func createRoom(
        name: String, kind: RoomKind = .group, members: [String], localPart: RoomLocalPart = .random
    ) async throws -> String {
        guard isConnected else { throw RoomError.offline }
        let chosen: String?
        switch localPart {
        case .random: chosen = nil
        case .custom(let text): chosen = text
        case .invalid: throw RoomError.invalidAddress
        }
        let service = try await findService()
        let room = "\(chosen ?? Self.randomLocalPart())@\(service.jid)"
        if chosen != nil { try await requireUnusedAddress(room) }
        do {
            _ = try await join(room: room, nickname: defaultNickname, password: nil, creating: true, requireNew: chosen != nil)
        } catch RoomError.joinFailed(let failure) where chosen != nil && Self.meansRoomExists(failure) {
            throw RoomError.addressTaken
        }
        do {
            try await configure(room, name: name, kind: kind)
        } catch {
            if let martinRoom = client.module(.muc).roomManager.room(for: client, with: BareJID(room)) {
                try? await client.module(.muc).destroy(room: martinRoom)
            }
            try? await leave(room: room)
            throw error
        }
        if var record = try await store.room(accountId: accountId, jid: room) {
            record.name = name
            record.kind = kind
            try await store.saveRoom(record)
            publishBookmark(record)
        }
        // Now that the room is configured it says what it really is; if it does not answer, assume what was asked for.
        let discovered = await refreshFeatures(of: room)
        update(room) {
            $0.features.name = name
            if !discovered {
                $0.features.isMembersOnly = kind == .group
                $0.features.isListed = kind == .channel
                $0.features.isPersistent = true
                $0.features.isDiscovered = false
            }
        }
        for member in members {
            do {
                try await invite(member, to: room, reason: nil)
            } catch {
                log("Could not invite \(member): \(error.localizedDescription)")
            }
        }
        return room
    }

    /// Throws `addressTaken` when a chosen address belongs to a room of ours or to a room that answers about itself,
    /// which only one that exists does. Checking first avoids entering a room that is not ours to begin with.
    private func requireUnusedAddress(_ room: String) async throws {
        if infos[room] != nil { throw RoomError.addressTaken }
        if try await store.room(accountId: accountId, jid: room) != nil { throw RoomError.addressTaken }
        if await freshFeatures(of: room) != nil { throw RoomError.addressTaken }
    }

    /// Joining a new room never fails for these reasons, so an existing room is the cause. Other reasons, such as the
    /// service refusing us, are not told apart from the room being there and are shown as they are.
    private static func meansRoomExists(_ failure: RoomJoinFailure) -> Bool {
        switch failure {
        case .nicknameConflict, .passwordRequired, .membersOnly: true
        default: false
        }
    }

    /// Settings of a lasting room. A group is private with members everyone can see, which is what OMEMO in groups
    /// needs; a channel is open and listed, with addresses shown to moderators only.
    private func configure(_ room: String, name: String, kind: RoomKind) async throws {
        let muc = client.module(.muc)
        let jid = Martin.JID(room)
        let config = try await Self.fetchConfiguration(muc, room: jid)
        func has(_ field: String) -> Bool { config.hasField(for: "muc#roomconfig_" + field) }
        let isGroup = kind == .group
        if has("roomname") { config.name = name }
        if has("persistentroom") { config.persistentRoom = true }
        if has("membersonly") { config.membersOnly = isGroup }
        if has("publicroom") { config.publicRoom = !isGroup }
        if has("whois") { config.whois = isGroup ? .anyone : .moderators }
        if has("allowinvites") { config.allowInvites = true }
        if has("enablelogging") { config.enableLogging = true }
        try await Self.submit(muc, room: jid, configuration: config)
    }

    /// Invites a person. In groups only members can enter, the person becomes a member first when we are allowed to.
    public func invite(_ address: String, to room: String, reason: String?) async throws {
        guard isConnected else { throw RoomError.offline }
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let target = MintzoCore.JID(trimmed), target.local != nil else { throw RoomError.invalidAddress }
        let muc = client.module(.muc)
        guard let martinRoom = muc.roomManager.room(for: client, with: BareJID(room)), martinRoom.state == .joined else {
            throw RoomError.notJoined
        }
        let invitee = Martin.JID(target.bareString)
        let current = info(for: room)
        if current.features.isMembersOnly, let affiliation = current.me?.affiliation, affiliation == .owner || affiliation == .admin {
            do {
                try await Self.makeMember(muc, room: martinRoom, jid: invitee)
            } catch {
                log("Could not make the invitee a member first: \(error.localizedDescription)")
            }
        }
        try await muc.invite(to: martinRoom, invitee: invitee, reason: reason)
    }

    /// Sets the subject (topic) of the room; an empty text clears it.
    public func setSubject(_ subject: String, in room: String) async throws {
        guard isConnected else { throw RoomError.offline }
        guard info(for: room).isJoined else { throw RoomError.notJoined }
        let text = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        try await client.module(.muc).setRoomSubject(roomJid: BareJID(room), newSubject: text.isEmpty ? nil : text)
    }

    // MARK: Moderation

    /// Takes down somebody else's message for everyone (XEP-0425). The room announces it to all occupants, us
    /// included, and the message is replaced when that notice arrives. `serverId` is the id the room gave it.
    public func moderate(serverId: String, in room: String, reason: String?) async throws {
        guard isConnected else { throw RoomError.offline }
        let current = info(for: room)
        guard current.isJoined else { throw RoomError.notJoined }
        guard current.canModerate else { throw RoomError.notAllowed }
        try await transport.messageModule.moderate(room: room, stanzaId: serverId, reason: reason)
    }

    // MARK: Invitations

    /// Joins the room of an invitation and clears it from the list.
    public func accept(_ invitation: RoomInvitation, nickname: String) async throws {
        try await join(room: invitation.roomJid, nickname: nickname, password: invitation.password)
        try await store.removeInvitation(accountId: accountId, roomJid: invitation.roomJid)
    }

    public func decline(_ invitation: RoomInvitation) async throws {
        try await store.removeInvitation(accountId: accountId, roomJid: invitation.roomJid)
    }

    // MARK: Helpers

    func update(_ room: String, _ change: (inout RoomInfo) -> Void) {
        var info = infos[room] ?? RoomInfo()
        change(&info)
        if infos[room] != info { infos[room] = info }
    }

    /// A room address as the server will know it: bare and lower case. Accepts `xmpp:` links.
    public static func normalize(_ address: String) throws -> String {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.lowercased().hasPrefix("xmpp:") {
            guard let link = XMPPLink.parse(text), link.hasLocalPart else { throw RoomError.invalidAddress }
            return link.jid
        }
        guard let jid = MintzoCore.JID(text), jid.local != nil else { throw RoomError.invalidAddress }
        return jid.bareString.lowercased()
    }

    private static func randomLocalPart() -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        return String((0..<12).map { _ in alphabet.randomElement()! })
    }

    nonisolated static func failure(for error: Error) -> RoomJoinFailure {
        guard let error = error as? XMPPError else { return .other(error.localizedDescription) }
        switch error.errorCondition {
        case .conflict: return .nicknameConflict
        case .not_authorized: return .passwordRequired
        case .forbidden: return .banned
        case .registration_required: return .membersOnly
        case .service_unavailable: return .roomFull
        case .item_not_found: return .notFound
        case .remote_server_timeout, .remote_server_not_found: return .timeout
        default: return .other(error.localizedDescription)
        }
    }
}

// MARK: - Martin bridges

// Martin answers on its own queues, so everything that touches its callbacks is kept out of the main actor.
extension RoomService {
    /// Calls `handler` on the main queue for each change another device made to our bookmarks.
    fileprivate nonisolated static func observeBookmarks(
        _ pubsub: PubSubModule, own: BareJID, handler: @escaping (BookmarkChange) -> Void
    ) -> AnyCancellable {
        pubsub.itemsEvents
            .compactMap { notification -> BookmarkChange? in
                // Only our own account may change our bookmarks.
                guard notification.node == MintzoBookmarksModule.node, notification.message.from?.bareJid == own else { return nil }
                switch notification.action {
                case .published(let item):
                    return MintzoBookmarksModule.bookmark(from: item).map { .published($0) }
                case .retracted(let id):
                    return .retracted(id)
                }
            }
            .receive(on: DispatchQueue.main)
            .sink(receiveValue: handler)
    }

    fileprivate nonisolated static func membership(of room: RoomProtocol) -> AnyPublisher<MembershipEvent, Never> {
        room.statePublisher.map { state -> MembershipEvent in
            switch state {
            case .joined: return .joined
            case .requested: return .requested
            case .destroyed: return .destroyed
            case .not_joined(let reason):
                if case .error(let error) = reason { return .left(failure(for: error)) }
                return .left(nil)
            }
        }.eraseToAnyPublisher()
    }

    fileprivate nonisolated static func occupants(of room: RoomProtocol) -> AnyPublisher<[RoomOccupant], Never> {
        room.occupantsPublisher.map { list in
            list.map { occupant in
                RoomOccupant(
                    nickname: occupant.nickname, role: RoomRole(rawValue: occupant.role.rawValue) ?? .none,
                    affiliation: RoomAffiliation(rawValue: occupant.affiliation.rawValue) ?? .none,
                    realJid: occupant.jid?.bareJid.description)
            }.sorted { $0.nickname.localizedCaseInsensitiveCompare($1.nickname) == .orderedAscending }
        }.eraseToAnyPublisher()
    }

    /// Keeps the directory of nicknames and addresses in step with the room, on the room store's own queue.
    fileprivate nonisolated static func rememberAddresses(
        of room: RoomProtocol, in address: String, directory: RoomDirectory
    ) -> AnyCancellable {
        room.occupantsPublisher.sink { list in
            var addresses: [String: String] = [:]
            for occupant in list {
                if let jid = occupant.jid { addresses[occupant.nickname] = jid.bareJid.description }
            }
            directory.record(room: address, occupants: addresses)
        }
    }

    /// The addresses the room lists under an affiliation, or `nil` when it would not say.
    nonisolated static func listAffiliates(
        _ muc: MucModule, room: RoomProtocol, affiliation: MucAffiliation, timeout: TimeInterval
    ) async -> [String]? {
        await awaitCallback(timeout, fallback: nil) { finish in
            muc.getRoomAffiliations(from: room, with: affiliation) { result in
                switch result {
                case .success(let list): finish(list.map { $0.jid.bareJid.description })
                case .failure: finish(nil)
                }
            }
        }
    }

    /// Returns whether the room was created by this join.
    nonisolated static func joinRoom(
        muc: MucModule, room: RoomProtocol, history: RoomHistoryFetch, timeout: TimeInterval
    ) async throws -> Bool {
        try await withCheckedThrowingContinuation { continuation in
            let gate = OnceGate()
            muc.join(room: room, fetchHistory: history) { result in
                guard gate.claim() else { return }
                switch result {
                case .success(.created): continuation.resume(returning: true)
                case .success(.joined): continuation.resume(returning: false)
                case .failure(let error): continuation.resume(throwing: error)
                }
            }
            // Martin has no timeout of its own for this request.
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                guard gate.claim() else { return }
                continuation.resume(throwing: XMPPError.remote_server_timeout)
            }
        }
    }

    nonisolated static func discover(
        _ disco: DiscoveryModule, room: Martin.JID, timeout: TimeInterval
    ) async throws -> DiscoveryModule.DiscoveryInfoResult {
        try await withCheckedThrowingContinuation { continuation in
            let gate = OnceGate()
            disco.getInfo(for: room, completionHandler: { (result: Result<DiscoveryModule.DiscoveryInfoResult, XMPPError>) in
                guard gate.claim() else { return }
                continuation.resume(with: result)
            })
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                guard gate.claim() else { return }
                continuation.resume(throwing: XMPPError.remote_server_timeout)
            }
        }
    }

    nonisolated static func fetchConfiguration(_ muc: MucModule, room: Martin.JID) async throws -> RoomConfig {
        try await withCheckedThrowingContinuation { continuation in
            muc.roomConfiguration(roomJid: room, completionHandler: { (result: Result<RoomConfig, XMPPError>) in
                continuation.resume(with: result)
            })
        }
    }

    nonisolated static func submit(_ muc: MucModule, room: Martin.JID, configuration: RoomConfig) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            muc.setRoomConfiguration(roomJid: room, configuration: configuration, completionHandler: { (result: Result<Void, XMPPError>) in
                continuation.resume(with: result)
            })
        }
    }

    fileprivate nonisolated static func makeMember(_ muc: MucModule, room: RoomProtocol, jid: Martin.JID) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            muc.setRoomAffiliations(
                to: room, changedAffiliations: [MucModule.RoomAffiliation(jid: jid, affiliation: .member)],
                completionHandler: { (result: Result<Void, XMPPError>) in
                    continuation.resume(with: result)
                })
        }
    }
}
