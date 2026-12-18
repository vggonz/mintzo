import SwiftUI

/// Gives a contact a name of the user's own. The name is kept in the roster on the server, so it follows the account
/// to other clients. Leaving it empty goes back to the name the person publishes.
struct RenameContactSheet: View {
    let model: AppModel
    let jid: String

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var published: String?
    @State private var hasLookedUp = false
    @State private var isWorking = false

    init(model: AppModel, jid: String) {
        self.model = model
        self.jid = jid
        _name = State(initialValue: model.rosterName(of: jid) ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(model.displayName(for: jid), text: $name)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit { Task { await save(name) } }
                } header: {
                    Text("Name")
                } footer: {
                    Text("Only you see this name. It is saved in your contact list on the server.")
                }

                Section {
                    Button("Use the name they publish") { Task { await save("") } }
                        .disabled(isWorking || model.rosterName(of: jid) == nil)
                } footer: {
                    publishedLine
                }
            }
            .navigationTitle("Rename contact")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save(name) } }
                        .disabled(isWorking)
                }
            }
            .task {
                published = await model.publishedName(of: jid)
                hasLookedUp = true
            }
        }
    }

    @ViewBuilder
    private var publishedLine: some View {
        if let published {
            Text("They publish: \(published)")
        } else if hasLookedUp {
            Text("They haven't published a name.")
        }
    }

    private func save(_ value: String) async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if await model.renameContact(jid: jid, name: trimmed.isEmpty ? nil : trimmed) {
            dismiss()
        }
    }
}
