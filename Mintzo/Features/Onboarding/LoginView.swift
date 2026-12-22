import MintzoCore
import SwiftUI

struct LoginView: View {
    let launch: AppLaunch

    @State private var address = ""
    @State private var password = ""
    @State private var isSigningIn = false
    @State private var error: AppLaunch.SignInError?
    @State private var showsRegistration = false
    @FocusState private var focus: Field?

    private enum Field { case address, password }

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                header
                VStack(spacing: 12) {
                    TextField("Address", text: $address, prompt: Text(verbatim: "you@example.org"))
                        .textContentType(.username)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.next)
                        .focused($focus, equals: .address)
                        .onSubmit { focus = .password }
                        .fieldStyle()
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                        .submitLabel(.go)
                        .focused($focus, equals: .password)
                        .onSubmit(signIn)
                        .fieldStyle()
                    if let error {
                        Text(verbatim: message(for: error))
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if case .connection = error, let details = launch.signInDetails {
                            connectionDetails(details)
                        }
                    }
                }
                Button(action: signIn) {
                    ZStack {
                        Text("Sign in").opacity(isSigningIn ? 0 : 1)
                        if isSigningIn { ProgressView() }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.brandFill)
                .controlSize(.large)
                .disabled(isSigningIn)

                Button("Create an account") { showsRegistration = true }
                    .font(.subheadline)
                    .disabled(isSigningIn)

                VStack(spacing: 14) {
                    Text("Your password is stored only in this device's Keychain.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("Explore with sample data") { Task { await launch.tryDemo() } }
                        .font(.subheadline)
                        .disabled(isSigningIn)
                }
            }
            .padding(24)
            .frame(maxWidth: 480)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .sheet(isPresented: $showsRegistration) {
            RegisterAccountView { newAddress, newPassword in
                if let newAddress { address = newAddress }
                if let newPassword { password = newPassword }
                if newAddress != nil, newPassword != nil { signIn() }
            }
        }
        .onAppear {
            if address.isEmpty { address = launch.suggestedAddress }
            focus = address.isEmpty ? .address : .password
        }
    }

    private var header: some View {
        VStack(spacing: 10) {
            Image(systemName: "bubble.left.and.bubble.right.fill")
                .font(.system(size: 38))
                .foregroundStyle(.white)
                .frame(width: 84, height: 84)
                .background(Theme.brandFill.gradient, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .accessibilityHidden(true)
            Text(verbatim: "Mintzo").font(.largeTitle.bold())
            Text("Private messaging on any XMPP server.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.top, 40)
    }

    private func connectionDetails(_ text: String) -> some View {
        DisclosureGroup("Connection details") {
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: text)
                    .font(.caption2.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ShareLink(item: text) {
                    Label("Share connection log", systemImage: "square.and.arrow.up")
                        .font(.footnote)
                }
            }
            .padding(.top, 6)
        }
        .font(.footnote)
    }

    private func signIn() {
        guard !isSigningIn else { return }
        isSigningIn = true
        error = nil
        focus = nil
        Task {
            error = await launch.signIn(address: address, password: password)
            isSigningIn = false
        }
    }

    private func message(for error: AppLaunch.SignInError) -> String {
        switch error {
        case .address(.empty):
            String(localized: "Enter your XMPP address.")
        case .address(.missingUser):
            String(localized: "The address must look like user@server.")
        case .address(.invalid):
            String(localized: "That doesn't look like a valid address.")
        case .emptyPassword:
            String(localized: "Enter your password.")
        case .connection(let failure):
            failure.userMessage
        case .storage(let text):
            String(localized: "Couldn't open the local database: \(text)")
        }
    }
}

private extension View {
    func fieldStyle() -> some View {
        padding(14)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
