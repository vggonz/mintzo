import Foundation

/// Sample data used for UI development without a server ("Try demo" on the sign-in screen).
public enum DemoSeeder {
    public static let accountJid = "you@mintzo.demo"
    public static let accountName = "You"

    /// Contacts that look online in demo mode.
    public static let onlineJids: Set<String> = ["alice@mintzo.demo", "carol@mintzo.demo"]

    private static let contactSeeds: [(jid: String, name: String)] = [
        ("alice@mintzo.demo", "Alice Martin"),
        ("bob@mintzo.demo", "Bob Keller"),
        ("carol@mintzo.demo", "Carol Ndiaye"),
        ("dani@mintzo.demo", "Dani Etxeberria"),
    ]

    @discardableResult
    public static func seed(into store: ChatStore, now: Date = Date()) async throws -> Account {
        let account = try await store.upsertAccount(jid: accountJid, displayName: accountName)
        let accountId = account.id!
        var counter = 0

        for seed in contactSeeds {
            try await store.upsertContact(
                Contact(accountId: accountId, jid: seed.jid, name: seed.name, subscription: .both, updatedAt: now))
        }

        func nextId() -> String {
            counter += 1
            return "demo-\(counter)"
        }

        /// Adds a message to a 1:1 conversation. `ago` is in minutes.
        @discardableResult
        func say(
            _ conversation: Conversation, _ body: String, from sender: String? = nil, nick: String? = nil,
            ago: Double, unread: Bool = false, encrypted: Bool = false, attachments: [AttachmentDraft] = []
        ) async throws -> Message {
            let mine = sender == nil
            let result = try await store.ingest(IncomingMessage(
                accountId: accountId, conversationJid: conversation.jid, kind: conversation.kind,
                stanzaId: nextId(), senderJid: sender ?? accountJid, senderNick: nick,
                direction: mine ? .outgoing : .incoming, body: body,
                sentAt: now.addingTimeInterval(-ago * 60), isEncrypted: encrypted,
                countsAsUnread: unread, attachments: attachments))
            let message = result.message
            if mine {
                try await store.updateStatus(conversationId: conversation.id!, stanzaId: message.stanzaId, to: .displayed)
            }
            return message
        }

        func react(_ conversation: Conversation, _ message: Message, by sender: String, _ emojis: [String], ago: Double) async throws {
            _ = try await store.applyReactions(
                conversationId: conversation.id!, target: .stanzaId(message.stanzaId), senderKey: sender,
                emojis: emojis, at: now.addingTimeInterval(-ago * 60))
        }

        // Alice: encrypted, unread, reactions in both directions.
        let alice = try await store.conversation(accountId: accountId, jid: "alice@mintzo.demo", kind: .chat, title: "Alice Martin")
        try await store.setOMEMOEnabled(conversationId: alice.id!, true)
        let day = 24.0 * 60
        try await say(alice, "Are we still on for Saturday?", from: "alice@mintzo.demo", ago: day + 120, encrypted: true)
        try await say(alice, "Yes! I booked the table for 8pm.", ago: day + 115, encrypted: true)
        let seat = try await say(alice, "Perfect. I'll bring the board games 🎲", from: "alice@mintzo.demo", ago: day + 110, encrypted: true)
        try await react(alice, seat, by: accountJid, ["❤️"], ago: day + 108)
        let booking = try await say(alice, "Sounds great, see you there.", ago: 9, encrypted: true)
        try await react(alice, booking, by: "alice@mintzo.demo", ["👍"], ago: 8)
        try await say(alice, "Quick question: can you send me the address?", from: "alice@mintzo.demo", ago: 4, unread: true, encrypted: true)
        try await say(alice, "I can't find it in my notes 😅", from: "alice@mintzo.demo", ago: 3, unread: true, encrypted: true)

        // Group chat: several senders and reaction chips.
        let hike = try await store.conversation(accountId: accountId, jid: "hike@conference.mintzo.demo", kind: .groupchat, title: "Weekend hike")
        try await store.setSubject(conversationId: hike.id!, "Saturday, 9:00 at the trailhead")
        try await store.setPinned(conversationId: hike.id!, true)
        let hikeJid = "hike@conference.mintzo.demo"
        try await say(hike, "Who's driving?", from: "\(hikeJid)/Bea", nick: "Bea", ago: 95)
        try await say(hike, "I can take three people.", from: "\(hikeJid)/Carlos", nick: "Carlos", ago: 93)
        let seats = try await say(hike, "I'm in, I'll bring the snacks 🥪", from: "\(hikeJid)/Dani", nick: "Dani", ago: 92)
        try await say(hike, "Count me in too.", ago: 90)
        try await react(hike, seats, by: "\(hikeJid)/Bea", ["😂", "👍"], ago: 88)
        try await react(hike, seats, by: "\(hikeJid)/Carlos", ["😂"], ago: 87)
        try await react(hike, seats, by: accountJid, ["❤️"], ago: 86)
        try await say(hike, "Forecast says clear skies until noon.", from: "\(hikeJid)/Bea", nick: "Bea", ago: 31, unread: true)
        try await say(hike, "Bring a jacket anyway, it gets windy.", from: "\(hikeJid)/Bea", nick: "Bea", ago: 30, unread: true)
        try await say(hike, "Meeting at 8:45 then?", from: "\(hikeJid)/Carlos", nick: "Carlos", ago: 12, unread: true)

        // Bob: muted, with a photo attachment.
        let bob = try await store.conversation(accountId: accountId, jid: "bob@mintzo.demo", kind: .chat, title: "Bob Keller")
        try await store.setMuted(conversationId: bob.id!, until: now.addingTimeInterval(8 * 3600))
        try await say(bob, "Look what I found at the market", from: "bob@mintzo.demo", ago: day + 30,
                      attachments: [AttachmentDraft(url: "https://files.mintzo.demo/market.jpg", mimeType: "image/jpeg",
                                                    fileName: "market.jpg", byteSize: 2_300_000, width: 1600, height: 1200)])
        try await say(bob, "Nice! Where is that?", ago: day + 25)

        // Carol: older conversation.
        let carol = try await store.conversation(accountId: accountId, jid: "carol@mintzo.demo", kind: .chat, title: "Carol Ndiaye")
        try await say(carol, "Thanks for the notes from yesterday's meeting.", from: "carol@mintzo.demo", ago: 4 * day)
        try await say(carol, "Anytime!", ago: 4 * day - 5)

        return account
    }
}
