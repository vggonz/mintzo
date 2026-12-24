import MintzoCore
import MintzoXMPP
import SwiftUI

/// Joins a group by address (an `xmpp:` link works too), or by picking one from the list of a group service.
struct JoinGroupSheet: View {
    let model: AppModel
    let initialAddress: String
    let initialNickname: String?
    let initialPassword: String
    /// The address cannot be edited when the sheet changes how the user takes part in a group they already know.
    let lockedAddress: Bool
    let onJoined: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var address: String
    @State private var nickname: String
    @State private var password: String
    @State private var isJoining = false
    @State private var errorText: String?

    /// The fields start with what was given, so the first frame already has it instead of waiting for `onAppear`.
    init(
        model: AppModel, initialAddress: String = "", initialNickname: String? = nil, initialPassword: String = "",
        lockedAddress: Bool = false, onJoined: @escaping (String) -> Void
    ) {
        self.model = model
        self.initialAddress = initialAddress
        self.initialNickname = initialNickname
        self.initialPassword = initialPassword
        self.lockedAddress = lockedAddress
        self.onJoined = onJoined
        _address = State(initialValue: initialAddress)
        _nickname = State(initialValue: initialNickname ?? model.rooms?.suggestedNickname ?? "")
        _password = State(initialValue: initialPassword)
    }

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
                ExtensionLog.detail("links: join sheet shown address=\(address.count) nickname=\(nickname.count)")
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
