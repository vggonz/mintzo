import Foundation
import MintzoCore

/// A STUN or TURN server announced by the account's server (XEP-0215), ready to hand to WebRTC.
public struct CallIceServer: Sendable, Equatable {
    public var urls: [String]
    public var username: String?
    public var credential: String?

    public init(urls: [String], username: String? = nil, credential: String? = nil) {
        self.urls = urls
        self.username = username
        self.credential = credential
    }
}

/// What the devices of a contact are known to support, from the capabilities they announced (XEP-0115).
public struct CallPeerSupport: Sendable, Equatable {
    public var audio: Bool
    public var video: Bool
    /// Every capable device understands Jingle Message Initiation (XEP-0353), so one proposal reaches all of them.
    public var messageInitiation: Bool

    public static let none = CallPeerSupport(audio: false, video: false, messageInitiation: false)

    public init(audio: Bool, video: Bool, messageInitiation: Bool) {
        self.audio = audio
        self.video = video
        self.messageInitiation = messageInitiation
    }

    public func supports(_ media: CallMediaKind) -> Bool {
        switch media {
        case .audio: audio
        case .video: video
        }
    }
}

public enum CallStartError: Error, Sendable, Equatable {
    case notConnected
    /// The contact has no connected device that can take this kind of call.
    case unsupported(CallMediaKind)
}

/// Why a call is being ended locally; maps to a Jingle termination reason (XEP-0166 §7.4).
public enum CallSignalReason: Sendable, Equatable {
    case success
    case decline
    case busy
    case cancel
    case timeout
    case connectivityError
    case failedApplication
}

/// How the signaling of a call ended, from the point of view of the local user.
public enum CallSignalEnd: Sendable, Equatable {
    case hangup
    case declined
    /// The caller gave up before an answer.
    case retracted
    case timeout
    /// Another device of ours took the call.
    case answeredElsewhere
    /// Another device of ours declined the call.
    case declinedElsewhere
    case failed
}

/// What the other side did, in the order it happened.
public enum CallSignalEvent: Sendable, Equatable {
    /// Outgoing: the contact accepted the proposal, so the offer can be created and sent.
    case proceed
    case ringing
    /// An SDP offer or answer, already converted from Jingle.
    case remoteOffer(String)
    case remoteAnswer(String)
    case remoteCandidate(sdp: String, mid: String, index: Int)
    case remoteMuted(Bool)
    case ended(CallSignalEnd)
}

/// A call that arrived and is waiting to be answered or declined.
public struct IncomingCallRequest: Sendable {
    public let session: CallSignalSession
    public let media: [CallMediaKind]
}

/// A proposal that was no longer worth ringing for, for instance one that sat in offline storage.
public struct MissedCallNotice: Sendable, Equatable {
    public let sid: String
    public let peer: String
    public let media: CallMediaKind
    public let date: Date
}
