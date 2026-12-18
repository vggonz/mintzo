import MintzoCore
import SwiftUI

struct ReactionChipsView: View {
    let reactions: [ReactionSummary]
    let onTap: (String) -> Void

    var body: some View {
        HStack(spacing: 4) {
            ForEach(reactions) { reaction in
                Button {
                    onTap(reaction.emoji)
                } label: {
                    HStack(spacing: 3) {
                        Text(reaction.emoji)
                        if reaction.count > 1 {
                            Text("\(reaction.count)")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.primary)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        reaction.reactedByMe ? Color.accentColor.opacity(0.2) : Color(uiColor: .tertiarySystemFill),
                        in: Capsule())
                    .overlay {
                        if reaction.reactedByMe {
                            Capsule().stroke(Color.accentColor, lineWidth: 1)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }
}
