import Foundation

/// A count of files and the space they take.
public struct StorageTotals: Sendable, Equatable {
    public var count: Int
    public var bytes: Int64

    public static let zero = StorageTotals(count: 0, bytes: 0)

    public init(count: Int, bytes: Int64) {
        self.count = count
        self.bytes = bytes
    }

    mutating func add(_ bytes: Int64) {
        count += 1
        self.bytes += bytes
    }
}

/// A file of a message that is kept on this device, with what is needed to decide whether it can be freed.
public struct StoredFile: Sendable, Equatable, Identifiable {
    /// The id of the attachment.
    public var id: Int64
    public var messageId: Int64
    public var conversationId: Int64
    /// The name of the file, relative to the attachments directory.
    public var localPath: String
    public var kind: AttachmentKind
    /// What the file takes on disk.
    public var bytes: Int64
    /// When the message was sent, which is how old the file counts as.
    public var sentAt: Date
    public var isOutgoing: Bool
    /// The file is the only copy of something still to be sent, so it must stay.
    public var isProtected: Bool

    public init(
        id: Int64, messageId: Int64, conversationId: Int64, localPath: String, kind: AttachmentKind, bytes: Int64,
        sentAt: Date, isOutgoing: Bool, isProtected: Bool
    ) {
        self.id = id
        self.messageId = messageId
        self.conversationId = conversationId
        self.localPath = localPath
        self.kind = kind
        self.bytes = bytes
        self.sentAt = sentAt
        self.isOutgoing = isOutgoing
        self.isProtected = isProtected
    }
}

/// How old a message has to be for its files to be freed.
public enum FreeUpAge: String, CaseIterable, Sendable, Equatable {
    case anyAge
    case oneMonth
    case threeMonths
    case sixMonths
    case oneYear

    var months: Int? {
        switch self {
        case .anyAge: return nil
        case .oneMonth: return 1
        case .threeMonths: return 3
        case .sixMonths: return 6
        case .oneYear: return 12
        }
    }

    /// Files of messages sent before this moment are old enough; `nil` when any age counts.
    public func cutoff(now: Date, calendar: Calendar = Calendar(identifier: .gregorian)) -> Date? {
        guard let months else { return nil }
        return calendar.date(byAdding: .month, value: -months, to: now)
    }
}

/// What to free.
public struct FreeUpCriteria: Sendable, Equatable {
    public var kinds: Set<AttachmentKind>
    /// Only files of messages sent before this moment; `nil` for any age.
    public var olderThan: Date?
    /// Include the files the user sent. Off, only what was received is freed.
    public var includeOwn: Bool
    /// Only the files of this conversation; `nil` for all of them.
    public var conversationId: Int64?

    public init(
        kinds: Set<AttachmentKind> = Set(AttachmentKind.allCases), olderThan: Date? = nil, includeOwn: Bool = false,
        conversationId: Int64? = nil
    ) {
        self.kinds = kinds
        self.olderThan = olderThan
        self.includeOwn = includeOwn
        self.conversationId = conversationId
    }
}

/// What a conversation's files take.
public struct ConversationStorage: Sendable, Equatable, Identifiable {
    public var conversationId: Int64
    public var totals: StorageTotals

    public var id: Int64 { conversationId }
}

/// Decides which files can be freed and measures what they take. Pure, so it is tested without a device.
public enum StoragePlanner {
    /// The files `criteria` selects. A protected file is never selected, whatever the criteria say.
    public static func candidates(in files: [StoredFile], matching criteria: FreeUpCriteria) -> [StoredFile] {
        files.filter { file in
            guard !file.isProtected, criteria.kinds.contains(file.kind) else { return false }
            if file.isOutgoing, !criteria.includeOwn { return false }
            if let conversationId = criteria.conversationId, file.conversationId != conversationId { return false }
            if let cutoff = criteria.olderThan, file.sentAt >= cutoff { return false }
            return true
        }
    }

    public static func totals(of files: [StoredFile]) -> StorageTotals {
        var totals = StorageTotals.zero
        for file in files { totals.add(file.bytes) }
        return totals
    }

    public static func totalsByKind(of files: [StoredFile]) -> [AttachmentKind: StorageTotals] {
        var result: [AttachmentKind: StorageTotals] = [:]
        for file in files { result[file.kind, default: .zero].add(file.bytes) }
        return result
    }

    /// The conversations that have files, the one that takes most first.
    public static func totalsByConversation(of files: [StoredFile]) -> [ConversationStorage] {
        var result: [Int64: StorageTotals] = [:]
        for file in files { result[file.conversationId, default: .zero].add(file.bytes) }
        return result
            .map { ConversationStorage(conversationId: $0.key, totals: $0.value) }
            .sorted { ($0.totals.bytes, $1.conversationId) > ($1.totals.bytes, $0.conversationId) }
    }
}

/// Sizes of what the app keeps on disk besides message files.
public enum StorageSizes {
    /// What the files at `urls` take; a directory counts for everything in it. What does not exist counts for 0.
    public static func bytes(at urls: [URL], fileManager: FileManager = .default) -> Int64 {
        var total: Int64 = 0
        for url in urls {
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else { continue }
            if isDirectory.boolValue {
                guard
                    let walker = fileManager.enumerator(
                        at: url, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey])
                else { continue }
                for case let item as URL in walker { total += regularFileSize(item) }
            } else {
                total += regularFileSize(url)
            }
        }
        return total
    }

    /// The database file and the files SQLite keeps beside it.
    public static func databaseFiles(at url: URL) -> [URL] {
        [url, URL(fileURLWithPath: url.path + "-wal"), URL(fileURLWithPath: url.path + "-shm")]
    }

    private static func regularFileSize(_ url: URL) -> Int64 {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
            values.isRegularFile == true
        else { return 0 }
        return Int64(values.fileSize ?? 0)
    }
}
