import Foundation
import MintzoCore
import Security

/// Keeps the tips in the iCloud Keychain, one item per transaction. Consumable purchases are not restorable, so this
/// is what lets the badge survive a reinstall and follow the person to their other devices. One item per tip means
/// two devices can add tips at the same time without one overwriting the other.
///
/// It is separate from the account data: signing out of an account does not touch it.
enum DonationVault {
    private static let service = "com.denibol.mintzo.donations"

    private static func match(_ transactionId: String? = nil) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
        ]
        if let transactionId { query[kSecAttrAccount as String] = transactionId }
        return query
    }

    static func load() -> [DonationRecord] {
        var query = match()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let items = result as? [Data] else {
            return []
        }
        return items.compactMap { DonationRecord(decoding: $0) }
    }

    /// Whether the record is now kept. The caller must not tell the App Store the tip is dealt with when it is not.
    static func save(_ record: DonationRecord) -> Bool {
        guard let data = record.encoded() else { return false }
        let updated = SecItemUpdate(match(record.transactionId) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        switch updated {
        case errSecSuccess:
            return true
        case errSecItemNotFound:
            var item = match(record.transactionId)
            item[kSecAttrSynchronizable as String] = true
            item[kSecValueData as String] = data
            // A synchronized item cannot be limited to this device.
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
        default:
            return false
        }
    }
}
