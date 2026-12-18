import MintzaCore
import SwiftUI

/// Password and account removal, which only some servers allow (XEP-0077).
struct ManageAccountView: View {
    let model: AppModel
    let launch: AppLaunch

    var body: some View {
        Form {
            Section {
                NavigationLink("Change password") { ChangePasswordView(model: model) }
            }
            Section {
                NavigationLink {
                    DeleteAccountView(model: model, launch: launch)
                } label: {
                    Text("Delete account").foregroundStyle(.red)
                }
            } footer: {
                Text("Deleting your account removes it from the server for good.")
            }
        }
        .navigationTitle("Manage account")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ChangePasswordView: View {
    let model: AppModel
    @State private var password = ""
    @State private var repeated = ""
    @State private var isWorking = false
    @State private var failure: String?
    @State private var isDone = false

    private var mismatch: Bool { !repeated.isEmpty && password != repeated }
    private var canSave: Bool {
        !password.isEmpty && password == repeated && model.connectionStatus.isConnected && !isWorking && !isDone
    }

    var body: some View {
        Form {
            Section {
                SecureField("New password", text: $password).textContentType(.newPassword)
                SecureField("Repeat the new password", text: $repeated).textContentType(.newPassword)
            } footer: {
                if mismatch {
                    Text("The passwords don't match.").foregroundStyle(.red)
                } else if !model.connectionStatus.isConnected {
                    Text("Connect to the server to change your password.")
                } else if let failure {
                    Text(verbatim: failure).foregroundStyle(.red)
                } else if isDone {
                    Text("Your password was changed. Other devices will ask for the new one.")
                } else {
                    Text("Choose a password you don't use anywhere else.")
                }
            }

            Section {
                Button {
                    Task { await save() }
                } label: {
                    HStack {
                        Text("Change password")
                        if isWorking { ProgressView() }
                    }
                }
                .disabled(!canSave)
            }
        }
        .navigationTitle("Change password")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func save() async {
        isWorking = true
        failure = nil
        defer { isWorking = false }
        do {
            try await model.changePassword(to: password)
            isDone = true
            password = ""
            repeated = ""
        } catch {
            failure = accountErrorText(error)
        }
    }
}

/// Asks for the address to be typed before the account is deleted, as there is no way back.
struct DeleteAccountView: View {
    let model: AppModel
    let launch: AppLaunch
    @State private var typed = ""
    @State private var isWorking = false
    @State private var failure: String?

    private var matches: Bool {
        typed.trimmingCharacters(in: .whitespaces).lowercased() == model.myJid.lowercased()
    }

    var body: some View {
        Form {
            Section {
                Text("Your account, your contacts list and your messages stored on the server will be deleted. Chats stored on this device will be removed too. This can't be undone.")
            }

            Section {
                TextField(text: $typed) { Text(verbatim: model.myJid) }
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.emailAddress)
            } header: {
                Text("Type your address to confirm")
            } footer: {
                if let failure { Text(verbatim: failure).foregroundStyle(.red) }
            }

            Section {
                Button(role: .destructive) {
                    Task { await delete() }
                } label: {
                    HStack {
                        Text("Delete account for good")
                        if isWorking { ProgressView() }
                    }
                }
                .disabled(!matches || isWorking || !model.connectionStatus.isConnected)
            }
        }
        .navigationTitle("Delete account")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func delete() async {
        isWorking = true
        failure = nil
        defer { isWorking = false }
        if let problem = await launch.deleteAccount() {
            failure = problem.localizedText
        }
    }
}

/// What the server keeps in the message archive, which is also where history on new devices comes from (XEP-0313).
struct ArchiveSettingsView: View {
    let model: AppModel
    @State private var policy: ArchivePolicy?
    @State private var isWorking = false
    @State private var failure: String?

    var body: some View {
        Form {
            Section {
                ForEach(ArchivePolicy.allCases, id: \.self) { option in
                    Button {
                        Task { await choose(option) }
                    } label: {
                        HStack {
                            Text(verbatim: option.localizedText).foregroundStyle(.primary)
                            Spacer()
                            if policy == option { Image(systemName: "checkmark").foregroundStyle(.tint) }
                        }
                    }
                    .disabled(isWorking || policy == nil)
                    .accessibilityAddTraits(policy == option ? .isSelected : [])
                }
            } header: {
                Text("Keep on the server")
            } footer: {
                if let failure {
                    Text(verbatim: failure).foregroundStyle(.red)
                } else {
                    Text("The server archive lets Mintza load earlier messages and catch up after being offline. Choosing \"Nothing\" stops that for new messages.")
                }
            }
        }
        .overlay { if policy == nil && failure == nil { ProgressView() } }
        .navigationTitle("Message archive")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        do {
            policy = try await model.archivePolicy()
        } catch {
            failure = accountErrorText(error)
        }
    }

    private func choose(_ option: ArchivePolicy) async {
        guard option != policy else { return }
        isWorking = true
        failure = nil
        defer { isWorking = false }
        do {
            try await model.setArchivePolicy(option)
            policy = option
        } catch {
            failure = accountErrorText(error)
        }
    }
}
