import Foundation
import Security

/// Stores account passwords in the Keychain. Items never leave this device and are readable after the first unlock,
/// so the connection can resume when the app is relaunched while the phone is locked.
enum CredentialVault {
    struct Failure: LocalizedError {
        let status: OSStatus

        var errorDescription: String? {
            (SecCopyErrorMessageString(status, nil) as String?) ?? "Keychain error \(status)"
        }
    }

    private static let service = "com.denibol.mintzo.xmpp"

    private static func query(for jid: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: jid,
        ]
    }

    static func password(for jid: String) -> String? {
        var query = query(for: jid)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
            let data = result as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ password: String, for jid: String) throws {
        let data = Data(password.utf8)
        let status = SecItemUpdate(
            query(for: jid) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        switch status {
        case errSecSuccess:
            return
        case errSecItemNotFound:
            var item = query(for: jid)
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let added = SecItemAdd(item as CFDictionary, nil)
            guard added == errSecSuccess else { throw Failure(status: added) }
        default:
            throw Failure(status: status)
        }
    }

    static func delete(for jid: String) {
        SecItemDelete(query(for: jid) as CFDictionary)
    }
}
