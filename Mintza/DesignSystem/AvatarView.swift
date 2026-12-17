import MintzaCore
import SwiftUI

/// Placeholder avatar: initials over a color derived from a stable seed.
struct AvatarView: View {
    let name: String
    let seed: String
    var size: CGFloat = 48
    var isOnline: Bool?

    var body: some View {
        let style = AvatarStyle(name: name, seed: seed)
        let color = Theme.avatarPalette[style.paletteIndex % Theme.avatarPalette.count]
        Text(style.initials)
            .font(.system(size: size * 0.38, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(
                LinearGradient(colors: [color.opacity(0.8), color], startPoint: .top, endPoint: .bottom),
                in: Circle())
            .overlay(alignment: .bottomTrailing) {
                if let isOnline {
                    Circle()
                        .fill(isOnline ? Color.green : Color.gray)
                        .frame(width: size * 0.26, height: size * 0.26)
                        .overlay(Circle().stroke(Color(uiColor: .systemBackground), lineWidth: 2))
                }
            }
            .accessibilityHidden(true)
    }
}
