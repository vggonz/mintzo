import Foundation
import GRDB

public enum CallDirection: String, Codable, Sendable {
    case incoming
    case outgoing
}

public enum CallMediaKind: String, Codable, Sendable, CaseIterable {
    case audio
    case video
}

/// How a call ended, from the point of view of the local user.
public enum CallOutcome: String, Codable, Sendable {
    case completed
    /// An incoming call nobody answered here (the caller gave up, it timed out, or it arrived while offline).
    case missed
    case declined
    /// An outgoing call the user hung up before it was answered.
    case cancelled
    /// An outgoing call that was not answered.
    case unanswered
    case failed
    /// Another device of the same account took the call.
    case answeredElsewhere
}

/// Why a call stopped; the input of `CallOutcome.resolve`.
public enum CallEnding: Sendable, Equatable {
    case localHangup
    case remoteHangup
    case remoteDeclined
    case timeout
    case failure
    case answeredElsewhere
}

extension CallOutcome {
    /// Classifies a finished call. `answered` is true once media flowed or the call was accepted by both sides.
    public static func resolve(direction: CallDirection, answered: Bool, ending: CallEnding) -> CallOutcome {
        if answered { return ending == .failure ? .failed : .completed }
        switch (direction, ending) {
        case (_, .failure): return .failed
        case (_, .answeredElsewhere): return .answeredElsewhere
        case (.incoming, .localHangup): return .declined
        case (.incoming, _): return .missed
        case (.outgoing, .localHangup): return .cancelled
        case (.outgoing, .remoteDeclined): return .declined
        case (.outgoing, _): return .unanswered
        }
    }

    /// The user may want to call back or look at these.
    public var needsAttention: Bool { self == .missed || self == .failed }
}

/// One entry of the call log.
public struct CallRecord: Codable, Sendable, Equatable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "call_log"
    /// The same call can be reported twice (a stale proposal and its retraction); only the first entry stays.
    public static let persistenceConflictPolicy = PersistenceConflictPolicy(insert: .ignore, update: .replace)

    public var accountId: Int64
    public var sid: String
    public var peerJid: String
    public var direction: CallDirection
    public var media: CallMediaKind
    public var outcome: CallOutcome
    public var startedAt: Date
    /// When both sides were connected; nil if the call never was.
    public var connectedAt: Date?
    public var endedAt: Date

    public var id: String { "\(accountId)/\(sid)" }

    public init(
        accountId: Int64, sid: String, peerJid: String, direction: CallDirection, media: CallMediaKind,
        outcome: CallOutcome, startedAt: Date, connectedAt: Date? = nil, endedAt: Date
    ) {
        self.accountId = accountId
        self.sid = sid
        self.peerJid = peerJid
        self.direction = direction
        self.media = media
        self.outcome = outcome
        self.startedAt = startedAt
        self.connectedAt = connectedAt
        self.endedAt = endedAt
    }

    /// Talk time, for calls that were connected.
    public var duration: TimeInterval? {
        guard let connectedAt else { return nil }
        return max(0, endedAt.timeIntervalSince(connectedAt))
    }

    /// "2:05", or "1:02:03" for long calls.
    public static func formatDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        let (hours, minutes, secs) = (total / 3600, (total % 3600) / 60, total % 60)
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d:%02d", minutes, secs)
    }
}

extension ChatStore {
    // MARK: Call log

    public func logCall(_ call: CallRecord) async throws {
        try await database.writer.write { db in try call.insert(db) }
    }

    public func calls(accountId: Int64, limit: Int = 200) async throws -> [CallRecord] {
        try await database.writer.read { db in
            try CallRecord.filter(Column("accountId") == accountId).order(Column("endedAt").desc).limit(limit).fetchAll(db)
        }
    }

    public func callsStream(accountId: Int64, limit: Int = 200) -> AsyncThrowingStream<[CallRecord], Error> {
        let observation = ValueObservation.tracking { db in
            try CallRecord.filter(Column("accountId") == accountId).order(Column("endedAt").desc).limit(limit).fetchAll(db)
        }
        return Self.stream(observation, in: database.writer)
    }

    public func deleteCall(accountId: Int64, sid: String) async throws {
        _ = try await database.writer.write { db in
            try CallRecord.filter(Column("accountId") == accountId && Column("sid") == sid).deleteAll(db)
        }
    }

    public func clearCalls(accountId: Int64) async throws {
        _ = try await database.writer.write { db in
            try CallRecord.filter(Column("accountId") == accountId).deleteAll(db)
        }
    }
}
