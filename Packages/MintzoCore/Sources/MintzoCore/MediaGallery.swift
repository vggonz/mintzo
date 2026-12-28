import Foundation
import GRDB

/// A file shared in a chat, with when it was sent and by whom: one entry of the media and files screen.
public struct GalleryItem: Sendable, Equatable, Identifiable {
    public var attachment: Attachment
    public var sentAt: Date
    public var isOutgoing: Bool

    public var id: Int64 { attachment.id ?? 0 }

    public init(attachment: Attachment, sentAt: Date, isOutgoing: Bool) {
        self.attachment = attachment
        self.sentAt = sentAt
        self.isOutgoing = isOutgoing
    }
}

/// The two lists of the screen: pictures and videos in a grid, everything else (audio included) as rows.
public enum GalleryCategory: Sendable, CaseIterable {
    case media
    case files

    public func contains(_ kind: AttachmentKind) -> Bool {
        switch kind {
        case .image, .video: self == .media
        case .audio, .file: self == .files
        }
    }
}

/// The items of one calendar month, newest first.
public struct GalleryMonth: Sendable, Equatable, Identifiable {
    /// The first instant of the month.
    public var start: Date
    public var items: [GalleryItem]

    public var id: Date { start }
}

public enum MediaGallery {
    /// The items of `category`, newest first as they come, grouped by the month they were sent in.
    public static func months(
        of items: [GalleryItem], in category: GalleryCategory, calendar: Calendar = .current
    ) -> [GalleryMonth] {
        var months: [GalleryMonth] = []
        for item in items where category.contains(item.attachment.kind) {
            let start = calendar.dateInterval(of: .month, for: item.sentAt)?.start ?? calendar.startOfDay(for: item.sentAt)
            if months.last?.start == start {
                months[months.count - 1].items.append(item)
            } else {
                months.append(GalleryMonth(start: start, items: [item]))
            }
        }
        return months
    }
}

extension ChatStore {
    /// Every attachment of a chat, newest first. A message taken back has no attachments left, so none shows up.
    public func galleryItems(conversationId: Int64) async throws -> [GalleryItem] {
        try await database.writer.read { db in try Self.fetchGallery(db, conversationId: conversationId) }
    }

    /// The same list, again whenever it changes: a file arriving on the device or being removed from it counts.
    public func galleryStream(conversationId: Int64) -> AsyncThrowingStream<[GalleryItem], Error> {
        let observation = ValueObservation.tracking { db in
            try Self.fetchGallery(db, conversationId: conversationId)
        }
        return Self.stream(observation, in: database.writer)
    }

    static func fetchGallery(_ db: Database, conversationId: Int64) throws -> [GalleryItem] {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT attachment.*, message.sentAt AS gallerySentAt, message.direction AS galleryDirection
                FROM message JOIN attachment ON attachment.messageId = message.id
                WHERE message.conversationId = ?
                ORDER BY message.sentAt DESC, message.id DESC, attachment.id DESC
                """, arguments: [conversationId])
        var items: [GalleryItem] = []
        items.reserveCapacity(rows.count)
        for row in rows {
            let direction: MessageDirection = row["galleryDirection"]
            items.append(
                GalleryItem(
                    attachment: try Attachment(row: row), sentAt: row["gallerySentAt"],
                    isOutgoing: direction == .outgoing))
        }
        return items
    }
}
