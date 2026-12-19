import MintzoCore
import SwiftUI

extension DonationTier {
    var symbol: String {
        switch self {
        case .coffee: "cup.and.saucer.fill"
        case .star: "star.fill"
        }
    }

    var tint: Color {
        switch self {
        case .coffee: .brown
        case .star: .yellow
        }
    }

    var title: String {
        switch self {
        case .coffee: String(localized: "Coffee")
        case .star: String(localized: "Star")
        }
    }

    var detail: String {
        switch self {
        case .coffee: String(localized: "A small thank-you")
        case .star: String(localized: "A big thank-you")
        }
    }
}

/// How many coffees and stars someone has left, as small chips. Draws nothing until there is a tip.
struct DonationBadge: View {
    let summary: DonationSummary
    var font: Font = .caption.weight(.semibold)

    private var accessibilityText: String {
        var parts: [String] = []
        if summary.coffees > 0 { parts.append(String(localized: "Coffees: \(summary.coffees)")) }
        if summary.stars > 0 { parts.append(String(localized: "Stars: \(summary.stars)")) }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        if !summary.isEmpty {
            HStack(spacing: 6) {
                ForEach(DonationTier.allCases, id: \.self) { tier in
                    let count = summary.count(of: tier)
                    if count > 0 {
                        HStack(spacing: 4) {
                            Image(systemName: tier.symbol).foregroundStyle(tier.tint)
                            Text(verbatim: String(count)).foregroundStyle(.primary)
                        }
                        .font(font)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(tier.tint.opacity(0.18), in: Capsule())
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityText)
        }
    }
}
