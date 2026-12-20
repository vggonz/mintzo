import AVFoundation
import MintzoXMPP
import WebRTC

/// Process-wide WebRTC state and the helpers around it.
enum CallMedia {
    static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        return RTCPeerConnectionFactory(
            encoderFactory: RTCDefaultVideoEncoderFactory(), decoderFactory: RTCDefaultVideoDecoderFactory())
    }()

    static func constraints() -> RTCMediaConstraints {
        RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
    }

    /// The settings Jingle clients interoperate with: muxed RTCP, UDP candidates only. A call we start bundles all
    /// media on one transport; one we answer follows whatever the caller's offer does.
    static func configuration(iceServers: [CallIceServer], bundlePolicy: RTCBundlePolicy) -> RTCConfiguration {
        let configuration = RTCConfiguration()
        configuration.sdpSemantics = .unifiedPlan
        configuration.bundlePolicy = bundlePolicy
        configuration.rtcpMuxPolicy = .require
        configuration.tcpCandidatePolicy = .disabled
        configuration.iceCandidatePoolSize = 5
        configuration.iceServers = iceServers.map {
            RTCIceServer(urlStrings: $0.urls, username: $0.username, credential: $0.credential)
        }
        return configuration
    }
}

/// What the other end of an `RTCPeerConnection` reports, moved onto the main queue.
final class PeerObserver: NSObject, RTCPeerConnectionDelegate {
    enum Event {
        case iceState(RTCIceConnectionState)
        case candidate(sdp: String, mid: String, index: Int)
        case remoteVideo(RTCVideoTrack)
        case remoteVideoGone
    }

    private let handler: @MainActor (Event) -> Void

    init(handler: @escaping @MainActor (Event) -> Void) {
        self.handler = handler
    }

    private func emit(_ event: Event) {
        DispatchQueue.main.async { [handler] in
            MainActor.assumeIsolated { handler(event) }
        }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}

    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}

    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}

    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        emit(.iceState(newState))
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}

    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        guard let mid = candidate.sdpMid else { return }
        emit(.candidate(sdp: candidate.sdp, mid: mid, index: Int(candidate.sdpMLineIndex)))
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}

    func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}

    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd rtpReceiver: RTCRtpReceiver, streams mediaStreams: [RTCMediaStream]) {
        if let track = rtpReceiver.track as? RTCVideoTrack { emit(.remoteVideo(track)) }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove rtpReceiver: RTCRtpReceiver) {
        if rtpReceiver.track is RTCVideoTrack { emit(.remoteVideoGone) }
    }
}

enum CallMediaError: Error {
    case noDescription
}

extension RTCPeerConnection {
    func makeOffer() async throws -> RTCSessionDescription {
        try await withCheckedThrowingContinuation { continuation in
            offer(for: CallMedia.constraints()) { description, error in
                if let description {
                    continuation.resume(returning: description)
                } else {
                    continuation.resume(throwing: error ?? CallMediaError.noDescription)
                }
            }
        }
    }

    func makeAnswer() async throws -> RTCSessionDescription {
        try await withCheckedThrowingContinuation { continuation in
            answer(for: CallMedia.constraints()) { description, error in
                if let description {
                    continuation.resume(returning: description)
                } else {
                    continuation.resume(throwing: error ?? CallMediaError.noDescription)
                }
            }
        }
    }

    func setLocal(_ description: RTCSessionDescription) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            setLocalDescription(description) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }

    func setRemote(_ description: RTCSessionDescription) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            setRemoteDescription(description) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }
}

extension RTCCameraVideoCapturer {
    /// The capture format closest to `width` × `height`, preferring the one the capturer can output without conversion.
    static func bestFormat(for device: AVCaptureDevice, width: Int32 = 1280, height: Int32 = 720, pixelFormat: FourCharCode) -> AVCaptureDevice.Format? {
        func rank(_ format: AVCaptureDevice.Format) -> Int {
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let distance = Int(abs(width - size.width)) + Int(abs(height - size.height))
            let converts = CMFormatDescriptionGetMediaSubType(format.formatDescription) == pixelFormat ? 0 : 1
            return distance * 2 + converts
        }
        return supportedFormats(for: device).min { rank($0) < rank($1) }
    }

    static func frameRate(for format: AVCaptureDevice.Format) -> Int {
        let best = format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 30
        return Int(min(best, 30))
    }
}

enum CallPermissions {
    static func requestMicrophone() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    static func requestCamera() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .video)
        default: return false
        }
    }
}
