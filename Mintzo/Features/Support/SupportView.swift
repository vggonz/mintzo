import MintzoCore
import StoreKit
import SwiftUI

/// Where someone can leave a tip, and see the badge it earns.
struct SupportView: View {
    @Environment(\.purchase) private var purchase
    private let donations = DonationStore.shared

    var body: some View {
        Form {
            Section {
                Text("Mintzo is free, open source and has no ads or tracking. If you enjoy it, you can leave a tip to support its development. Tips are optional and don't unlock anything.")
                    .font(.subheadline)
            }

            Section {
                ForEach(DonationTier.allCases, id: \.self) { tier in
                    tipButton(tier)
                }
                if donations.catalog == .unavailable {
                    Button("Try again") { Task { await donations.loadProducts() } }
                }
            } header: {
                Text("Leave a tip")
            } footer: {
                footer
            }

            if !donations.summary.isEmpty {
                Section {
                    HStack(spacing: 12) {
                        DonationBadge(summary: donations.summary, font: .subheadline.weight(.semibold))
                        Text("Thank you for your support!")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Your badge")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Only you see this badge. It's kept in your iCloud Keychain, so it follows you to your other devices.")
                        if donations.includesTestTips {
                            Text("This build counts test purchases made with TestFlight; the App Store version won't.")
                        }
                    }
                }
            }
        }
        .navigationTitle("Support Mintzo")
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.success, trigger: donations.thanks)
        .task { if donations.catalog != .ready { await donations.loadProducts() } }
    }

    private func tipButton(_ tier: DonationTier) -> some View {
        Button {
            Task { await donations.purchase(tier, using: purchase) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: tier.symbol)
                    .font(.title2)
                    .foregroundStyle(tier.tint)
                    .frame(width: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: tier.title).font(.headline).foregroundStyle(.primary)
                    Text(verbatim: tier.detail).font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if donations.buying == tier {
                    ProgressView()
                } else if let price = donations.price(for: tier) {
                    Text(verbatim: price).font(.headline).fixedSize()
                } else if donations.catalog == .loading {
                    ProgressView()
                }
            }
        }
        .disabled(!donations.canBuy(tier))
    }

    @ViewBuilder
    private var footer: some View {
        if let failure = donations.failure {
            Text(verbatim: failure).foregroundStyle(.red)
        } else if donations.isPending {
            Text("Your purchase is waiting for approval. It will count once it's approved.")
        } else if donations.catalog == .unavailable {
            Text("Tips aren't available right now. They only work in builds installed from TestFlight or the App Store.")
        } else {
            Text("You can leave as many tips as you like. Payments are handled by Apple; Mintzo never sees your payment details.")
        }
    }
}
