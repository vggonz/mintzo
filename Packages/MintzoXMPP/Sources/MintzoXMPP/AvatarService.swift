import Combine
import CryptoKit
import Foundation
import Martin
import MintzoCore

/// Runs on the main actor from callbacks already delivered on the main queue.
private func onMain(_ work: @MainActor () -> Void) {
    MainActor.assumeIsolated(work)
}

public enum AvatarPublishError: Error, Sendable, Equatable {
    /// The image is bigger than servers normally accept.
    case tooLarge
    case failed
}

/// A change of somebody's picture, as their server announced it.
struct AvatarAnnouncement: Sendable {
    struct Image: Sendable {
        var id: String
        var mimeType: String
        var size: Int
        /// The picture is hosted elsewhere and the metadata only points to it.
        var isExternal: Bool
    }

    var jid: String
    /// Empty when the person removed their picture.
    var images: [Image]
}

/// Keeps the pictures people publish for themselves (XEP-0084, over PEP) on this device and publishes ours.
/// Images are stored in files named after their SHA-1 identifier; the database only says who uses which.
@MainActor
final class AvatarService {
    /// Larger images are ignored: they are most likely not avatars and are slow to decode.
    static let maxBytes = 1_000_000
    /// What a published picture may weigh, so it fits comfortably in a single stanza after base64 encoding.
    static let maxPublishedBytes = 100_000
    private static let imageTypes: Set<String> = ["image/png", "image/jpeg", "image/gif", "image/webp"]

    private let accountId: Int64
    private let ownJid: String
    private let store: MintzoCore.ChatStore
    private let module: PEPUserAvatarModule
    private let vcards: MintzoVCardModule
    private let files: AttachmentFiles
    private var observer: AnyCancellable?
    private var sweepTask: Task<Void, Never>?
    /// Contacts whose server has answered in this session, so reconnecting doesn't ask again.
    private var checked: Set<String> = []
    private var fetching: [String: String] = [:]
    var log: ((String) -> Void)?

    init(
        accountId: Int64, ownJid: String, store: MintzoCore.ChatStore, module: PEPUserAvatarModule,
        vcards: MintzoVCardModule, files: AttachmentFiles
    ) {
        self.accountId = accountId
        self.ownJid = ownJid
        self.store = store
        self.module = module
        self.vcards = vcards
        self.files = files
        observer = Self.observe(module) { [weak self] announcement in
            onMain { self?.received(announcement) }
        }
    }

    func stop() {
        sweepTask?.cancel()
        observer = nil
    }

    // MARK: Stream lifecycle

    /// Looks for the pictures of contacts that haven't announced one yet (servers only push changes for contacts that
    /// are online).
    func streamStarted() {
        sweepTask?.cancel()
        sweepTask = Task { [weak self] in await self?.sweep() }
    }

    func streamEnded() {
        sweepTask?.cancel()
    }

    private func sweep() async {
        var jids = [ownJid]
        if let contacts = try? await store.contacts(accountId: accountId) {
            jids += contacts.filter { $0.subscription.receivesPresence }.map(\.jid)
        }
        for jid in jids where !checked.contains(jid) {
            if Task.isCancelled { return }
            await check(jid)
        }
    }

    private func check(_ jid: String) async {
        do {
            let info = try await module.retrieveAvatarMetadata(from: BareJID(jid), fireEvents: false)
            checked.insert(jid)
            await apply(jid: jid, images: [Self.image(from: info)])
        } catch let error as XMPPError {
            if case .item_not_found = error.errorCondition {
                // No picture, or one that was removed while we were away.
                checked.insert(jid)
                await apply(jid: jid, images: [])
            } else {
                log?("Avatar lookup for \(jid) failed")
            }
        } catch {
            log?("Avatar lookup for \(jid) failed")
        }
    }

    // MARK: Receiving

    private func received(_ announcement: AvatarAnnouncement) {
        Task { await apply(jid: announcement.jid, images: announcement.images) }
    }

    private func apply(jid: String, images: [AvatarAnnouncement.Image]) async {
        guard await isKnown(jid) else { return }
        guard let image = images.first(where: Self.isUsable) else {
            if images.isEmpty { await remove(jid) }
            return
        }
        let key = image.id.lowercased()
        guard AvatarHash.isValid(key) else {
            log?("Ignored a picture of \(jid) with a malformed identifier")
            return
        }
        let current = try? await store.avatar(accountId: accountId, jid: jid)
        if current?.hash == key, files.exists(key) { return }
        guard fetching[jid] != key else { return }
        fetching[jid] = key
        defer { if fetching[jid] == key { fetching[jid] = nil } }

        if !files.exists(key) {
            do {
                let data = try await download(itemId: image.id, of: jid)
                guard data.count <= Self.maxBytes, Self.sha1(data) == key else {
                    log?("Ignored a picture of \(jid) that didn't match its identifier")
                    return
                }
                try files.prepare()
                try data.write(to: files.url(for: key), options: .atomic)
            } catch {
                log?("Couldn't fetch the picture of \(jid): \(Self.reason(error))")
                return
            }
        }
        await record(key, for: jid)
    }

    private enum PictureError: Error {
        case unavailable
        case missing
        case notBase64
    }

    /// Reads a picture from the person's data node. Martin's own call turns every failure into "item not found" and
    /// rejects base64 text that contains line breaks, which is how some clients (Android's default encoder) publish it.
    private func download(itemId: String, of jid: String) async throws -> Data {
        guard let pubsub = module.pubsubModule else { throw PictureError.unavailable }
        let items = try await pubsub.retrieveItems(
            from: BareJID(jid), for: PEPUserAvatarModule.DATA_XMLNS, limit: .items(withIds: [itemId]))
        guard let text = items.items.first?.payload?.value else { throw PictureError.missing }
        guard let data = Data(base64Encoded: text, options: .ignoreUnknownCharacters) else { throw PictureError.notBase64 }
        return data
    }

    private nonisolated static func reason(_ error: Error) -> String {
        guard let picture = error as? PictureError else { return error.localizedDescription }
        switch picture {
        case .unavailable: return "the server doesn't offer publish-subscribe"
        case .missing: return "the picture is no longer on the server"
        case .notBase64: return "the picture data is not valid base64"
        }
    }

    /// Only our own account and our contacts may set a picture here, so an unknown sender can't fill the device.
    private func isKnown(_ jid: String) async -> Bool {
        if jid == ownJid { return true }
        return (try? await store.contact(accountId: accountId, jid: jid)) != nil
    }

    private func record(_ key: String, for jid: String) async {
        do {
            let previous = try await store.setAvatar(accountId: accountId, jid: jid, hash: key)
            await discard(previous, replacedBy: key)
        } catch {
            log?("Couldn't store the picture of \(jid)")
        }
    }

    private func remove(_ jid: String) async {
        guard let previous = try? await store.removeAvatar(accountId: accountId, jid: jid) else { return }
        await discard(previous, replacedBy: nil)
    }

    private func discard(_ hash: String?, replacedBy new: String?) async {
        guard let hash, hash != new, (try? await store.isAvatarInUse(hash: hash)) == false else { return }
        files.remove(hash)
    }

    // MARK: Group chats

    /// Brings the picture of a room in step with what it advertises (XEP-0486). The picture itself is the photo of the
    /// room's vCard, and it is only believed when its SHA-1 is one the room announced.
    func roomAdvertised(_ room: String, hashes: [String]) {
        Task { await applyRoom(room, advertised: hashes) }
    }

    /// A room we left for good no longer needs its picture.
    func roomGone(_ room: String) {
        Task { await remove(room) }
    }

    private func applyRoom(_ room: String, advertised hashes: [String]) async {
        guard (try? await store.room(accountId: accountId, jid: room)) != nil else { return }
        guard !hashes.isEmpty else {
            await remove(room)
            return
        }
        let current = try? await store.avatar(accountId: accountId, jid: room)
        if let held = current?.hash, hashes.contains(held), files.exists(held) { return }
        let wanted = hashes.joined(separator: ",")
        guard fetching[room] != wanted else { return }
        fetching[room] = wanted
        defer { if fetching[room] == wanted { fetching[room] = nil } }

        do {
            let card = try await vcards.fetch(from: Martin.JID(room))
            let candidates = MintzoVCardModule.photos(in: card.root, format: card.format)
                .filter { $0.count <= Self.maxBytes && RoomAvatar.isDisplayable($0) }
                .map { (hash: Self.sha1($0), picture: $0) }
            guard let match = RoomAvatar.select(from: candidates, advertised: hashes) else {
                log?("Ignored the picture of \(room): it doesn't match what the room announced")
                return
            }
            // The room may have been left while its card was on the way.
            guard (try? await store.room(accountId: accountId, jid: room)) != nil else { return }
            if !files.exists(match.hash) {
                try files.prepare()
                try match.picture.write(to: files.url(for: match.hash), options: .atomic)
            }
            await record(match.hash, for: room)
        } catch {
            log?("Couldn't fetch the picture of \(room): \(error.localizedDescription)")
        }
    }

    // MARK: Our own picture

    /// Publishes a PNG as our picture and keeps it locally right away.
    func publish(png: Data, width: Int, height: Int) async throws {
        guard png.count <= Self.maxPublishedBytes else { throw AvatarPublishError.tooLarge }
        let avatar = PEPUserAvatarModule.Avatar(data: png, mimeType: "image/png", width: width, height: height)
        do {
            _ = try await module.publishAvatar(avatar: [avatar])
            let key = avatar.info.id.lowercased()
            try files.prepare()
            try png.write(to: files.url(for: key), options: .atomic)
            await record(key, for: ownJid)
        } catch {
            log?("Publishing the picture failed: \(error)")
            throw AvatarPublishError.failed
        }
    }

    func removeOwnPicture() async throws {
        do {
            _ = try await module.retractAvatar()
            await remove(ownJid)
        } catch {
            log?("Removing the picture failed: \(error)")
            throw AvatarPublishError.failed
        }
    }

    // MARK: Helpers

    private static func isUsable(_ image: AvatarAnnouncement.Image) -> Bool {
        !image.isExternal && imageTypes.contains(image.mimeType.lowercased()) && image.size > 0 && image.size <= maxBytes
    }

    private nonisolated static func image(from info: PEPUserAvatarModule.Info) -> AvatarAnnouncement.Image {
        AvatarAnnouncement.Image(id: info.id, mimeType: info.mimeType, size: info.size, isExternal: info.url != nil)
    }

    private nonisolated static func sha1(_ data: Data) -> String {
        Insecure.SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Calls `handler` on the main queue for each picture change announced for a person.
    private nonisolated static func observe(
        _ module: PEPUserAvatarModule, handler: @escaping (AvatarAnnouncement) -> Void
    ) -> AnyCancellable {
        module.avatarChangePublisher
            .compactMap { change -> AvatarAnnouncement? in
                // A room occupant's address carries a nickname; only whole accounts speak for their picture.
                guard change.jid.resource == nil else { return nil }
                return AvatarAnnouncement(jid: change.jid.bareJid.description, images: change.info.map(image(from:)))
            }
            .receive(on: DispatchQueue.main)
            .sink(receiveValue: handler)
    }
}
