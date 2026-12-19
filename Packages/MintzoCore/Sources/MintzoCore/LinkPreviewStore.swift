import Foundation
import GRDB

/// What was learned about a linked page, kept so a message is not fetched again every time it is shown. A failed
/// attempt is kept too, so a dead link is not retried on every scroll.
public struct LinkPreviewRecord: Codable, Sendable, Equatable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "link_preview"

    public var url: String
    public var title: String?
    public var summary: String?
    public var siteName: String?
    /// The page's picture, already reduced (see `LinkPreviewPolicy.storedImageMaxBytes`).
    public var imageData: Data?
    public var fetchedAt: Date
    public var failed: Bool

    public init(
        url: String, title: String? = nil, summary: String? = nil, siteName: String? = nil, imageData: Data? = nil,
        fetchedAt: Date = Date(), failed: Bool = false
    ) {
        self.url = url
        self.title = title
        self.summary = summary
        self.siteName = siteName
        self.imageData = imageData
        self.fetchedAt = fetchedAt
        self.failed = failed
    }

    /// The record of a page that could not be read or had nothing to show.
    public static func failure(url: URL, at date: Date = Date()) -> LinkPreviewRecord {
        LinkPreviewRecord(url: url.absoluteString, fetchedAt: date, failed: true)
    }
}

public enum LinkPreviewCache {
    /// How long what was learned about a page is used before asking again.
    public static let timeToLive: TimeInterval = 30 * 24 * 3600
    /// How long before a page that failed is tried again.
    public static let failureRetry: TimeInterval = 24 * 3600
    public static let maxEntries = 300

    /// What the cache says about a link.
    public enum Lookup: Sendable, Equatable {
        /// Never fetched, or old enough to fetch again.
        case missing
        /// Fetched recently and there is nothing to show.
        case failed
        case ready(LinkPreviewRecord)
    }

    public static func lookup(_ record: LinkPreviewRecord?, now: Date) -> Lookup {
        guard let record else { return .missing }
        let age = now.timeIntervalSince(record.fetchedAt)
        if record.failed { return age >= 0 && age < failureRetry ? .failed : .missing }
        return age >= 0 && age < timeToLive ? .ready(record) : .missing
    }
}

extension ChatStore {
    public func cachedLinkPreview(url: URL, now: Date = Date()) async throws -> LinkPreviewCache.Lookup {
        let key = url.absoluteString
        let record = try await database.writer.read { db in try LinkPreviewRecord.fetchOne(db, key: key) }
        return LinkPreviewCache.lookup(record, now: now)
    }

    /// Keeps a preview (a failed one included) and drops the oldest entries beyond `LinkPreviewCache.maxEntries`.
    public func saveLinkPreview(_ record: LinkPreviewRecord) async throws {
        var record = record
        if let image = record.imageData, image.count > LinkPreviewPolicy.storedImageMaxBytes { record.imageData = nil }
        try await database.writer.write { [record] db in
            try record.save(db)
            try db.execute(
                sql: """
                    DELETE FROM link_preview WHERE url NOT IN
                        (SELECT url FROM link_preview ORDER BY fetchedAt DESC, url LIMIT ?)
                    """,
                arguments: [LinkPreviewCache.maxEntries])
        }
    }

    public func clearLinkPreviews() async throws {
        try await database.writer.write { db in _ = try LinkPreviewRecord.deleteAll(db) }
    }
}
