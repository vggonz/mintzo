import Foundation
import Martin
import MintzaCore

/// Bookmarks (XEP-0402): the list of rooms kept on the server so that all of a user's clients know them.
///
/// Martin only ships the legacy `storage:bookmarks` format. This module speaks the current one through Martin's
/// PubSub module, advertises `+notify` so that changes made elsewhere arrive as events, and announces room
/// support (XEP-0045) and direct invitations (XEP-0249).
final class MintzaBookmarksModule: XmppModuleBase, XmppModule {
    static let ID = "mintza:bookmarks"
    static let IDENTIFIER = XmppModuleIdentifier<MintzaBookmarksModule>()

    static let node = "urn:xmpp:bookmarks:1"

    let criteria = Criteria.empty()
    let features = ["urn:xmpp:bookmarks:1+notify", "http://jabber.org/protocol/muc", "jabber:x:conference"]

    func process(stanza: Stanza) throws {
        throw XMPPError.feature_not_implemented
    }

    private var pubsub: PubSubModule? { context?.module(.pubsub) }

    private var ownJid: BareJID? { context?.userBareJid }

    /// Every bookmark the server has.
    func fetchAll() async throws -> [RoomBookmark] {
        guard let pubsub, let ownJid else { throw XMPPError.undefined_condition }
        let result = try await Self.retrieve(pubsub: pubsub, from: ownJid)
        return result.items.compactMap(Self.bookmark(from:))
    }

    func publish(_ bookmark: RoomBookmark) async throws {
        guard let pubsub, let ownJid else { throw XMPPError.undefined_condition }
        let payload = Self.payload(for: bookmark)
        let options = PubSubNodeConfig()
        options.persistItems = true
        options.maxItems = .max
        options.accessModel = .whitelist
        options.sendLastPublishedItem = .never
        do {
            try await Self.publish(pubsub: pubsub, at: ownJid, id: bookmark.jid, payload: payload, options: options)
        } catch {
            // A server that cannot honour the recommended node settings still stores the bookmark.
            try await Self.publish(pubsub: pubsub, at: ownJid, id: bookmark.jid, payload: payload, options: nil)
        }
    }

    func retract(room jid: String) async throws {
        guard let pubsub, let ownJid else { throw XMPPError.undefined_condition }
        try await Self.retract(pubsub: pubsub, at: ownJid, id: jid)
    }

    // MARK: Payload

    static func bookmark(from item: PubSubModule.Item) -> RoomBookmark? {
        guard let conference = item.payload, conference.name == "conference", conference.xmlns == node else { return nil }
        let autojoin = conference.getAttribute("autojoin")
        return RoomBookmark(
            jid: item.id,
            name: conference.getAttribute("name"),
            nickname: conference.findChild(name: "nick")?.value,
            password: conference.findChild(name: "password")?.value,
            autojoin: autojoin == "true" || autojoin == "1")
    }

    private static func payload(for bookmark: RoomBookmark) -> Element {
        let conference = Element(name: "conference", xmlns: node)
        if let name = bookmark.name, !name.isEmpty { conference.setAttribute("name", value: name) }
        conference.setAttribute("autojoin", value: bookmark.autojoin ? "true" : "false")
        if let nickname = bookmark.nickname, !nickname.isEmpty {
            conference.addChild(Element(name: "nick", cdata: nickname))
        }
        if let password = bookmark.password, !password.isEmpty {
            conference.addChild(Element(name: "password", cdata: password))
        }
        return conference
    }

    // Martin answers on its own queue, so these must not be tied to an actor.

    private static func retrieve(pubsub: PubSubModule, from jid: BareJID) async throws -> PubSubModule.RetrievedItems {
        try await withCheckedThrowingContinuation { continuation in
            pubsub.retrieveItems(from: jid, for: node) { result in
                continuation.resume(with: result.mapError { $0 as Error })
            }
        }
    }

    private static func publish(
        pubsub: PubSubModule, at jid: BareJID, id: String, payload: Element, options: PubSubNodeConfig?
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let handler: (PubSubPublishItemResult) -> Void = { result in
                continuation.resume(with: result.map { _ in () }.mapError { $0 as Error })
            }
            if let options {
                pubsub.publishItem(at: jid, to: node, itemId: id, payload: payload, publishOptions: options, completionHandler: handler)
            } else {
                pubsub.publishItem(at: jid, to: node, itemId: id, payload: payload, completionHandler: handler)
            }
        }
    }

    private static func retract(pubsub: PubSubModule, at jid: BareJID, id: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            pubsub.retractItem(at: jid, from: node, itemId: id) { result in
                continuation.resume(with: result.map { _ in () }.mapError { $0 as Error })
            }
        }
    }
}
