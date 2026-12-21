import MintzoCore
import MintzoXMPP
import SwiftUI

/// Joins a group by address (an `xmpp:` link works too), or by picking one from the list of a group service.
struct JoinGroupSheet: View {
    let model: AppModel
    var initialAddress = ""
    var initialNickname: String?
    var initialPassword = ""
    /// The address cannot be edited when the sheet changes how the user takes part in a group they already know.
    var lockedAddress = false
    let onJoined: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var nickname = ""
    @State private var password = ""
    @State private var isJoining = false
    @State private var errorText: String?

    private var canJoin: Bool {
        !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !nickname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isJoining
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("group@conference.example.org", text: $address)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.emailAddress)
                        .disabled(lockedAddress)
                    if !lockedAddress {
                        NavigationLink {
                            BrowseGroupsView(
                                model: model, initialService: RoomBrowse.serviceAddress(from: address) ?? ""
                            ) { address = $0 }
                        } label: {
                            Label("Browse channels and groups", systemImage: "magnifyingglass")
                        }
                    }
                } header: {
                    Text("Group address")
                }

                Section {
                    TextField("Nickname", text: $nickname)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Password (optional)", text: $password)
                } header: {
                    Text("How you appear")
                } footer: {
                    if let errorText {
                        Text(verbatim: errorText).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Join a group or channel")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isJoining {
                        ProgressView()
                    } else {
                        Button("Join", action: join).disabled(!canJoin)
                    }
                }
            }
            .onAppear {
                if address.isEmpty { address = initialAddress }
                if password.isEmpty { password = initialPassword }
                if nickname.isEmpty { nickname = initialNickname ?? model.rooms?.suggestedNickname ?? "" }
            }
        }
        .interactiveDismissDisabled(isJoining)
    }

    private func join() {
        guard let rooms = model.rooms else { return }
        isJoining = true
        errorText = nil
        Task {
            defer { isJoining = false }
            do {
                let jid = try RoomService.normalize(address)
                try await rooms.join(room: jid, nickname: nickname, password: password)
                dismiss()
                onJoined(jid)
            } catch is CancellationError {
                return
            } catch {
                errorText = groupErrorText(error)
            }
        }
    }
}
