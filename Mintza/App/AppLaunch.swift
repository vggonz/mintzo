import MintzaCore
import MintzaXMPP
import Observation
import SwiftUI
import UIKit

/// Decides what the app shows (sign-in, live account or demo) and ties the connection to the app lifecycle.
@MainActor
@Observable
final class AppLaunch {
    enum Phase {
        case launching
        case needsLogin
        case ready(AppModel)
        case failed(String)
    }

    enum SignInError: Equatable {
        case address(LoginAddressError)
        case emptyPassword
        case connection(ConnectionFailure)
        case storage(String)
    }

    private(set) var phase: Phase = .launching
    private(set) var suggestedAddress = ""
    private(set) var isSigningOut = false
    /// Connection log of the last failed sign-in, so the user can see (and share) why it failed.
    private(set) var signInDetails: String?

    @ObservationIgnored private var store: ChatStore?
    @ObservationIgnored private let grace = BackgroundGrace()
    @ObservationIgnored private let notifications = LocalNotifications()

    // MARK: Start-up

    func bootstrap() async {
        guard case .launching = phase else { return }
        do {
            let store = ChatStore(database: try MintzaDatabase.open(at: try Self.databaseURL()))
            self.store = store
            let accounts = try await store.accounts()
            suggestedAddress = accounts.first?.jid ?? ""
            for account in accounts {
                if let password = CredentialVault.password(for: account.jid) {
                    let session = makeSession(account: account, password: password, store: store)
                    let model = AppModel(store: store, account: account, session: session, notifications: notifications)
                    model.start()
                    session.start()
                    phase = .ready(model)
                    return
                }
            }
            phase = .needsLogin
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    // MARK: Account

    func signIn(address: String, password: String) async -> SignInError? {
        signInDetails = nil
        let jid: JID
        do {
            jid = try LoginAddress.parse(address)
        } catch let error as LoginAddressError {
            return .address(error)
        } catch {
            return .address(.invalid)
        }
        guard !password.isEmpty else { return .emptyPassword }
        guard let store else { return .storage("The database is not available") }

        do {
            let isNew = try await store.accounts().allSatisfy { $0.jid != jid.bareString }
            let account = try await store.upsertAccount(jid: jid.bareString)
            let session = makeSession(account: account, password: password, store: store)
            if let failure = await session.signIn() {
                signInDetails = session.logText
                await session.stop()
                if isNew, let id = account.id { try? await store.removeAccount(id: id) }
                return .connection(failure)
            }

            let model = AppModel(store: store, account: account, session: session, notifications: notifications)
            do {
                try CredentialVault.save(password, for: account.jid)
            } catch {
                model.errorMessage = String(
                    localized: "Signed in, but the password couldn't be saved in the Keychain (\(error.localizedDescription)). You'll need to sign in again next time.")
            }
            model.start()
            phase = .ready(model)
            return nil
        } catch {
            return .storage(error.localizedDescription)
        }
    }

    func signOut() async {
        guard case .ready(let model) = phase, let session = model.session else { return }
        isSigningOut = true
        grace.cancel()
        model.stopObserving()
        await session.stop()
        CredentialVault.delete(for: model.myJid)
        try? await model.store.removeAccount(id: model.accountId)
        suggestedAddress = model.myJid
        isSigningOut = false
        phase = .needsLogin
    }

    // MARK: Demo

    func tryDemo() async {
        do {
            let demo = try await AppModel.makeDemo()
            demo.start()
            phase = .ready(demo)
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    func leaveDemo() {
        guard case .ready(let model) = phase, model.isDemo else { return }
        model.stopObserving()
        phase = .needsLogin
    }

    // MARK: Lifecycle

    func scenePhaseChanged(_ scenePhase: ScenePhase) {
        guard case .ready(let model) = phase else { return }
        if scenePhase == .active || scenePhase == .background {
            model.setAppActive(scenePhase == .active)
        }
        guard let session = model.session else { return }
        switch scenePhase {
        case .active:
            grace.cancel()
            session.resume()
            session.setAppActive(true)
        case .background:
            session.setAppActive(false)
            grace.begin { await session.suspend() }
        default:
            break
        }
    }

    // MARK: Helpers

    private func makeSession(account: Account, password: String, store: ChatStore) -> XMPPAccountSession {
        XMPPAccountSession(
            accountId: account.id ?? 0, jid: account.jid, password: password, store: store, appInfo: Self.appInfo)
    }

    private static var appInfo: XMPPAccountSession.AppInfo {
        let info = Bundle.main.infoDictionary
        let device = UIDevice.current
        return XMPPAccountSession.AppInfo(
            name: info?["CFBundleName"] as? String ?? "Mintza",
            version: info?["CFBundleShortVersionString"] as? String ?? "0",
            os: "\(device.systemName) \(device.systemVersion)")
    }

    private static func databaseURL() throws -> URL {
        let directory = URL.applicationSupportDirectory.appending(path: "Mintza", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        return directory.appending(path: "mintza.sqlite")
    }
}
