import SwiftUI

struct ComposerView: View {
    @Binding var text: String
    var isEnabled = true
    /// Present when the chat can send voice messages: the microphone takes the place of Send while the field is empty.
    var recorder: VoiceRecorder?
    let onAttach: () -> Void
    let onSend: () -> Void
    var onRecord: () -> Void = {}
    var onSendRecording: () -> Void = {}
    var onCancelRecording: () -> Void = {}

    private var canSend: Bool { isEnabled && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var showsMicrophone: Bool { recorder != nil && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        Group {
            if let recorder, recorder.isRecording {
                recordingBar(recorder)
            } else {
                fieldBar
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.bar)
        .opacity(isEnabled ? 1 : 0.5)
        .allowsHitTesting(isEnabled)
    }

    private var fieldBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            Button(action: onAttach) {
                Image(systemName: "plus")
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 36, height: 36)
                    .background(Color(uiColor: .tertiarySystemFill), in: Circle())
            }
            .accessibilityLabel(Text("Attach"))

            TextField("Message", text: $text, axis: .vertical)
                .lineLimit(1...5)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20))

            if showsMicrophone {
                Button(action: onRecord) {
                    Image(systemName: "mic.circle.fill")
                        .font(.system(size: 36))
                        .symbolRenderingMode(.hierarchical)
                }
                .accessibilityLabel(Text("Record a voice message"))
            } else {
                Button(action: onSend) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 36))
                        .symbolRenderingMode(.hierarchical)
                }
                .disabled(!canSend)
                .accessibilityLabel(Text("Send"))
            }
        }
    }

    private func recordingBar(_ recorder: VoiceRecorder) -> some View {
        HStack(spacing: 12) {
            Button(role: .destructive, action: onCancelRecording) {
                Image(systemName: "trash.circle.fill")
                    .font(.system(size: 36))
                    .symbolRenderingMode(.hierarchical)
            }
            .accessibilityLabel(Text("Discard recording"))

            HStack(spacing: 8) {
                Circle().fill(.red).frame(width: 10, height: 10)
                Text(verbatim: Self.format(recorder.elapsed))
                    .monospacedDigit()
                Spacer()
                Text("Recording…").font(.footnote).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .frame(height: 38)
            .background(Color(uiColor: .secondarySystemBackground), in: Capsule())

            Button(action: onSendRecording) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 36))
                    .symbolRenderingMode(.hierarchical)
            }
            .accessibilityLabel(Text("Send the recording"))
        }
    }

    private static func format(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
