import Foundation

/// A call message of Jingle Message Initiation (XEP-0353), reduced to plain data.
public struct CallSignal: Sendable, Equatable {
    public enum Action: Sendable, Equatable {
        case propose(media: [CallMediaKind])
        /// The caller gave up.
        case retract
        /// A device took the call. Also what a device tells the others of the same account.
        case proceed
        case accept
        case reject
    }

    /// The session id that ties the messages of one call together.
    public var sid: String
    public var action: Action

    public init(sid: String, action: Action) {
        self.sid = sid
        self.action = action
    }
}

/// A call that is ringing for the user while the app is closed, as the notification extension found it in the archive.
/// It travels to the app inside the call push, so it only holds what is needed to ring and to answer.
public struct PushCall: Sendable, Equatable {
    /// How long a proposal is worth ringing for. It is the same limit as for a proposal the app reads while running.
    public static let maxAge: TimeInterval = 75

    private enum Key {
        static let version = "mintzo.call"
        static let sid = "sid"
        static let peer = "peer"
        static let caller = "from"
        static let media = "media"
        static let sentAt = "sentAt"
        static let account = "account"
        static let name = "name"
    }

    public var sid: String
    /// Bare address of the caller.
    public var peer: String
    /// Full address the proposal came from; the answer goes back to it.
    public var caller: String
    public var media: CallMediaKind
    public var sentAt: Date
    /// Bare address of our own account.
    public var account: String
    /// What the call screen calls the caller; the app has not loaded its contacts yet when it rings.
    public var name: String?

    public init(
        sid: String, peer: String, caller: String, media: CallMediaKind, sentAt: Date, account: String, name: String? = nil
    ) {
        self.sid = sid
        self.peer = peer
        self.caller = caller
        self.media = media
        self.sentAt = sentAt
        self.account = account
        self.name = name
    }

    public init(proposal: CallProposalTracker.Proposal, account: String) {
        self.init(
            sid: proposal.sid, peer: proposal.peer, caller: proposal.caller, media: proposal.media,
            sentAt: proposal.sentAt, account: account)
    }

    /// The dictionary handed to the system for the call push; every key and value is a property-list type, as it
    /// must be to cross over to the app.
    public var payload: [String: Any] {
        var payload: [String: Any] = [
            Key.version: 1, Key.sid: sid, Key.peer: peer, Key.caller: caller, Key.media: media.rawValue,
            Key.sentAt: Int(sentAt.timeIntervalSince1970), Key.account: account,
        ]
        if let name, !name.isEmpty { payload[Key.name] = name }
        return payload
    }

    /// Reads what `payload` wrote. Anything else (a push of another kind, or a damaged one) gives `nil`.
    public init?(payload: [AnyHashable: Any]) {
        guard payload[Key.version] as? Int == 1,
            let sid = payload[Key.sid] as? String, !sid.isEmpty,
            let peer = payload[Key.peer] as? String, !peer.isEmpty,
            let caller = payload[Key.caller] as? String, !caller.isEmpty,
            let media = (payload[Key.media] as? String).flatMap(CallMediaKind.init(rawValue:)),
            let sentAt = payload[Key.sentAt] as? Int,
            let account = payload[Key.account] as? String, !account.isEmpty
        else { return nil }
        self.init(
            sid: sid, peer: peer, caller: caller, media: media, sentAt: Date(timeIntervalSince1970: TimeInterval(sentAt)),
            account: account, name: payload[Key.name] as? String)
    }

    /// Whether the call has been ringing for longer than it is worth.
    public func isStale(now: Date = Date()) -> Bool {
        now.timeIntervalSince(sentAt) > Self.maxAge
    }
}

/// Follows the call messages of an archive to tell which proposals are still open: one that nobody took back and that
/// none of our devices has answered. It only needs messages in the order they were archived.
public struct CallProposalTracker: Sendable {
    public struct Proposal: Sendable, Equatable {
        public var sid: String
        public var peer: String
        public var caller: String
        public var media: CallMediaKind
        public var sentAt: Date
    }

    private let me: String
    private var proposals: [String: Proposal] = [:]

    public init(me: JID) {
        self.me = me.bareString
    }

    /// - Parameters:
    ///   - from: who sent the message, as the archive kept it.
    ///   - at: when the archive stored it. Without it a proposal can't be judged, so it is not counted.
    public mutating func record(_ signal: CallSignal, from: JID?, at: Date?) {
        guard let from else { return }
        let fromMe = from.bareString == me
        switch signal.action {
        case .propose(let media):
            guard !fromMe, let at, !media.isEmpty else { return }
            proposals[signal.sid] = Proposal(
                sid: signal.sid, peer: from.bareString, caller: from.description,
                media: media.contains(.video) ? .video : .audio, sentAt: at)
        case .retract:
            // Only the caller can take a call back.
            if proposals[signal.sid]?.peer == from.bareString { proposals[signal.sid] = nil }
        case .proceed, .accept, .reject:
            // Our own devices tell each other who took the call or turned it down.
            if fromMe { proposals[signal.sid] = nil }
        }
    }

    /// The proposals still worth ringing for, the newest first.
    public func open(at now: Date = Date(), maxAge: TimeInterval = PushCall.maxAge) -> [Proposal] {
        proposals.values
            .filter { now.timeIntervalSince($0.sentAt) <= maxAge }
            .sorted { ($0.sentAt, $0.sid) > ($1.sentAt, $1.sid) }
    }
}

/// The calls the notification extension and the app have already dealt with, so a later push for the same call (the
/// archive still shows it open for a while) does not make the phone ring twice. It lives in a defaults suite both
/// processes can use.
public struct CallLedger {
    public static let defaultsKey = "mintzo.handledCalls"
    /// How long a call is remembered: longer than a proposal is worth ringing for.
    public static let retention: TimeInterval = 600
    private static let capacity = 32

    private let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    public func contains(_ sid: String, now: Date = Date()) -> Bool {
        guard let handledAt = entries()[sid] else { return false }
        return now.timeIntervalSince1970 - handledAt <= Self.retention
    }

    public func record(_ sid: String, now: Date = Date()) {
        let time = now.timeIntervalSince1970
        var kept = entries().filter { time - $0.value <= Self.retention }
        kept[sid] = time
        while kept.count > Self.capacity, let oldest = kept.min(by: { $0.value < $1.value }) {
            kept[oldest.key] = nil
        }
        defaults.set(kept, forKey: Self.defaultsKey)
    }

    private func entries() -> [String: Double] {
        defaults.dictionary(forKey: Self.defaultsKey) as? [String: Double] ?? [:]
    }
}
