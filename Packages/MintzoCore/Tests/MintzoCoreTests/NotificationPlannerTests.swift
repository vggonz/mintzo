import XCTest

@testable import MintzoCore

final class NotificationPlannerTests: XCTestCase {
    private func body(
        _ text: String = "hi", unreadable: Bool = false, kind: AttachmentKind? = nil, previews: Bool = true
    ) -> NotificationBody {
        NotificationBody(text: text, isUnreadable: unreadable, attachmentKind: kind, showsPreview: previews)
    }

    private func plan(_ text: String, jid: String = "bob@example.org") -> NotificationPlan {
        NotificationPlan(conversationJid: jid, title: "Bob", body: .text(text))
    }

    func testBodyKinds() {
        XCTAssertEqual(body("hello"), .text("hello"))
        XCTAssertEqual(body("", kind: .image), .attachment(.image))
        XCTAssertEqual(body("look at this", kind: .image), .text("look at this"))
        XCTAssertEqual(body("geo:40.4,-3.7"), .location)
        XCTAssertEqual(body("", unreadable: true), .unreadable)
    }

    func testTheQuoteOfAReplyIsLeftOutOfTheAlert() {
        XCTAssertEqual(body("> Anna wrote:\n> are you coming?\n\nYes!"), .text("Yes!"))
        XCTAssertEqual(body("> only a quote"), .text("only a quote"))
    }

    func testTheMarksThatStyleTheTextAreLeftOutOfTheAlert() {
        XCTAssertEqual(body("see *this* and _that_"), .text("see this and that"))
        XCTAssertEqual(body("2 * 3 * 4"), .text("2 * 3 * 4"))
    }

    func testHiddenPreviewsRevealNothingAboutTheMessage() {
        XCTAssertEqual(body("secret", previews: false), .hidden)
        XCTAssertEqual(body("", unreadable: true, previews: false), .hidden)
        XCTAssertEqual(body("", kind: .video, previews: false), .hidden)
        XCTAssertEqual(body(""), .hidden)
    }

    func testLongTextIsCut() {
        guard case .text(let text) = body(String(repeating: "a", count: 5_000)) else { return XCTFail("expected text") }
        XCTAssertEqual(text.count, NotificationBody.maxTextLength)
    }

    func testAlertsOfAConversationShareAThread() {
        XCTAssertEqual(plan("x", jid: "room@muc.example.org").threadIdentifier, "room@muc.example.org")
    }

    private func decide(
        _ news: [NotificationPlan] = [], found: Bool = false, handledByApp: Bool = false, fetched: Bool = true,
        canSuppress: Bool = true, badge: Int = 2, earlierGeneric: Int = 0
    ) -> PushDecision {
        PushPlanner.decide(
            news: news, found: found, handledByApp: handledByApp, fetched: fetched, canSuppress: canSuppress, badge: badge,
            earlierGeneric: earlierGeneric)
    }

    func testNewestMessageIsShownAndOlderOnesAreKeptInOrder() {
        let news = [plan("1"), plan("2"), plan("3")]
        XCTAssertEqual(
            decide(news, found: true, canSuppress: false, badge: 3),
            .show(latest: plan("3"), earlier: [plan("1"), plan("2")], badge: 3))
    }

    func testOnlyTheNewestEarlierAlertsAreKept() {
        let news = (1...10).map { plan("\($0)") }
        guard case .show(let latest, let earlier, _) = decide(news, found: true, badge: 10)
        else { return XCTFail("expected show") }
        XCTAssertEqual(latest, plan("10"))
        XCTAssertEqual(earlier, (4...9).suffix(PushPlanner.maxEarlier).map { plan("\($0)") })
    }

    func testFoundButNothingToAlertAboutIsDroppedOnlyWhenAllowed() {
        // A message of a muted conversation, a correction, a call the phone rings for.
        XCTAssertEqual(decide(found: true), .suppress(badge: 2))
        XCTAssertEqual(decide(found: true, canSuppress: false), .generic(badge: 2))
    }

    func testAPushForAMessageTheAppHadIsDroppedOnlyWhenAllowed() {
        XCTAssertEqual(decide(handledByApp: true), .suppress(badge: 2))
        XCTAssertEqual(decide(handledByApp: true, canSuppress: false), .generic(badge: 2))
    }

    func testAPushNothingExplainsIsDroppedWhenAllowedAndOtherwiseCountsOnTheBadge() {
        XCTAssertEqual(decide(badge: 0), .suppress(badge: 0))
        XCTAssertEqual(decide(badge: 4), .suppress(badge: 4))
        XCTAssertEqual(decide(canSuppress: false, badge: 0), .generic(badge: 1))
        XCTAssertEqual(decide(canSuppress: false, badge: 4), .generic(badge: 5))
    }

    func testAlertsNobodyExplainedAddUpOnTheBadgeWithTheUnreadMessages() {
        // Two earlier alerts that stayed generic, two unread messages, and this push is the third such alert.
        XCTAssertEqual(decide(canSuppress: false, badge: 2, earlierGeneric: 2), .generic(badge: 5))
        XCTAssertEqual(decide(badge: 2, earlierGeneric: 2), .suppress(badge: 4))
        XCTAssertEqual(decide([plan("1")], found: true, badge: 3, earlierGeneric: 2), .show(latest: plan("1"), earlier: [], badge: 5))
        // An explained push is no new alert, but the earlier ones are not forgotten.
        XCTAssertEqual(decide(found: true, canSuppress: false, badge: 2, earlierGeneric: 2), .generic(badge: 4))
        XCTAssertEqual(decide(found: true, badge: 2, earlierGeneric: 2), .suppress(badge: 4))
    }

    func testOnlyAPushLeftGenericBecauseNothingExplainedItIsCounted() {
        func leaves(
            _ news: [NotificationPlan] = [], found: Bool = false, handledByApp: Bool = false, fetched: Bool = true,
            canSuppress: Bool = false
        ) -> Bool {
            PushPlanner.leavesGenericAlert(
                news: news, found: found, handledByApp: handledByApp, fetched: fetched, canSuppress: canSuppress)
        }
        XCTAssertTrue(leaves())
        XCTAssertFalse(leaves(found: true))
        XCTAssertFalse(leaves(handledByApp: true))
        XCTAssertFalse(leaves([plan("1")]))
        // The archive could not be read: the message may be the app's, which has counted it already.
        XCTAssertFalse(leaves(fetched: false))
        // A push that is dropped leaves no alert to count.
        XCTAssertFalse(leaves(canSuppress: true))
    }

    func testAReactionAlertQuotesTheMessageItIsAbout() {
        func reaction(_ text: String, kind: AttachmentKind? = nil, previews: Bool = true) -> NotificationBody {
            NotificationBody(reactions: ["👍", "❤️"], toText: text, attachmentKind: kind, showsPreview: previews)
        }
        XCTAssertEqual(reaction("lunch?"), .reaction(emojis: ["👍", "❤️"], to: .text("lunch?")))
        XCTAssertEqual(reaction("", kind: .image), .reaction(emojis: ["👍", "❤️"], to: .attachment(.image)))
        XCTAssertEqual(reaction("see *this*"), .reaction(emojis: ["👍", "❤️"], to: .text("see this")))
        XCTAssertEqual(reaction("secret", previews: false), .hiddenReaction)
        guard case .reaction(_, .text(let quote)) = reaction(String(repeating: "a", count: 500))
        else { return XCTFail("expected a quote") }
        XCTAssertEqual(quote.count, NotificationBody.maxQuoteLength)
    }

    func testTheBadgeLedgerCountsAlertsUntilItIsReset() {
        let suite = "BadgeLedgerTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let ledger = BadgeLedger(defaults: defaults)
        XCTAssertEqual(ledger.genericAlerts, 0)
        XCTAssertEqual(ledger.addGenericAlert(), 1)
        XCTAssertEqual(ledger.addGenericAlert(), 2)
        // Both processes read the same suite.
        XCTAssertEqual(BadgeLedger(defaults: defaults).genericAlerts, 2)
        ledger.reset()
        XCTAssertEqual(BadgeLedger(defaults: defaults).genericAlerts, 0)
    }

    func testBackgroundRefreshShowsTheNewestAlertsInOrder() {
        let few = [plan("1"), plan("2")]
        XCTAssertEqual(PushPlanner.backgroundAlerts(news: few), few)
        XCTAssertEqual(PushPlanner.backgroundAlerts(news: []), [])
        let many = (1...10).map { plan("\($0)") }
        XCTAssertEqual(
            PushPlanner.backgroundAlerts(news: many), (5...10).map { plan("\($0)") })
        XCTAssertEqual(PushPlanner.backgroundAlerts(news: many).count, PushPlanner.maxEarlier + 1)
    }

    func testFailedFetchLeavesTheServersAlertAndTheBadgeAlone() {
        XCTAssertEqual(decide(handledByApp: true, fetched: false), .generic(badge: nil))
        XCTAssertEqual(decide([plan("1")], found: true, fetched: false, canSuppress: false), .generic(badge: nil))
    }

    func testAPushThatCannotBeReadIsNotRepeatedWhileTheAlertForAnEarlierOneStands() {
        func unreadable(canSuppress: Bool = true, standing: Bool) -> PushDecision {
            PushPlanner.decide(
                news: [], found: false, handledByApp: false, fetched: false, canSuppress: canSuppress, badge: 2,
                earlierGeneric: 1, standingUnreadable: standing)
        }
        XCTAssertEqual(unreadable(standing: false), .generic(badge: nil))
        XCTAssertEqual(unreadable(standing: true), .suppress(badge: 3))
        // Without the right to drop an alert the server's stays, whatever came before.
        XCTAssertEqual(unreadable(canSuppress: false, standing: true), .generic(badge: nil))
        // What can be read is never held back by it.
        XCTAssertEqual(
            PushPlanner.decide(
                news: [plan("1")], found: true, handledByApp: false, fetched: true, canSuppress: true, badge: 2,
                standingUnreadable: true),
            .show(latest: plan("1"), earlier: [], badge: 2))
    }

    func testTheAlertForAPushThatCannotBeReadStandsForAWhileAndUntilTheAppIsOpened() {
        let suite = "UnreadableLedgerTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let ledger = BadgeLedger(defaults: defaults)
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertFalse(ledger.hasStandingUnreadablePush(now: now))
        ledger.noteUnreadablePush(now: now)
        XCTAssertTrue(BadgeLedger(defaults: defaults).hasStandingUnreadablePush(now: now.addingTimeInterval(60)))
        XCTAssertTrue(ledger.hasStandingUnreadablePush(now: now.addingTimeInterval(BadgeLedger.unreadableWindow)))
        XCTAssertFalse(ledger.hasStandingUnreadablePush(now: now.addingTimeInterval(BadgeLedger.unreadableWindow + 1)))
        // The icon does not count it: the message may be one the app has counted.
        XCTAssertEqual(ledger.genericAlerts, 0)
        ledger.reset()
        XCTAssertFalse(ledger.hasStandingUnreadablePush(now: now.addingTimeInterval(60)))
    }

    func testTheAppsLastLiveMessageExplainsPushesForAWhile() {
        let suite = "AlertLedgerTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let ledger = AlertLedger(defaults: defaults)
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertFalse(ledger.hasRecent(now: now))
        ledger.record(now: now)
        XCTAssertTrue(ledger.hasRecent(now: now.addingTimeInterval(AlertLedger.window)))
        XCTAssertFalse(ledger.hasRecent(now: now.addingTimeInterval(AlertLedger.window + 1)))
        XCTAssertTrue(AlertLedger(defaults: defaults).hasRecent(now: now))
        // The extension's entry is separate from the app's.
        XCTAssertFalse(AlertLedger(defaults: defaults, key: AlertLedger.extensionKey).hasRecent(now: now))
        AlertLedger(defaults: defaults, key: AlertLedger.extensionKey).record(now: now)
        XCTAssertTrue(AlertLedger(defaults: defaults, key: AlertLedger.extensionKey).hasRecent(now: now))
    }
}

final class NotificationStoreTests: XCTestCase {
    private var store: ChatStore!
    private var account: Account!
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUp() async throws {
        store = ChatStore(database: try MintzoDatabase.inMemory())
        account = try await store.upsertAccount(jid: "me@example.org")
    }

    private func receive(_ id: String, from jid: String, kind: ConversationKind = .chat) async throws {
        _ = try await store.ingest(
            IncomingMessage(
                accountId: account.id!, conversationJid: jid, kind: kind, stanzaId: id, serverId: nil, senderJid: jid,
                direction: .incoming, body: "hello", sentAt: t0, countsAsUnread: true))
    }

    func testBadgeCountsUnreadOfConversationsThatAreNotMuted() async throws {
        try await receive("a1", from: "bob@example.org")
        try await receive("a2", from: "bob@example.org")
        try await receive("b1", from: "carol@example.org")
        try await receive("c1", from: "dave@example.org")
        let carol = try await store.conversation(accountId: account.id!, jid: "carol@example.org", kind: .chat)
        try await store.setMuted(conversationId: carol.id!, until: t0.addingTimeInterval(3_600))
        let dave = try await store.conversation(accountId: account.id!, jid: "dave@example.org", kind: .chat)
        try await store.setMuted(conversationId: dave.id!, until: t0.addingTimeInterval(-3_600))

        let badge = try await store.unreadBadgeCount(accountId: account.id!, now: t0)
        XCTAssertEqual(badge, 3)
    }

    func testBadgeIsZeroWithoutConversations() async throws {
        let badge = try await store.unreadBadgeCount(accountId: account.id!)
        XCTAssertEqual(badge, 0)
    }

    func testMutedConversationsAreRecognisedUntilTheyExpire() async throws {
        try await receive("a1", from: "bob@example.org")
        let bob = try await store.conversation(accountId: account.id!, jid: "bob@example.org", kind: .chat)
        let unmuted = try await store.isConversationMuted(accountId: account.id!, jid: "bob@example.org", now: t0)
        XCTAssertFalse(unmuted)
        try await store.setMuted(conversationId: bob.id!, until: t0.addingTimeInterval(60))
        let muted = try await store.isConversationMuted(accountId: account.id!, jid: "bob@example.org", now: t0)
        XCTAssertTrue(muted)
        let expired = try await store.isConversationMuted(
            accountId: account.id!, jid: "bob@example.org", now: t0.addingTimeInterval(120))
        XCTAssertFalse(expired)
        let unknown = try await store.isConversationMuted(accountId: account.id!, jid: "nobody@example.org", now: t0)
        XCTAssertFalse(unknown)
    }

    func testTitleIsTheRosterNameThenThePublishedOneThenTheAddress() async throws {
        let id = account.id!
        try await receive("a1", from: "bob@example.org")
        let unnamed = try await store.notificationTitle(accountId: id, jid: "bob@example.org")
        XCTAssertEqual(unnamed, "bob@example.org")

        try await store.setPeerName(accountId: id, jid: "bob@example.org", name: "Bobby")
        let published = try await store.notificationTitle(accountId: id, jid: "bob@example.org")
        XCTAssertEqual(published, "Bobby")

        try await store.upsertContact(
            Contact(accountId: id, jid: "bob@example.org", name: "Robert", subscription: .both, ask: false))
        let roster = try await store.notificationTitle(accountId: id, jid: "bob@example.org")
        XCTAssertEqual(roster, "Robert")
    }

    func testTitleOfARoomIsItsOwnName() async throws {
        let id = account.id!
        _ = try await store.conversation(accountId: id, jid: "room@muc.example.org", kind: .groupchat, title: "Hikers")
        try await store.setPeerName(accountId: id, jid: "room@muc.example.org", name: "Someone")
        let title = try await store.notificationTitle(accountId: id, jid: "room@muc.example.org")
        XCTAssertEqual(title, "Hikers")
    }

    private func say(_ id: String, serverId: String?, in room: String, at offset: TimeInterval) async throws {
        _ = try await store.ingest(
            IncomingMessage(
                accountId: account.id!, conversationJid: room, kind: .groupchat, stanzaId: id, serverId: serverId,
                senderJid: "\(room)/alice", direction: .incoming, body: "hi", sentAt: t0 + offset, countsAsUnread: true))
    }

    func testPushRoomsAreTheJoinedOnesMutedLastWithTheirArchivePosition() async throws {
        let id = account.id!
        for name in ["a", "b", "c", "d"] {
            try await store.saveRoom(
                RoomRecord(accountId: id, jid: "\(name)@muc.example.org", nickname: "me-\(name)", autojoin: name != "c"))
        }
        // Newest by time, not by the order they were stored in; messages without an archive id do not count.
        try await say("a1", serverId: "s1", in: "a@muc.example.org", at: 10)
        try await say("a2", serverId: "s2", in: "a@muc.example.org", at: 20)
        try await say("a3", serverId: nil, in: "a@muc.example.org", at: 30)
        try await say("b1", serverId: "s9", in: "b@muc.example.org", at: 40)
        let muted = try await store.conversation(accountId: id, jid: "b@muc.example.org", kind: .groupchat)
        try await store.setMuted(conversationId: muted.id!, until: t0.addingTimeInterval(3_600))

        // A room nobody has written in yet counts from the moment it was joined, so it comes first. A muted room is
        // still listed, after the others, because a push can be about it.
        let rooms = try await store.roomsForPushCatchUp(accountId: id, limit: 10, now: t0)
        XCTAssertEqual(
            rooms,
            [
                PushRoom(jid: "d@muc.example.org", nickname: "me-d", cursor: nil),
                PushRoom(jid: "a@muc.example.org", nickname: "me-a", cursor: "s2"),
                PushRoom(jid: "b@muc.example.org", nickname: "me-b", cursor: "s9", isMuted: true),
            ])
        let capped = try await store.roomsForPushCatchUp(accountId: id, limit: 2, now: t0)
        XCTAssertEqual(capped.map(\.jid), ["d@muc.example.org", "a@muc.example.org"], "the muted room is the first to be left out")

        // Once the mute has run out the room is an ordinary one again.
        let later = try await store.roomsForPushCatchUp(accountId: id, limit: 10, now: t0.addingTimeInterval(7_200))
        XCTAssertEqual(later.map(\.jid), ["d@muc.example.org", "b@muc.example.org", "a@muc.example.org"])
        XCTAssertEqual(later.map(\.isMuted), [false, false, false])
    }
}
