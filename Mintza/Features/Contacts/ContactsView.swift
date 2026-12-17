import MintzaCore
import SwiftUI

struct ContactsView: View {
    let model: AppModel
    @State private var searchText = ""

    private var filtered: [DemoContact] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return model.contacts }
        return model.contacts.filter {
            $0.name.localizedCaseInsensitiveContains(query) || $0.jid.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        NavigationStack {
            List(filtered) { contact in
                NavigationLink(value: contact.jid) {
                    HStack(spacing: 12) {
                        AvatarView(name: contact.name, seed: contact.jid, size: 44, isOnline: contact.isOnline)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: contact.name).font(.headline)
                            Text(verbatim: contact.jid).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            .listStyle(.plain)
            .navigationTitle("Contacts")
            .searchable(text: $searchText, prompt: Text("Search contacts"))
            .navigationDestination(for: String.self) { jid in
                ChatLoaderView(model: model, jid: jid, title: model.contacts.first { $0.jid == jid }?.name)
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
