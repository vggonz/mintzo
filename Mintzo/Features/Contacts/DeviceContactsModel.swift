import Contacts
import MintzoCore
import Observation

/// Reads the device's address book, once, to suggest people who have an XMPP address. Read-only: nothing is written to the
/// address book and nothing leaves the device.
@MainActor @Observable
final class DeviceContactsModel {
    enum State: Equatable {
        case idle, loading, loaded, denied
    }

    private(set) var state = State.idle
    private(set) var contacts: [DeviceContact] = []
    /// The person shared only some of their contacts with the app (iOS 18 and later).
    private(set) var isLimited = false

    func load() async {
        guard state == .idle else { return }
        state = .loading
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .notDetermined:
            let granted = (try? await CNContactStore().requestAccess(for: .contacts)) ?? false
            guard granted else {
                state = .denied
                return
            }
        case .authorized, .limited:
            break
        default:
            state = .denied
            return
        }
        isLimited = CNContactStore.authorizationStatus(for: .contacts) == .limited
        contacts = await Task.detached(priority: .userInitiated) { DeviceContactsModel.fetch() }.value
        state = .loaded
    }

    /// Enumerating the address book blocks, so it never runs on the main thread.
    private nonisolated static func fetch() -> [DeviceContact] {
        let keys: [CNKeyDescriptor] = [
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
            CNContactNicknameKey as CNKeyDescriptor,
            CNContactInstantMessageAddressesKey as CNKeyDescriptor,
            CNContactUrlAddressesKey as CNKeyDescriptor,
        ]
        var found: [DeviceContact] = []
        let request = CNContactFetchRequest(keysToFetch: keys)
        try? CNContactStore().enumerateContacts(with: request) { contact, _ in
            let name = CNContactFormatter.string(from: contact, style: .fullName) ?? contact.nickname
            let messages = contact.instantMessageAddresses.map {
                (service: $0.value.service, username: $0.value.username)
            }
            let links = contact.urlAddresses.map { $0.value as String }
            if let person = DeviceContactAddresses.contact(
                id: contact.identifier, name: name, instantMessages: messages, urls: links)
            {
                found.append(person)
            }
        }
        return found
    }
}
