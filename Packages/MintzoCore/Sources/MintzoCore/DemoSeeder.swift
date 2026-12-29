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

    /// What the sample chats say. Names stay as they are; only the words change with the language.
    private struct Script {
        var accountName: String
        var aliceStillOn, aliceBooked, aliceBoardGames, aliceSeeYou, aliceAddress, aliceNotes: String
        var hikeTitle, hikeSubject, hikeWhoDrives, hikeThreePeople, hikeSnacks, hikeCountMeIn: String
        var hikeForecast, hikeJacket, hikeMeeting: String
        var bobMarket, bobWhere: String
        var carolThanks, carolAnytime: String

        static let english = Script(
            accountName: DemoSeeder.accountName,
            aliceStillOn: "Are we still on for Saturday?",
            aliceBooked: "Yes! I booked the table for 8pm.",
            aliceBoardGames: "Perfect. I'll bring the board games 🎲",
            aliceSeeYou: "Sounds great, see you there.",
            aliceAddress: "Quick question: can you send me the address?",
            aliceNotes: "I can't find it in my notes 😅",
            hikeTitle: "Weekend hike",
            hikeSubject: "Saturday, 9:00 at the trailhead",
            hikeWhoDrives: "Who's driving?",
            hikeThreePeople: "I can take three people.",
            hikeSnacks: "I'm in, I'll bring the snacks 🥪",
            hikeCountMeIn: "Count me in too.",
            hikeForecast: "Forecast says clear skies until noon.",
            hikeJacket: "Bring a jacket anyway, it gets windy.",
            hikeMeeting: "Meeting at 8:45 then?",
            bobMarket: "Look what I found at the market",
            bobWhere: "Nice! Where is that?",
            carolThanks: "Thanks for the notes from yesterday's meeting.",
            carolAnytime: "Anytime!")

        static let spanish = Script(
            accountName: "Tú",
            aliceStillOn: "¿Seguimos con lo del sábado?",
            aliceBooked: "¡Sí! He reservado mesa para las 20:00.",
            aliceBoardGames: "Perfecto. Yo llevo los juegos de mesa 🎲",
            aliceSeeYou: "Genial, nos vemos allí.",
            aliceAddress: "Una pregunta rápida: ¿me pasas la dirección?",
            aliceNotes: "No la encuentro en mis notas 😅",
            hikeTitle: "Excursión del fin de semana",
            hikeSubject: "Sábado, 9:00 en el inicio del sendero",
            hikeWhoDrives: "¿Quién conduce?",
            hikeThreePeople: "Yo puedo llevar a tres personas.",
            hikeSnacks: "Me apunto, yo llevo el bocadillo 🥪",
            hikeCountMeIn: "Contad conmigo también.",
            hikeForecast: "El pronóstico dice cielos despejados hasta el mediodía.",
            hikeJacket: "Traed chaqueta igualmente, hace viento.",
            hikeMeeting: "¿Quedamos a las 8:45, entonces?",
            bobMarket: "Mira lo que he encontrado en el mercado",
            bobWhere: "¡Qué bonito! ¿Dónde es?",
            carolThanks: "Gracias por las notas de la reunión de ayer.",
            carolAnytime: "¡Cuando quieras!")

        /// `language` is a language code or locale identifier ("es", "es-ES"); anything else gets English.
        static func forLanguage(_ language: String) -> Script {
            language.lowercased().hasPrefix("es") ? .spanish : .english
        }
    }

    @discardableResult
    public static func seed(into store: ChatStore, now: Date = Date(), language: String = "en") async throws -> Account {
        let script = Script.forLanguage(language)
        let account = try await store.upsertAccount(jid: accountJid, displayName: script.accountName)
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
        try await say(alice, script.aliceStillOn, from: "alice@mintzo.demo", ago: day + 120, encrypted: true)
        try await say(alice, script.aliceBooked, ago: day + 115, encrypted: true)
        let seat = try await say(alice, script.aliceBoardGames, from: "alice@mintzo.demo", ago: day + 110, encrypted: true)
        try await react(alice, seat, by: accountJid, ["❤️"], ago: day + 108)
        let booking = try await say(alice, script.aliceSeeYou, ago: 9, encrypted: true)
        try await react(alice, booking, by: "alice@mintzo.demo", ["👍"], ago: 8)
        try await say(alice, script.aliceAddress, from: "alice@mintzo.demo", ago: 4, unread: true, encrypted: true)
        try await say(alice, script.aliceNotes, from: "alice@mintzo.demo", ago: 3, unread: true, encrypted: true)

        // Group chat: several senders and reaction chips.
        let hike = try await store.conversation(accountId: accountId, jid: "hike@conference.mintzo.demo", kind: .groupchat, title: script.hikeTitle)
        try await store.setSubject(conversationId: hike.id!, script.hikeSubject)
        try await store.setPinned(conversationId: hike.id!, true)
        let hikeJid = "hike@conference.mintzo.demo"
        try await say(hike, script.hikeWhoDrives, from: "\(hikeJid)/Bea", nick: "Bea", ago: 95)
        try await say(hike, script.hikeThreePeople, from: "\(hikeJid)/Carlos", nick: "Carlos", ago: 93)
        let seats = try await say(hike, script.hikeSnacks, from: "\(hikeJid)/Dani", nick: "Dani", ago: 92)
        try await say(hike, script.hikeCountMeIn, ago: 90)
        try await react(hike, seats, by: "\(hikeJid)/Bea", ["😂", "👍"], ago: 88)
        try await react(hike, seats, by: "\(hikeJid)/Carlos", ["😂"], ago: 87)
        try await react(hike, seats, by: accountJid, ["❤️"], ago: 86)
        try await say(hike, script.hikeForecast, from: "\(hikeJid)/Bea", nick: "Bea", ago: 31, unread: true)
        try await say(hike, script.hikeJacket, from: "\(hikeJid)/Bea", nick: "Bea", ago: 30, unread: true)
        try await say(hike, script.hikeMeeting, from: "\(hikeJid)/Carlos", nick: "Carlos", ago: 12, unread: true)

        // Bob: muted, with a photo attachment.
        let bob = try await store.conversation(accountId: accountId, jid: "bob@mintzo.demo", kind: .chat, title: "Bob Keller")
        try await store.setMuted(conversationId: bob.id!, until: now.addingTimeInterval(8 * 3600))
        try await say(bob, script.bobMarket, from: "bob@mintzo.demo", ago: day + 30,
                      attachments: [AttachmentDraft(url: "https://files.mintzo.demo/market.jpg", mimeType: "image/jpeg",
                                                    fileName: "market.jpg", byteSize: 2_300_000, width: 1600, height: 1200)])
        try await say(bob, script.bobWhere, ago: day + 25)

        // Carol: older conversation.
        let carol = try await store.conversation(accountId: accountId, jid: "carol@mintzo.demo", kind: .chat, title: "Carol Ndiaye")
        try await say(carol, script.carolThanks, from: "carol@mintzo.demo", ago: 4 * day)
        try await say(carol, script.carolAnytime, ago: 4 * day - 5)

        // Call log: a mix of directions, media and outcomes. `ago` is in minutes, `talk` in seconds.
        func call(_ peer: String, _ direction: CallDirection, _ media: CallMediaKind, _ outcome: CallOutcome,
                  ago: Double, talk: Double? = nil) async throws {
            let started = now.addingTimeInterval(-ago * 60)
            var connected: Date?
            var ended = started.addingTimeInterval(30)
            if let talk {
                connected = started.addingTimeInterval(8)
                ended = started.addingTimeInterval(8 + talk)
            }
            try await store.logCall(CallRecord(
                accountId: accountId, sid: nextId(), peerJid: peer, direction: direction, media: media, outcome: outcome,
                startedAt: started, connectedAt: connected, endedAt: ended))
        }
        try await call("alice@mintzo.demo", .incoming, .audio, .missed, ago: 25)
        try await call("bob@mintzo.demo", .outgoing, .video, .completed, ago: 180, talk: 522)
        try await call("carol@mintzo.demo", .incoming, .audio, .completed, ago: day + 60, talk: 847)
        try await call("dani@mintzo.demo", .outgoing, .audio, .unanswered, ago: day + 200)
        try await call("alice@mintzo.demo", .outgoing, .video, .completed, ago: 2 * day + 90, talk: 125)
        try await call("bob@mintzo.demo", .incoming, .video, .declined, ago: 3 * day + 30)

        return account
    }
}
