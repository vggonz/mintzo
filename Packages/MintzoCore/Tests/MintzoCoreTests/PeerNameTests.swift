import XCTest
@testable import MintzoCore

final class PeerNameTests: XCTestCase {
    private let jid = "alice@example.org"

    func testNamesAreCleanedBeforeUse() {
        XCTAssertEqual(PeerName.sanitize("  Alice \n  Liddell\t", jid: jid), "Alice Liddell")
        XCTAssertEqual(PeerName.sanitize("Mal\u{202E}lory\u{0007}", jid: jid), "Mallory")
        XCTAssertEqual(PeerName.sanitize("Ana 👩‍💻", jid: jid), "Ana 👩‍💻")
        XCTAssertEqual(PeerName.sanitize(String(repeating: "x", count: 500), jid: jid)?.count, PeerName.maxLength)
    }

    func testEmptyNamesAndTheAddressItselfAreRejected() {
        XCTAssertNil(PeerName.sanitize(nil, jid: jid))
        XCTAssertNil(PeerName.sanitize(" \n\u{200E} ", jid: jid))
        XCTAssertNil(PeerName.sanitize("Alice@Example.org", jid: jid))
    }

    func testTheFirstUsableCandidateWins() {
        XCTAssertEqual(PeerName.choose([nil, "  ", "Ali", "Alice Liddell"], jid: jid), "Ali")
        XCTAssertNil(PeerName.choose([nil, jid], jid: jid))
    }
}

final class PeerDirectoryTests: XCTestCase {
    private func contact(_ jid: String, name: String? = nil) -> Contact {
        Contact(accountId: 1, jid: jid, name: name, subscription: .both)
    }

    func testTheRosterNameBeatsThePublishedOne() {
        let directory = PeerDirectory(
            contacts: [contact("alice@example.org", name: "Mum"), contact("bob@example.org")],
            published: [
                PeerNameRecord(accountId: 1, jid: "alice@example.org", name: "Alice"),
                PeerNameRecord(accountId: 1, jid: "bob@example.org", name: "Bob")])
        XCTAssertEqual(directory.name(for: "alice@example.org"), "Mum")
        XCTAssertEqual(directory.name(for: "bob@example.org"), "Bob")
        XCTAssertNil(directory.name(for: "carol@example.org"))
    }

    func testBlankRosterNamesFallBackToThePublishedName() {
        let directory = PeerDirectory(
            contacts: [contact("bob@example.org", name: "   ")],
            published: [PeerNameRecord(accountId: 1, jid: "bob@example.org", name: "Bob")])
        XCTAssertEqual(directory.name(for: "bob@example.org"), "Bob")
    }

    func testResolvedContactsShowAndSortByName() {
        let directory = PeerDirectory(
            contacts: [contact("a@example.org"), contact("z@example.org", name: "Anna"), contact("m@example.org")],
            published: [PeerNameRecord(accountId: 1, jid: "a@example.org", name: "Zed")])
        let resolved = directory.resolving([contact("a@example.org"), contact("z@example.org", name: "Anna"), contact("m@example.org")])
        XCTAssertEqual(resolved.map(\.displayName), ["Anna", "m@example.org", "Zed"])
    }

    func testYourOwnConversationTakesYourPublishedName() {
        let directory = PeerDirectory(
            contacts: [], published: [PeerNameRecord(accountId: 1, jid: "me@example.org", name: "Me Myself")])
        let notes = Conversation(accountId: 1, jid: "me@example.org", kind: .chat)
        XCTAssertEqual(directory.resolving(notes).displayTitle, "Me Myself")
    }

    func testOnlyOneToOneConversationsTakeThePersonsName() {
        let directory = PeerDirectory(
            contacts: [], published: [PeerNameRecord(accountId: 1, jid: "bob@example.org", name: "Bob")])
        let chat = Conversation(accountId: 1, jid: "bob@example.org", kind: .chat, title: "bob@example.org")
        let room = Conversation(accountId: 1, jid: "bob@example.org", kind: .groupchat, title: "Lunch")
        XCTAssertEqual(directory.resolving(chat).displayTitle, "Bob")
        XCTAssertEqual(directory.resolving(room).displayTitle, "Lunch")
        let unknown = Conversation(accountId: 1, jid: "dan@example.org", kind: .chat)
        XCTAssertEqual(directory.resolving(unknown).displayTitle, "dan@example.org")
    }
}

final class PeerNameStoreTests: XCTestCase {
    private var store: ChatStore!
    private var accountId: Int64!

    override func setUp() async throws {
        store = ChatStore(database: try MintzoDatabase.inMemory())
        accountId = try await store.upsertAccount(jid: "me@example.org").id!
    }

    func testStoringReportsWhetherAnythingChanged() async throws {
        let first = try await store.setPeerName(accountId: accountId, jid: "bob@example.org", name: " Bob ")
        XCTAssertTrue(first)
        let same = try await store.setPeerName(accountId: accountId, jid: "bob@example.org", name: "Bob")
        XCTAssertFalse(same)
        let renamed = try await store.setPeerName(accountId: accountId, jid: "bob@example.org", name: "Robert")
        XCTAssertTrue(renamed)
        let records = try await store.peerNames(accountId: accountId)
        XCTAssertEqual(records.map(\.name), ["Robert"])
    }

    func testAnUnusableNameForgetsTheOldOne() async throws {
        try await store.setPeerName(accountId: accountId, jid: "bob@example.org", name: "Bob")
        let removed = try await store.setPeerName(accountId: accountId, jid: "bob@example.org", name: "  ")
        XCTAssertTrue(removed)
        let none = try await store.setPeerName(accountId: accountId, jid: "bob@example.org", name: nil)
        XCTAssertFalse(none)
        let records = try await store.peerNames(accountId: accountId)
        XCTAssertTrue(records.isEmpty)
    }

    func testNamesAreRemovedWithTheAccount() async throws {
        try await store.setPeerName(accountId: accountId, jid: "bob@example.org", name: "Bob")
        try await store.removeAccount(id: accountId)
        let records = try await store.peerNames(accountId: accountId)
        XCTAssertTrue(records.isEmpty)
    }

    func testConfirmingANameRenewsItsDate() async throws {
        try await store.setPeerName(accountId: accountId, jid: "bob@example.org", name: "Bob")
        let first = try await store.peerNames(accountId: accountId)[0].updatedAt
        try await Task.sleep(for: .milliseconds(100))
        try await store.setPeerName(accountId: accountId, jid: "bob@example.org", name: "Bob")
        let second = try await store.peerNames(accountId: accountId)[0].updatedAt
        XCTAssertGreaterThan(second, first)
    }

    func testChatPeersAreOnlyOneToOneConversationsWithMessages() async throws {
        _ = try await store.conversation(accountId: accountId, jid: "empty@example.org", kind: .chat)
        _ = try await store.queueOutgoing(
            accountId: accountId, conversationJid: "bob@example.org", kind: .chat, myJid: "me@example.org",
            stanzaId: "1", body: "hi", now: Date())
        _ = try await store.queueOutgoing(
            accountId: accountId, conversationJid: "room@muc.example.org", kind: .groupchat, myJid: "me@example.org",
            stanzaId: "2", body: "hi", now: Date())
        let peers = try await store.chatPeers(accountId: accountId)
        XCTAssertEqual(peers, ["bob@example.org"])
    }
}

final class ReactionPaletteTests: XCTestCase {
    func testStartsWithTheDefaultEmojis() {
        XCTAssertEqual(ReactionPalette.standard.emojis, ReactionPalette.defaultEmojis)
        XCTAssertTrue(ReactionPalette.standard.isDefault)
        XCTAssertEqual(ReactionPalette([]).emojis, ReactionPalette.defaultEmojis)
        XCTAssertEqual(ReactionPalette(["a", "12"]).emojis, ReactionPalette.defaultEmojis)
    }

    func testOnlySingleEmojisAreKeptWithoutRepeats() {
        let palette = ReactionPalette(["🔥", "🔥", "hello", "🇪🇸", "👍🏽", "1", "🎉 "])
        XCTAssertEqual(palette.emojis, ["🔥", "🇪🇸", "👍🏽", "🎉"])
    }

    func testAddingRespectsLimitsAndRepeats() throws {
        var palette = ReactionPalette(["🔥"])
        XCTAssertNil(palette.adding("🔥"))
        XCTAssertNil(palette.adding("x"))
        palette = try XCTUnwrap(palette.adding(" 🎉 "))
        XCTAssertEqual(palette.emojis, ["🔥", "🎉"])
        for emoji in ["😀", "😁", "😂", "🤣", "😃", "😄"] { palette = try XCTUnwrap(palette.adding(emoji)) }
        XCTAssertTrue(palette.isFull)
        XCTAssertEqual(palette.emojis.count, ReactionPalette.maxCount)
        XCTAssertNil(palette.adding("😅"))
    }

    func testEverySuggestionIsAValidDistinctEmoji() {
        let suggestions = ReactionPalette.suggestions
        XCTAssertEqual(Set(suggestions).count, suggestions.count)
        XCTAssertEqual(suggestions.compactMap(ReactionPalette.normalize), suggestions)
        XCTAssertTrue(ReactionPalette.defaultEmojis.allSatisfy(suggestions.contains))
    }

    func testTheLastEmojiCannotBeRemoved() {
        let palette = ReactionPalette(["🔥", "🎉"]).removing("🔥")
        XCTAssertEqual(palette.emojis, ["🎉"])
        XCTAssertEqual(palette.removing("🎉").emojis, ["🎉"])
    }

    func testMovingKeepsEveryEmoji() {
        let palette = ReactionPalette(["1️⃣", "2️⃣", "3️⃣", "4️⃣"])
        XCTAssertEqual(palette.moving(from: IndexSet(integer: 0), to: 3).emojis, ["2️⃣", "3️⃣", "1️⃣", "4️⃣"])
        XCTAssertEqual(palette.moving(from: IndexSet(integer: 3), to: 0).emojis, ["4️⃣", "1️⃣", "2️⃣", "3️⃣"])
        XCTAssertEqual(palette.moving(from: IndexSet(integer: 1), to: 4).emojis, ["1️⃣", "3️⃣", "4️⃣", "2️⃣"])
    }

    func testSurvivesBeingSavedAndGarbage() {
        let palette = ReactionPalette(["🔥", "🎉"])
        XCTAssertEqual(ReactionPalette(encoded: palette.encoded).emojis, ["🔥", "🎉"])
        XCTAssertEqual(ReactionPalette(encoded: Data("nonsense".utf8)).emojis, ReactionPalette.defaultEmojis)
        XCTAssertEqual(ReactionPalette(encoded: nil).emojis, ReactionPalette.defaultEmojis)
    }
}
