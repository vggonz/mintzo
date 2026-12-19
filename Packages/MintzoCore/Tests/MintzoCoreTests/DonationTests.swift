import XCTest

@testable import MintzoCore

final class DonationTests: XCTestCase {
    private let day = Date(timeIntervalSince1970: 1_800_000_000)

    private func record(
        _ id: String, _ tier: DonationTier = .coffee, test: Bool = false, revoked: Bool = false
    ) -> DonationRecord {
        DonationRecord(transactionId: id, tier: tier, purchasedAt: day, isTest: test, isRevoked: revoked)
    }

    func testProductIdsAreStableAndMapBack() {
        XCTAssertEqual(DonationTier.coffee.productId, "com.denibol.mintzo.donation.coffee")
        XCTAssertEqual(DonationTier.star.productId, "com.denibol.mintzo.donation.star")
        XCTAssertEqual(DonationTier.productIds.count, 2)
        for tier in DonationTier.allCases { XCTAssertEqual(DonationTier(productId: tier.productId), tier) }
        XCTAssertNil(DonationTier(productId: "com.denibol.mintzo.donation.gold"))
        XCTAssertNil(DonationTier(productId: "com.example.other.coffee"))
    }

    func testEveryTipCountsAndTheSameTransactionCountsOnce() {
        var ledger = DonationLedger()
        XCTAssertTrue(ledger.merge(record("1")))
        XCTAssertTrue(ledger.merge(record("2")))
        XCTAssertTrue(ledger.merge(record("3", .star)))
        XCTAssertFalse(ledger.merge(record("2")))
        XCTAssertEqual(ledger.summary(includingTest: false), DonationSummary(coffees: 2, stars: 1))
        XCTAssertEqual(ledger.summary(includingTest: false).count(of: .star), 1)
    }

    func testAnEmptyLedgerHasNothingToShow() {
        XCTAssertTrue(DonationLedger().summary(includingTest: true).isEmpty)
    }

    func testARefundRemovesTheTipEvenWhenItArrivesFirstOrTwice() {
        var ledger = DonationLedger(records: [record("1"), record("2", .star)])
        XCTAssertTrue(ledger.merge(record("1", revoked: true)))
        XCTAssertFalse(ledger.merge(record("1", revoked: true)))
        // A refund for a tip this device never saw, followed by the tip itself.
        XCTAssertTrue(ledger.merge(record("9", revoked: true)))
        XCTAssertFalse(ledger.merge(record("9")))
        XCTAssertEqual(ledger.summary(includingTest: true), DonationSummary(coffees: 0, stars: 1))
    }

    func testARefundIsNotUndoneByAnOlderCopyOfTheTip() {
        var ledger = DonationLedger(records: [record("1", revoked: true)])
        XCTAssertFalse(ledger.merge(record("1")))
        XCTAssertTrue(ledger.summary(includingTest: true).isEmpty)
    }

    func testTestPurchasesOnlyCountInATestBuild() {
        let ledger = DonationLedger(records: [record("1"), record("2", test: true), record("3", .star, test: true)])
        XCTAssertEqual(ledger.summary(includingTest: false), DonationSummary(coffees: 1, stars: 0))
        XCTAssertEqual(ledger.summary(includingTest: true), DonationSummary(coffees: 2, stars: 1))
        XCTAssertTrue(ledger.hasTestRecords)
        XCTAssertFalse(DonationLedger(records: [record("1")]).hasTestRecords)
        XCTAssertFalse(DonationLedger(records: [record("1", test: true, revoked: true)]).hasTestRecords)
    }

    func testARecordSurvivesBeingStored() throws {
        let original = record("1000000123", .star, test: true)
        let data = try XCTUnwrap(original.encoded())
        XCTAssertEqual(DonationRecord(decoding: data), original)
    }

    func testStoredJunkIsNotARecord() {
        XCTAssertNil(DonationRecord(decoding: Data("not json".utf8)))
        XCTAssertNil(DonationRecord(decoding: Data(#"{"transactionId":"1","tier":"gold","purchasedAt":"2027-01-01T00:00:00Z","isTest":false,"isRevoked":false}"#.utf8)))
        XCTAssertNil(DonationRecord(decoding: Data(#"{"transactionId":"","tier":"coffee","purchasedAt":"2027-01-01T00:00:00Z","isTest":false,"isRevoked":false}"#.utf8)))
    }
}
