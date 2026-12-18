import MintzoCore
import MintzoXMPP
import SwiftUI

/// The settings only a group's owners can change (XEP-0045 room configuration).
struct GroupSettingsView: View {
    let model: AppModel
    let room: String
    @Environment(\.dismiss) private var dismiss
    @State private var original: RoomSettings?
    @State private var edited = RoomSettings()
    @State private var isLoading = true
    @State private var isSaving = false
    @State private var failure: String?
    @State private var confirmsBreaking = false

    private var breaksEncryption: Bool { original.map { edited.breaksEncryption(comparedTo: $0) } ?? false }
    private var hasChanges: Bool { original.map { edited.trimmed != $0.trimmed } ?? false }
    private var canSave: Bool { hasChanges && edited.isValid && !isSaving }

    var body: some View {
        Form {
            if edited.name != nil || edited.description != nil {
                Section {
                    if edited.name != nil {
                        TextField("Group name", text: Binding(get: { edited.name ?? "" }, set: { edited.name = $0 }))
                    }
                    if edited.description != nil {
                        TextField(
                            "Description", text: Binding(get: { edited.description ?? "" }, set: { edited.description = $0 }),
                            axis: .vertical
                        )
                        .lineLimit(2...5)
                    }
                }
            }

            Section {
                toggle("Only members can join", \.isMembersOnly)
                toggle("Show in the server's group list", \.isListed)
                toggle("Keep the group when everyone leaves", \.isPersistent)
            } header: {
                Text("Access")
            } footer: {
                Text("A members-only group can be joined only by people an owner or admin added or invited.")
            }

            Section {
                toggle("Everybody can see each other's address", \.showsAddressesToEveryone)
                toggle("Members can invite others", \.membersMayInvite)
                toggle("Members can change the subject", \.membersMayChangeSubject)
                toggle("Only people with a voice can write", \.isModerated)
            } header: {
                Text("Who can do what")
            } footer: {
                if breaksEncryption {
                    Label {
                        Text("Without members-only access and visible addresses, OMEMO can't encrypt messages for everybody in the group.")
                    } icon: {
                        Image(systemName: "lock.open.trianglebadge.exclamationmark")
                    }
                    .foregroundStyle(.orange)
                } else if let failure {
                    Text(verbatim: failure).foregroundStyle(.red)
                } else {
                    Text("Encrypted groups need to be members-only and show addresses, so everybody's keys can be found.")
                }
            }
            if breaksEncryption, let failure {
                Section { Text(verbatim: failure).foregroundStyle(.red) }
            }
        }
        .disabled(isLoading || original == nil)
        .overlay {
            if isLoading {
                ProgressView()
            } else if original == nil {
                ContentUnavailableView {
                    Label("Couldn't load the settings", systemImage: "gearshape.2")
                } description: {
                    Text(verbatim: failure ?? "")
                } actions: {
                    Button("Try again") { Task { await load() } }
                }
                .background(Color(.systemGroupedBackground))
            }
        }
        .navigationTitle("Group settings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if isSaving {
                    ProgressView()
                } else {
                    Button("Save") {
                        if breaksEncryption { confirmsBreaking = true } else { Task { await save() } }
                    }
                    .disabled(!canSave)
                }
            }
        }
        .confirmationDialog("Stop encrypting this group?", isPresented: $confirmsBreaking, titleVisibility: .visible) {
            Button("Save anyway", role: .destructive) { Task { await save() } }
        } message: {
            Text("Mintzo can't encrypt messages for a group that is open to anyone or hides who is in it. Messages in an encrypted group will fail to send until you turn encryption off in the chat menu.")
        }
        .task { await load() }
    }

    @ViewBuilder
    private func toggle(_ title: LocalizedStringKey, _ path: WritableKeyPath<RoomSettings, Bool?>) -> some View {
        if edited[keyPath: path] != nil {
            Toggle(
                title,
                isOn: Binding(get: { edited[keyPath: path] ?? false }, set: { edited[keyPath: path] = $0 }))
        }
    }

    private func load() async {
        guard let rooms = model.rooms else { return }
        isLoading = true
        failure = nil
        defer { isLoading = false }
        do {
            let loaded = try await rooms.settings(of: room)
            original = loaded
            edited = loaded
        } catch {
            failure = groupErrorText(error)
        }
    }

    private func save() async {
        guard let rooms = model.rooms, let original else { return }
        isSaving = true
        failure = nil
        defer { isSaving = false }
        do {
            try await rooms.saveSettings(edited, replacing: original, in: room)
            dismiss()
        } catch {
            failure = groupErrorText(error)
        }
    }
}
