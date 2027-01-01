import MintzoCalls
import MintzoCore
import MintzoXMPP
import Observation
import SwiftUI
import UIKit

/// Decides what the app shows (sign-in, live account or demo) and ties the connection to the app lifecycle.
@MainActor
@Observable
final class AppLaunch {
    /// One for the whole process: a call push can start the app with no window, and the scene that shows up later has
    /// to find the account that push brought up.
    static let shared = AppLaunch()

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
        case storage
    }

    /// What the person is told when the local database can't be opened; the cause goes to the log.
    static var storageFailureText: String {
        String(localized: "Mintzo couldn't open its data on this device. Close the app and open it again.")
    }

    private(set) var phase: Phase = .launching
    private(set) var suggestedAddress = ""
    private(set) var isSigningOut = false
    /// Connection log of the last failed sign-in, so the user can see (and share) why it failed.
    private(set) var signInDetails: String?

    @ObservationIgnored private var store: ChatStore?
    @ObservationIgnored private var attachmentFiles: AttachmentFiles?
    @ObservationIgnored private var avatarFiles: AttachmentFiles?
    @ObservationIgnored private let grace = BackgroundGrace()
    @ObservationIgnored private let notifications = LocalNotifications()
    @ObservationIgnored private var isCallActive = false
    @ObservationIgnored private var isInBackground = false
    @ObservationIgnored private var bootstrapTask: Task<Void, Never>?
    /// Holds the connection (and the process) while the account takes over the calls a push announced.
    @ObservationIgnored private var wakeTask: Task<Void, Never>?
    @ObservationIgnored private var isWakingForCall = false
    @ObservationIgnored private let wakeHold = BackgroundGrace(duration: .seconds(30))
    /// Hears the notification extension (a separate process) when it stores messages while the app is running.
    @ObservationIgnored private var extensionSignal: DatabaseChangeSignal.Observer?
    /// A link that arrived before there was an account to open it with. It waits for the sign-in only while the app
    /// stays open; it is never stored.
    @ObservationIgnored private var queuedLink: IncomingLink?

    // MARK: Links

    /// Handles an `xmpp:` URL, whether it came from another app, from the system or from a message.
    func open(url: URL) {
        let text = url.absoluteString
        let incoming = IncomingLink(link: XMPPLink.parse(text))
        let reading = incoming.link == nil ? "unreadable" : "read"
        if case .ready(let model) = phase {
            ExtensionLog.add("links: tap \(reading), handed to the chat list")
            model.pendingLink = incoming
        } else {
            ExtensionLog.add("links: tap \(reading), waits for the sign-in")
            queuedLink = incoming
        }
    }

    private func deliverQueuedLink(to model: AppModel) {
        guard let link = queuedLink else { return }
        queuedLink = nil
        model.pendingLink = link
    }

    // MARK: Start-up

    /// Makes the app the notification delegate; called as the app finishes launching, before any window exists.
    func installNotificationDelegate() {
        notifications.install()
    }

    /// Starts the app up once, however many ask: the window does when it appears, and a call push does when it starts
    /// the app without one.
    func bootstrap() async {
        if bootstrapTask == nil {
            bootstrapTask = Task { [self] in
                await startUp()
                // Nothing was decided (the Keychain was out of reach): whoever asks next tries again.
                if case .launching = phase { bootstrapTask = nil }
            }
        }
        await bootstrapTask?.value
    }

    private func startUp() async {
        guard case .launching = phase else { return }
        do {
            try SharedContainer.prepare()
            let store = try self.store ?? ChatStore(database: try MintzoDatabase.open(at: SharedContainer.databaseURL))
            self.store = store
            SharedSettings.mirror(
                showsNotificationPreviews: Preferences.showsNotificationPreviews,
                usesOMEMOByDefault: Preferences.usesOMEMOByDefault,
                notificationKinds: Preferences.notificationKinds)
            extensionSignal = DatabaseChangeSignal.Observer { [weak self] in
                Task {
                    try? await store.notifyExternalChanges()
                    // The share extension may have left messages for the app to send.
                    await self?.sendQueuedMessages()
                }
            }
            attachmentFiles = try attachmentFiles ?? Self.openAttachmentFiles()
            avatarFiles = try avatarFiles ?? Self.openAvatarFiles()
            // Housekeeping can wait until the first screen is up.
            defer { Task { [self] in await sweepAttachmentFiles(olderThan: 3600) } }
            let accounts = try await store.accounts()
            suggestedAddress = accounts.first?.jid ?? ""
            for account in accounts {
                if let password = CredentialVault.password(for: account.jid) {
                    let (session, model) = makeLiveModel(account: account, password: password, store: store)
                    model.start()
                    // Started in the background (a refresh), the app does not go online: nothing would end the
                    // connection when iOS freezes the process, which would be left holding a session the notification
                    // extension can never take over. The scene becoming active starts it.
                    if UIApplication.shared.applicationState != .background { session.start() }
                    phase = .ready(model)
                    deliverQueuedLink(to: model)
                    return
                }
            }
            // Started in the background (by a call push) before the first unlock after a restart, the Keychain can't
            // be read yet. That is no reason to ask for the password: the window decides when it appears.
            if !accounts.isEmpty, UIApplication.shared.applicationState == .background { return }
            phase = .needsLogin
        } catch {
            ExtensionLog.add("start-up: failed (\(error.localizedDescription))")
            phase = .failed(Self.storageFailureText)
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
        guard let store else { return .storage }

        do {
            let isNew = try await store.accounts().allSatisfy { $0.jid != jid.bareString }
            let account = try await store.upsertAccount(jid: jid.bareString)
            let (session, model) = makeLiveModel(account: account, password: password, store: store)
            if let failure = await session.signIn() {
                signInDetails = session.logText
                await session.stop()
                if isNew, let id = account.id { try? await store.removeAccount(id: id) }
                return .connection(failure)
            }

            do {
                try CredentialVault.save(password, for: account.jid)
            } catch {
                model.errorMessage = String(
                    localized: "Signed in, but the password couldn't be saved in the Keychain (\(error.localizedDescription)). You'll need to sign in again next time.")
            }
            model.start()
            phase = .ready(model)
            deliverQueuedLink(to: model)
            return nil
        } catch {
            ExtensionLog.add("sign-in: local storage failed (\(error.localizedDescription))")
            return .storage
        }
    }

    func signOut() async {
        guard case .ready(let model) = phase, let session = model.session else { return }
        await endSession(of: model, session: session, suggesting: model.myJid)
    }

    /// Removes the account from the server, then from this device. Nothing local changes when the server refuses.
    func deleteAccount() async -> AccountFailure? {
        guard case .ready(let model) = phase, let session = model.session else { return .notOffered }
        do {
            try await session.deleteAccountOnServer()
        } catch let failure as AccountFailure {
            return failure
        } catch {
            return .other(error.localizedDescription)
        }
        await endSession(of: model, session: session, suggesting: "", unregistersPush: false)
        return nil
    }

    private func endSession(
        of model: AppModel, session: XMPPAccountSession, suggesting address: String, unregistersPush: Bool = true
    ) async {
        isSigningOut = true
        grace.cancel()
        isCallActive = false
        model.stopObserving()
        BackgroundRefresh.cancel()
        // The server keeps pushing to this phone until told otherwise. A deleted account has nothing left to tell.
        if unregistersPush { await session.removePushRegistration() }
        await session.stop()
        CredentialVault.delete(for: model.myJid)
        try? await model.store.removeAccount(id: model.accountId)
        await sweepAttachmentFiles(olderThan: 0)
        ConversationDonor.forgetAll()
        if let avatarFiles { try? FileManager.default.removeItem(at: avatarFiles.directory) }
        avatarFiles = try? Self.openAvatarFiles()
        suggestedAddress = address
        queuedLink = nil
        Preferences.ownStatus = OwnStatus()
        isSigningOut = false
        phase = .needsLogin
    }

    // MARK: Files

    /// Deletes the files no message refers to any more (taken back by their sender, or left by a removed account).
    /// Files younger than `grace` seconds stay, as one may be about to be attached.
    private func sweepAttachmentFiles(olderThan grace: TimeInterval) async {
        guard let store, let files = attachmentFiles, let names = try? await store.referencedFileNames() else { return }
        _ = await Task.detached(priority: .utility) { files.removeUnreferenced(keeping: names, olderThan: grace) }.value
    }

    // MARK: Demo

    func tryDemo() async {
        do {
            let demo = try await AppModel.makeDemo()
            demo.start()
            phase = .ready(demo)
            deliverQueuedLink(to: demo)
        } catch {
            ExtensionLog.add("demo: failed (\(error.localizedDescription))")
            phase = .failed(Self.storageFailureText)
        }
    }

    func leaveDemo() {
        guard case .ready(let model) = phase, model.isDemo else { return }
        model.stopObserving()
        queuedLink = nil
        phase = .needsLogin
    }

    // MARK: Lifecycle

    func scenePhaseChanged(_ scenePhase: ScenePhase) {
        SharedSettings.mirror(
            showsNotificationPreviews: Preferences.showsNotificationPreviews,
            usesOMEMOByDefault: Preferences.usesOMEMOByDefault,
            notificationKinds: Preferences.notificationKinds)
        if scenePhase == .active {
            MintzoDatabase.resumeAll()
            // What the notification extension stored while the app was away.
            if let store { Task { try? await store.notifyExternalChanges() } }
            // A start-up in the background may have left the decision to the window (see `startUp`).
            if case .launching = phase { Task { await bootstrap() } }
        }
        guard case .ready(let model) = phase else { return }
        if scenePhase == .active || scenePhase == .background {
            model.setAppActive(scenePhase == .active)
        }
        guard let session = model.session else { return }
        switch scenePhase {
        case .active:
            isInBackground = false
            grace.cancel()
            // Not while signing out: the session is stopped, and `start()` would bring it back up.
            if !isSigningOut { session.start() }
            session.resume()
            session.setAppActive(true)
        case .background:
            isInBackground = true
            BackgroundRefresh.schedule()
            // A call keeps the connection up (the audio background mode keeps the app running), and so does
            // taking over the calls a push announced.
            guard !isCallActive, !isWakingForCall else { return }
            session.setAppActive(false)
            beginGrace(for: session)
        default:
            break
        }
    }

    private func beginGrace(for session: XMPPAccountSession) {
        grace.begin(
            onExpiry: { [weak self] in self?.letGoBeforeSuspension("the time ran out") },
            suspend: { [weak self] in await self?.suspendConnection(session) })
    }

    /// Drops the connection, then lets go of the database: a process suspended while it holds a lock on a database in
    /// the shared container is killed by iOS. Not when the app came back to the foreground in the meantime.
    private func suspendConnection(_ session: XMPPAccountSession) async {
        await session.suspend()
        if isInBackground { letGoBeforeSuspension("the connection was dropped") }
    }

    /// Lets go of the database and of every file lock. What was still holding a lock is written to the log, so a
    /// 0xDEAD10CC crash can be traced to it.
    private func letGoBeforeSuspension(_ reason: String) {
        guard !isCallActive, !isWakingForCall else { return }
        let locks = ProcessLock.heldCount
        MintzoDatabase.suspendAll()
        if locks > 0 { ExtensionLog.add("suspend: let go of \(locks) file lock(s) still held (\(reason))") }
    }

    /// A call started or ended. When the last one ends while the app is in the background, the usual grace period starts.
    private func callActivityChanged(_ active: Bool, session: XMPPAccountSession) {
        isCallActive = active
        if active {
            grace.cancel()
            if isInBackground { session.setAppActive(true) }
            return
        }
        guard isInBackground, !isWakingForCall else { return }
        session.setAppActive(false)
        beginGrace(for: session)
    }

    // MARK: Calls from a push

    /// A call push started the app, or reached it in the background: the system is ringing for the call already, and
    /// the account has to come up to take it over. Without a window nothing else would start the app, so this does.
    func wakeForCall() {
        guard wakeTask == nil else { return }
        isWakingForCall = true
        grace.cancel()
        wakeHold.begin {}
        wakeTask = Task { [self] in
            await takeOverPushedCalls()
            isWakingForCall = false
            wakeTask = nil
            wakeHold.cancel()
            guard isInBackground, !isCallActive, case .ready(let model) = phase, let session = model.session else { return }
            session.setAppActive(false)
            beginGrace(for: session)
        }
    }

    private func takeOverPushedCalls() async {
        let background = UIApplication.shared.applicationState == .background
        if background { isInBackground = true }
        grace.cancel()
        MintzoDatabase.resumeAll()
        await bootstrap()
        guard case .ready(let model) = phase, let session = model.session, let calls = model.calls else {
            // No account to answer for (none signed in, or the Keychain is still locked).
            CallKitHost.shared.endAllPending()
            return
        }
        if background { model.setAppActive(false) }
        session.setAppActive(true)
        if !isSigningOut { session.start() }
        session.resume()
        let deadline = ContinuousClock.now + .seconds(20)
        while session.status != .connected, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(250))
        }
        guard session.status == .connected else {
            calls.dropPushedCalls()
            return
        }
        calls.adoptPushedCalls()
        // Opening the sessions takes a moment, and the connection has to be there for them.
        try? await Task.sleep(for: .seconds(2))
    }

    // MARK: Background refresh

    /// Catches up with the archive while iOS has the app awake in the background, and announces what is new with local
    /// notifications. Returns whether the run went through (finding nothing new counts).
    func catchUpInBackground() async -> Bool {
        // In the foreground the live session already shows everything; with a connection up in the background (a call,
        // or the grace period) it reads what arrives.
        guard UIApplication.shared.applicationState != .active, !liveSessionOwnsDatabase else { return true }
        defer { releaseDatabaseInBackground() }
        do {
            try SharedContainer.prepare()
            MintzoDatabase.resumeAll()
            let store = try self.store ?? ChatStore(database: try MintzoDatabase.open(at: SharedContainer.databaseURL))
            self.store = store
            guard let account = try await store.accounts().first(where: \.isEnabled), let accountId = account.id else {
                ExtensionLog.add("refresh: no account is signed in")
                BackgroundRefresh.cancel()
                return true
            }
            guard let password = CredentialVault.password(for: account.jid) else {
                ExtensionLog.add("refresh: the password is not available (device locked since start?)")
                return true
            }
            let catchUp = PushCatchUp(
                accountId: accountId, jid: account.jid, password: password, store: store,
                lockURL: SharedContainer.omemoLockURL,
                streamStateURL: SharedContainer.isShared ? SharedContainer.streamStateURL : nil,
                streamLockURL: SharedContainer.isShared ? SharedContainer.streamLockURL : nil,
                appInfo: Self.appInfo, log: { ExtensionLog.add("refresh: \($0)") })
            // A call found minutes or hours late would not ring any more, so none is handed over.
            let outcome = try await catchUp.run(timeout: 20)
            ExtensionLog.add("refresh: \(outcome.notices.count) new message(s); \(outcome.stats.description)")
            // The app's own setting: the notification extension's copy is empty in builds without the App Group.
            let plans = await NoticePlans.make(
                from: outcome.notices, store: store, accountId: accountId,
                showsPreview: Preferences.showsNotificationPreviews, kinds: Preferences.notificationKinds)
            let counted = try? await store.badgeCount(accountId: accountId, global: Preferences.notificationKinds)
            let badge = counted.map { $0 + SharedSettings.badgeLedger.genericAlerts }
            await notifications.announce(PushPlanner.backgroundAlerts(news: plans), badge: badge)
            // A push for what was found here may still be on its way: the extension must see it was dealt with.
            if outcome.stats.stored > 0 || !outcome.notices.isEmpty { SharedSettings.alertLedger.record() }
            return true
        } catch {
            let reason = (error as? PushCatchUp.Failure)?.description ?? String(describing: type(of: error))
            ExtensionLog.add("refresh: failed (\(reason))")
            return false
        }
    }

    /// Lets go of the database when the app is in the background: iOS kills a process it suspends holding a lock on a
    /// database in the shared container. Not when the app came back to the foreground in the meantime.
    func releaseDatabaseInBackground(_ reason: String = "the background work ended") {
        // A call, a wake for one, or a connection in its grace period keep using the database; `suspendConnection`
        // lets go of it when they are over.
        guard UIApplication.shared.applicationState != .active, !liveSessionOwnsDatabase else { return }
        letGoBeforeSuspension(reason)
    }

    private var liveSessionOwnsDatabase: Bool {
        if isCallActive || isWakingForCall { return true }
        guard case .ready(let model) = phase, let session = model.session else { return false }
        return session.status.isConnected || session.status.isWorking
    }

    // MARK: Helpers

    private func sendQueuedMessages() {
        guard case .ready(let model) = phase, let session = model.session else { return }
        session.sendQueuedMessages()
    }

    private func makeLiveModel(account: Account, password: String, store: ChatStore) -> (XMPPAccountSession, AppModel) {
        let files = attachmentFiles ?? AttachmentFiles(directory: SharedContainer.attachmentsDirectory)
        let avatars = avatarFiles ?? AttachmentFiles(directory: SharedContainer.avatarsDirectory)
        let session = XMPPAccountSession(
            accountId: account.id ?? 0, jid: account.jid, password: password, store: store, appInfo: Self.appInfo,
            attachments: files, avatarFiles: avatars,
            omemoLockURL: SharedContainer.isShared ? SharedContainer.omemoLockURL : nil,
            outboxLockURL: SharedContainer.isShared ? SharedContainer.outboxLockURL : nil,
            streamStateURL: SharedContainer.isShared ? SharedContainer.streamStateURL : nil,
            streamLockURL: SharedContainer.isShared ? SharedContainer.streamLockURL : nil,
            resource: Self.sessionResource)
        session.onStreamStateEvent = { ExtensionLog.add("session: \($0)") }
        let saver = MediaLibrarySaver(store: store, files: files)
        let coordinator = AttachmentCoordinator(
            files: files, ownDomain: JID(account.jid)?.domain ?? "",
            fetch: { attachment, limit in try await session.downloadAttachment(attachment, maxBytes: limit) },
            isTrustedSource: { attachment in (try? await store.isTrustedSource(of: attachment)) ?? false },
            didFetch: { attachment in await saver.saveIfWanted(attachment) })
        let model = AppModel(
            store: store, account: account, session: session, attachments: coordinator,
            avatars: AvatarStore(files: avatars), notifications: notifications)
        model.calls?.onActivityChange = { [weak self, weak session] active in
            guard let self, let session else { return }
            self.callActivityChanged(active, session: session)
        }
        return (session, model)
    }

    private static func openAvatarFiles() throws -> AttachmentFiles {
        try SharedContainer.prepare()
        try FileManager.default.createDirectory(
            at: SharedContainer.avatarsDirectory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        let files = AttachmentFiles(directory: SharedContainer.avatarsDirectory)
        try files.prepare()
        return files
    }

    private static func openAttachmentFiles() throws -> AttachmentFiles {
        try SharedContainer.prepare()
        try FileManager.default.createDirectory(
            at: SharedContainer.attachmentsDirectory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        let files = AttachmentFiles(directory: SharedContainer.attachmentsDirectory)
        try files.prepare()
        return files
    }

    /// One resource per install. A connection that cannot resume its stream then replaces the session the server still
    /// holds for it, instead of adding one: servers cap the sessions of an account (often at 10) and refuse more.
    private static var sessionResource: String {
        let key = "sessionResource"
        if let saved = UserDefaults.standard.string(forKey: key) { return saved }
        let created = "Mintzo-\(UUID().uuidString.prefix(8))"
        UserDefaults.standard.set(created, forKey: key)
        return created
    }

    private static var appInfo: XMPPAccountSession.AppInfo {
        let info = Bundle.main.infoDictionary
        let device = UIDevice.current
        return XMPPAccountSession.AppInfo(
            name: info?["CFBundleName"] as? String ?? "Mintzo",
            version: info?["CFBundleShortVersionString"] as? String ?? "0",
            os: "\(device.systemName) \(device.systemVersion)")
    }
}
