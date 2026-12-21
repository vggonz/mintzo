import MintzoCore
import SwiftUI

/// The chats with files kept on this device, the one that takes most first.
struct StorageByChatView: View {
    let storage: StorageModel

    private struct Row: Identifiable {
        let id: Int64
        let name: String
        let jid: String
        let totals: StorageTotals
    }

    private var rows: [Row] {
        storage.totalsByConversation.compactMap { entry in
            guard let chat = storage.conversation(entry.conversationId) else { return nil }
            return Row(id: entry.conversationId, name: chat.name, jid: chat.jid, totals: entry.totals)
        }
    }

    var body: some View {
        let items = rows
        List {
            if items.isEmpty {
                ContentUnavailableView("Nothing to free", systemImage: "internaldrive")
                    .listRowBackground(Color.clear)
            }
            ForEach(items) { row in
                NavigationLink {
                    FreeUpSpaceView(storage: storage, conversationId: row.id)
                } label: {
                    HStack(spacing: 12) {
                        AvatarView(name: row.name, seed: row.jid, size: 40)
                        Text(verbatim: row.name)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text(verbatim: StorageFormat.detail(row.totals))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("By chat")
        .navigationBarTitleDisplayMode(.inline)
    }
}
