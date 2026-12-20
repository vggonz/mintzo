import Combine
import Foundation
import Martin
import MintzoCore

/// Call signaling over Jingle (XEP-0166) with RTP (XEP-0167), ICE-UDP (XEP-0176) and DTLS-SRTP (XEP-0320),
/// started through Jingle Message Initiation (XEP-0353) when the contact's devices support it.
///
/// This is the only place where Martin's Jingle types appear. Everything it exposes is plain: SDP travels as
/// text and events arrive on the main queue in the order they happened, so the media engine in MintzoCalls
/// does not have to know about XMPP.
public final class CallSignaling: JingleSessionManager, @unchecked Sendable {
    private let lock = NSLock()
    private var sessions: [String: CallSignalSession] = [:]
    /// The last few sessions that ended, newest last.
    private var endedSids: [String] = []
    private weak var client: XMPPClient?
    private var presence: PresenceStore?
    private var capabilities: CapabilitiesCache?
    private var gate: CallSignalGate?

    /// Called on the main queue. Set it before the account connects.
    public var onIncomingCall: ((IncomingCallRequest) -> Void)?
    /// Called on the main queue for proposals that were already too old to ring for.
    public var onMissedCall: ((MissedCallNotice) -> Void)?
    /// Short, content-free trace for the connection log.
    var log: ((String) -> Void)?
    /// Whether the person with this bare address may ring the phone. Without it nobody may.
    var mayRing: ((String) -> Bool)?

    public init() {}

    private func allowsIncomingCall(from jid: Martin.JID) -> Bool {
        lock.lock()
        let policy = mayRing
        lock.unlock()
        guard policy?(jid.bareJid.description) == true else {
            log?("Call: ignored a call from someone who isn't a contact")
            return false
        }
        return true
    }

    func attach(client: XMPPClient, presence: PresenceStore, capabilities: CapabilitiesCache, gate: CallSignalGate) {
        lock.lock()
        self.client = client
        self.presence = presence
        self.capabilities = capabilities
        self.gate = gate
        lock.unlock()
    }

    // MARK: What a contact can do

    private struct Device {
        let jid: Martin.JID
        let priority: Int
        let audio: Bool
        let video: Bool
        let messageInitiation: Bool
    }

    private func devices(of peer: String) -> [Device] {
        lock.lock()
        let (client, presence, capabilities) = (self.client, self.presence, self.capabilities)
        lock.unlock()
        guard let client, let presence, let capabilities else { return [] }
        return presence.presences(for: BareJID(peer), context: client).compactMap { entry -> Device? in
            guard (entry.type ?? .available) == .available, let jid = entry.from,
                  let node = entry.capsNode, let features = capabilities.getFeatures(for: node) else { return nil }
            // The features a peer announces when it can take part in a call.
            let needed = [JingleModule.XMLNS, Jingle.Transport.ICEUDPTransport.XMLNS, "urn:xmpp:jingle:apps:dtls:0", "urn:xmpp:jingle:apps:rtp:1"]
            guard needed.allSatisfy(features.contains) else { return nil }
            let audio = features.contains("urn:xmpp:jingle:apps:rtp:audio")
            guard audio else { return nil }
            return Device(
                jid: jid, priority: entry.priority ?? 0, audio: audio,
                video: features.contains("urn:xmpp:jingle:apps:rtp:video"),
                messageInitiation: features.contains(JingleModule.MESSAGE_INITIATION_XMLNS))
        }
    }

    public func support(for peer: String) -> CallPeerSupport {
        let devices = devices(of: peer)
        guard !devices.isEmpty else { return .none }
        return CallPeerSupport(
            audio: true, video: devices.contains(where: \.video),
            messageInitiation: devices.allSatisfy(\.messageInitiation))
    }

    // MARK: Outgoing calls

    /// Opens an outgoing call. With Message Initiation the contact's devices are asked first and the offer is
    /// created once one of them accepts (`.proceed`); otherwise the offer goes straight to the best device.
    public func start(to peer: String, media: CallMediaKind) throws -> CallSignalSession {
        lock.lock()
        let client = self.client
        lock.unlock()
        guard let client, case .connected = client.state else { throw CallStartError.notConnected }

        let capable = devices(of: peer).filter { media == .audio || $0.video }
        guard let best = capable.max(by: { $0.priority < $1.priority }) else { throw CallStartError.unsupported(media) }

        let kinds: [CallMediaKind] = media == .video ? [.audio, .video] : [.audio]
        let sid = UUID().uuidString.lowercased()
        if capable.allSatisfy(\.messageInitiation) {
            let session = open(
                context: client, jid: Martin.JID(BareJID(peer)), sid: sid, role: .initiator, type: .message,
                direction: .outgoing, media: kinds)
            session.sendProposal(kinds)
            log?("Call: proposing a \(media.rawValue) call")
            return session
        }
        let session = open(
            context: client, jid: best.jid, sid: sid, role: .initiator, type: .iq, direction: .outgoing, media: kinds)
        session.post(.proceed)
        log?("Call: calling a device directly (no message initiation)")
        return session
    }

    /// STUN and TURN servers of the account's server (XEP-0215); empty if it offers none.
    public func iceServers() async -> [CallIceServer] {
        guard let module = externalServiceModule(), module.isAvailable else { return [] }
        let services = await Self.discover(with: module)
        return services.compactMap { service in
            guard let url = IceServerURL.make(
                type: service.type, host: service.host, port: service.port,
                transport: service.transport?.rawValue, hasUsername: service.username != nil) else { return nil }
            return CallIceServer(urls: [url], username: service.username, credential: service.password)
        }
    }

    private func externalServiceModule() -> ExternalServiceDiscoveryModule? {
        lock.lock()
        defer { lock.unlock() }
        return client?.modulesManager.moduleOrNil(.externalServiceDiscovery)
    }

    private static func discover(with module: ExternalServiceDiscoveryModule) async -> [ExternalServiceDiscoveryModule.Service] {
        // The first of the answer and the deadline wins. A task group would wait for Martin's own (longer) timeout.
        await withCheckedContinuation { continuation in
            let gate = OnceGate()
            let deadline = Task {
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                if gate.claim() { continuation.resume(returning: []) }
            }
            Task {
                let services = (try? await module.discover(from: nil, type: nil)) ?? []
                deadline.cancel()
                if gate.claim() { continuation.resume(returning: services) }
            }
        }
    }

    // MARK: Sessions

    private func open(
        context: Context, jid: Martin.JID, sid: String, role: Jingle.Content.Creator, type: JingleSessionInitiationType,
        direction: CallDirection, media: [CallMediaKind]
    ) -> CallSignalSession {
        let session = CallSignalSession(
            context: context, owner: self, jid: jid, sid: sid, role: role, type: type, direction: direction, media: media)
        lock.lock()
        sessions[sid] = session
        lock.unlock()
        return session
    }

    func remove(_ session: CallSignalSession) {
        lock.lock()
        if sessions[session.sid] === session {
            sessions[session.sid] = nil
            endedSids.append(session.sid)
            if endedSids.count > 32 { endedSids.removeFirst() }
        }
        lock.unlock()
    }

    /// A call that ended here must not come back to life when a late message for it arrives.
    private func hasEnded(sid: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return endedSids.contains(sid)
    }

    private func session(sid: String, peer: BareJID? = nil) -> CallSignalSession? {
        lock.lock()
        defer { lock.unlock() }
        guard let session = sessions[sid] else { return nil }
        if let peer, session.peer != peer.description { return nil }
        return session
    }

    private func markEnded(sid: String) {
        lock.lock()
        if !endedSids.contains(sid) {
            endedSids.append(sid)
            if endedSids.count > 32 { endedSids.removeFirst() }
        }
        lock.unlock()
    }

    // MARK: Calls learned from the archive

    /// Rings for a call whose proposal the app did not receive from the stream, because it was closed when it was
    /// sent: the notification extension found it in the archive and woke the app with the call push. Goes through the
    /// same checks as a proposal that arrives live. Returns `false` when the call can't be rung for (it already
    /// ended, a session for it exists, the caller is not a contact, or the account is not connected).
    @discardableResult
    public func adopt(sid: String, account: String, caller: String, media: CallMediaKind) -> Bool {
        lock.lock()
        let client = self.client
        lock.unlock()
        guard let client, case .connected = client.state, BareJID(account) == client.userBareJid else { return false }
        let jid = Martin.JID(caller)
        guard jid.bareJid != client.userBareJid, session(sid: sid) == nil, !hasEnded(sid: sid),
            allowsIncomingCall(from: jid)
        else { return false }
        let kinds: [CallMediaKind] = media == .video ? [.audio, .video] : [.audio]
        let session = open(
            context: client, jid: jid, sid: sid, role: .responder, type: .message, direction: .incoming, media: kinds)
        deliverIncoming(session, media: kinds)
        return true
    }

    /// A call message read from the account archive instead of the stream (the app was away when it was sent). It can
    /// end a call that is ringing, or make sure one that is about to be rung for is not, but it never starts one.
    func archivedSignal(_ signal: CallSignal, from: MintzoCore.JID, account: BareJID) {
        let sid = signal.sid
        let fromOwnAccount = from.bareString == account.description.lowercased()
        switch signal.action {
        case .propose:
            return
        case .retract:
            guard !fromOwnAccount else { return }
            if let session = session(sid: sid, peer: BareJID(from.bareString)) {
                session.finish(.retracted)
            } else if session(sid: sid) == nil {
                markEnded(sid: sid)
            }
        case .proceed, .accept, .reject:
            guard fromOwnAccount else { return }
            if let session = session(sid: sid) {
                guard session.direction == .incoming, !session.isAnswered else { return }
                session.finish(signal.action == .reject ? .declinedElsewhere : .answeredElsewhere)
            } else {
                markEnded(sid: sid)
            }
        }
    }

    /// The end of a session that the other side terminated, from its Jingle reason.
    func terminationEnd(sid: String) -> CallSignalEnd {
        lock.lock()
        let gate = self.gate
        lock.unlock()
        let text = gate?.terminationText(sid: sid)
        let reason = gate?.terminationReason(sid: sid)
        if let reason, !["success", "gone", "alternative-session", "cancel"].contains(reason) {
            log?("Call: the other side ended the session (\(Self.plain(reason))\(text.map { ": " + Self.plain($0) } ?? ""))")
        }
        switch reason {
        case nil, "success", "gone", "alternative-session": return .hangup
        case "decline", "busy": return .declined
        case "cancel": return .retracted
        case "expired", "timeout": return .timeout
        default: return .failed
        }
    }

    /// Text the other side wrote, reduced to something safe and short for the log.
    static func plain(_ text: String) -> String {
        String(String(text.prefix(120)).unicodeScalars.map { $0.value < 32 || $0.value == 127 ? " " : Character($0) })
    }

    private func mediaKinds(_ names: [String]) -> [CallMediaKind] {
        names.compactMap(CallMediaKind.init(rawValue:))
    }

    // MARK: JingleSessionManager

    public func messageInitiation(for context: Context, from jid: Martin.JID, action: Jingle.MessageInitiationAction) throws {
        let fromOwnAccount = jid.bareJid == context.userBareJid
        switch action {
        case .propose(let sid, let descriptions):
            guard !fromOwnAccount, session(sid: sid) == nil, !hasEnded(sid: sid) else { return }
            let kinds = mediaKinds(descriptions.map(\.media))
            guard !kinds.isEmpty, allowsIncomingCall(from: jid) else { return }
            if let sent = gate?.delayedProposalDate(sid: sid), Date().timeIntervalSince(sent) > CallSignalGate.staleAfter {
                log?("Call: an old call proposal was logged as missed")
                notifyMissed(MissedCallNotice(sid: sid, peer: jid.bareJid.description, media: kinds.contains(.video) ? .video : .audio, date: sent))
                return
            }
            let session = open(
                context: context, jid: jid, sid: sid, role: .responder, type: .message, direction: .incoming, media: kinds)
            deliverIncoming(session, media: kinds)
        case .retract(let sid):
            session(sid: sid, peer: jid.bareJid)?.finish(.retracted)
        case .accept(let sid):
            guard fromOwnAccount, let session = session(sid: sid), session.direction == .incoming, !session.isAnswered else { return }
            session.finish(.answeredElsewhere)
        case .reject(let sid):
            if fromOwnAccount {
                guard let session = session(sid: sid), session.direction == .incoming, !session.isAnswered else { return }
                session.finish(.declinedElsewhere)
            } else if let session = session(sid: sid, peer: jid.bareJid), session.direction == .outgoing, !session.isAnswered {
                session.finish(.declined)
            }
        case .proceed(let sid):
            guard let session = session(sid: sid, peer: jid.bareJid), session.direction == .outgoing else { return }
            session.proceeded(by: jid)
        }
    }

    public func sessionInitiated(for context: Context, with jid: Martin.JID, sid: String, contents: [Jingle.Content], bundle: [String]?) throws {
        guard contents.contains(where: { $0.description is Jingle.RTP.Description }) else {
            throw XMPPError.feature_not_implemented
        }
        if let existing = session(sid: sid, peer: jid.bareJid) {
            existing.jingle.initiated(contents: contents, bundle: bundle)
            return
        }
        guard jid.bareJid != context.userBareJid, session(sid: sid) == nil else { throw XMPPError.conflict() }
        // The call was already ended or declined here; this is the caller's initiation still on its way.
        guard !hasEnded(sid: sid) else { throw XMPPError.item_not_found }
        guard allowsIncomingCall(from: jid) else { throw XMPPError.not_allowed() }
        let kinds = mediaKinds(contents.compactMap { ($0.description as? Jingle.RTP.Description)?.media })
        let session = open(context: context, jid: jid, sid: sid, role: .responder, type: .iq, direction: .incoming, media: kinds)
        session.jingle.initiated(contents: contents, bundle: bundle)
        deliverIncoming(session, media: kinds)
    }

    public func sessionAccepted(for context: Context, with jid: Martin.JID, sid: String, contents: [Jingle.Content], bundle: [String]?) throws {
        guard let session = session(sid: sid, peer: jid.bareJid) else {
            log?("Call: an acceptance arrived for a call that isn't in progress")
            throw XMPPError.item_not_found
        }
        session.jingle.accepted(contents: contents, bundle: bundle)
    }

    public func sessionTerminated(for context: Context, with jid: Martin.JID, sid: String) throws {
        guard let session = session(sid: sid, peer: jid.bareJid) else { return }
        session.finish(terminationEnd(sid: sid))
    }

    public func transportInfo(for context: Context, with jid: Martin.JID, sid: String, contents: [Jingle.Content]) throws {
        guard let session = session(sid: sid, peer: jid.bareJid) else { throw XMPPError.item_not_found }
        session.receivedTransport(contents)
    }

    public func contentModified(for context: Context, with jid: Martin.JID, sid: String, action: Jingle.ContentAction, contents: [Jingle.Content], bundle: [String]?) throws {
        // Adding or removing media in the middle of a call is not supported; the call carries on unchanged.
        guard session(sid: sid, peer: jid.bareJid) != nil else { throw XMPPError.item_not_found }
        throw XMPPError.feature_not_implemented
    }

    public func sessionInfo(for context: Context, with jid: Martin.JID, sid: String, info: [Jingle.SessionInfo]) throws {
        guard let session = session(sid: sid, peer: jid.bareJid) else { throw XMPPError.item_not_found }
        session.receivedInfo(info)
    }

    // MARK: Delivery

    private func deliverIncoming(_ session: CallSignalSession, media: [CallMediaKind]) {
        log?("Call: incoming \(media.contains(.video) ? "video" : "voice") call")
        DispatchQueue.main.async { [weak self] in
            guard let handler = self?.onIncomingCall else {
                session.end(.busy)
                return
            }
            handler(IncomingCallRequest(session: session, media: media))
        }
    }

    private func notifyMissed(_ notice: MissedCallNotice) {
        DispatchQueue.main.async { [weak self] in self?.onMissedCall?(notice) }
    }
}

/// One call in flight, as the media engine sees it.
public final class CallSignalSession: @unchecked Sendable {
    public let sid: String
    /// Bare address of the other side.
    public let peer: String
    public let direction: CallDirection
    public let media: [CallMediaKind]

    let jingle: MintzoJingleSession
    private weak var owner: CallSignaling?
    private weak var context: Context?
    private let lock = NSLock()
    private var handler: ((CallSignalEvent) -> Void)?
    private var buffered: [CallSignalEvent] = []
    private var drainScheduled = false
    private var finished = false
    private var answered = false
    private var localSDP: SDP?
    private var remoteSDP: SDP?
    private var waitingCandidates: [(sdp: String, mid: String)] = []
    private var cancellables = Set<AnyCancellable>()
    private let webrtcSid = String(UInt64.random(in: 1...UInt64.max))

    init(
        context: Context, owner: CallSignaling, jid: Martin.JID, sid: String, role: Jingle.Content.Creator,
        type: JingleSessionInitiationType, direction: CallDirection, media: [CallMediaKind]
    ) {
        self.sid = sid
        self.peer = jid.bareJid.description
        self.direction = direction
        self.media = media
        self.owner = owner
        self.context = context
        self.jingle = MintzoJingleSession(context: context, jid: jid, sid: sid, role: role, initiationType: type)
        jingle.owner = self
    }

    /// Adds a line to the connection log. Keep it free of addresses, message content and SDP.
    public func note(_ text: String) {
        owner?.log?("Call: " + text)
    }

    // MARK: Events

    /// Events that arrived before the handler was set are delivered first, in order.
    public func setEventHandler(_ handler: @escaping (CallSignalEvent) -> Void) {
        lock.lock()
        self.handler = handler
        let pending = !buffered.isEmpty && !drainScheduled
        if pending { drainScheduled = true }
        lock.unlock()
        if pending { DispatchQueue.main.async { [self] in drain() } }
    }

    func post(_ event: CallSignalEvent) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        buffered.append(event)
        let schedule = handler != nil && !drainScheduled
        if schedule { drainScheduled = true }
        lock.unlock()
        if schedule { DispatchQueue.main.async { [self] in drain() } }
    }

    private func drain() {
        while true {
            lock.lock()
            guard let handler, !buffered.isEmpty else {
                drainScheduled = false
                lock.unlock()
                return
            }
            let event = buffered.removeFirst()
            lock.unlock()
            handler(event)
        }
    }

    /// The other side (or another device of ours) ended the call.
    func finish(_ end: CallSignalEnd) {
        guard report(end) else { return }
        jingle.terminated()
        owner?.remove(self)
    }

    /// Queues the end of the call exactly once; whatever comes after it is dropped.
    private func report(_ end: CallSignalEnd) -> Bool {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return false
        }
        finished = true
        buffered.append(.ended(end))
        let schedule = handler != nil && !drainScheduled
        if schedule { drainScheduled = true }
        lock.unlock()
        if schedule { DispatchQueue.main.async { [self] in drain() } }
        return true
    }

    var isAnswered: Bool {
        lock.lock()
        defer { lock.unlock() }
        return answered
    }

    // MARK: Sending

    func sendProposal(_ kinds: [CallMediaKind]) {
        let descriptions = kinds.map { Jingle.MessageInitiationAction.Description(xmlns: "urn:xmpp:jingle:apps:rtp:1", media: $0.rawValue) }
        sendInitiation(.propose(id: sid, descriptions: descriptions)) { [weak self] result in
            guard case .failure = result, let self else { return }
            jingle.terminated()
            fail()
        }
    }

    /// Sends a message of Jingle Message Initiation to the other side with a `<store/>` hint (XEP-0334), so that the
    /// server keeps it in the archive. A device whose app is closed finds out about the call from there.
    private func sendInitiation(
        _ action: Jingle.MessageInitiationAction, completion: ((Result<Void, XMPPError>) -> Void)? = nil
    ) {
        guard let context else {
            completion?(.failure(.remote_server_timeout))
            return
        }
        let message = Martin.Message()
        message.type = .chat
        message.to = Martin.JID(BareJID(peer))
        message.jingleMessageInitiationAction = action
        message.hints = [.store]
        context.writer.write(message, writeCompleted: completion)
    }

    /// Outgoing: sends the offer to the device that accepted.
    public func sendOffer(_ sdp: String) {
        guard let local = convert(sdp, what: "offer") else { return fail() }
        note("sending the offer: \(SDPSummary.describe(sdp))")
        noteSources(of: sdp, as: local, what: "offer")
        setLocal(local)
        watch(jingle.initiate(contents: local.contents, bundle: local.bundle), step: "the offer")
        flushCandidates()
    }

    /// Incoming: tells the caller (and our other devices) that this device takes the call.
    public func accept() {
        lock.lock()
        answered = true
        lock.unlock()
        jingle.accept()
    }

    public func sendAnswer(_ sdp: String) {
        guard let local = convert(sdp, what: "answer") else { return fail() }
        note("sending the answer: \(SDPSummary.describe(sdp))")
        noteSources(of: sdp, as: local, what: "answer")
        setLocal(local)
        watch(jingle.accept(contents: local.contents, bundle: local.bundle), step: "the answer")
        flushCandidates()
    }

    /// `sdp` is the ICE candidate as WebRTC produced it. Candidates wait until the offer or answer is out.
    public func sendCandidate(sdp: String, mid: String) {
        lock.lock()
        let ready = localSDP != nil
        if !ready { waitingCandidates.append((sdp, mid)) }
        lock.unlock()
        if ready { transmit(candidate: sdp, mid: mid) }
    }

    public func setMuted(_ muted: Bool) {
        lock.lock()
        let name = localSDP?.contents.first(where: { ($0.description as? Jingle.RTP.Description)?.media == "audio" })?.name
        lock.unlock()
        jingle.sessionInfo([muted ? .mute(contentName: name) : .unmute(contentName: name)])
    }

    /// Ends the call from this side. Nothing more is reported afterwards.
    public func end(_ reason: CallSignalReason) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        handler = nil
        buffered = []
        lock.unlock()
        owner?.remove(self)

        let neverAccepted = jingle.initiationType == .message && jingle.role == .initiator && jingle.state != .accepted
        if neverAccepted {
            // Withdraws the proposal; a session-terminate would reach a device that never saw a session.
            sendInitiation(.retract(id: sid))
            jingle.terminated()
        } else {
            jingle.terminate(reason: reason.jingleReason)
        }
    }

    // MARK: Receiving (called on Martin's queue)

    func proceeded(by jid: Martin.JID) {
        guard jingle.state != .accepted else { return }
        lock.lock()
        answered = true
        lock.unlock()
        jingle.accepted(by: jid)
    }

    func jingleInitiated(contents: [Jingle.Content], bundle: [String]?) {
        let sdp = SDP(contents: contents, bundle: bundle)
        setRemote(sdp)
        let text = sdp.toString(withSid: webrtcSid, localRole: jingle.role, direction: .incoming)
        note("received the offer: \(SDPSummary.describe(text))")
        note("offer sources: \(SDPSummary.describeSources(text))")
        post(.remoteOffer(text))
    }

    func jingleAccepted(contents: [Jingle.Content], bundle: [String]?) {
        let sdp = SDP(contents: contents, bundle: bundle)
        setRemote(sdp)
        let text = sdp.toString(withSid: webrtcSid, localRole: jingle.role, direction: .incoming)
        note("received the answer: \(SDPSummary.describe(text))")
        note("answer sources: \(SDPSummary.describeSources(text))")
        post(.remoteAnswer(text))
    }

    func receivedTransport(_ contents: [Jingle.Content]) {
        for content in contents {
            for case let transport as Jingle.Transport.ICEUDPTransport in content.transports {
                for candidate in transport.candidates {
                    post(.remoteCandidate(sdp: candidate.toSDP(), mid: content.name, index: mediaIndex(of: content.name)))
                }
            }
        }
    }

    func receivedInfo(_ info: [Jingle.SessionInfo]) {
        for item in info {
            switch item {
            case .mute: post(.remoteMuted(true))
            case .unmute: post(.remoteMuted(false))
            case .ringing: post(.ringing)
            default: break
            }
        }
    }

    // MARK: Helpers

    private func parse(_ sdp: String) -> SDP? {
        SDP.parse(sdpString: sdp, creatorProvider: jingle.contentCreator(of:), localRole: jingle.role)?.0
    }

    /// Converts WebRTC's SDP to Jingle. Martin drops a media section it can't express (one without ICE credentials,
    /// for instance), which would leave the two sides disagreeing about the sections, so that counts as a failure.
    /// Rejected sections are left out on purpose: Jingle has no way to say "no".
    private func convert(_ sdp: String, what: String) -> SDP? {
        guard let converted = parse(SDPBundleTransport.inheritingTransport(sdp)) else {
            note("couldn't convert the \(what) to Jingle")
            return nil
        }
        let expected = SDPSummary.activeMediaSections(in: sdp)
        guard converted.contents.count >= expected else {
            note("the \(what) lost media sections in conversion to Jingle (\(converted.contents.count) of \(expected))")
            return nil
        }
        return converted
    }

    private func setLocal(_ sdp: SDP) {
        lock.lock()
        localSDP = sdp
        lock.unlock()
    }

    /// Logs how the media is identified (SSRCs and their attribute names, never values) as WebRTC wrote it and as the
    /// Jingle we send describes it, which is what the other side rebuilds its SDP from.
    private func noteSources(of sdp: String, as jingleSDP: SDP, what: String) {
        let rebuilt = jingleSDP.toString(withSid: webrtcSid, localRole: jingle.role, direction: .outgoing)
        note("\(what) sources: \(SDPSummary.describeSources(sdp)) | in Jingle: \(SDPSummary.describeSources(rebuilt))")
    }

    private func setRemote(_ sdp: SDP) {
        lock.lock()
        remoteSDP = sdp
        lock.unlock()
    }

    private func mediaIndex(of name: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        let contents = remoteSDP?.contents ?? localSDP?.contents ?? []
        return contents.firstIndex(where: { $0.name == name }) ?? 0
    }

    private func flushCandidates() {
        lock.lock()
        let waiting = waitingCandidates
        waitingCandidates = []
        lock.unlock()
        for candidate in waiting { transmit(candidate: candidate.sdp, mid: candidate.mid) }
    }

    private func transmit(candidate: String, mid: String) {
        // Martin expects the "a=" prefix that WebRTC leaves out.
        let line = candidate.hasPrefix("a=") ? candidate : "a=" + candidate
        lock.lock()
        let content = localSDP?.contents.first(where: { $0.name == mid })
        lock.unlock()
        guard let content, let candidate = Jingle.Transport.ICEUDPTransport.Candidate(fromSDP: line),
              let transport = content.transports.compactMap({ $0 as? Jingle.Transport.ICEUDPTransport }).first else { return }
        _ = jingle.transportInfo(
            contentName: mid,
            transport: Jingle.Transport.ICEUDPTransport(pwd: transport.pwd, ufrag: transport.ufrag, candidates: [candidate]))
    }

    private func watch(_ future: Future<Void, XMPPError>, step: String) {
        future.sink(
            receiveCompletion: { [weak self] completion in
                guard case .failure(let error) = completion, let self else { return }
                note("the other side refused \(step) (\(error))")
                fail()
            },
            receiveValue: { _ in }
        ).store(in: &cancellables)
    }

    /// Something went wrong on our side: tell the other side and report the failure once.
    private func fail() {
        guard report(.failed) else { return }
        jingle.terminate(reason: .failedApplication)
        owner?.remove(self)
    }
}

extension CallSignalReason {
    var jingleReason: JingleSessionTerminateReason {
        switch self {
        case .success: .success
        case .decline: .decline
        case .busy: .busy
        case .cancel: .cancel
        case .timeout: .timeout
        case .connectivityError: .connectivityError
        case .failedApplication: .failedApplication
        }
    }
}

/// Martin's session object, with its notifications forwarded to the call it belongs to.
final class MintzoJingleSession: JingleSession {
    weak var owner: CallSignalSession?

    override func initiated(contents: [Jingle.Content], bundle: [String]?) {
        super.initiated(contents: contents, bundle: bundle)
        owner?.jingleInitiated(contents: contents, bundle: bundle)
    }

    override func accepted(by jid: Martin.JID) {
        super.accepted(by: jid)
        owner?.post(.proceed)
    }

    override func accepted(contents: [Jingle.Content], bundle: [String]?) {
        super.accepted(contents: contents, bundle: bundle)
        owner?.jingleAccepted(contents: contents, bundle: bundle)
    }

    override func sessionInfoReceived(info: [Jingle.SessionInfo]) {
        owner?.receivedInfo(info)
    }
}
