import MintzaCore
import SwiftUI

extension MuteDuration {
    var title: LocalizedStringKey {
        switch self {
        case .eightHours: "For 8 hours"
        case .oneWeek: "For 1 week"
        case .forever: "Always"
        }
    }
}

/// The ways to silence a chat, plus a way back when it already is. Used inside a `Menu` or a confirmation dialog.
struct MuteChoices: View {
    let isMuted: Bool
    let apply: (MuteDuration?) -> Void

    var body: some View {
        ForEach(MuteDuration.allCases, id: \.self) { duration in
            Button { apply(duration) } label: { Text(duration.title) }
        }
        if isMuted {
            Button { apply(nil) } label: { Label("Unmute", systemImage: "bell") }
        }
    }
}

extension Conversation {
    /// "Muted until …" for a timed mute, "Muted" for one without end, nil when notifications are on.
    var muteStatus: Text? {
        guard let mutedUntil, isMuted() else { return nil }
        if isMutedForever() { return Text("Muted") }
        return Text("Muted until \(mutedUntil.formatted(date: .abbreviated, time: .shortened))")
    }
}
