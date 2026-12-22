import Foundation

/// Position of a message inside a run of consecutive messages from the same sender,
/// which drives bubble corner shapes and avatar/name display.
public enum ClusterPosition: Sendable, Equatable {
    case single
    case first
    case middle
    case last
}

public struct TimelineMessage: Sendable, Equatable, Identifiable {
    public let row: MessageRow
    public let position: ClusterPosition
    /// Group chats show the sender's name above the first bubble of an incoming run.
    public let showsSenderName: Bool

    public var id: Int64 { row.id }

    public init(row: MessageRow, position: ClusterPosition, showsSenderName: Bool) {
        self.row = row
        self.position = position
        self.showsSenderName = showsSenderName
    }
}

public enum TimelineEntry: Sendable, Equatable, Identifiable {
    case daySeparator(Date)
    case message(TimelineMessage)

    public var id: String {
        switch self {
        case .daySeparator(let day): return "day-\(Int64(day.timeIntervalSince1970))"
        case .message(let message): return "msg-\(message.id)"
        }
    }
}

/// Turns chronologically ordered message rows into UI entries: day separators and clustered runs.
public enum MessageTimeline {
    public static let defaultClusterGap: TimeInterval = 5 * 60

    public static func build(
        rows: [MessageRow], isGroup: Bool, calendar: Calendar = .current,
        clusterGap: TimeInterval = defaultClusterGap
    ) -> [TimelineEntry] {
        var entries: [TimelineEntry] = []
        var previousDay: Date?

        for (index, row) in rows.enumerated() {
            let day = calendar.startOfDay(for: row.message.sentAt)
            if day != previousDay {
                entries.append(.daySeparator(day))
                previousDay = day
            }

            let joinsPrevious = index > 0
                && sameRun(rows[index - 1].message, row.message, isGroup: isGroup, calendar: calendar, gap: clusterGap)
            let joinsNext = index + 1 < rows.count
                && sameRun(row.message, rows[index + 1].message, isGroup: isGroup, calendar: calendar, gap: clusterGap)

            let position: ClusterPosition
            switch (joinsPrevious, joinsNext) {
            case (false, false): position = .single
            case (false, true): position = .first
            case (true, true): position = .middle
            case (true, false): position = .last
            }

            let showsName = isGroup && row.message.direction == .incoming && !joinsPrevious
            entries.append(.message(TimelineMessage(row: row, position: position, showsSenderName: showsName)))
        }
        return entries
    }

    private static func sameRun(_ a: Message, _ b: Message, isGroup: Bool, calendar: Calendar, gap: TimeInterval) -> Bool {
        guard a.direction == b.direction, !a.isRetracted, !b.isRetracted else { return false }
        guard calendar.isDate(a.sentAt, inSameDayAs: b.sentAt), b.sentAt.timeIntervalSince(a.sentAt) <= gap else { return false }
        if isGroup && a.direction == .incoming {
            return senderIdentity(a) == senderIdentity(b)
        }
        return true
    }

    private static func senderIdentity(_ message: Message) -> String {
        message.senderNick ?? message.senderJid
    }
}

/// Where a chat with unread messages opens: on the oldest of them.
public enum FirstUnread {
    /// The most messages a chat loads to reach its first unread one.
    public static let maximumWindow = 1_000
    /// Loaded beyond the unread count, since messages we sent or took back in between do not count as unread.
    private static let margin = 20

    /// How many of the newest messages to load so that the first unread one is among them: at least `base`.
    public static func windowSize(unread: Int, base: Int) -> Int {
        guard unread > 0 else { return base }
        return max(base, min(maximumWindow, unread + margin))
    }

    /// The id of the timeline entry of the oldest unread message: counting back from the newest, the `unreadCount`-th
    /// incoming message that has not been taken back (the same approximation that taking a message back uses when it
    /// lowers the count). When fewer are loaded, the oldest incoming one is the closest the window gets. `nil` when
    /// nothing is unread or no incoming message is loaded.
    public static func entryId(in entries: [TimelineEntry], unreadCount: Int) -> String? {
        guard unreadCount > 0 else { return nil }
        var remaining = unreadCount
        var oldest: String?
        for entry in entries.reversed() {
            guard case .message(let item) = entry else { continue }
            let message = item.row.message
            guard message.direction == .incoming, !message.isRetracted else { continue }
            oldest = entry.id
            remaining -= 1
            if remaining == 0 { break }
        }
        return oldest
    }
}
