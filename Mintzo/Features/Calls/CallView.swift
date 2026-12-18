import MintzoCalls
import MintzoCore
import SwiftUI

/// The full-screen call: ringing, in progress and (briefly) ending.
struct CallView: View {
    let model: AppModel
    let manager: CallManager
    let session: CallSession

    private var name: String { model.displayName(for: session.peer) }
    private var hasRemoteVideo: Bool { session.remoteVideo != nil }
    private var isIncomingRinging: Bool { session.direction == .incoming && session.phase == .ringing }

    var body: some View {
        ZStack {
            background
            VStack(spacing: 0) {
                header
                Spacer(minLength: 0)
                controls
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 32)
        }
        .overlay(alignment: .topTrailing) { localPreview }
        .preferredColorScheme(.dark)
    }

    // MARK: Pieces

    @ViewBuilder private var background: some View {
        if hasRemoteVideo {
            ZStack {
                Color.black
                VideoView(track: session.remoteVideo)
                LinearGradient(
                    colors: [.black.opacity(0.55), .clear, .clear, .black.opacity(0.6)],
                    startPoint: .top, endPoint: .bottom)
            }
            .ignoresSafeArea()
        } else {
            LinearGradient(
                colors: [Color(red: 0.24, green: 0.12, blue: 0.45), Color(red: 0.07, green: 0.05, blue: 0.14)],
                startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        }
    }

    private var header: some View {
        VStack(spacing: 10) {
            if !hasRemoteVideo {
                AvatarView(name: name, seed: session.peer, size: 128)
                    .padding(.top, 40)
            }
            HStack(spacing: 6) {
                Text(verbatim: name)
                    .font(hasRemoteVideo ? .title3.weight(.semibold) : .largeTitle.weight(.semibold))
                    .lineLimit(1)
                if session.isRemoteMuted && session.phase == .connected {
                    Image(systemName: "mic.slash.fill")
                        .font(.footnote)
                        .accessibilityLabel(Text("Muted"))
                }
            }
            statusLabel
                .font(.title3)
                .foregroundStyle(.white.opacity(0.8))
                .monospacedDigit()
        }
        .foregroundStyle(.white)
        .multilineTextAlignment(.center)
    }

    @ViewBuilder private var statusLabel: some View {
        switch session.phase {
        case .ringing:
            if session.direction == .incoming {
                if session.media == .video {
                    Text("Incoming video call")
                } else {
                    Text("Incoming call")
                }
            } else if session.isRemoteRinging {
                Text("Ringing…")
            } else {
                Text("Calling…")
            }
        case .connecting:
            Text("Connecting…")
        case .connected:
            if let connectedAt = session.connectedAt {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(verbatim: CallRecord.formatDuration(context.date.timeIntervalSince(connectedAt)))
                }
            }
        case .reconnecting:
            Text("Reconnecting…")
        case .ended:
            Text("Call ended")
        }
    }

    @ViewBuilder private var localPreview: some View {
        if session.media == .video, session.isCameraOn, session.localVideo != nil {
            VideoView(track: session.localVideo, mirrored: session.isFrontCamera)
                .frame(width: 108, height: 152)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.35), lineWidth: 1))
                .shadow(radius: 6)
                .padding(.trailing, 16)
                .padding(.top, 8)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private var controls: some View {
        if isIncomingRinging {
            HStack(spacing: 72) {
                labeledButton("Decline", systemImage: "phone.down.fill", tint: .red) { manager.hangUp() }
                labeledButton(
                    "Answer", systemImage: session.media == .video ? "video.fill" : "phone.fill", tint: .green
                ) { manager.answer() }
            }
        } else {
            VStack(spacing: 28) {
                HStack(spacing: 12) {
                    roundButton(
                        session.isMuted ? "mic.slash.fill" : "mic.fill", isOn: session.isMuted,
                        label: session.isMuted ? "Unmute" : "Mute"
                    ) { manager.setMuted(!session.isMuted) }
                    if session.media == .video {
                        roundButton(
                            session.isCameraOn ? "video.fill" : "video.slash.fill", isOn: !session.isCameraOn,
                            label: session.isCameraOn ? "Turn camera off" : "Turn camera on"
                        ) { manager.setCamera(!session.isCameraOn) }
                        roundButton("camera.rotate.fill", isOn: false, label: "Switch camera") { manager.switchCamera() }
                            .disabled(!session.isCameraOn)
                    }
                    roundButton(
                        "speaker.wave.3.fill", isOn: session.isSpeakerOn,
                        label: session.isSpeakerOn ? "Speaker off" : "Speaker"
                    ) { manager.setSpeaker(!session.isSpeakerOn) }
                    RoutePickerView()
                        .frame(width: 28, height: 28)
                        .frame(width: 56, height: 56)
                        .background(.white.opacity(0.18), in: Circle())
                }
                labeledButton("End call", systemImage: "phone.down.fill", tint: .red) { manager.hangUp() }
            }
        }
    }

    // MARK: Buttons

    private func roundButton(
        _ systemImage: String, isOn: Bool, label: LocalizedStringKey, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(isOn ? Color.black : Color.white)
                .frame(width: 56, height: 56)
                .background(isOn ? Color.white : Color.white.opacity(0.18), in: Circle())
        }
        .accessibilityLabel(Text(label))
    }

    private func labeledButton(
        _ title: LocalizedStringKey, systemImage: String, tint: Color, action: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 8) {
            Button(action: action) {
                Image(systemName: systemImage)
                    .font(.title)
                    .foregroundStyle(.white)
                    .frame(width: 72, height: 72)
                    .background(tint, in: Circle())
            }
            .accessibilityLabel(Text(title))
            Text(title)
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.85))
                .accessibilityHidden(true)
        }
    }
}
