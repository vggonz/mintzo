import MintzoCore
import MintzoXMPP
import SwiftUI

/// Creates an account on a server that allows it (XEP-0077): asks which server, shows the questions it sends and, once
/// the account exists, hands the address and password back so the caller can sign in.
struct RegisterAccountView: View {
    /// Called with the new address and password; either is `nil` when the server chose it or didn't say.
    let onCreated: (_ address: String?, _ password: String?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var server = ""
    @State private var repeated = ""
    @State private var registrar: AccountRegistrar?
    @State private var form: RegistrationForm?
    @State private var isWorking = false
    @State private var failure: String?
    @FocusState private var serverFocused: Bool

    private var hasPasswordField: Bool { form?.fields.contains { $0.name == "password" && $0.kind == .secret } ?? false }

    var body: some View {
        NavigationStack {
            Group {
                if let form {
                    if form.isSupported { questions(form) } else { unsupported(form) }
                } else {
                    serverStep
                }
            }
            .navigationTitle("Create account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .interactiveDismissDisabled(isWorking)
        .onDisappear { closeRegistrar() }
    }

    // MARK: Step 1: the server

    private var serverStep: some View {
        Form {
            Section {
                TextField("Server", text: $server, prompt: Text(verbatim: "example.org"))
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .focused($serverFocused)
                    .onSubmit { Task { await loadForm() } }
            } header: {
                Text("Where do you want your account?")
            } footer: {
                if let failure {
                    Text(verbatim: failure).foregroundStyle(.red)
                } else {
                    Text("Enter the address of an XMPP server that lets people sign up from an app, such as example.org.")
                }
            }

            Section {
                Button {
                    Task { await loadForm() }
                } label: {
                    HStack {
                        Text("Continue")
                        if isWorking { ProgressView() }
                    }
                }
                .disabled(isWorking || domain == nil)
            }
        }
        .onAppear { serverFocused = true }
    }

    /// The server written in the field, or `nil` when it can't be one. An address like `user@server` counts as `server`.
    private var domain: String? {
        var text = server.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let at = text.lastIndex(of: "@") { text = String(text[text.index(after: at)...]) }
        guard !text.isEmpty, JID(local: nil, domain: text) != nil else { return nil }
        return text
    }

    private func loadForm() async {
        guard let domain, !isWorking else { return }
        isWorking = true
        failure = nil
        defer { isWorking = false }
        let registrar = AccountRegistrar(domain: domain)
        do {
            form = try await registrar.loadForm()
            self.registrar = registrar
        } catch let problem as AccountFailure {
            await registrar.close()
            switch problem {
            case .notOffered, .notAllowed:
                failure = String(localized: "This server doesn't let people create an account from an app.")
            default:
                failure = problem.localizedText
            }
        } catch {
            await registrar.close()
            failure = error.localizedDescription
        }
    }

    // MARK: Step 2: the questions

    private func questions(_ form: RegistrationForm) -> some View {
        Form {
            if !form.instructions.isEmpty {
                Section { Text(verbatim: form.instructions).font(.subheadline) }
            }

            Section {
                ForEach(form.fields) { field in
                    fieldView(field)
                }
                if hasPasswordField {
                    SecureField("Repeat the password", text: $repeated).textContentType(.newPassword)
                }
            } header: {
                Text(verbatim: registrar?.domain ?? "")
            } footer: {
                if let failure { Text(verbatim: failure).foregroundStyle(.red) }
            }

            Section {
                Button {
                    Task { await submit() }
                } label: {
                    HStack {
                        Text("Create account")
                        if isWorking { ProgressView() }
                    }
                }
                .disabled(isWorking || !form.missingRequiredFields.isEmpty || (hasPasswordField && repeated != form.value(of: "password")))
            }
        }
    }

    @ViewBuilder
    private func fieldView(_ field: RegistrationField) -> some View {
        let label = registrationLabel(field)
        switch field.kind {
        case .text:
            TextField(text: binding(for: field)) { Text(verbatim: label) }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(field.name == "email" ? .emailAddress : .default)
        case .secret:
            SecureField(text: binding(for: field)) { Text(verbatim: label) }
                .textContentType(.newPassword)
        case .choice:
            Picker(selection: binding(for: field)) {
                ForEach(field.options, id: \.value) { Text(verbatim: $0.label).tag($0.value) }
            } label: {
                Text(verbatim: label)
            }
        case .toggle:
            Toggle(isOn: Binding(
                get: { field.value == "1" },
                set: { form?.set($0 ? "1" : "0", for: field.name) }
            )) { Text(verbatim: label) }
        case .note:
            Text(verbatim: field.value.isEmpty ? label : field.value).font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func binding(for field: RegistrationField) -> Binding<String> {
        Binding(
            get: { form?.value(of: field.name) ?? "" },
            set: { form?.set($0, for: field.name) })
    }

    /// Standard questions are translated; anything else is shown as the server wrote it.
    private func registrationLabel(_ field: RegistrationField) -> String {
        let text = NSLocalizedString(field.label, comment: "")
        return field.isRequired ? text : text + " " + String(localized: "(optional)")
    }

    private func submit() async {
        guard let registrar, let form, !isWorking else { return }
        isWorking = true
        failure = nil
        defer { isWorking = false }
        do {
            let account = try await registrar.submit(form)
            closeRegistrar()
            onCreated(account.jid, account.password)
            dismiss()
        } catch let problem as AccountFailure {
            failure = problem.localizedText
        } catch {
            failure = error.localizedDescription
        }
    }

    // MARK: Servers that need more

    private func unsupported(_ form: RegistrationForm) -> some View {
        Form {
            Section {
                Label {
                    Text("This server asks for something Mintzo can't do yet, such as solving a CAPTCHA or confirming through a web page.")
                } icon: {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                if !form.instructions.isEmpty {
                    Text(verbatim: form.instructions).font(.subheadline).textSelection(.enabled)
                }
            } footer: {
                Text("Create the account on the server's website, then sign in here with it.")
            }
            Section {
                Button("Choose another server") {
                    closeRegistrar()
                    self.form = nil
                }
            }
        }
    }

    private func closeRegistrar() {
        guard let registrar else { return }
        self.registrar = nil
        Task { await registrar.close() }
    }
}
