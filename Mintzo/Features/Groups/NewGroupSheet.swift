import MintzoCore
import MintzoXMPP
import SwiftUI

/// Creates a group or a channel on the server's group service and invites the chosen contacts.
struct NewGroupSheet: View {
    let model: AppModel
    var kind: RoomKind = .group
    let onCreated: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var address = ""
    @State private var selected: Set<String> = []
    @State private var isCreating = false
    @State private var errorText: String?
    @State private var addressTaken = false

    /// Only channels let the address be chosen; a group keeps a made-up one, as it is private and never typed in.
    private var localPart: RoomLocalPart {
        kind == .channel ? RoomLocalPart.parse(address) : .random
    }

    private var canCreate: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && localPart != .invalid && !isCreating
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if kind == .channel {
                        TextField("Channel name", text: $name)
                    } else {
                        TextField("Group name", text: $name)
                    }
                } header: {
                    Text("Name")
                } footer: {
                    if kind == .channel {
                        Text("Anyone can find a channel and join it, and only moderators see people's addresses. Messages are not end-to-end encrypted.")
                    } else {
                        Text("Only people you invite can join, and members see each other's addresses. Messages are end-to-end encrypted (OMEMO) for members whose apps support it.")
                    }
                }

                if kind == .channel {
                    Section {
                        TextField("Address", text: $address, prompt: Text(verbatim: "my-channel"))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.asciiCapable)
                    } header: {
                        Text("Address")
                    } footer: {
                        if addressTaken {
                            Text("That address is already in use.").foregroundStyle(.red)
                        } else {
                            Text("Optional. Letters, numbers, dots, hyphens and underscores. Leave it empty for a random address. It can't be changed later.")
                                .foregroundStyle(localPart == .invalid ? Color.red : Color.secondary)
                        }
                    }
                }

                if !model.contacts.isEmpty {
                    Section {
                        ForEach(model.contacts) { contact in
                            Button {
                                toggle(contact.jid)
                            } label: {
                                HStack(spacing: 12) {
                                    AvatarView(name: contact.displayName, seed: contact.jid, size: 36)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(verbatim: contact.displayName).foregroundStyle(.primary)
                                        Text(verbatim: contact.jid).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if selected.contains(contact.jid) {
                                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
                                    } else {
                                        Image(systemName: "circle").foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    } header: {
                        Text("Invite")
                    } footer: {
                        if let errorText {
                            Text(verbatim: errorText).foregroundStyle(.red)
                        }
                    }
                } else if let errorText {
                    Section { Text(verbatim: errorText).foregroundStyle(.red) }
                }
            }
            .navigationTitle(kind == .channel ? Text("New channel") : Text("New group"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isCreating {
                        ProgressView()
                    } else {
                        Button("Create", action: create).disabled(!canCreate)
                    }
                }
            }
        }
        .interactiveDismissDisabled(isCreating)
        .onChange(of: address) { addressTaken = false }
    }

    private func toggle(_ jid: String) {
        if selected.contains(jid) { selected.remove(jid) } else { selected.insert(jid) }
    }

    private func create() {
        guard let rooms = model.rooms else { return }
        isCreating = true
        errorText = nil
        addressTaken = false
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let members = model.contacts.map(\.jid).filter(selected.contains)
        let chosen = localPart
        Task {
            defer { isCreating = false }
            do {
                let jid = try await rooms.createRoom(name: title, kind: kind, members: members, localPart: chosen)
                dismiss()
                onCreated(jid)
            } catch is CancellationError {
                return
            } catch RoomError.addressTaken {
                addressTaken = true
            } catch {
                errorText = groupErrorText(error)
            }
        }
    }
}
