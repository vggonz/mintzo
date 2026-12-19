import Foundation

/// What a person can leave as a tip. Both are consumable in-app purchases, so they can be bought any number of times,
/// and neither unlocks anything: Mintzo is free either way.
public enum DonationTier: String, CaseIterable, Codable, Sendable {
    case coffee
    case star

    /// App Store Connect product ids are permanent: once used, one can never be reused, even after it is deleted.
    private static let productIdPrefix = "com.denibol.mintzo.donation."

    public static var productIds: [String] { allCases.map(\.productId) }

    public var productId: String { Self.productIdPrefix + rawValue }

    public init?(productId: String) {
        guard productId.hasPrefix(Self.productIdPrefix),
            let tier = DonationTier(rawValue: String(productId.dropFirst(Self.productIdPrefix.count)))
        else { return nil }
        self = tier
    }
}

/// One tip, as the App Store reported it. The transaction id is what makes it countable exactly once.
public struct DonationRecord: Codable, Equatable, Sendable {
    public var transactionId: String
    public var tier: DonationTier
    public var purchasedAt: Date
    /// A sandbox or TestFlight purchase: nobody was charged.
    public var isTest: Bool
    /// Apple refunded it.
    public var isRevoked: Bool

    public init(transactionId: String, tier: DonationTier, purchasedAt: Date, isTest: Bool = false, isRevoked: Bool = false) {
        self.transactionId = transactionId
        self.tier = tier
        self.purchasedAt = purchasedAt
        self.isTest = isTest
        self.isRevoked = isRevoked
    }

    public func encoded() -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try? encoder.encode(self)
    }

    public init?(decoding data: Data) {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let record = try? decoder.decode(DonationRecord.self, from: data), !record.transactionId.isEmpty else {
            return nil
        }
        self = record
    }
}

/// How many tips of each kind someone has left.
public struct DonationSummary: Equatable, Sendable {
    public var coffees: Int
    public var stars: Int

    public init(coffees: Int = 0, stars: Int = 0) {
        self.coffees = coffees
        self.stars = stars
    }

    public var isEmpty: Bool { coffees == 0 && stars == 0 }

    public func count(of tier: DonationTier) -> Int {
        switch tier {
        case .coffee: coffees
        case .star: stars
        }
    }
}

/// Every tip known on this account, keyed by transaction id. The same tip reported twice (the App Store repeats
/// transactions, and the copies on two devices meet) counts once, and a refund is final: it never comes back.
public struct DonationLedger: Sendable {
    public private(set) var records: [String: DonationRecord] = [:]

    public init(records: [DonationRecord] = []) {
        for record in records { merge(record) }
    }

    /// Adds a tip or learns more about one already known. Returns whether the ledger changed.
    @discardableResult
    public mutating func merge(_ record: DonationRecord) -> Bool {
        guard var known = records[record.transactionId] else {
            records[record.transactionId] = record
            return true
        }
        guard record.isRevoked, !known.isRevoked else { return false }
        known.isRevoked = true
        records[record.transactionId] = known
        return true
    }

    /// Test purchases are left out unless this build is itself a test build (TestFlight), so a tip made while testing
    /// does not show up in the released app.
    public func summary(includingTest: Bool) -> DonationSummary {
        var summary = DonationSummary()
        for record in records.values where !record.isRevoked && (includingTest || !record.isTest) {
            switch record.tier {
            case .coffee: summary.coffees += 1
            case .star: summary.stars += 1
            }
        }
        return summary
    }

    public var hasTestRecords: Bool { records.values.contains { $0.isTest && !$0.isRevoked } }
}
