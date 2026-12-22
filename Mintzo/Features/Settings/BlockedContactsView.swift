import SwiftUI

/// What the server blocks for the account (XEP-0191): contacts and any other address.
struct BlockedContactsView: View {
    let model: AppModel
    @State private var address = ""

    private var trimmedAddress: String { address.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        List {
            Section {
                if model.blockedAddresses.isEmpty {
                    Text("No blocked contacts").foregroundStyle(.secondary)
                }
                ForEach(model.blockedAddresses, id: \.self) { jid in
                    HStack(spacing: 12) {
                        AvatarView(name: jid, seed: jid, size: 36)
                        Text(verbatim: jid).lineLimit(1)
                    }
                    .swipeActions(edge: .trailing) {
                        Button("Unblock") { Task { await model.unblock(jid: jid) } }
                            .tint(Theme.brandFill)
                    }
                }
            } footer: {
                Text("Blocked people can't reach you and don't see when you are online. They are not told.")
            }

            Section {
                TextField("user@example.org", text: $address)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.emailAddress)
                Button("Block") {
                    let jid = trimmedAddress
                    address = ""
                    Task { await model.block(jid: jid) }
                }
                .disabled(trimmedAddress.isEmpty)
            } header: {
                Text("Block an address")
            }
        }
        .navigationTitle("Blocked contacts")
    }
}
