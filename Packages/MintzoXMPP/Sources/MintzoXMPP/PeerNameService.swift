import Combine
import Foundation
import Martin
import MintzoCore

/// Runs on the main actor from callbacks already delivered on the main queue.
private func onMain(_ work: @MainActor () -> Void) {
    MainActor.assumeIsolated(work)
}

/// A contact's nickname (XEP-0172), published over PEP. Only reads it: announcing interest makes servers send the
/// current nickname of every contact who shares their presence with us, and each later change.
final class MintzoNickModule: AbstractPEPModule, XmppModule {
    static let ID = "mintzo:nick"
    static let IDENTIFIER = XmppModuleIdentifier<MintzoNickModule>()
    static let node = "http://jabber.org/protocol/nick"

    let criteria = Criteria.empty()
    let features = [MintzoNickModule.node + "+notify"]

    struct Change {
        var jid: String
        /// `nil` when the contact withdrew their nickname.
        var name: String?
    }

    let changes = PassthroughSubject<Change, Never>()

    func process(stanza: Stanza) throws {
        throw ErrorCondition.feature_not_implemented
    }

    override func onItemNotification(notification: PubSubModule.ItemNotification) {
        guard notification.node == Self.node, let from = notification.message.from, from.resource == nil else { return }
        switch notification.action {
        case .published(let item):
            changes.send(Change(jid: from.bareJid.description, name: item.payload?.value))
        case .retracted:
            changes.send(Change(jid: from.bareJid.description, name: nil))
        }
    }
}

/// Finds the names people publish for themselves (the PEP nickname, then the vCard) so contacts the roster doesn't
/// name aren't shown by their bare address. What the roster says always wins; this only fills the gaps.
@MainActor
final class PeerNameService {
    /// Lookups made per connection, so a large roster of nameless contacts doesn't flood the server.
    private static let maxLookups = 100
    /// A name is asked for again once it is this old.
    private static let refreshAfter: TimeInterval = 3 * 24 * 3600

    private let accountId: Int64
    private let ownJid: String
    private let store: MintzoCore.ChatStore
    private let nicks: MintzoNickModule
    private let vcards: MintzoVCardModule
    private var observer: AnyCancellable?
    private var sweepTask: Task<Void, Never>?
    /// People whose server has answered in this session, so reconnecting doesn't ask again.
    private var checked: Set<String> = []
    var log: ((String) -> Void)?

    init(accountId: Int64, ownJid: String, store: MintzoCore.ChatStore, nicks: MintzoNickModule, vcards: MintzoVCardModule) {
        self.accountId = accountId
        self.ownJid = ownJid
        self.store = store
        self.nicks = nicks
        self.vcards = vcards
        observer = nicks.changes
            .receive(on: DispatchQueue.main)
            .sink { [weak self] change in onMain { self?.received(change) } }
    }

    func stop() {
        sweepTask?.cancel()
        observer = nil
    }

    // MARK: Stream lifecycle

    func streamStarted() {
        sweepTask?.cancel()
        sweepTask = Task { [weak self] in await self?.sweep() }
    }

    func streamEnded() {
        sweepTask?.cancel()
    }

    /// Servers only push nicknames of contacts that are online, so the rest are asked for.
    private func sweep() async {
        let candidates = await namesToLookUp().filter { !checked.contains($0) }
        guard !candidates.isEmpty else { return }
        var found = 0
        for jid in candidates.prefix(Self.maxLookups) {
            if Task.isCancelled { return }
            if await lookUp(jid) != nil { found += 1 }
        }
        log?("Looked up the names of \(min(candidates.count, Self.maxLookups)) contacts and found \(found)")
    }

    /// Contacts without a roster name and people we chat with who aren't contacts, minus the ones with a recent name.
    /// Our own name is looked up too: it titles the chat with ourselves.
    private func namesToLookUp() async -> [String] {
        let contacts = (try? await store.contacts(accountId: accountId)) ?? []
        let named = Set(contacts.filter { !($0.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.map(\.jid))
        let peers = (try? await store.chatPeers(accountId: accountId)) ?? []
        let recent = Dictionary(
            ((try? await store.peerNames(accountId: accountId)) ?? []).map { ($0.jid, $0.updatedAt) },
            uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        return ([ownJid] + contacts.map(\.jid) + peers).filter { jid in
            !named.contains(jid) && seen.insert(jid).inserted
                && (recent[jid].map { Date().timeIntervalSince($0) >= Self.refreshAfter } ?? true)
        }
    }

    // MARK: Looking up

    /// Asks the person's server again for the name they publish, whatever the roster calls them. `nil` when they
    /// publish none (or the server didn't answer).
    @discardableResult
    func refresh(_ jid: String) async -> String? {
        await lookUp(jid)
    }

    /// Remembers the name on our own card, which titles the chat with ourselves.
    func ownCardSaved(_ card: ContactCard) async {
        await record(PeerName.choose([card.nickname, card.fullName], jid: ownJid), for: ownJid)
    }

    private func lookUp(_ jid: String) async -> String? {
        let published = await nickname(of: jid)
        let nick = PeerName.sanitize(published, jid: jid)
        if Task.isCancelled { return nil }
        if let nick {
            await record(nick, for: jid)
            checked.insert(jid)
            return nick
        }
        let name = await cardName(of: jid)
        if Task.isCancelled { return nil }
        checked.insert(jid)
        return name
    }

    private func nickname(of jid: String) async -> String? {
        guard let pubsub = nicks.pubsubModule else { return nil }
        let items = try? await pubsub.retrieveItems(
            from: BareJID(jid), for: MintzoNickModule.node, limit: .lastItems(1))
        return items?.items.first?.payload?.value
    }

    /// The name on the person's card, which is stored (or, when the card has none, whatever name was stored is
    /// forgotten). A card that can't be read changes nothing.
    private func cardName(of jid: String) async -> String? {
        let owner: Martin.JID? = jid == ownJid ? nil : Martin.JID(jid)
        guard let card = try? await vcards.fetch(from: owner).card else { return nil }
        let name = PeerName.choose([card.nickname, card.fullName], jid: jid)
        await record(name, for: jid)
        return name
    }

    // MARK: Receiving

    private func received(_ change: MintzoNickModule.Change) {
        Task { [weak self] in
            guard let self else { return }
            if change.jid != ownJid, (try? await store.contact(accountId: accountId, jid: change.jid)) == nil { return }
            if let name = PeerName.sanitize(change.name, jid: change.jid) {
                await record(name, for: change.jid)
            } else {
                _ = await cardName(of: change.jid)
            }
        }
    }

    private func record(_ name: String?, for jid: String) async {
        do {
            try await store.setPeerName(accountId: accountId, jid: jid, name: name)
        } catch {
            log?("Couldn't store the name of \(jid)")
        }
    }
}
