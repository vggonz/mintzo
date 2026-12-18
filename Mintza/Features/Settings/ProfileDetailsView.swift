import MintzaCore
import SwiftUI

/// Edits the optional details of the user's vCard (XEP-0054 / XEP-0292).
struct ProfileDetailsView: View {
    let model: AppModel
    @State private var card = ContactCard()
    @State private var loaded: ContactCard?
    @State private var isLoading = true
    @State private var isSaving = false
    @State private var failure: String?
    @State private var didSave = false

    private var hasChanges: Bool { loaded.map { card.trimmed != $0.trimmed } ?? false }
    private var birthdayIsValid: Bool { ContactCard.isValidBirthday(card.birthday) }
    private var canSave: Bool {
        loaded != nil && hasChanges && birthdayIsValid && !isSaving && model.connectionStatus.isConnected
    }

    var body: some View {
        Form {
            Section {
                TextField("Full name", text: $card.fullName).textContentType(.name)
                TextField("Nickname", text: $card.nickname).textContentType(.nickname)
                TextField("Birthday (YYYY-MM-DD)", text: $card.birthday)
                    .keyboardType(.numbersAndPunctuation)
                    .foregroundStyle(birthdayIsValid ? Color.primary : Color.red)
            } footer: {
                if !birthdayIsValid { Text("Write the birthday as year-month-day, for example 1990-04-23.").foregroundStyle(.red) }
            }

            Section {
                TextField("Email", text: $card.email)
                    .textContentType(.emailAddress)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Phone", text: $card.phone).textContentType(.telephoneNumber).keyboardType(.phonePad)
                TextField("Website", text: $card.website)
                    .textContentType(.URL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }

            Section {
                TextField("Organization", text: $card.organization).textContentType(.organizationName)
                TextField("Job title", text: $card.title).textContentType(.jobTitle)
            }

            Section {
                TextField("About me", text: $card.note, axis: .vertical).lineLimit(3...8)
            } footer: {
                if let failure {
                    Text(verbatim: failure).foregroundStyle(.red)
                } else if didSave {
                    Text("Saved.")
                } else if !model.connectionStatus.isConnected {
                    Text("Connect to the server to change your details.")
                } else {
                    Text("Everything on this page is visible to your contacts.")
                }
            }
        }
        .disabled(loaded == nil)
        .overlay {
            if isLoading {
                ProgressView()
            } else if loaded == nil {
                ContentUnavailableView {
                    Label("Couldn't load your details", systemImage: "person.crop.circle.badge.exclamationmark")
                } description: {
                    Text(verbatim: failure ?? "")
                } actions: {
                    Button("Try again") { Task { await load() } }
                }
                .background(Color(.systemGroupedBackground))
            }
        }
        .navigationTitle("Personal details")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { Task { await save() } }.disabled(!canSave)
            }
        }
        .onChange(of: hasChanges) { if hasChanges { didSave = false } }
        .task { await load() }
    }

    private func load() async {
        isLoading = true
        failure = nil
        defer { isLoading = false }
        do {
            let fetched = try await model.ownCard()
            card = fetched
            loaded = fetched
        } catch {
            failure = accountErrorText(error)
        }
    }

    private func save() async {
        isSaving = true
        failure = nil
        defer { isSaving = false }
        let trimmed = card.trimmed
        do {
            try await model.saveOwnCard(trimmed)
            card = trimmed
            loaded = trimmed
            didSave = true
        } catch {
            failure = accountErrorText(error)
        }
    }
}
