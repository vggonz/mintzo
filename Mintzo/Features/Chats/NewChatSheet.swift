import MintzoCore
import SwiftUI

/// Starts a one-to-one chat with any XMPP address, or with someone from the contact list.
struct NewChatSheet: View {
    let model: AppModel
    let onStart: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var addsContact = true
    @State private var showsDeviceContacts = false
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("user@example.org", text: $address)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.emailAddress)
                        .textContentType(.emailAddress)
                        .submitLabel(.go)
                        .onSubmit(startWithAddress)
                    if !model.isDemo {
                        Button { showsDeviceContacts = true } label: {
                            Label("Choose from Contacts", systemImage: "person.crop.circle.badge.plus")
                        }
                    }
                } header: {
                    Text("Address")
                } footer: {
                    if let errorText {
                        Text(verbatim: errorText).foregroundStyle(.red)
                    }
                }

                if !model.isDemo {
                    Section {
                        Toggle("Add to contacts", isOn: $addsContact)
                    } footer: {
                        Text("The person is asked to share their presence with you.")
                    }
                }

                if !model.addressBook.isEmpty {
                    Section("Contacts") {
                        ForEach(model.addressBook) { contact in
                            Button {
                                finish(with: contact.jid)
                            } label: {
                                HStack(spacing: 12) {
                                    AvatarView(name: contact.displayName, seed: contact.jid, size: 36)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(verbatim: contact.displayName).foregroundStyle(.primary)
                                        Text(verbatim: model.isSelf(contact.jid) ? String(localized: "You") : contact.jid)
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("New chat")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Start", action: startWithAddress)
                        .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .sheet(isPresented: $showsDeviceContacts) {
                DeviceContactsPicker { suggestion in
                    address = suggestion.jid
                    errorText = nil
                }
            }
        }
    }

    private func startWithAddress() {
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
        let isKnown = model.contacts.contains { $0.jid == jid.bareString } || model.isSelf(jid.bareString)
        if addsContact, !model.isDemo, !isKnown {
            Task { await model.addContact(jid: jid.bareString) }
        }
        finish(with: jid.bareString)
    }

    private func finish(with jid: String) {
        dismiss()
        onStart(jid)
    }
}
