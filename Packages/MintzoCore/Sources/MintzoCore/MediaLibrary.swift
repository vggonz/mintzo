import Foundation
import GRDB

/// A file that has just arrived on this device, with what decides whether it goes to the photo library by itself.
public struct LibrarySaveCandidate: Sendable, Equatable {
    public var attachment: Attachment
    /// The message came from somebody else: what we send is not saved, and what is picked from the library is
    /// already in it.
    public var isIncoming: Bool
    /// What the conversation chose, or `nil` to follow Settings.
    public var conversationChoice: Bool?

    public init(attachment: Attachment, isIncoming: Bool, conversationChoice: Bool?) {
        self.attachment = attachment
        self.isIncoming = isIncoming
        self.conversationChoice = conversationChoice
    }

    /// The library keeps photos and videos only; audio and other files stay in the chat.
    public var isSavable: Bool {
        attachment.kind == .image || attachment.kind == .video
    }

    /// Whether to save it now. A file saved before is not saved again, however many times it is fetched.
    public func isWanted(settingsOn: Bool) -> Bool {
        isIncoming && isSavable && attachment.localPath != nil && attachment.savedToLibraryAt == nil
            && (conversationChoice ?? settingsOn)
    }
}

extension ChatStore {
    /// The attachment as stored now, with the choice of its conversation; `nil` when it is not there any more.
    public func librarySaveCandidate(attachmentId: Int64) async throws -> LibrarySaveCandidate? {
        try await database.writer.read { db in
            guard let attachment = try Attachment.fetchOne(db, key: attachmentId),
                let message = try Message.fetchOne(db, key: attachment.messageId),
                let conversation = try Conversation.fetchOne(db, key: message.conversationId)
            else { return nil }
            return LibrarySaveCandidate(
                attachment: attachment, isIncoming: message.direction == .incoming,
                conversationChoice: conversation.savesMedia)
        }
    }

    public func markSavedToLibrary(attachmentId: Int64, at date: Date = Date()) async throws {
        try await database.writer.write { db in
            try db.execute(
                sql: "UPDATE attachment SET savedToLibraryAt = ? WHERE id = ?", arguments: [date, attachmentId])
        }
    }

    /// Chooses whether a conversation saves what it receives to the photo library; `nil` goes back to following
    /// Settings.
    public func setSavesMedia(conversationId: Int64, _ saves: Bool?) async throws {
        try await database.writer.write { db in
            try db.execute(
                sql: "UPDATE conversation SET savesMedia = ? WHERE id = ?", arguments: [saves, conversationId])
        }
    }
}
