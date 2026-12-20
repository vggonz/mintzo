import AVFoundation
import Foundation
import MintzoCore
import MintzoXMPP
import Observation
import WebRTC

/// One call as the user sees it: its state, its controls and the media of the WebRTC connection behind it.
/// The signaling (Jingle) arrives through a `CallSignalSession`; this class turns it into SDP and ICE for WebRTC.
@MainActor
@Observable
public final class CallSession: Identifiable {
    public enum Phase: Equatable, Sendable {
        /// Incoming: waiting for the user. Outgoing: waiting for the other side to answer.
        case ringing
        case connecting
        case connected
        /// The media path broke; the call is dropped if it doesn't come back soon.
        case reconnecting
        case ended
    }

    /// Also the identifier CallKit uses.
    public nonisolated let id: UUID
    public let sid: String
    /// Bare address of the other side.
    public let peer: String
    public let direction: CallDirection
    public let media: CallMediaKind
    public let startedAt = Date()

    public private(set) var phase = Phase.ringing
    public private(set) var connectedAt: Date?
    /// Outgoing: the other side is ringing.
    public private(set) var isRemoteRinging = false
    public private(set) var isMuted = false
    public private(set) var isRemoteMuted = false
    public private(set) var isSpeakerOn = false
    public private(set) var isCameraOn = false
    public private(set) var isFrontCamera = true
    public private(set) var localVideo: RTCVideoTrack?
    public private(set) var remoteVideo: RTCVideoTrack?

    @ObservationIgnored var knownToCallKit = false
    @ObservationIgnored private(set) var ending: CallEnding?
    @ObservationIgnored var onConnected: (() -> Void)?
    @ObservationIgnored var onEnded: ((CallEnding) -> Void)?

    @ObservationIgnored private let signal: CallSignalSession
    @ObservationIgnored private let signaling: CallSignaling
    @ObservationIgnored private var connection: RTCPeerConnection?
    @ObservationIgnored private var observer: PeerObserver?
    @ObservationIgnored private var audioTrack: RTCAudioTrack?
    @ObservationIgnored private var videoSource: RTCVideoSource?
    @ObservationIgnored private var capturer: RTCCameraVideoCapturer?
    @ObservationIgnored private var routeObserver: NSObjectProtocol?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var proceeded = false
    @ObservationIgnored private var offering = false
    @ObservationIgnored private var locallyAnswered = false
    @ObservationIgnored private var answering = false
    @ObservationIgnored private var remoteOffer: String?
    @ObservationIgnored private var remoteDescriptionSet = false
    @ObservationIgnored private var pendingCandidates: [RTCIceCandidate] = []

    /// `id` is the call's identifier for CallKit; a call the system already rings for from a push has one.
    init(signal: CallSignalSession, signaling: CallSignaling, id: UUID = UUID()) {
        self.id = id
        self.signal = signal
        self.signaling = signaling
        sid = signal.sid
        peer = signal.peer
        direction = signal.direction
        media = signal.media.contains(.video) ? .video : .audio
        arm(seconds: Self.ringTimeout(for: signal.direction))
        signal.setEventHandler { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }
    }

    private static func ringTimeout(for direction: CallDirection) -> Double {
        direction == .outgoing ? 60 : 45
    }

    // MARK: Controls

    /// Outgoing: builds the media; the offer goes out once the other side accepts.
    func startOutgoing() {
        Task { [self] in
            guard await prepare(sendVideo: media == .video) else {
                finish(.failure, signal: .failedApplication)
                return
            }
            offerIfReady()
        }
    }

    /// Incoming: the user picked up.
    func answer() {
        guard direction == .incoming, phase == .ringing, !locallyAnswered else { return }
        locallyAnswered = true
        setPhase(.connecting)
        Task { [self] in
            guard await prepare(sendVideo: media == .video) else {
                finish(.failure, signal: .failedApplication)
                return
            }
            signal.accept()
            answerIfReady()
        }
    }

    /// The user ends the call (or declines it while it rings).
    func hangUp() {
        let reason: CallSignalReason
        if direction == .incoming && !locallyAnswered {
            reason = .decline
        } else if connectedAt == nil {
            reason = .cancel
        } else {
            reason = .success
        }
        finish(.localHangup, signal: reason)
    }

    func setMuted(_ muted: Bool) {
        guard muted != isMuted else { return }
        isMuted = muted
        audioTrack?.isEnabled = !muted
        if connectedAt != nil { signal.setMuted(muted) }
    }

    func setSpeaker(_ on: Bool) {
        try? AVAudioSession.sharedInstance().overrideOutputAudioPort(on ? .speaker : .none)
        isSpeakerOn = on
    }

    func setCamera(_ on: Bool) {
        guard localVideo != nil, on != isCameraOn else { return }
        isCameraOn = on
        localVideo?.isEnabled = on
        if on { startCapture() } else { stopCapture() }
    }

    func switchCamera() {
        guard isCameraOn else { return }
        isFrontCamera.toggle()
        startCapture()
    }

    // MARK: Signaling events

    private func handle(_ event: CallSignalEvent) {
        guard phase != .ended else { return }
        switch event {
        case .proceed:
            proceeded = true
            signal.note("the contact accepted")
            offerIfReady()
        case .ringing:
            isRemoteRinging = true
        case .remoteOffer(let sdp):
            remoteOffer = sdp
            answerIfReady()
        case .remoteAnswer(let sdp):
            applyAnswer(sdp)
        case .remoteCandidate(let sdp, let mid, let index):
            addRemoteCandidate(RTCIceCandidate(sdp: sdp, sdpMLineIndex: Int32(index), sdpMid: mid))
        case .remoteMuted(let muted):
            isRemoteMuted = muted
        case .ended(let end):
            finish(Self.ending(for: end), signal: nil)
        }
    }

    private static func ending(for end: CallSignalEnd) -> CallEnding {
        switch end {
        case .hangup, .retracted: .remoteHangup
        case .declined: .remoteDeclined
        case .timeout: .timeout
        case .answeredElsewhere, .declinedElsewhere: .answeredElsewhere
        case .failed: .failure
        }
    }

    private func offerIfReady() {
        guard direction == .outgoing, proceeded, !offering, let connection else { return }
        offering = true
        Task { [self] in
            do {
                let offer = try await connection.makeOffer()
                // Without RTX a video section has one SSRC: peers that go by SSRC rather than msid when they rebuild
                // the SDP from Jingle count two tracks in one section otherwise and refuse the offer.
                var outgoing = offer
                let plain = SDPOffer.withoutRetransmission(offer.sdp)
                if plain != offer.sdp {
                    let stripped = RTCSessionDescription(type: .offer, sdp: plain)
                    do {
                        try await connection.setLocal(stripped)
                        outgoing = stripped
                    } catch {
                        signal.note("couldn't drop retransmission streams from the offer: \(Self.describe(error))")
                    }
                }
                if outgoing === offer { try await connection.setLocal(offer) }
                guard phase != .ended else { return }
                signal.sendOffer(outgoing.sdp)
            } catch {
                signal.note("couldn't create the offer: \(Self.describe(error))")
                finish(.failure, signal: .failedApplication)
            }
        }
    }

    private func answerIfReady() {
        guard direction == .incoming, locallyAnswered, !answering, let connection, let sdp = remoteOffer else { return }
        answering = true
        Task { [self] in
            do {
                try await connection.setRemote(RTCSessionDescription(type: .offer, sdp: sdp))
                remoteDescriptionIsSet()
                let answer = try await connection.makeAnswer()
                try await connection.setLocal(answer)
                guard phase != .ended else { return }
                signal.sendAnswer(answer.sdp)
            } catch {
                signal.note("couldn't create the answer: \(Self.describe(error))")
                finish(.failure, signal: .failedApplication)
            }
        }
    }

    private func applyAnswer(_ sdp: String) {
        guard direction == .outgoing, let connection else { return }
        setPhase(.connecting)
        Task { [self] in
            do {
                try await connection.setRemote(RTCSessionDescription(type: .answer, sdp: sdp))
                remoteDescriptionIsSet()
            } catch {
                signal.note("the answer was rejected by the media engine: \(Self.describe(error))")
                finish(.failure, signal: .failedApplication)
            }
        }
    }

    /// Candidates can arrive before the description they belong to; they wait until it is set.
    private func addRemoteCandidate(_ candidate: RTCIceCandidate) {
        guard remoteDescriptionSet, let connection else {
            pendingCandidates.append(candidate)
            return
        }
        connection.add(candidate) { _ in }
    }

    private func remoteDescriptionIsSet() {
        remoteDescriptionSet = true
        let waiting = pendingCandidates
        pendingCandidates = []
        for candidate in waiting { addRemoteCandidate(candidate) }
    }

    // MARK: WebRTC

    /// Creates the connection and the local tracks. `false` if the call can't be carried out on this device.
    private func prepare(sendVideo: Bool) async -> Bool {
        guard await CallPermissions.requestMicrophone() else {
            signal.note("the microphone isn't allowed")
            return false
        }
        var video = sendVideo
        if video { video = await CallPermissions.requestCamera() }
        // A video call that can't send video is still a call: the other side is seen, we are not.
        if sendVideo && !video && direction == .outgoing {
            signal.note("the camera isn't allowed")
            return false
        }
        let servers = await signaling.iceServers()
        guard phase != .ended else { return false }

        let observer = PeerObserver { [weak self] in self?.handle(peer: $0) }
        let factory = CallMedia.factory
        // An offer bundles all media on one transport, as every Jingle client expects; an answer takes what the
        // offer does, so it tolerates a caller that doesn't bundle.
        let configuration = CallMedia.configuration(
            iceServers: servers, bundlePolicy: direction == .outgoing ? .maxBundle : .maxCompat)
        guard let connection = factory.peerConnection(
            with: configuration, constraints: CallMedia.constraints(), delegate: observer)
        else {
            signal.note("couldn't create the media connection")
            return false
        }
        self.observer = observer
        self.connection = connection

        let audio = factory.audioTrack(withTrackId: "audio-" + UUID().uuidString)
        audio.isEnabled = !isMuted
        connection.add(audio, streamIds: ["mintzo"])
        audioTrack = audio

        if video {
            let source = factory.videoSource()
            let track = factory.videoTrack(with: source, trackId: "video-" + UUID().uuidString)
            connection.add(track, streamIds: ["mintzo"])
            videoSource = source
            capturer = RTCCameraVideoCapturer(delegate: source)
            localVideo = track
            isCameraOn = true
            startCapture()
        }
        observeAudioRoute()
        return true
    }

    private func startCapture() {
        guard let capturer else { return }
        let position: AVCaptureDevice.Position = isFrontCamera ? .front : .back
        let devices = RTCCameraVideoCapturer.captureDevices()
        guard let device = devices.first(where: { $0.position == position }) ?? devices.first,
              let format = RTCCameraVideoCapturer.bestFormat(for: device, pixelFormat: capturer.preferredOutputPixelFormat())
        else { return }
        capturer.startCapture(with: device, format: format, fps: RTCCameraVideoCapturer.frameRate(for: format)) { _ in }
    }

    private func stopCapture() {
        guard let capturer else { return }
        // The capturer must outlive the asynchronous stop.
        capturer.stopCapture { withExtendedLifetime(capturer) {} }
    }

    private func handle(peer event: PeerObserver.Event) {
        guard phase != .ended else { return }
        switch event {
        case .iceState(let state):
            signal.note("connection state: \(Self.name(of: state))")
            iceStateChanged(state)
        case .candidate(let sdp, let mid, _):
            signal.sendCandidate(sdp: sdp, mid: mid)
        case .remoteVideo(let track):
            remoteVideo = track
        case .remoteVideoGone:
            remoteVideo = nil
        }
    }

    private func iceStateChanged(_ state: RTCIceConnectionState) {
        switch state {
        case .connected, .completed:
            let first = connectedAt == nil
            if first { connectedAt = Date() }
            setPhase(.connected)
            if first {
                if media == .video { preferLoudspeaker() }
                onConnected?()
            }
        case .disconnected:
            if phase == .connected { setPhase(.reconnecting) }
        case .failed:
            finish(.failure, signal: .connectivityError)
        default:
            break
        }
    }

    private static func name(of state: RTCIceConnectionState) -> String {
        switch state {
        case .new: "new"
        case .checking: "checking"
        case .connected: "connected"
        case .completed: "completed"
        case .failed: "failed"
        case .disconnected: "disconnected"
        case .closed: "closed"
        case .count: "count"
        @unknown default: "unknown"
        }
    }

    /// The text of an error from the media engine, which says what it didn't like.
    private static func describe(_ error: Error) -> String {
        String(error.localizedDescription.prefix(300))
    }

    /// Video calls are held at arm's length: use the speaker unless headphones or a car are connected.
    private func preferLoudspeaker() {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        if outputs.allSatisfy({ $0.portType == .builtInReceiver }) { setSpeaker(true) }
    }

    private func observeAudioRoute() {
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
                self?.isSpeakerOn = outputs.contains { $0.portType == .builtInSpeaker }
            }
        }
    }

    // MARK: Phases and timers

    private func setPhase(_ new: Phase) {
        guard phase != .ended, phase != new else { return }
        phase = new
        switch new {
        case .ringing: arm(seconds: Self.ringTimeout(for: direction))
        case .connecting: arm(seconds: 30)
        case .reconnecting: arm(seconds: 15)
        case .connected, .ended: disarm()
        }
    }

    private func arm(seconds: Double) {
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.timerFired()
        }
    }

    private func disarm() {
        timer?.cancel()
        timer = nil
    }

    private func timerFired() {
        switch phase {
        case .ringing:
            finish(.timeout, signal: direction == .outgoing ? .cancel : .timeout)
        case .connecting, .reconnecting:
            signal.note("the media connection didn't come up in time")
            finish(.failure, signal: .connectivityError)
        case .connected, .ended:
            break
        }
    }

    // MARK: End

    /// Ends the call once. `signal` is the reason to send to the other side; `nil` when it is the one that ended it.
    func finish(_ ending: CallEnding, signal reason: CallSignalReason?) {
        guard phase != .ended else { return }
        if ending == .failure { signal.note("the call failed (\(phase))") }
        phase = .ended
        self.ending = ending
        disarm()
        if let reason { signal.end(reason) }
        tearDown()
        onEnded?(ending)
    }

    private func tearDown() {
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
        routeObserver = nil
        stopCapture()
        capturer = nil
        connection?.close()
        connection = nil
        observer = nil
        audioTrack = nil
        videoSource = nil
        localVideo = nil
        remoteVideo = nil
        pendingCandidates = []
        isCameraOn = false
    }
}
