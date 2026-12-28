import Combine
import Foundation
import Martin
import MintzoCore
import Network
import Observation
import os
import Security

/// One XMPP account connection: owns the Martin client, keeps it alive (backoff, network changes,
/// app lifecycle) and publishes what the UI needs. Single-use: after `stop()` create a new session.
@MainActor
@Observable
public final class XMPPAccountSession {
    public struct AppInfo: Sendable {
        public var name: String
        public var version: String
        public var os: String

        public init(name: String, version: String, os: String) {
            self.name = name
            self.version = version
            self.os = os
        }
    }

    public struct LogEntry: Identifiable, Sendable {
        public let id = UUID()
        public let date: Date
        public let text: String
    }

    public let accountId: Int64
    public let jid: String

    public private(set) var status: ConnectionStatus = .offline
    public private(set) var lastFailure: ConnectionFailure?
    public private(set) var capabilities: ServerCapabilities = .empty
    /// Bare addresses of contacts that currently have at least one available resource.
    public private(set) var onlineJids: Set<String> = []
    /// What each online contact says about themselves (away, do not disturb, a status message).
    public private(set) var contactPresence: [String: ContactPresence] = [:]
    /// What we show to contacts; set it before connecting and it goes out with the first presence.
    public internal(set) var ownStatus = OwnStatus()
    /// Short connection history for troubleshooting (state changes only, never stanzas or credentials).
    public private(set) var log: [LogEntry] = []
    /// Told what became of the session the app leaves for the notification extension, so that it can be kept where a
    /// process the system ends cannot lose it.
    @ObservationIgnored public var onStreamStateEvent: ((String) -> Void)?

    /// Bare addresses of people who asked to see our presence and wait for an answer.
    public internal(set) var subscriptionRequests: [String] = []
    /// What the server blocks for us (XEP-0191): addresses, or whole domains. The last list is kept while offline.
    public private(set) var blockedJids: Set<String> = []
    /// Whether the server will wake this device through the app server when a message arrives (see `configurePush`).
    public internal(set) var pushStatus: PushStatus = .off

    let client: XMPPClient
    let store: MintzoCore.ChatStore
    let transport: ChatTransport
    /// Group chats (XEP-0045) and the bookmarks that keep them in step across devices.
    public let rooms: RoomService
    /// Voice and video call signaling (Jingle).
    public let calls: CallSignaling
    /// The pictures of contacts (XEP-0084) and ours.
    let avatars: AvatarService
    /// The names contacts publish for themselves, for the ones the roster doesn't name.
    let peerNames: PeerNameService
    /// `nil` only if the Signal library could not be set up; the app then has no end-to-end encryption.
    let omemo: OMEMOService?
    /// Our OMEMO keys are published, so contacts can encrypt to us.
    public private(set) var omemoReady = false
    private let endpoints: EndpointSelector
    /// The stream management of the session (XEP-0198), which can be handed to the notification extension while the app sleeps.
    private let streams: SharedStreamManagement
    private let streamStateStore: StreamResumptionStore?
    /// The lock that says who may use the session; while the app holds it the notification extension keeps away.
    private let streamLockURL: URL?
    @ObservationIgnored private var lastStreamPhase: StreamResumptionRecord.Phase?
    /// The generation of the record the app last left for the extension; another one means the extension used the session.
    @ObservationIgnored private var lastStreamGeneration = 0
    let presenceStore: DefaultPresenceStore
    private let policy: ReconnectPolicy
    private let logger = Logger(subsystem: "com.denibol.mintzo", category: "session")
    private let pathMonitor = NWPathMonitor()
    @ObservationIgnored private var cancellables = Set<AnyCancellable>()
    @ObservationIgnored private var pathIsSatisfied = true
    @ObservationIgnored private var attempt = 0
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var livenessTask: Task<Void, Never>?
    @ObservationIgnored private var signInContinuation: CheckedContinuation<ConnectionFailure?, Never>?
    @ObservationIgnored private var wantsConnection = false
    @ObservationIgnored private var reconnectEnabled = false
    @ObservationIgnored private var isSuspended = false
    @ObservationIgnored var isAppActive = true
    /// Whether presence tells contacts since when we have been away from the app (XEP-0319). Set by the app.
    @ObservationIgnored var sharesLastSeen = false
    /// When the app last stopped being used; `nil` while it is in use.
    @ObservationIgnored var idleSince: Date?
    @ObservationIgnored private var attemptStarted = Date()
    @ObservationIgnored private var attemptConnected = false
    // Push registration state (XMPPAccountSession+Push.swift).
    @ObservationIgnored var pushWanted: PushRegistration?
    @ObservationIgnored var pushRegistered: PushRegistration?
    /// The groups the server is asked not to push for, and the ones its confirmed registration holds.
    @ObservationIgnored var pushMutedWanted: [String] = []
    @ObservationIgnored var pushMutedRegistered: [String] = []
    @ObservationIgnored var pushFailure: String?
    @ObservationIgnored var pushBusy = false
    /// Changes whenever a stream begins or ends, so the answer to a request from an earlier stream is ignored.
    @ObservationIgnored var pushGeneration = 0

    public init(
        accountId: Int64, jid: String, password: String, store: MintzoCore.ChatStore, appInfo: AppInfo,
        attachments: AttachmentFiles, avatarFiles: AttachmentFiles, omemoLockURL: URL? = nil, outboxLockURL: URL? = nil,
        streamStateURL: URL? = nil, streamLockURL: URL? = nil, policy: ReconnectPolicy = ReconnectPolicy(),
        resource: String? = nil
    ) {
        self.accountId = accountId
        self.jid = jid
        self.policy = policy

        let client = XMPPClient()
        client.connectionConfiguration.userJid = BareJID(jid)
        client.connectionConfiguration.resource = resource
        client.connectionConfiguration.credentials = .password(password: password, authenticationName: nil, cache: nil)
        let selector = EndpointSelector()
        let domain = BareJID(jid).domain
        ConnectorSetup.configure(client, domain: domain, selector: selector)

        let modules = client.modulesManager
        modules.register(SecureAuthModule(isEncrypted: { [weak client] in client.map(ConnectorSetup.isEncrypted) ?? false }))
        modules.register(StreamFeaturesModule())
        let streams = SharedStreamManagement(role: .app)
        modules.register(streams)
        modules.register(SaslModule())
        modules.register(streams.binder)
        modules.register(SessionEstablishmentModule())
        modules.register(DiscoveryModule(identity: DiscoveryModule.Identity(category: "client", type: "phone", name: appInfo.name)))
        modules.register(SoftwareVersionModule(
            version: SoftwareVersionModule.SoftwareVersion(name: appInfo.name, version: appInfo.version, os: appInfo.os)))
        modules.register(RosterModule(rosterManager: RosterManagerBase(store: GRDBRosterStore(store: store, accountId: accountId))))
        modules.register(PingModule())
        modules.register(BlockingCommandModule())
        modules.register(ClientStateIndicationModule())
        let presenceStore = DefaultPresenceStore()
        modules.register(PresenceModule(store: presenceStore))
        let capabilitiesCache = DefaultCapabilitiesCache()
        modules.register(CapabilitiesModule(cache: capabilitiesCache, additionalFeatures: []))
        modules.register(ChatStateNotificationsModule())
        modules.register(MessageArchiveManagementModule())
        // OMEMO publishes and reads its keys through PEP, which needs the PubSub module registered first.
        modules.register(PubSubModule())
        modules.register(PushNotificationsModule())
        let avatarModule = PEPUserAvatarModule()
        modules.register(avatarModule)
        modules.register(MintzoMucModule(roomManager: RoomManagerBase(store: MintzoRoomStore())))
        modules.register(MintzoBookmarksModule())
        modules.register(HttpFileUploadModule())
        modules.register(MintzoTimeModule())
        let nickModule = MintzoNickModule()
        modules.register(nickModule)
        let vcardModule = MintzoVCardModule()
        modules.register(vcardModule)
        modules.register(MintzoRegistrationModule())
        modules.register(MintzoArchivePrefsModule())
        // Calls: the gate reads what Jingle hides, so it comes first; the features must be registered before connecting.
        let callGate = CallSignalGate()
        modules.register(callGate)
        let calls = CallSignaling()
        let jingle = JingleModule(sessionManager: calls)
        jingle.supportsMessageInitiation = true
        jingle.register(
            transport: Jingle.Transport.ICEUDPTransport.self,
            features: [Jingle.Transport.ICEUDPTransport.XMLNS, "urn:xmpp:jingle:apps:dtls:0"])
        jingle.register(
            description: Jingle.RTP.Description.self,
            features: ["urn:xmpp:jingle:apps:rtp:1", "urn:xmpp:jingle:apps:rtp:audio", "urn:xmpp:jingle:apps:rtp:video"])
        modules.register(jingle)
        modules.register(ExternalServiceDiscoveryModule())
        let directory = RoomDirectory(store: store, accountId: accountId)
        // With a lock file, decryption is ordered against the notification extension, which shares the keys.
        let omemo = OMEMOService(
            accountId: accountId, ownJid: OMEMOAddress.bare(jid), chat: store, directory: directory,
            processLock: omemoLockURL.map { ProcessLock(url: $0) })
        if let omemo { modules.register(omemo.module) }
        let me = MintzoCore.JID(jid) ?? MintzoCore.JID(local: nil, domain: domain)!
        let transport = ChatTransport(
            accountId: accountId, me: me, store: store, client: client, omemo: omemo,
            transfer: FileTransfer(client: client, files: attachments), outboxLock: outboxLockURL.map { ProcessLock(url: $0) })
        modules.register(transport.messageModule)
        let rooms = RoomService(
            accountId: accountId, ownJid: jid, store: store, client: client, transport: transport,
            bookmarks: client.module(MintzoBookmarksModule.IDENTIFIER), directory: directory)
        // Who may read an encrypted group message is the room's business; the transport asks when it sends one.
        transport.groupRecipients = { [weak rooms] room in
            guard let rooms else { throw OMEMOSendFailure.unavailable }
            return try await rooms.omemoRecipients(of: room)
        }
        transport.groupEncryptionGaps = { [weak rooms] room, gaps in rooms?.setEncryptionGaps(gaps, in: room) }
        transport.onArchivedCallSignal = { [weak calls] signal, from in
            calls?.archivedSignal(signal, from: from, account: BareJID(jid))
        }
        self.client = client
        self.store = store
        self.transport = transport
        self.rooms = rooms
        self.omemo = omemo
        self.calls = calls
        self.avatars = AvatarService(
            accountId: accountId, ownJid: jid, store: store, module: avatarModule, vcards: vcardModule, files: avatarFiles)
        self.peerNames = PeerNameService(
            accountId: accountId, ownJid: jid, store: store, nicks: nickModule, vcards: vcardModule)
        self.endpoints = selector
        self.streams = streams
        self.streamStateStore = streamStateURL.map { StreamResumptionStore(url: $0) }
        self.streamLockURL = streamLockURL
        self.presenceStore = presenceStore
        calls.attach(client: client, presence: presenceStore, capabilities: capabilitiesCache, gate: callGate)

        selector.onEvent = { [weak self] text in
            Task { @MainActor [weak self] in self?.record(text) }
        }
        streams.onEnabled = { [weak self] seconds in
            let text = seconds.map { "Stream management: the server keeps a lost session for \($0) s" }
                ?? "Stream management: the server announced no limit for a lost session"
            Task { @MainActor [weak self] in self?.recordStreamState(text) }
        }
        transport.log = { [weak self] text in self?.record(text) }
        rooms.log = { [weak self] text in self?.record(text) }
        calls.log = { [weak self] text in Task { @MainActor [weak self] in self?.record(text) } }
        omemo?.setLog { [weak self] text in Task { @MainActor [weak self] in self?.record(text) } }
        calls.mayRing = { [store] peer in
            (try? store.contactBlocking(accountId: accountId, jid: peer))?.isTrusted == true
        }
        avatars.log = { [weak self] text in self?.record(text) }
        rooms.onRoomPicture = { [weak avatars] room, hashes in avatars?.roomAdvertised(room, hashes: hashes) }
        rooms.onRoomGone = { [weak avatars] room in avatars?.roomGone(room) }
        transport.onRoomConfigurationChanged = { [weak rooms] room in rooms?.configurationChanged(room) }
        peerNames.log = { [weak self] text in self?.record(text) }
        observeClient()
    }

    // MARK: Lifecycle

    /// Connects once and reports the outcome without retrying, for the sign-in screen.
    /// Automatic reconnection is enabled only after a successful connection.
    public func signIn() async -> ConnectionFailure? {
        // A second call would overwrite the first continuation, which would then never resume.
        guard signInContinuation == nil else { return .other("The connection is busy") }
        wantsConnection = true
        reconnectEnabled = false
        isSuspended = false
        startPathMonitor()
        let failure: ConnectionFailure? = await withCheckedContinuation { continuation in
            signInContinuation = continuation
            if !beginConnect() { resolveSignIn(.other("The connection is busy")) }
        }
        reconnectEnabled = failure == nil
        return failure
    }

    /// Connects and keeps the connection alive, retrying with backoff.
    public func start() {
        guard !wantsConnection else { return }
        wantsConnection = true
        reconnectEnabled = true
        isSuspended = false
        startPathMonitor()
        beginConnect()
    }

    /// Closes the stream cleanly and stops all automatic activity.
    public func stop() async {
        wantsConnection = false
        reconnectEnabled = false
        retryTask?.cancel()
        livenessTask?.cancel()
        resolveSignIn(.other("Cancelled"))
        pathMonitor.cancel()
        rooms.stop()
        avatars.stop()
        peerNames.stop()
        await closeStream()
        // A clean close ends the session on the server, so there is nothing left to take up.
        clearStreamState()
        transport.stop()
        cancellables.removeAll()
        status = .offline
    }

    /// Ends the XMPP stream cleanly so contacts see us go offline; falls back to dropping TCP if the server doesn't answer.
    private func closeStream() async {
        let client = self.client
        Task { try? await client.disconnect(force: false) }
        let deadline = ContinuousClock.now + .seconds(3)
        while client.state != .disconnected(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        if client.state != .disconnected() {
            try? await client.disconnect(force: true)
        }
    }

    /// Reports whether the app is in the foreground (Client State Indication, XEP-0352). With last-seen sharing on, the
    /// moment it leaves the foreground also goes out in our presence once, as a fixed time.
    public func setAppActive(_ active: Bool) {
        let wasActive = isAppActive
        isAppActive = active
        if wasActive != active {
            idleSince = active ? nil : Date()
            if sharesLastSeen { publishPresence() }
        }
        guard status == .connected else { return }
        applyClientState()
        if active { verifyConnection() }
    }

    /// Drops the TCP connection but keeps the stream state so XEP-0198 can resume it later.
    public func suspend() async {
        guard wantsConnection, !isSuspended else { return }
        isSuspended = true
        retryTask?.cancel()
        livenessTask?.cancel()
        // Still waiting to take the session back: the record is the extension's now, and the app's own count is out of
        // date, so saving it would hide what the extension did.
        if lastStreamPhase == .suspended {
            if case .failed = status { return }
            status = .offline
            record("Suspended")
            return
        }
        // Whoever takes the session over cannot send again what the server has not acknowledged yet.
        let isSettled = await streams.flush(timeout: 2)
        guard isSuspended else { return }
        let held = streams.snapshot()
        let boundJid = client.boundJid?.description
        try? await client.disconnect(force: true)
        guard isSuspended else { return }
        // An acknowledgement may have gone out after the snapshot; the server would not take a lower count.
        saveStreamState(held, boundJid: boundJid, isSettled: isSettled)
        if case .failed = status { return }
        status = .offline
        record("Suspended")
    }

    public func resume() {
        guard wantsConnection, isSuspended else { return }
        isSuspended = false
        if case .failed(let failure) = status, failure.isPermanent { return }
        attempt = 0
        beginConnect()
    }

    /// Skips the current backoff delay and reconnects now.
    public func retryNow() {
        guard wantsConnection, !isSuspended else { return }
        attempt = 0
        beginConnect()
    }

    // MARK: Stream state for the notification extension

    /// While the app is connected, the extension has nothing to take up: the server holds the stream for the app.
    private func markStreamLive() {
        guard lastStreamPhase != .live else { return }
        writeLiveRecord()
    }

    private func writeLiveRecord() {
        guard let streamStateStore else { return }
        lastStreamPhase = .live
        // The count of times the extension held the session is the extension's to change, not the app's.
        let generation = streamStateStore.load()?.generation ?? 0
        streamStateStore.save(StreamResumptionRecord(phase: .live, updatedAt: Date(), generation: generation))
    }

    /// Leaves the stream the server holds for the app described to the extension, which may take it up while the app
    /// sleeps. Nothing is left when the server does not hold one, and the extension is told to keep away when the
    /// server did not confirm everything the app sent.
    private func saveStreamState(_ held: SharedStreamManagement.Held?, boundJid: String?, isSettled: Bool) {
        guard let streamStateStore else { return }
        guard let held, let boundJid else {
            recordStreamState(
                "Nothing left for the notification extension: "
                    + (held == nil ? "the server holds no session that can be resumed" : "the session has no address"))
            clearStreamState()
            return
        }
        guard isSettled else {
            recordStreamState("Nothing left for the notification extension: the server did not confirm what was sent")
            writeLiveRecord()
            return
        }
        lastStreamPhase = .suspended
        let generation = streamStateStore.load()?.generation ?? 0
        lastStreamGeneration = generation
        let handled = max(held.h, streams.handledCount)
        streamStateStore.save(
            StreamResumptionRecord(
                phase: .suspended, id: held.id, boundJid: boundJid, h: handled, maxSeconds: held.maxSeconds,
                updatedAt: Date(), generation: generation))
        recordStreamState("Session left for the notification extension (\(handled) stanzas handled)")
    }

    private func recordStreamState(_ text: String) {
        record(text)
        onStreamStateEvent?(text)
    }

    /// Takes the session back before the app connects, when it was left to the extension: the extension may have used
    /// it, and then what it acknowledged is more than the app's own count says. Call it holding the stream lock, so
    /// that the extension is not using the session, and it will not start to.
    private func claimStream() {
        guard let streamStateStore, lastStreamPhase == .suspended else { return }
        switch StreamTakeover.decide(found: streamStateStore.load(), leftGeneration: lastStreamGeneration) {
        case .keepOwn:
            break
        case .adopt(let left):
            streams.adopt(left)
            recordStreamState("Took the session back from the notification extension (\(left.h) stanzas handled)")
        case .signInAnew:
            streams.forgetSession()
            recordStreamState("The notification extension left nothing to resume; signing in anew")
        }
        // Before the lock goes, so that the extension that comes next finds the session taken.
        writeLiveRecord()
    }

    /// The lock is not free: the extension is using the session. It is asked to let go, and the connection starts when
    /// it has; if it does not in time, the session is given up and a new one signed in (the server ends the old one when
    /// the same resource signs in).
    private func connectAfterHandoff(_ lock: ProcessLock) {
        status = .connecting
        record("Waiting for the notification extension to let go of the session")
        retryTask = Task { [weak self] in
            var holds = false
            let deadline = Date().addingTimeInterval(Self.handoffTimeout)
            var nextRequest = Date.distantPast
            while !Task.isCancelled {
                holds = lock.tryAcquire()
                if holds || Date() >= deadline { break }
                // The extension that gets the lock next did not hear the first request.
                if Date() >= nextRequest {
                    StreamHandoffSignal.post()
                    nextRequest = Date().addingTimeInterval(0.5)
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard let self, !Task.isCancelled, self.wantsConnection, !self.isSuspended,
                self.client.state == .disconnected()
            else {
                lock.release()
                return
            }
            if holds {
                self.claimStream()
            } else {
                self.recordStreamState("The notification extension did not let go of the session; signing in anew")
                self.streams.forgetSession()
                self.writeLiveRecord()
            }
            lock.release()
            self.login()
        }
    }

    /// How long the app waits for the extension to let go of the session.
    private static let handoffTimeout: TimeInterval = 4

    private func clearStreamState() {
        lastStreamPhase = nil
        streamStateStore?.clear()
    }

    // MARK: Connection handling

    @discardableResult
    private func beginConnect() -> Bool {
        retryTask?.cancel()
        retryTask = nil
        guard client.state == .disconnected() else { return false }
        // A session left to the notification extension is taken back first, unless the extension is using it.
        if lastStreamPhase == .suspended, let streamLockURL {
            let lock = ProcessLock(url: streamLockURL)
            if lock.tryAcquire() {
                claimStream()
                lock.release()
            } else {
                StreamHandoffSignal.post()
                connectAfterHandoff(lock)
                return true
            }
        }
        login()
        return true
    }

    private func login() {
        markStreamLive()
        status = .connecting
        record("Connecting to \(BareJID(jid).domain)")
        attemptStarted = Date()
        attemptConnected = false
        client.login()
    }

    private func handle(_ state: XMPPClient.State) {
        switch state {
        case .connecting:
            status = .connecting
        case .connected(let resumed):
            didConnect(resumed: resumed)
        case .disconnecting:
            break
        case .disconnected(let reason):
            didDisconnect(reason: reason)
        }
    }

    private func didConnect(resumed: Bool) {
        attempt = 0
        attemptConnected = true
        endpoints.markWorking()
        lastFailure = nil
        retryTask?.cancel()
        status = .connected
        record(resumed ? "Connected (stream resumed)" : "Connected")
        resolveSignIn(nil)
        applyClientState()
        // A resumed stream keeps the presence the server holds, which may predate a change in the app's use.
        if resumed, sharesLastSeen { publishPresence() }
        transport.streamStarted(resumed: resumed)
        rooms.streamStarted(resumed: resumed)
        avatars.streamStarted()
        peerNames.streamStarted()
        pushStreamStarted(resumed: resumed)
    }

    private func didDisconnect(reason: XMPPClient.State.DisconnectionReason) {
        livenessTask?.cancel()
        pushStreamEnded()
        transport.streamEnded()
        rooms.streamEnded()
        avatars.streamEnded()
        peerNames.streamEnded()
        let failure = Self.failure(from: reason)
        let elapsed = String(format: "%.1f", Date().timeIntervalSince(attemptStarted))
        record("Disconnected: \(Self.describe(reason)) (\(elapsed) s after the attempt started)")

        if wantsConnection, !isSuspended, !attemptConnected, failure.isTransportFailure, endpoints.markCurrentFailed() {
            tryNextEndpoint()
            return
        }

        let wasSigningIn = signInContinuation != nil
        resolveSignIn(failure)

        guard wantsConnection, !isSuspended else {
            status = .offline
            return
        }
        lastFailure = failure
        if wasSigningIn || !reconnectEnabled || !policy.shouldRetry(after: failure) {
            status = .failed(failure)
            return
        }
        scheduleRetry()
    }

    /// The last address failed before any XMPP session existed: connect again right away to the next one,
    /// without backoff and without reporting a failure yet.
    private func tryNextEndpoint() {
        status = .connecting
        record("Trying the next server address")
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            // Martin publishes the new state before the client is ready for another login.
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self, self.wantsConnection, !self.isSuspended else { return }
            if !self.beginConnect() { self.connectionIsBusy() }
        }
    }

    private func connectionIsBusy() {
        guard signInContinuation != nil else { return scheduleRetry() }
        let failure = ConnectionFailure.other("The connection is busy")
        status = .failed(failure)
        resolveSignIn(failure)
    }

    private func scheduleRetry() {
        attempt += 1
        let delay = policy.delay(forAttempt: attempt)
        status = .waitingToRetry(attempt: attempt, delay: delay)
        record("Retrying in \(Int(delay.rounded())) s (attempt \(attempt))")
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.beginConnect()
        }
    }

    private func resolveSignIn(_ failure: ConnectionFailure?) {
        guard let continuation = signInContinuation else { return }
        signInContinuation = nil
        continuation.resume(returning: failure)
    }

    private func applyClientState() {
        _ = client.module(.csi).setState(isAppActive)
    }

    // MARK: Network and liveness

    private func startPathMonitor() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            onMain { self?.pathChanged(satisfied: satisfied) }
        }
        pathMonitor.start(queue: .main)
    }

    private func pathChanged(satisfied: Bool) {
        let regained = satisfied && !pathIsSatisfied
        pathIsSatisfied = satisfied
        guard satisfied, wantsConnection, !isSuspended else { return }
        switch status {
        case .waitingToRetry where regained:
            retryNow()
        case .failed(let failure) where regained && reconnectEnabled && !failure.isPermanent:
            retryNow()
        case .connected:
            verifyConnection()
        default:
            break
        }
    }

    /// After a network change or when returning to the foreground the socket may be dead without
    /// the client noticing; a ping that times out forces a reconnect (stream resumption applies).
    private func verifyConnection() {
        guard status == .connected else { return }
        livenessTask?.cancel()
        let domain = BareJID(jid).domain
        livenessTask = Task { [weak self] in
            guard let self else { return }
            let alive = await MinimalSession.ping(client: self.client, domain: domain, timeout: 6)
            guard !Task.isCancelled, !alive, self.status == .connected else { return }
            self.record("Connection check failed, reconnecting")
            try? await self.client.disconnect(force: true)
        }
    }

    /// The connection log as plain text, for sharing.
    public var logText: String {
        let lines = log.map { "\($0.date.formatted(.iso8601)) \($0.text)" }
        return (["Mintzo connection log for \(jid)"] + lines).joined(separator: "\n")
    }

    public func clearLog() {
        log.removeAll()
    }

    // MARK: Observation of Martin

    private func observeClient() {
        client.$state
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                onMain { self?.handle(state) }
            }
            .store(in: &cancellables)

        let disco = client.module(.disco)
        // Stream management and client state indication are advertised in the stream features, not in disco#info.
        let streamFeatures = client.module(.streamFeatures).$streamFeatures
        disco.$serverDiscoResult
            .combineLatest(disco.$accountDiscoResult, streamFeatures)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] server, account, stream in
                var features = server.features + account.features
                if stream.contains(.sm) { features.append("urn:xmpp:sm:3") }
                if stream.contains(.csi) { features.append("urn:xmpp:csi:0") }
                onMain {
                    self?.capabilities = ServerCapabilities(features: features)
                    self?.syncPush()
                }
            }
            .store(in: &cancellables)

        presenceStore.bestPresenceEvents
            .receive(on: DispatchQueue.main)
            .sink { [weak self] event in
                onMain { self?.applyPresence(event) }
            }
            .store(in: &cancellables)

        omemo?.module.$isReady
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] ready in
                onMain { self?.omemoReady = ready }
            }
            .store(in: &cancellables)

        // `nil` means the list is unknown (not asked for yet, or the stream is down): keep showing the last one.
        client.module(.blockingCommand).$blockedJids
            .compactMap { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] list in
                let blocked = Set(list.map { $0.description })
                onMain { self?.blockedJids = blocked }
            }
            .store(in: &cancellables)

        client.module(.presence).subscriptionPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] change in
                let jid = change.jid.bareJid.description
                onMain {
                    switch change.action {
                    case .subscribe: self?.receivedSubscriptionRequest(from: jid)
                    case .unsubscribed: self?.subscriptionRequests.removeAll { $0 == jid }
                    }
                }
            }
            .store(in: &cancellables)
    }

    private func applyPresence(_ event: BestPresenceEvent) {
        let contact = event.jid.stringValue
        guard contact != jid else { return }
        if let presence = event.presence {
            onlineJids.insert(contact)
            let idle = presence.findChild(name: "idle", xmlns: IdleTime.namespace)
            contactPresence[contact] = ContactPresence(
                availability: Availability(show: presence.show?.rawValue), status: presence.status,
                idleSince: IdleTime.parse(idle?.attribute("since")))
        } else {
            onlineJids.remove(contact)
            contactPresence[contact] = nil
        }
    }

    // MARK: Helpers

    func record(_ text: String) {
        logger.info("\(text, privacy: .private)")
        log.append(LogEntry(date: Date(), text: text))
        if log.count > 300 { log.removeFirst(log.count - 300) }
    }

    static func failure(from reason: XMPPClient.State.DisconnectionReason) -> ConnectionFailure {
        switch reason {
        case .none: return .connectionLost
        case .timeout: return .timeout
        case .sslCertError: return .certificateRejected
        case .xmlError(let message): return .streamError(message ?? "xml error")
        case .streamError(let element): return .streamError(streamErrorSummary(element))
        // Nothing was sent: another address (one that starts encrypted) may work.
        case .authenticationFailure(let error) where error is SecureAuthModule.Refused: return .connectionLost
        case .authenticationFailure: return .authenticationFailed
        case .noRouteToServer: return .serverNotFound
        }
    }

    /// The condition of a stream error plus the server's own explanation when it sent one (RFC 6120 `<text/>`), which
    /// is what tells a size limit from a session limit.
    private static func streamErrorSummary(_ error: Element) -> String {
        let condition = error.children.first { $0.name != "text" }?.name ?? "unknown"
        guard let text = error.findChild(name: "text")?.value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return condition }
        return "\(condition): \(text)"
    }

    private static func describe(_ reason: XMPPClient.State.DisconnectionReason) -> String {
        switch reason {
        case .none: return "connection closed"
        case .timeout: return "timeout"
        case .sslCertError(let trust):
            var error: CFError?
            _ = SecTrustEvaluateWithError(trust, &error)
            let detail = (error as Error?)?.localizedDescription ?? "unknown reason"
            return "TLS certificate rejected (\(detail))"
        case .xmlError(let message): return "XML error (\(message ?? "no details"))"
        case .streamError(let element): return "stream error (\(streamErrorSummary(element)))"
        case .authenticationFailure(let error as SecureAuthModule.Refused):
            return "refused to sign in: \(error.localizedDescription)"
        case .authenticationFailure(let error): return "authentication failed (\(error.localizedDescription))"
        case .noRouteToServer: return "no route to server"
        }
    }
}
