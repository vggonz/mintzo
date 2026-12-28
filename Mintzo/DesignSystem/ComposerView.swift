import MintzoCore
import SwiftUI

/// What the banner above the field shows about the message being answered.
struct ComposerReply: Equatable {
    var author: String
    var text: String
}

struct ComposerView: View {
    @Binding var text: String
    /// Whether the field has the keyboard, so the chat can take it away when the conversation is tapped.
    var isFocused: Binding<Bool>
    var isEnabled = true
    /// Present when the chat can send voice messages: the microphone takes the place of Send while the field is empty.
    var recorder: VoiceRecorder?
    let onAttach: () -> Void
    let onSend: () -> Void
    var onRecord: () -> Void = {}
    var onSendRecording: () -> Void = {}
    var onCancelRecording: () -> Void = {}
    /// The text of a message already sent is being changed: the field shows a banner and Send saves the change.
    var isEditing = false
    var onCancelEdit: () -> Void = {}
    /// The message the next text will answer: the field shows a banner naming it.
    var reply: ComposerReply?
    var onCancelReply: () -> Void = {}
    /// Receives pictures and videos pasted into the field. Without it the field pastes text only.
    var onPasteMedia: (([NSItemProvider]) -> Void)?
    /// The nicknames that can be mentioned with `@` (the people in a group), and the user's own, which is left out.
    var mentionNames: [String] = []
    var ownNickname: String?

    @State private var selection = NSRange(location: 0, length: 0)
    @State private var field = MessageFieldController()

    private var canSend: Bool { isEnabled && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var showsMicrophone: Bool {
        recorder != nil && !isEditing && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        Group {
            if let recorder, recorder.isRecording {
                recordingBar(recorder)
            } else {
                VStack(spacing: 6) {
                    if isEditing { editBanner }
                    if let reply, !isEditing { replyBanner(reply) }
                    mentionBar
                    fieldBar
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.bar)
        .opacity(isEnabled ? 1 : 0.5)
        .allowsHitTesting(isEnabled)
    }

    /// The people whose nickname fits the `@` being typed, to complete it with a tap.
    @ViewBuilder
    private var mentionBar: some View {
        if !mentionNames.isEmpty, selection.length == 0,
            let query = Mentions.query(in: text, caret: selection.location)
        {
            let names = Mentions.candidates(matching: query.text, among: mentionNames, excluding: ownNickname)
            if !names.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(names, id: \.self) { name in
                            Button {
                                let result = Mentions.complete(query, with: name, in: text)
                                field.apply(text: result.text, selection: NSRange(location: result.caret, length: 0))
                            } label: {
                                Text(verbatim: "@\(name)")
                                    .font(.subheadline.weight(.medium))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 2)
                }
            }
        }
    }

    private var editBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "pencil")
            Text("Editing message")
            Spacer()
            Button(action: onCancelEdit) {
                Image(systemName: "xmark.circle.fill")
            }
            .accessibilityLabel(Text("Cancel editing"))
        }
        .font(.footnote.weight(.medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
    }

    private func replyBanner(_ reply: ComposerReply) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "arrowshape.turn.up.left")
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: reply.author).font(.footnote.weight(.semibold))
                Text(verbatim: reply.text).font(.footnote).lineLimit(1)
            }
            Spacer()
            Button(action: onCancelReply) {
                Image(systemName: "xmark.circle.fill")
            }
            .accessibilityLabel(Text("Cancel reply"))
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
    }

    private var fieldBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            Button(action: onAttach) {
                Image(systemName: "plus")
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 36, height: 36)
                    .background(Color(uiColor: .tertiarySystemFill), in: Circle())
            }
            .disabled(isEditing)
            .accessibilityLabel(Text("Attach"))

            MessageField(
                text: $text, isFocused: isFocused, selection: $selection, controller: field, onPasteMedia: onPasteMedia)

            if showsMicrophone {
                Button(action: onRecord) {
                    Image(systemName: "mic.circle.fill")
                        .font(.system(size: 36))
                        .symbolRenderingMode(.hierarchical)
                }
                .accessibilityLabel(Text("Record a voice message"))
            } else {
                Button(action: onSend) {
                    Image(systemName: isEditing ? "checkmark.circle.fill" : "arrow.up.circle.fill")
                        .font(.system(size: 36))
                        .symbolRenderingMode(.hierarchical)
                }
                .disabled(!canSend)
                .accessibilityLabel(isEditing ? Text("Save changes") : Text("Send"))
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
