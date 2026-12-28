import MintzoCore
import SwiftUI

/// The switches for what Mintzo alerts about. Used in Settings, and for a single chat that chooses its own.
struct NotificationKindsSection: View {
    @Binding var kinds: NotificationKinds
    /// Only groups have mentions.
    var includesMentions = true

    var body: some View {
        Section {
            toggle("New messages", .messages)
            if includesMentions { toggle("Mentions", .mentions) }
            toggle("Replies", .replies)
            toggle("Reactions", .reactions)
        } header: {
            Text("Notify me about")
        } footer: {
            if includesMentions {
                Text("Mentions and replies are alerted even when new messages are off.")
            }
        }
    }

    private func toggle(_ title: LocalizedStringKey, _ kind: NotificationKinds) -> some View {
        Toggle(title, isOn: Binding(
            get: { kinds.contains(kind) },
            set: { isOn in
                if isOn { kinds.insert(kind) } else { kinds.remove(kind) }
            }))
    }
}
