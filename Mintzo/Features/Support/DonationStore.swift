import Foundation
import MintzoCore
import Observation
import StoreKit
import SwiftUI

/// The tips someone has left, and the buying of new ones (StoreKit 2). Both tips are consumable in-app purchases:
/// they can be bought again and again, and nothing in the app depends on them.
@MainActor
@Observable
final class DonationStore {
    static let shared = DonationStore()

    enum Catalog: Equatable {
        case idle, loading, ready, unavailable
    }

    private(set) var catalog: Catalog = .idle
    private(set) var summary = DonationSummary()
    /// Whether the badge includes test purchases (see `isTestBuild`); the screen says so.
    private(set) var includesTestTips = false
    private(set) var buying: DonationTier?
    /// The App Store is waiting for someone else to approve the purchase (Ask to Buy).
    private(set) var isPending = false
    private(set) var failure: String?
    /// Goes up with every tip completed on this screen, to trigger the thank-you feedback.
    private(set) var thanks = 0

    @ObservationIgnored private var products: [DonationTier: Product] = [:]
    @ObservationIgnored private var ledger = DonationLedger()
    @ObservationIgnored private var listener: Task<Void, Never>?
    /// Purchases made in a TestFlight or sandbox build charge nobody, so they only count in such a build, never in
    /// the released app. The receipt file name answers at once and offline; the App Store's own word replaces it.
    @ObservationIgnored private var isTestBuild = Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt"

    private init() {}

    func price(for tier: DonationTier) -> String? { products[tier]?.displayPrice }

    func canBuy(_ tier: DonationTier) -> Bool { products[tier] != nil && buying == nil }

    /// Loads what was kept and listens for purchases that finish outside the screen (approved Ask to Buy requests,
    /// purchases interrupted by the app closing, refunds). Safe to call more than once.
    func start() {
        guard listener == nil else { return }
        for record in DonationVault.load() { ledger.merge(record) }
        refreshSummary()
        listener = Task { [weak self] in
            for await result in StoreKit.Transaction.updates {
                await self?.handle(result)
            }
        }
        Task { [weak self] in
            await self?.resolveEnvironment()
            await self?.reconcile()
        }
    }

    private func resolveEnvironment() async {
        guard case .verified(let app)? = try? await AppTransaction.shared else { return }
        isTestBuild = app.environment != .production
        refreshSummary()
    }

    func loadProducts() async {
        guard catalog != .loading else { return }
        catalog = .loading
        do {
            var found: [DonationTier: Product] = [:]
            for product in try await Product.products(for: DonationTier.productIds) {
                if let tier = DonationTier(productId: product.id) { found[tier] = product }
            }
            products = found
            catalog = found.isEmpty ? .unavailable : .ready
        } catch {
            products = [:]
            catalog = .unavailable
        }
    }

    func purchase(_ tier: DonationTier, using action: PurchaseAction) async {
        guard buying == nil, let product = products[tier] else { return }
        buying = tier
        failure = nil
        isPending = false
        defer { buying = nil }
        do {
            switch try await action(product) {
            case .success(let verification):
                guard case .verified = verification else {
                    failure = String(localized: "The App Store couldn't verify this purchase.")
                    return
                }
                await handle(verification)
                thanks += 1
            case .pending:
                isPending = true
            case .userCancelled:
                break
            @unknown default:
                break
            }
        } catch StoreKitError.userCancelled {
            // Nothing to report.
        } catch {
            failure = String(localized: "The purchase couldn't be completed: \(error.localizedDescription)")
        }
    }

    /// Everything the App Store still knows about, so tips made on another device, or a refund, are noticed.
    private func reconcile() async {
        for await result in StoreKit.Transaction.unfinished { await handle(result) }
        for await result in StoreKit.Transaction.all { await handle(result) }
    }

    private func handle(_ result: VerificationResult<StoreKit.Transaction>) async {
        guard case .verified(let transaction) = result, let tier = DonationTier(productId: transaction.productID) else {
            return
        }
        ledger.merge(
            DonationRecord(
                transactionId: String(transaction.id), tier: tier, purchasedAt: transaction.purchaseDate,
                isTest: transaction.environment != .production, isRevoked: transaction.revocationDate != nil))
        refreshSummary()
        // Left unfinished when it could not be kept, so the App Store delivers it again.
        guard let kept = ledger.records[String(transaction.id)], DonationVault.save(kept) else { return }
        await transaction.finish()
    }

    private func refreshSummary() {
        summary = ledger.summary(includingTest: isTestBuild)
        includesTestTips = isTestBuild && ledger.hasTestRecords
    }
}
