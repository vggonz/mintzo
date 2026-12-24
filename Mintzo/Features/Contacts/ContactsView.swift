import MintzoCore
import SwiftUI

struct ContactsView: View {
    let model: AppModel
    @State private var searchText = ""
    @State private var showsAddContact = false
    @State private var contactToRemove: Contact?
    @State private var contactToInspect: Contact?
    @State private var contactToRename: Contact?

    private var filtered: [Contact] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let book = model.addressBook
        guard !query.isEmpty else { return book }
        return book.filter {
            $0.displayName.localizedCaseInsensitiveContains(query) || $0.jid.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if !model.subscriptionRequests.isEmpty {
                    Section("Requests") {
                        ForEach(model.subscriptionRequests, id: \.self) { jid in
                            RequestRow(model: model, jid: jid)
                                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                        }
                    }
                }
                Section {
                    ForEach(filtered) { contact in
                        let isSelf = model.isSelf(contact.jid)
                        NavigationLink(value: contact.jid) {
                            contactRow(contact, isSelf: isSelf)
                        }
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                        .contextMenu {
                            Button { contactToInspect = contact } label: {
                                Label("Contact info", systemImage: "person.crop.circle")
                            }
                            if !isSelf && !model.isDemo {
                                Button { contactToRename = contact } label: {
                                    Label("Rename", systemImage: "pencil")
                                }
                            }
                        }
                        .swipeActions(edge: .leading) {
                            if model.supportsBlocking && !model.isDemo && !isSelf {
                                if model.isBlocked(contact.jid) {
                                    Button { Task { await model.unblock(jid: contact.jid) } } label: {
                                        Label("Unblock", systemImage: "hand.raised.slash")
                                    }
                                    .tint(.blue)
                                } else {
                                    Button { Task { await model.block(jid: contact.jid) } } label: {
                                        Label("Block", systemImage: "hand.raised")
                                    }
                                    .tint(.orange)
                                }
                            }
                        }
                        .swipeActions(edge: .trailing) {
                            if !model.isDemo && !isSelf {
                                Button(role: .destructive) {
                                    contactToRemove = contact
                                } label: {
                                    Label("Remove", systemImage: "person.badge.minus")
                                }
                            }
                        }
                    }
                } footer: {
                    if model.contacts.isEmpty && model.subscriptionRequests.isEmpty {
                        Text("Your contacts appear here once the server sends your roster.")
                            .padding(.top, 8)
                    }
                }
            }
            .listStyle(.plain)
            .navigationTitle("Contacts")
            .mintzoTabBar(model: model)
            .searchable(text: $searchText, prompt: Text("Search contacts"))
            .toolbar {
                if !model.isDemo {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { showsAddContact = true } label: { Image(systemName: "person.badge.plus") }
                            .accessibilityLabel(Text("Add contact"))
                    }
                }
            }
            .navigationDestination(for: String.self) { jid in
                ChatLoaderView(model: model, jid: jid, title: model.addressBook.first { $0.jid == jid }?.displayName)
            }
            .sheet(isPresented: $showsAddContact) {
                AddContactSheet(model: model)
            }
            .sheet(item: $contactToInspect) { contact in
                NavigationStack {
                    ContactProfileView(model: model, jid: contact.jid)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { contactToInspect = nil }
                            }
                        }
                }
            }
            .sheet(item: $contactToRename) { contact in
                RenameContactSheet(model: model, jid: contact.jid)
            }
            .confirmationDialog(
                "Remove this contact?", isPresented: Binding(
                    get: { contactToRemove != nil }, set: { if !$0 { contactToRemove = nil } }),
                titleVisibility: .visible, presenting: contactToRemove
            ) { contact in
                Button("Remove", role: .destructive) {
                    Task { await model.removeContact(jid: contact.jid) }
                }
            } message: { contact in
                Text("\(contact.displayName) will no longer see your presence and you won't see theirs.")
            }
        }
    }

    // Same avatar size and insets as a conversation row, so both lists have the same rhythm.
    private func contactRow(_ contact: Contact, isSelf: Bool) -> some View {
        let presence = isSelf ? nil : model.presence(of: contact.jid)
        let blocked = model.isBlocked(contact.jid)
        let status = presence?.summary
        return HStack(spacing: 12) {
            AvatarView(
                name: contact.displayName, seed: contact.jid, size: 48,
                isOnline: !isSelf && model.onlineJids.contains(contact.jid), availability: presence?.availability)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(verbatim: contact.displayName).font(.headline).lineLimit(1)
                    if isSelf {
                        Text("You").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text(verbatim: contact.jid).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                if status != nil || contact.ask || blocked {
                    HStack(spacing: 6) {
                        if let status {
                            Text(verbatim: status).foregroundStyle(.secondary).lineLimit(1)
                        }
                        if contact.ask {
                            Text("Waiting for approval").foregroundStyle(.orange).lineLimit(1)
                        }
                        if blocked {
                            Text("Blocked").foregroundStyle(.red).lineLimit(1)
                        }
                    }
                    .font(.caption)
                }
            }
        }
    }
}

private struct RequestRow: View {
    let model: AppModel
    let jid: String

    var body: some View {
        HStack(spacing: 12) {
            AvatarView(name: jid, seed: jid, size: 48)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: jid).font(.headline).lineLimit(1)
                Text("Wants to see your presence").font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Button {
                Task { await model.declineSubscriptionRequest(from: jid) }
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.bordered)
            .tint(.red)
            .accessibilityLabel(Text("Decline"))
            Button {
                Task { await model.acceptSubscriptionRequest(from: jid) }
            } label: {
                Image(systemName: "checkmark")
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.brandFill)
            .accessibilityLabel(Text("Accept"))
        }
    }
}

private struct AddContactSheet: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var name = ""
    @State private var errorText: String?
    @State private var isAdding = false
    @State private var showsDeviceContacts = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("user@example.org", text: $address)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.emailAddress)
                        .textContentType(.emailAddress)
                    TextField("Name (optional)", text: $name)
                    Button { showsDeviceContacts = true } label: {
                        Label("Choose from Contacts", systemImage: "person.crop.circle.badge.plus")
                    }
                } header: {
                    Text("Address")
                } footer: {
                    if let errorText {
                        Text(verbatim: errorText).foregroundStyle(.red)
                    } else {
                        Text("They are asked to share their presence with you. Chats work even before they accept.")
                    }
                }
            }
            .navigationTitle("Add contact")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { Task { await add() } }
                        .disabled(isAdding || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .sheet(isPresented: $showsDeviceContacts) {
                DeviceContactsPicker(excluding: Set(model.contacts.map(\.jid))) { suggestion in
                    address = suggestion.jid
                    errorText = nil
                    if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { name = suggestion.name }
                }
            }
        }
    }

    private func add() async {
        let jid: JID
        do {
            jid = try LoginAddress.parse(address)
        } catch LoginAddressError.missingUser {
            errorText = String(localized: "The address must look like user@server.")
            return
        } catch {
            errorText = String(localized: "That doesn't look like a valid address.")
            return
        }
        guard jid.bareString != model.myJid else {
            errorText = String(localized: "That's your own address.")
            return
        }
        isAdding = true
        defer { isAdding = false }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if await model.addContact(jid: jid.bareString, name: trimmedName.isEmpty ? nil : trimmedName) {
            dismiss()
        }
    }
}

