import Foundation
import GRDB

/// What another app handed to the share extension, once the files have been copied into the attachments directory.
public struct SharedContent: Sendable, Equatable {
    public var files: [AttachmentDraft]
    public var texts: [String]
    public var links: [String]
    /// What the user typed in the share sheet; goes out as its own message after everything else.
    public var note: String?

    public init(files: [AttachmentDraft] = [], texts: [String] = [], links: [String] = [], note: String? = nil) {
        self.files = files
        self.texts = texts
        self.links = links
        self.note = note
    }
}

/// The messages a share turns into, in the order they are sent.
public struct PlannedShare: Sendable, Equatable {
    public enum Payload: Sendable, Equatable {
        case file(AttachmentDraft)
        case text(String)
    }

    public struct Message: Sendable, Equatable {
        public var payload: Payload
        /// Whether the extension sends it itself. When not, it waits in the queue for the app.
        public var sendsNow: Bool

        public init(payload: Payload, sendsNow: Bool) {
            self.payload = payload
            self.sendsNow = sendsNow
        }
    }

    public var messages: [Message]
    /// Files left out because more than `SharePlanner.maxFiles` were shared.
    public var omittedFiles: Int
    /// A text was left out for being longer than `SharePlanner.maxTextLength`.
    public var skippedLongText: Bool

    public var isEmpty: Bool { messages.isEmpty }
    public var sendsEverythingNow: Bool { messages.allSatisfy(\.sendsNow) }
    public var queuedCount: Int { messages.filter { !$0.sendsNow }.count }
}

/// Decides what a share sends and how. The extension has little memory and a short life, so only what fits is sent
/// there; the rest waits in the queue for the app. Order is kept: once one message waits, everything after it does.
public enum SharePlanner {
    public static let maxFiles = 10
    public static let maxTextLength = 20_000
    /// A plain file is uploaded straight from disk; an encrypted one is held in memory twice while it is sealed.
    public static let maxDirectPlainBytes: Int64 = 50 * 1024 * 1024
    public static let maxDirectEncryptedBytes: Int64 = 20 * 1024 * 1024
    /// What one share may upload from the extension in all, so that it is done in a reasonable time.
    public static let maxDirectTotalBytes: Int64 = 60 * 1024 * 1024

    public static func plan(_ content: SharedContent, encrypted: Bool) -> PlannedShare {
        var messages: [PlannedShare.Message] = []
        var allowsDirect = true
        var directBytes: Int64 = 0
        let perFileLimit = encrypted ? maxDirectEncryptedBytes : maxDirectPlainBytes

        for file in content.files.prefix(maxFiles) {
            var sendsNow = false
            // A file of unknown size is not trusted to fit.
            if allowsDirect, let size = file.byteSize, size <= perFileLimit, directBytes + size <= maxDirectTotalBytes {
                sendsNow = true
                directBytes += size
            } else {
                allowsDirect = false
            }
            messages.append(.init(payload: .file(file), sendsNow: sendsNow))
        }

        var skippedLongText = false
        for text in [body(texts: content.texts, links: content.links), clean(content.note)] {
            guard let text else { continue }
            if text.count > maxTextLength {
                skippedLongText = true
                continue
            }
            messages.append(.init(payload: .text(text), sendsNow: allowsDirect))
        }
        return PlannedShare(
            messages: messages, omittedFiles: max(0, content.files.count - maxFiles), skippedLongText: skippedLongText)
    }

    /// One text out of the texts and the links of a share: a page shared from a browser comes as a title and an
    /// address, and the address is often also part of the text.
    static func body(texts: [String], links: [String]) -> String? {
        var parts: [String] = []
        for part in texts.compactMap(clean) where !parts.contains(part) { parts.append(part) }
        for link in links.compactMap(clean) where !parts.contains(where: { $0.contains(link) }) { parts.append(link) }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    private static func clean(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

/// Reads the text of a share that arrived as bytes rather than as a string.
public enum SharedText {
    /// The text in `data`: UTF-16 or UTF-32 when it starts with their byte order mark, UTF-8 otherwise (a UTF-8 mark is
    /// dropped). `nil` when it is empty or not text.
    public static func decode(_ data: Data) -> String? {
        guard !data.isEmpty else { return nil }
        let bytes = [UInt8](data.prefix(4))
        let text: String?
        if bytes.starts(with: [0xFF, 0xFE, 0x00, 0x00]) || bytes.starts(with: [0x00, 0x00, 0xFE, 0xFF]) {
            text = String(data: data, encoding: .utf32)
        } else if bytes.starts(with: [0xFF, 0xFE]) || bytes.starts(with: [0xFE, 0xFF]) {
            text = String(data: data, encoding: .utf16)
        } else if bytes.starts(with: [0xEF, 0xBB, 0xBF]) {
            text = String(data: data.dropFirst(3), encoding: .utf8)
        } else {
            text = String(data: data, encoding: .utf8)
        }
        guard let text, !text.contains("\0") else { return nil }
        return text
    }
}

/// Somebody, or some group, a share can go to.
public struct ShareTarget: Sendable, Equatable, Identifiable {
    public var jid: String
    public var title: String
    /// Identifier of the picture in the avatars directory.
    public var avatarHash: String?
    /// The user's own account: notes to oneself, shared between devices.
    public var isSelf: Bool
    /// A person (`.chat`) or a group (`.groupchat`, the address of the room).
    public var kind: ConversationKind

    public var id: String { jid }
    public var isGroup: Bool { kind == .groupchat }

    public init(
        jid: String, title: String, avatarHash: String? = nil, isSelf: Bool = false, kind: ConversationKind = .chat
    ) {
        self.jid = jid
        self.title = title
        self.avatarHash = avatarHash
        self.isSelf = isSelf
        self.kind = kind
    }
}

/// How a share reaches its target.
public enum ShareRoute: Sendable, Equatable {
    /// Over the account's stream, to a person.
    case direct
    /// Join the room with the nickname the app uses there, send, and leave again.
    case joinRoom(nickname: String, password: String?)
    /// Nothing is sent from the extension: everything waits in the queue for the app.
    case queueOnly

    /// A room the app has no record of (or without a nickname) cannot be joined the way the app joins it, so what is
    /// shared to it waits for the app.
    public static func route(kind: ConversationKind, room: RoomRecord?) -> ShareRoute {
        switch kind {
        case .chat:
            return .direct
        case .groupchat:
            guard let room, !room.nickname.isEmpty else { return .queueOnly }
            return .joinRoom(nickname: room.nickname, password: room.password)
        }
    }
}

extension ChatStore {
    /// What the share sheet offers: the conversations of the chat list, one-to-one and groups together (pinned first,
    /// then the most recent), then the contacts the user has no conversation with yet, then oneself.
    public func shareTargets(accountId: Int64) async throws -> [ShareTarget] {
        try await database.writer.read { db in
            guard let account = try Account.fetchOne(db, key: accountId) else { return [] }
            let me = account.jid
            let contacts = try Contact.filter(Column("accountId") == accountId).fetchAll(db)
            var published = try PeerNameRecord.filter(Column("accountId") == accountId).fetchAll(db)
            if !published.contains(where: { $0.jid == me }),
                let name = account.displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty
            {
                published.append(PeerNameRecord(accountId: accountId, jid: me, name: name))
            }
            let directory = PeerDirectory(contacts: contacts, published: published)
            let avatars = Dictionary(
                try AvatarRecord.filter(Column("accountId") == accountId).fetchAll(db).map { ($0.jid, $0.hash) },
                uniquingKeysWith: { $1 })
            let conversations = try Conversation
                .filter(Column("accountId") == accountId)
                .order(Column("isPinned").desc, Column("lastActivityAt").desc)
                .fetchAll(db)

            func target(_ jid: String, fallbackTitle: String) -> ShareTarget {
                ShareTarget(jid: jid, title: directory.name(for: jid) ?? fallbackTitle, avatarHash: avatars[jid], isSelf: jid == me)
            }

            var targets = conversations.map { conversation in
                // A group is named by its own subject or name, never by what the roster calls a person.
                conversation.kind == .groupchat
                    ? ShareTarget(jid: conversation.jid, title: conversation.displayTitle, kind: .groupchat)
                    : target(conversation.jid, fallbackTitle: conversation.displayTitle)
            }
            var listed = Set(targets.map(\.jid))
            for contact in directory.resolving(contacts) where contact.isTrusted && !listed.contains(contact.jid) {
                targets.append(target(contact.jid, fallbackTitle: contact.displayName))
                listed.insert(contact.jid)
            }
            if !listed.contains(me) { targets.append(target(me, fallbackTitle: me)) }
            return targets
        }
    }
}
