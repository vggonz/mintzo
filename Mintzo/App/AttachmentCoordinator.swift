import Foundation
import MintzoCore
import MintzoXMPP
import Observation

/// What the screens need to show and fetch files: where they are on this device and which downloads are running.
@MainActor
@Observable
final class AttachmentCoordinator {
    enum Phase: Equatable {
        case downloading
        /// Fetched; the stored attachment catches up a moment later.
        case done
        case failed(FileDownloadError)
    }

    /// What is fetched without asking: small images and voice messages from the user's own server, sent by
    /// contacts, people in the user's groups or the user. The size limit is enforced while the file arrives.
    private static let automaticLimit: Int64 = 15 * 1024 * 1024

    let files: AttachmentFiles
    private(set) var phases: [Int64: Phase] = [:]
    @ObservationIgnored private let ownDomain: String
    @ObservationIgnored private let fetch: (@MainActor (Attachment, Int64?) async throws -> Void)?
    /// Whether the sender may have this file fetched without asking (see `ChatStore.isTrustedSource`).
    @ObservationIgnored private let isTrustedSource: @MainActor (Attachment) async -> Bool
    /// Runs once a fetched file is on this device (and its stored attachment says where).
    @ObservationIgnored private let didFetch: @MainActor (Attachment) async -> Void

    /// `fetch` is `nil` without a live account (demo mode): nothing can be downloaded.
    init(
        files: AttachmentFiles, ownDomain: String, fetch: (@MainActor (Attachment, Int64?) async throws -> Void)?,
        isTrustedSource: @escaping @MainActor (Attachment) async -> Bool = { _ in false },
        didFetch: @escaping @MainActor (Attachment) async -> Void = { _ in }
    ) {
        self.files = files
        self.ownDomain = ownDomain.lowercased()
        self.fetch = fetch
        self.isTrustedSource = isTrustedSource
        self.didFetch = didFetch
    }

    var canDownload: Bool { fetch != nil }

    /// The file on this device, if it is there.
    func localURL(for attachment: Attachment) -> URL? {
        guard let path = attachment.localPath, files.exists(path) else { return nil }
        return files.url(for: path)
    }

    func phase(of attachment: Attachment) -> Phase? {
        attachment.id.flatMap { phases[$0] }
    }

    /// Drops what is remembered about finished downloads of these attachments, after their files were freed:
    /// otherwise a download that finished earlier would still read as waiting for its file.
    func forgetDownloads(of ids: [Int64]) {
        for id in ids where phases[id] != .downloading { phases[id] = nil }
    }

    /// The download is running, or finished and waiting for the stored attachment to say where the file is.
    func isFetching(_ attachment: Attachment) -> Bool {
        switch phase(of: attachment) {
        case .downloading: return true
        case .done: return localURL(for: attachment) == nil
        default: return false
        }
    }

    func shouldFetchAutomatically(_ attachment: Attachment) -> Bool {
        // A file the user freed stays off the device until they ask for it.
        guard canDownload, attachment.isUploaded, attachment.freedAt == nil, localURL(for: attachment) == nil,
            phase(of: attachment) == nil,
            attachment.kind == .image || attachment.kind == .audio,
            (attachment.byteSize ?? 0) <= Self.automaticLimit,
            let host = URL(string: attachment.url)?.host?.lowercased()
        else { return false }
        return host == ownDomain || host.hasSuffix("." + ownDomain)
    }

    /// Fetches the file. A failed download is tried again only when the user asks (`automatic` false).
    func download(_ attachment: Attachment, automatic: Bool = false) {
        guard let id = attachment.id, let fetch else { return }
        switch phases[id] {
        case .downloading, .done: return
        case .failed where automatic: return
        default: break
        }
        phases[id] = .downloading
        let limit = automatic ? Self.automaticLimit : nil
        Task { [weak self] in
            if automatic, let trusted = self?.isTrustedSource, !(await trusted(attachment)) {
                // Not fetched on a stranger's word; the file stays one tap away.
                self?.phases[id] = nil
                return
            }
            do {
                try await fetch(attachment, limit)
                self?.phases[id] = .done
                await self?.didFetch(attachment)
            } catch let error as FileDownloadError {
                self?.phases[id] = .failed(error)
            } catch {
                self?.phases[id] = .failed(.failed)
            }
        }
    }
}
