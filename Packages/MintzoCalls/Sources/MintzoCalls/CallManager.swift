import AVFoundation
import CallKit
import Foundation
import MintzoCore
import MintzoXMPP
import Observation
import WebRTC

/// Runs the calls of one account: it listens for incoming calls, starts outgoing ones, keeps CallKit in step
/// (lock-screen UI, audio session, system mute) and writes every finished call to the call log. CallKit itself is
/// owned by `CallKitHost`, which forwards what the system asks for.
@MainActor
@Observable
public final class CallManager {
    public enum StartFailure: Error, Equatable {
        case busy
        case notConnected
        /// The contact has no device that can take this kind of call.
        case unsupported(CallMediaKind)
        case microphoneDenied
        case cameraDenied
        case failed
    }

    /// The call on screen, if any. Only one call at a time.
    public private(set) var current: CallSession?
    /// A call was missed (or arrived while offline); the app may raise a notification.
    @ObservationIgnored public var onMissedCall: ((CallRecord) -> Void)?
    /// A call ended because the connection or the media couldn't be established or broke.
    @ObservationIgnored public var onFailedCall: ((CallRecord) -> Void)?
    /// A call started (`true`) or the last one ended (`false`); the connection must stay up while it lasts.
    @ObservationIgnored public var onActivityChange: ((Bool) -> Void)?

    @ObservationIgnored private let accountId: Int64
    @ObservationIgnored private let signaling: CallSignaling
    @ObservationIgnored private let store: ChatStore
    @ObservationIgnored private let displayName: @MainActor (String) -> String
    @ObservationIgnored private let host = CallKitHost.shared
    private var provider: CXProvider { host.provider }

    public init(
        accountId: Int64, signaling: CallSignaling, store: ChatStore, displayName: @escaping @MainActor (String) -> String
    ) {
        self.accountId = accountId
        self.signaling = signaling
        self.store = store
        self.displayName = displayName
        host.attach(self)

        signaling.onIncomingCall = { [weak self] request in
            MainActor.assumeIsolated { self?.handleIncoming(request) }
        }
        signaling.onMissedCall = { [weak self] notice in
            MainActor.assumeIsolated { self?.handleMissed(notice) }
        }
    }

    public func support(for peer: String) -> CallPeerSupport {
        signaling.support(for: peer)
    }

    // MARK: Starting and answering

    /// Starts a call. Returns why it couldn't, or `nil` when it is under way.
    public func startCall(to peer: String, media: CallMediaKind) async -> StartFailure? {
        guard current == nil else { return .busy }
        guard await CallPermissions.requestMicrophone() else { return .microphoneDenied }
        if media == .video, !(await CallPermissions.requestCamera()) { return .cameraDenied }
        guard current == nil else { return .busy }

        let signal: CallSignalSession
        do {
            signal = try signaling.start(to: peer, media: media)
        } catch CallStartError.notConnected {
            return .notConnected
        } catch CallStartError.unsupported(let kind) {
            return .unsupported(kind)
        } catch {
            return .failed
        }

        let session = register(signal)
        let action = CXStartCallAction(call: session.id, handle: CXHandle(type: .generic, value: peer))
        action.isVideo = media == .video
        action.contactIdentifier = displayName(peer)
        if await request(action) != nil {
            session.finish(.failure, signal: .failedApplication)
            return .failed
        }
        session.knownToCallKit = true
        return nil
    }

    public func answer() {
        guard let session = current, session.phase == .ringing, session.direction == .incoming else { return }
        Task { [self] in
            if session.knownToCallKit, await request(CXAnswerCallAction(call: session.id)) == nil { return }
            CallKitHost.configureAudioSession(video: session.media == .video)
            session.answer()
        }
    }

    public func hangUp() {
        guard let session = current, session.phase != .ended else { return }
        Task { [self] in
            guard session.knownToCallKit else {
                session.hangUp()
                return
            }
            if await request(CXEndCallAction(call: session.id)) == nil { return }
            // CallKit refused (it no longer knows the call): end it ourselves and make sure its UI goes away.
            session.hangUp()
            provider.reportCall(with: session.id, endedAt: Date(), reason: .remoteEnded)
        }
    }

    public func setMuted(_ muted: Bool) {
        guard let session = current, session.phase != .ended else { return }
        Task { [self] in
            if session.knownToCallKit, await request(CXSetMutedCallAction(call: session.id, muted: muted)) == nil { return }
            session.setMuted(muted)
        }
    }

    public func setSpeaker(_ on: Bool) { current?.setSpeaker(on) }
    public func setCamera(_ on: Bool) { current?.setCamera(on) }
    public func switchCamera() { current?.switchCamera() }

    // MARK: Incoming

    private func handleIncoming(_ request: IncomingCallRequest) {
        let signal = request.session
        let media: CallMediaKind = request.media.contains(.video) ? .video : .audio
        // The system may be ringing for this call already, from the call push that woke the app.
        let pushed = host.claim(sid: signal.sid)
        guard current == nil else {
            signal.end(.busy)
            record(peer: signal.peer, sid: signal.sid, media: media, direction: .incoming, outcome: .missed, date: Date())
            if let pushed { provider.reportCall(with: pushed.id, endedAt: Date(), reason: .unanswered) }
            return
        }
        if AVAudioApplication.shared.recordPermission == .undetermined {
            // Ask now, while the app is open, so the answer isn't blocked by a prompt later.
            Task { _ = await CallPermissions.requestMicrophone() }
        }
        let session = register(signal, id: pushed?.id)
        let update = CXCallUpdate()
        update.remoteHandle = CXHandle(type: .generic, value: signal.peer)
        update.localizedCallerName = displayName(signal.peer)
        update.hasVideo = media == .video
        update.supportsHolding = false
        update.supportsGrouping = false
        update.supportsUngrouping = false
        update.supportsDTMF = false
        if let pushed {
            takeOver(session, pushed: pushed, update: update)
            return
        }
        // The notification extension must not ring again for a call that is ringing already.
        host.ledger?.record(signal.sid)
        provider.reportNewIncomingCall(with: session.id, update: update) { [weak self] error in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    guard error == nil else {
                        // Filtered by Do Not Disturb or similar: the user never saw it ring.
                        session.finish(.timeout, signal: .decline)
                        return
                    }
                    session.knownToCallKit = true
                    if let ending = session.ending { self.reportEnded(session, ending) }
                }
            }
        }
    }

    /// The call is already on the system's call screen, from the call push: the session carries on from there, with
    /// whatever the user did in the meantime.
    private func takeOver(_ session: CallSession, pushed: CallKitHost.PushedCall, update: CXCallUpdate) {
        session.knownToCallKit = true
        provider.reportCall(with: session.id, updated: update)
        if pushed.declined {
            session.hangUp()
        } else if pushed.answered {
            CallKitHost.configureAudioSession(video: session.media == .video)
            session.answer()
        }
    }

    /// Takes over the calls the system is ringing for from a call push, which this account has not seen arrive: the
    /// app was closed when they were proposed. Call it once the account is connected.
    public func adoptPushedCalls() {
        var refused: [UUID] = []
        for pushed in host.pendingCalls {
            let call = pushed.call
            if !signaling.adopt(sid: call.sid, account: call.account, caller: call.caller, media: call.media) {
                refused.append(pushed.id)
            }
        }
        guard !refused.isEmpty else { return }
        // A proposal that arrived live at the same moment is on its way here and takes its call over itself.
        Task { [host] in
            try? await Task.sleep(for: .seconds(1))
            for id in refused { host.endPending(id, reason: .unanswered) }
        }
    }

    /// Ends every call the system is ringing for that no session ever took over (the account could not connect).
    public func dropPushedCalls() {
        for pushed in host.pendingCalls {
            let call = pushed.call
            if !pushed.declined {
                record(
                    peer: call.peer, sid: call.sid, media: call.media, direction: .incoming,
                    outcome: pushed.answered ? .failed : .missed, date: call.sentAt)
            }
            host.endPending(pushed.id, reason: .failed)
        }
    }

    private func handleMissed(_ notice: MissedCallNotice) {
        record(
            peer: notice.peer, sid: notice.sid, media: notice.media, direction: .incoming, outcome: .missed,
            date: notice.date, endedAt: notice.date)
    }

    // MARK: Bookkeeping

    private func register(_ signal: CallSignalSession, id: UUID? = nil) -> CallSession {
        let session = CallSession(signal: signal, signaling: signaling, id: id ?? UUID())
        session.onEnded = { [weak self, weak session] ending in
            guard let self, let session else { return }
            self.ended(session, ending: ending)
        }
        session.onConnected = { [weak self, weak session] in
            guard let self, let session, session.direction == .outgoing, session.knownToCallKit else { return }
            self.provider.reportOutgoingCall(with: session.id, connectedAt: session.connectedAt)
        }
        current = session
        onActivityChange?(true)
        return session
    }

    private func ended(_ session: CallSession, ending: CallEnding) {
        let outcome = CallOutcome.resolve(direction: session.direction, answered: session.connectedAt != nil, ending: ending)
        record(
            peer: session.peer, sid: session.sid, media: session.media, direction: session.direction, outcome: outcome,
            date: session.startedAt, connectedAt: session.connectedAt)
        if session.knownToCallKit { reportEnded(session, ending) }
        if current === session {
            current = nil
            onActivityChange?(false)
        }
    }

    /// Tells CallKit about an end it didn't ask for. Ends it did ask for (the user's) are already known.
    private func reportEnded(_ session: CallSession, _ ending: CallEnding) {
        let reason: CXCallEndedReason
        switch ending {
        case .localHangup:
            return
        case .remoteHangup, .remoteDeclined:
            reason = .remoteEnded
        case .timeout:
            reason = .unanswered
        case .failure:
            reason = .failed
        case .answeredElsewhere:
            reason = .answeredElsewhere
        }
        provider.reportCall(with: session.id, endedAt: Date(), reason: reason)
    }

    private func record(
        peer: String, sid: String, media: CallMediaKind, direction: CallDirection, outcome: CallOutcome,
        date: Date, connectedAt: Date? = nil, endedAt: Date = Date()
    ) {
        let entry = CallRecord(
            accountId: accountId, sid: sid, peerJid: peer, direction: direction, media: media, outcome: outcome,
            startedAt: date, connectedAt: connectedAt, endedAt: endedAt)
        let store = store
        Task { try? await store.logCall(entry) }
        if outcome == .missed { onMissedCall?(entry) }
        if outcome == .failed { onFailedCall?(entry) }
    }

    private func request(_ action: CXAction) async -> Error? {
        await withCheckedContinuation { continuation in
            host.controller.request(CXTransaction(action: action)) { error in
                continuation.resume(returning: error)
            }
        }
    }

    /// What the system asked for through `CallKitHost`, for the calls of this account.
    func didReset() {
        guard let session = current else { return }
        session.knownToCallKit = false
        session.finish(.failure, signal: .failedApplication)
    }

    func perform(_ action: CXStartCallAction) {
        guard let session = current, session.id == action.callUUID else {
            action.fail()
            return
        }
        session.knownToCallKit = true
        CallKitHost.configureAudioSession(video: session.media == .video)
        action.fulfill()
        provider.reportOutgoingCall(with: session.id, startedConnectingAt: Date())
        session.startOutgoing()
    }

    func perform(_ action: CXAnswerCallAction) {
        guard let session = current, session.id == action.callUUID else {
            action.fail()
            return
        }
        CallKitHost.configureAudioSession(video: session.media == .video)
        session.answer()
        action.fulfill()
    }

    func perform(_ action: CXEndCallAction) {
        if let session = current, session.id == action.callUUID { session.hangUp() }
        action.fulfill()
    }

    func perform(_ action: CXSetMutedCallAction) {
        guard let session = current, session.id == action.callUUID else {
            action.fail()
            return
        }
        session.setMuted(action.isMuted)
        action.fulfill()
    }
}
