import Foundation
import MintzoCore
import Observation

/// What the storage screens show: the files this device keeps for the chats, what else the app stores, and the work
/// of freeing some of it. The files are read once and the choices of the screens are worked out from that list.
@MainActor
@Observable
final class StorageModel {
    let app: AppModel

    private(set) var isLoading = true
    private(set) var isFreeing = false
    private(set) var files: [StoredFile] = []
    private(set) var total = StorageTotals.zero
    private(set) var totalsByKind: [AttachmentKind: StorageTotals] = [:]
    private(set) var totalsByConversation: [ConversationStorage] = []
    private(set) var linkPreviews = StorageTotals.zero
    /// The database file with the files SQLite keeps beside it.
    private(set) var databaseBytes: Int64 = 0
    private(set) var avatarBytes: Int64 = 0
    /// What the last release freed, shown until the person leaves or starts another.
    private(set) var freedBytes: Int64?

    init(app: AppModel) {
        self.app = app
    }

    /// Reads what is stored. The disk is read off the main thread: a long history holds thousands of files.
    func load() async {
        guard !isFreeing else { return }
        await reload()
    }

    private func reload() async {
        let store = app.store, attachmentFiles = app.attachments.files
        do {
            let stored = try await store.storedFiles(in: attachmentFiles)
            let previews = try await store.linkPreviewTotals()
            let sizes = await Task.detached(priority: .utility) {
                (
                    StorageSizes.bytes(at: StorageSizes.databaseFiles(at: SharedContainer.databaseURL)),
                    StorageSizes.bytes(at: [SharedContainer.avatarsDirectory])
                )
            }.value
            files = stored
            total = StoragePlanner.totals(of: stored)
            totalsByKind = StoragePlanner.totalsByKind(of: stored)
            totalsByConversation = StoragePlanner.totalsByConversation(of: stored)
            linkPreviews = previews
            databaseBytes = sizes.0
            avatarBytes = sizes.1
        } catch is CancellationError {
            return
        } catch {
            app.errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    /// The files `criteria` selects, which never include one that must stay.
    func candidates(matching criteria: FreeUpCriteria) -> [StoredFile] {
        StoragePlanner.candidates(in: files, matching: criteria)
    }

    /// The files of one chat, or all of them.
    func storedFiles(in conversationId: Int64?) -> [StoredFile] {
        guard let conversationId else { return files }
        return files.filter { $0.conversationId == conversationId }
    }

    /// How a chat is shown in the lists; `nil` when it is not known (it was deleted).
    func conversation(_ id: Int64) -> (name: String, jid: String)? {
        guard let item = app.conversations.first(where: { $0.id == id }) else { return nil }
        return (item.conversation.displayTitle, item.conversation.jid)
    }

    func dismissResult() {
        freedBytes = nil
    }

    /// Takes the files off this device. The messages and the attachments stay; each attachment is marked as freed, so
    /// it is not fetched again by itself. The database is updated first and the files are deleted after it: if the
    /// app stops in between, the files left over are swept at the next start.
    func free(_ selected: [StoredFile]) async {
        guard !selected.isEmpty, !isFreeing else { return }
        isFreeing = true
        defer { isFreeing = false }
        let before = total.bytes
        let ids = selected.map(\.id)
        var succeeded = false
        do {
            let names = try await app.store.freeLocalFiles(attachmentIds: ids)
            let attachmentFiles = app.attachments.files
            await Task.detached(priority: .utility) {
                for name in names { attachmentFiles.remove(name) }
            }.value
            app.attachments.forgetDownloads(of: ids)
            succeeded = true
        } catch {
            app.errorMessage = error.localizedDescription
        }
        await reload()
        let freed = before - total.bytes
        freedBytes = succeeded && freed > 0 ? freed : nil
    }

    /// Forgets the stored link previews; they are fetched again when a message with a link is shown.
    func clearLinkPreviews() async {
        await app.linkPreviews.clear()
        await reload()
    }
}
