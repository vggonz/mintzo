import MintzoCore
import SwiftUI
import UIKit

/// Lists the people in the device's address book who have an XMPP address, to fill in an address without typing it.
struct DeviceContactsPicker: View {
    /// Addresses not worth offering, such as people already in the contact list.
    var excluding: Set<String> = []
    let onPick: (DeviceContactSuggestion) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var model = DeviceContactsModel()
    @State private var query = ""

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Contacts")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                }
        }
        .task { await model.load() }
    }

    @ViewBuilder private var content: some View {
        switch model.state {
        case .idle, .loading:
            ProgressView()
        case .denied:
            ContentUnavailableView {
                Label("No access to Contacts", systemImage: "person.crop.circle.badge.xmark")
            } description: {
                Text("Allow Mintzo to read your contacts in Settings to pick people who have a Jabber address.")
            } actions: {
                settingsButton
            }
        case .loaded:
            list
        }
    }

    private var list: some View {
        let items = DeviceContactSuggestion.suggestions(from: model.contacts, matching: query, excluding: excluding)
        return List {
            ForEach(items) { item in
                Button {
                    dismiss()
                    onPick(item)
                } label: {
                    HStack(spacing: 12) {
                        AvatarView(name: item.name, seed: item.jid, size: 36)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: item.name).foregroundStyle(.primary)
                            Text(verbatim: item.jid).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if model.isLimited {
                Section {
                    settingsButton
                } footer: {
                    Text("You shared only some of your contacts with Mintzo.")
                }
            }
        }
        .searchable(text: $query)
        .overlay {
            if items.isEmpty {
                if query.isEmpty {
                    ContentUnavailableView(
                        "No addresses found", systemImage: "person.crop.circle",
                        description: Text("Contacts with a Jabber address or an xmpp: link show up here."))
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
    }

    private var settingsButton: some View {
        Button("Open Settings") {
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        }
    }
}
