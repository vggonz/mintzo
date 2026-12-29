import Foundation

/// Sample data used for UI development without a server ("Try demo" on the sign-in screen).
public enum DemoSeeder {
    public static let accountJid = "you@mintzo.demo"
    public static let accountName = "You"

    /// Contacts that look online in demo mode.
    public static let onlineJids: Set<String> = ["alice@mintzo.demo", "carol@mintzo.demo", "emma@mintzo.demo", "hiro@mintzo.demo"]

    private static let contactSeeds: [(jid: String, name: String)] = [
        ("alice@mintzo.demo", "Alice Martin"),
        ("bob@mintzo.demo", "Bob Keller"),
        ("carol@mintzo.demo", "Carol Ndiaye"),
        ("dani@mintzo.demo", "Dani Etxeberria"),
        ("emma@mintzo.demo", "Emma Rossi"),
        ("farid@mintzo.demo", "Farid Haddad"),
        ("grace@mintzo.demo", "Grace Okafor"),
        ("hiro@mintzo.demo", "Hiro Tanaka"),
        ("ines@mintzo.demo", "Inés Silva"),
        ("jonas@mintzo.demo", "Jonas Weber"),
    ]

    /// What the sample chats say. Names stay as they are; only the words change with the language.
    private struct Script {
        var accountName: String
        var aliceStillOn, aliceBooked, aliceBoardGames, aliceSeeYou, aliceAddress, aliceNotes: String
        var hikeTitle, hikeSubject, hikeWhoDrives, hikeThreePeople, hikeSnacks, hikeCountMeIn: String
        var hikeForecast, hikeJacket, hikeMeeting: String
        var bobMarket, bobWhere: String
        var carolThanks, carolAnytime: String
        var aliceNewPlace, aliceNotYet, aliceCroquettes, aliceLetsGo: String
        var daniTickets: String
        var emmaBirthday, emmaThanks: String
        var bookTitle, bookSubject, bookFinished, bookAlmostThere: String
        var faridRun, faridSevenThirty: String
        var gracePhotos, graceLookGreat: String
        var hiroRamen, hiroToldYou: String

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
            carolAnytime: "Anytime!",
            aliceNewPlace: "Have you tried that new tapas place downtown?",
            aliceNotYet: "Not yet, is it good?",
            aliceCroquettes: "The croquettes alone are worth it 😍",
            aliceLetsGo: "Then let's go on Saturday!",
            daniTickets: "Did you get the concert tickets?",
            emmaBirthday: "Happy birthday, Emma! 🎂",
            emmaThanks: "Thank you so much! 🥰",
            bookTitle: "Book club",
            bookSubject: "Next meeting: first Thursday of the month",
            bookFinished: "Has anyone finished this month's book yet?",
            bookAlmostThere: "Almost there, no spoilers please!",
            faridRun: "Up for a run tomorrow morning?",
            faridSevenThirty: "Sure, 7:30 works for me.",
            gracePhotos: "Here are the photos from the trip 📸",
            graceLookGreat: "They look great, thanks!",
            hiroRamen: "The ramen recipe came out perfect 🍜",
            hiroToldYou: "Told you! 😄")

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
            carolAnytime: "¡Cuando quieras!",
            aliceNewPlace: "¿Has probado el sitio nuevo de tapas del centro?",
            aliceNotYet: "Todavía no, ¿está bien?",
            aliceCroquettes: "Solo por las croquetas ya merece la pena 😍",
            aliceLetsGo: "¡Pues vamos el sábado!",
            daniTickets: "¿Has conseguido las entradas del concierto?",
            emmaBirthday: "¡Feliz cumpleaños, Emma! 🎂",
            emmaThanks: "¡Muchas gracias! 🥰",
            bookTitle: "Club de lectura",
            bookSubject: "Próxima reunión: el primer jueves del mes",
            bookFinished: "¿Alguien ha terminado ya el libro de este mes?",
            bookAlmostThere: "Casi, ¡sin spoilers, por favor!",
            faridRun: "¿Te apuntas a correr mañana por la mañana?",
            faridSevenThirty: "Vale, a las 7:30 me va bien.",
            gracePhotos: "Aquí están las fotos del viaje 📸",
            graceLookGreat: "¡Han quedado genial, gracias!",
            hiroRamen: "La receta del ramen salió perfecta 🍜",
            hiroToldYou: "¡Te lo dije! 😄")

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
        // Two days back, at least a day before the next message, so it always lands on a date of its own.
        try await say(alice, script.aliceNewPlace, from: "alice@mintzo.demo", ago: 2 * day + 300, encrypted: true)
        try await say(alice, script.aliceNotYet, ago: 2 * day + 295, encrypted: true)
        try await say(alice, script.aliceCroquettes, from: "alice@mintzo.demo", ago: 2 * day + 290, encrypted: true)
        try await say(alice, script.aliceLetsGo, ago: 2 * day + 285, encrypted: true)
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

        // More chats so the list looks lived in: one unread, a second group and a few older exchanges.
        let dani = try await store.conversation(accountId: accountId, jid: "dani@mintzo.demo", kind: .chat, title: "Dani Etxeberria")
        try await say(dani, script.daniTickets, from: "dani@mintzo.demo", ago: 50, unread: true)

        let bookJid = "bookclub@conference.mintzo.demo"
        let book = try await store.conversation(accountId: accountId, jid: bookJid, kind: .groupchat, title: script.bookTitle)
        try await store.setSubject(conversationId: book.id!, script.bookSubject)
        try await say(book, script.bookFinished, from: "\(bookJid)/Grace", nick: "Grace", ago: 210)
        try await say(book, script.bookAlmostThere, from: "\(bookJid)/Farid", nick: "Farid", ago: 200)

        let emma = try await store.conversation(accountId: accountId, jid: "emma@mintzo.demo", kind: .chat, title: "Emma Rossi")
        try await say(emma, script.emmaBirthday, ago: 300)
        try await say(emma, script.emmaThanks, from: "emma@mintzo.demo", ago: 290)

        let farid = try await store.conversation(accountId: accountId, jid: "farid@mintzo.demo", kind: .chat, title: "Farid Haddad")
        try await say(farid, script.faridRun, from: "farid@mintzo.demo", ago: day + 250)
        try await say(farid, script.faridSevenThirty, ago: day + 240)

        let grace = try await store.conversation(accountId: accountId, jid: "grace@mintzo.demo", kind: .chat, title: "Grace Okafor")
        try await say(grace, script.gracePhotos, from: "grace@mintzo.demo", ago: 6 * day)
        try await say(grace, script.graceLookGreat, ago: 6 * day - 10)

        let hiro = try await store.conversation(accountId: accountId, jid: "hiro@mintzo.demo", kind: .chat, title: "Hiro Tanaka")
        try await say(hiro, script.hiroRamen, from: "hiro@mintzo.demo", ago: 9 * day)
        try await say(hiro, script.hiroToldYou, ago: 9 * day - 10)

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
        try await call("farid@mintzo.demo", .incoming, .video, .completed, ago: day + 400, talk: 1930)
        try await call("grace@mintzo.demo", .outgoing, .audio, .unanswered, ago: 2 * day + 600)
        try await call("hiro@mintzo.demo", .incoming, .audio, .missed, ago: 3 * day + 300)
        try await call("emma@mintzo.demo", .outgoing, .video, .completed, ago: 4 * day + 120, talk: 305)

        return account
    }
}
