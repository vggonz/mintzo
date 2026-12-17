import MintzaCore
import SwiftUI

struct ContactsView: View {
    let model: AppModel
    @State private var searchText = ""

    private var filtered: [Contact] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return model.contacts }
        return model.contacts.filter {
            $0.displayName.localizedCaseInsensitiveContains(query) || $0.jid.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        NavigationStack {
            List(filtered) { contact in
                NavigationLink(value: contact.jid) {
                    HStack(spacing: 12) {
                        AvatarView(
                            name: contact.displayName, seed: contact.jid, size: 44,
                            isOnline: model.onlineJids.contains(contact.jid))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: contact.displayName).font(.headline)
                            Text(verbatim: contact.jid).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            .listStyle(.plain)
            .navigationTitle("Contacts")
            .searchable(text: $searchText, prompt: Text("Search contacts"))
            .overlay {
                if model.contacts.isEmpty {
                    ContentUnavailableView(
                        "No contacts yet", systemImage: "person.2",
                        description: Text("Your contacts appear here once the server sends your roster."))
                }
            }
            .navigationDestination(for: String.self) { jid in
                ChatLoaderView(model: model, jid: jid, title: model.contacts.first { $0.jid == jid }?.displayName)
            }
        }
    }
}

/// Opens (creating it if needed) the one-to-one conversation with a contact.
private struct ChatLoaderView: View {
    let model: AppModel
    let jid: String
    let title: String?
    @State private var conversation: Conversation?

    var body: some View {
        Group {
            if let conversation {
                ChatView(model: model, conversation: conversation)
            } else {
                ProgressView()
            }
        }
        .task {
            conversation = await model.openConversation(jid: jid, title: title, kind: .chat)
        }
    }
}
