import MintzoCore
import SwiftUI

/// Delivery state glyph (pending → sent → delivered → displayed). The tint comes from the environment.
struct StatusIcon: View {
    let status: MessageStatus

    var body: some View {
        Image(systemName: symbol)
            .font(.caption2)
    }

    private var symbol: String {
        switch status {
        case .pending: "clock"
        case .sent: "checkmark"
        case .delivered: "checkmark.circle"
        case .displayed: "checkmark.circle.fill"
        case .failed: "exclamationmark.circle.fill"
        }
    }
}

struct UnreadBadge: View {
    let count: Int
    var isMuted = false

    var body: some View {
        Text("\(count)")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .frame(minWidth: 22)
            .background(isMuted ? Color.gray : Theme.brandFill, in: Capsule())
    }
}

/// Small capsule that marks screens showing sample data.
struct DemoBadge: View {
    var body: some View {
        if !ScreenshotMode.isActive {
            Text("Demo")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.orange)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.orange.opacity(0.15), in: Capsule())
        }
    }
}
