import Intents
import MintzoCore
import MintzoXMPP
import Observation
import UIKit
import UserNotifications

/// The state of the share sheet: what was shared, who can receive it and how the send is going.
@MainActor
@Observable
final class ShareModel {
    enum Unavailable: Equatable {
        /// No account is signed in (or the app never ran with the shared storage).
        case needsApp
        /// The password can't be read, normally because the phone has not been unlocked since it started.
        case locked
        /// Nothing the extension can send.
        case nothingToShare
    }

    enum Work: Equatable {
        case preparing
        case connecting
        case sending(done: Int, total: Int)
    }

    struct Finish: Equatable {
        var sent = 0
        var queued = 0
        var failed = 0
        var unreadable = 0
        var tooLarge = 0
        var omittedFiles = 0
        var skippedLongText = false
        /// The database could not be used, so nothing was queued either.
        var notQueued = false

        var isComplete: Bool {
            !notQueued && queued == 0 && failed == 0 && unreadable == 0 && tooLarge == 0 && omittedFiles == 0
                && !skippedLongText
        }
    }

    enum Stage: Equatable {
        case loading
        case unavailable(Unavailable)
        case choosing
        case working(Work)
        case finished(Finish)
    }

    private(set) var stage: Stage = .loading
    private(set) var targets: [ShareTarget] = []
    private(set) var items = SharedItems()
    var selected: String?
    var search = ""
    var note = ""

    private let extensionItems: [NSExtensionItem]
    private let suggestedJid: String?
    @ObservationIgnored private var store: MintzoCore.ChatStore?
    @ObservationIgnored private var account: MintzoCore.Account?
    private let avatarFiles = AttachmentFiles(directory: SharedContainer.avatarsDirectory)
    private let attachmentFiles = AttachmentFiles(directory: SharedContainer.attachmentsDirectory)

    /// `suggestedJid` is the conversation the user picked from a suggestion at the top of the share sheet.
    init(items: [NSExtensionItem], suggestedJid: String?) {
        extensionItems = items
        self.suggestedJid = suggestedJid
    }

    // MARK: Reading

    var visibleTargets: [ShareTarget] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return targets }
        return targets.filter { title(of: $0).localizedStandardContains(query) || $0.jid.localizedStandardContains(query) }
    }

    func title(of target: ShareTarget) -> String {
        target.isSelf ? String(localized: "Notes to yourself") : target.title
    }

    func avatarURL(of target: ShareTarget) -> URL? {
        target.avatarHash.map { avatarFiles.url(for: $0) }
    }

    var selectedIsGroup: Bool { targets.first { $0.jid == selected }?.isGroup ?? false }

    var hasNote: Bool { !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var canSend: Bool { stage == .choosing && selected != nil }
    var isWorking: Bool {
        if case .working = stage { return true }
        return false
    }

    // MARK: Loading

    func load() async {
        guard stage == .loading else { return }
        items = await SharedItems.load(from: extensionItems)
        guard !items.isEmpty else {
            stage = .unavailable(.nothingToShare)
            return
        }
        do {
            let store = MintzoCore.ChatStore(
                database: try MintzoDatabase.open(at: SharedContainer.databaseURL, role: .appExtension))
            guard let account = try await store.accounts().first(where: \.isEnabled), let accountId = account.id else {
                stage = .unavailable(.needsApp)
                return
            }
            guard CredentialVault.password(for: account.jid) != nil else {
                stage = .unavailable(.locked)
                return
            }
            targets = try await store.shareTargets(accountId: accountId)
            try attachmentFiles.prepare()
            self.store = store
            self.account = account
        } catch {
            // Missing or not yet migrated: the app owns the database, and has to run first.
            ExtensionLog.add("share: database not usable: \(String(describing: error))")
            stage = .unavailable(.needsApp)
            return
        }
        if let suggestedJid, targets.contains(where: { $0.jid == suggestedJid }) { selected = suggestedJid }
        stage = .choosing
    }

    // MARK: Sending

    /// Sends what was shared to the chosen contact or group. `close` is called once the sheet has nothing more to show.
    func send(close: @escaping @MainActor () -> Void) async {
        guard canSend, let store, let account, let accountId = account.id, let jid = selected,
            let target = targets.first(where: { $0.jid == jid }),
            let password = CredentialVault.password(for: account.jid)
        else { return }

        stage = .working(.preparing)
        let imported = await items.importFiles(
            with: MediaImporter(files: attachmentFiles), limit: SharePlanner.maxFiles)
        var finish = Finish(unreadable: imported.unreadable, tooLarge: imported.tooLarge, omittedFiles: imported.omitted)
        let content = SharedContent(
            files: imported.files.map(\.draft), texts: items.texts, links: items.links, note: hasNote ? note : nil)

        guard !content.files.isEmpty || !content.texts.isEmpty || !content.links.isEmpty || content.note != nil else {
            stage = .finished(finish)
            return
        }

        let session = ShareSend(
            accountId: accountId, jid: account.jid, password: password, store: store, attachments: attachmentFiles,
            omemoLockURL: SharedContainer.omemoLockURL, outboxLockURL: SharedContainer.outboxLockURL,
            appInfo: Self.appInfo, log: { ExtensionLog.add("share: \($0)") })
        do {
            let outcome = try await session.run(
                content, to: jid, kind: target.kind, usesOMEMOByDefault: SharedSettings.usesOMEMOByDefault,
                onChange: { DatabaseChangeSignal.post() },
                onPhase: { [weak self] phase in
                    Task { @MainActor in self?.report(phase) }
                })
            finish.sent = outcome.sent
            finish.queued = outcome.queued
            finish.failed = outcome.failed
            finish.omittedFiles += outcome.omittedFiles
            finish.skippedLongText = outcome.skippedLongText
            ExtensionLog.add("share: \(outcome.sent) sent, \(outcome.queued) queued, \(outcome.failed) failed")
        } catch {
            // Nothing reached the outbox, so the copies made for it are of no use.
            imported.files.forEach { attachmentFiles.remove($0.localPath) }
            ExtensionLog.add("share: not queued: \(String(describing: type(of: error)))")
            finish.notQueued = true
            stage = .finished(finish)
            return
        }

        if finish.sent + finish.queued > 0 {
            ConversationDonor.donate(
                jid: jid, title: title(of: target), avatarFile: avatarURL(of: target), isGroup: target.isGroup)
        }
        if finish.queued > 0 { await remindToOpenApp(for: target) }
        stage = .finished(finish)
        if finish.isComplete {
            try? await Task.sleep(for: .milliseconds(900))
            close()
        }
    }

    private func report(_ phase: ShareSend.Phase) {
        guard isWorking else { return }
        switch phase {
        case .connecting: stage = .working(.connecting)
        case .sending(let done, let total): stage = .working(.sending(done: done, total: total))
        }
    }

    /// What waits in the queue goes out when the app next runs; a reminder makes sure that is soon.
    private func remindToOpenApp(for target: ShareTarget) async {
        let content = UNMutableNotificationContent()
        content.title = title(of: target)
        content.body = String(localized: "Open Mintzo to finish sending.")
        content.threadIdentifier = target.jid
        content.userInfo = [NotificationKeys.jid: target.jid]
        try? await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    private static var appInfo: XMPPAccountSession.AppInfo {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return XMPPAccountSession.AppInfo(
            name: "Mintzo",
            version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
            os: "iOS \(version.majorVersion).\(version.minorVersion)")
    }
}
