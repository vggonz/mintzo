import MintzoCore
import SwiftUI

/// Avatar of a person: the picture they published, or initials over a color derived from a stable seed.
struct AvatarView: View {
    let name: String
    let seed: String
    var size: CGFloat = 48
    var isOnline: Bool?
    /// Tints the online dot: green, orange for away and red for do not disturb.
    var availability: Availability?
    /// Draws initials even when a picture is known. The occupants of a room are addressed as `room/nickname`, which would
    /// otherwise show the room's picture for each of them.
    var showsPicture = true
    @Environment(AvatarStore.self) private var avatars: AvatarStore?

    var body: some View {
        face
            .frame(width: size, height: size)
            .clipShape(Circle())
            .overlay(alignment: .bottomTrailing) {
                if let isOnline {
                    Circle()
                        .fill(isOnline ? (availability?.color ?? Color.green) : Color.gray)
                        .frame(width: size * 0.26, height: size * 0.26)
                        .overlay(Circle().stroke(Color(uiColor: .systemBackground), lineWidth: 2))
                }
            }
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var face: some View {
        if showsPicture, let image = avatars?.image(for: seed) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
        } else {
            let style = AvatarStyle(name: name, seed: seed)
            let color = Theme.avatarFills[style.paletteIndex % Theme.avatarFills.count]
            Text(style.initials)
                .font(.system(size: size * 0.38, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                // Both ends are at least as dark as the base color, so the contrast of the initials holds.
                .background(LinearGradient(colors: [color, color.mix(with: .black, by: 0.12)], startPoint: .top, endPoint: .bottom))
        }
    }
}
