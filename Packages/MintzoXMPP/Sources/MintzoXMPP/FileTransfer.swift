import Foundation
import Martin
import MintzoCore
import MintzoTLS
import Security

/// Why a file could not be uploaded. A permanent failure ends the attempt for good (the message fails and the user
/// decides); a temporary one is tried again later.
struct UploadFailure: Error {
    var code: String
    var isPermanent: Bool

    static func permanent(_ code: String) -> UploadFailure { UploadFailure(code: code, isPermanent: true) }
    static func temporary(_ code: String = SendErrorCode.uploadFailed) -> UploadFailure {
        UploadFailure(code: code, isPermanent: false)
    }
}

/// Why a file could not be fetched.
public enum FileDownloadError: Error, Sendable, Equatable {
    /// The link is not an HTTPS address, or leads to a private network address.
    case invalidLink
    case tooLarge
    /// The server no longer has the file.
    case notFound
    /// The file did not match its key: it was changed on the way or the link is wrong.
    case decryptionFailed
    case failed
}

/// What a finished upload leaves behind: where the file is and, for an encrypted one, the IV and key.
struct UploadedFile: Sendable {
    var url: String
    var secret: Data?
}

/// Uploads files to the server's HTTP upload service (XEP-0363) and downloads the files others share, decrypting the
/// `aesgcm://` ones (OMEMO Media Sharing, the format common clients use).
@MainActor
final class FileTransfer {
    /// The biggest file handled. Decryption works in memory.
    static let maxBytes: Int64 = 100 * 1024 * 1024
    /// The biggest file uploaded encrypted: it is read and encrypted entirely in memory, which a share extension or
    /// a phone under memory pressure cannot afford for 100 MB.
    static let maxEncryptedUploadBytes: Int64 = 25 * 1024 * 1024

    private let client: XMPPClient
    private let files: AttachmentFiles
    private let session: URLSession
    private let downloader = GuardedDownloader()
    private var component: HttpFileUploadModule.UploadComponent?

    /// Headers a slot may ask for. Anything else could let a service steer the request somewhere it should not.
    private static let allowedSlotHeaders: Set<String> = ["authorization", "cookie", "expires"]

    init(client: XMPPClient, files: AttachmentFiles) {
        self.client = client
        self.files = files
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.waitsForConnectivity = false
        self.session = URLSession(configuration: configuration)
    }

    deinit {
        session.invalidateAndCancel()
        downloader.invalidate()
    }

    /// Deletes files that are no longer needed, by their names in the files directory.
    func removeFiles(_ names: [String]) {
        for name in names { files.remove(name) }
    }

    // MARK: Upload

    /// Puts the file on the server's upload service. With `encrypted`, what is uploaded is AES-256-GCM ciphertext and
    /// the key goes back to the caller; the server never sees the content.
    func upload(_ attachment: Attachment, encrypted: Bool) async throws -> UploadedFile {
        guard let localPath = attachment.localPath, let size = files.size(of: localPath) else {
            throw UploadFailure.permanent(SendErrorCode.uploadFileMissing)
        }
        let overhead = encrypted ? Int64(AESGCM.tagLength) : 0
        guard size + overhead <= (encrypted ? Self.maxEncryptedUploadBytes : Self.maxBytes) else {
            throw UploadFailure.permanent(SendErrorCode.uploadTooLarge)
        }

        let component = try await uploadComponent()
        guard size + overhead <= Int64(component.maxSize) else { throw UploadFailure.permanent(SendErrorCode.uploadTooLarge) }

        let source = files.url(for: localPath)
        let pathExtension = (attachment.fileName.map { ($0 as NSString).pathExtension }) ?? (source.pathExtension)
        let name: String
        let contentType: String
        let body: Upload
        var secret: Data?
        if encrypted {
            name = files.newName(pathExtension: pathExtension)
            contentType = "application/octet-stream"
            let sealed = try await Task.detached { try Self.encrypt(fileAt: source) }.value
            body = .data(sealed.ciphertext)
            secret = sealed.secret
        } else {
            name = Self.safeFileName(attachment.fileName) ?? files.newName(pathExtension: pathExtension)
            contentType = attachment.mimeType ?? "application/octet-stream"
            body = .file(source)
        }

        let slot: HttpFileUploadModule.Slot
        do {
            slot = try await client.module(.httpFileUpload).requestUploadSlot(
                componentJid: component.jid, filename: name, size: Int(size + overhead), contentType: contentType)
        } catch let error as XMPPError {
            throw Self.failure(for: error)
        } catch {
            throw UploadFailure.temporary()
        }
        guard slot.putUri.scheme?.lowercased() == "https", slot.getUri.scheme?.lowercased() == "https" else {
            throw UploadFailure.permanent(SendErrorCode.uploadRejected)
        }

        var request = URLRequest(url: slot.putUri)
        request.httpMethod = "PUT"
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        for (name, value) in slot.putHeaders where Self.allowedSlotHeaders.contains(name.lowercased()) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        let response: URLResponse
        do {
            switch body {
            case .data(let data): response = try await session.upload(for: request, from: data).1
            case .file(let url): response = try await session.upload(for: request, fromFile: url).1
            }
        } catch {
            throw UploadFailure.temporary()
        }
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw UploadFailure.temporary() }
        switch status {
        case 200..<300: break
        case 413: throw UploadFailure.permanent(SendErrorCode.uploadTooLarge)
        case 408, 429, 500...: throw UploadFailure.temporary()
        default: throw UploadFailure.permanent(SendErrorCode.uploadRejected)
        }
        return UploadedFile(url: slot.getUri.absoluteString, secret: secret)
    }

    private enum Upload {
        case data(Data)
        case file(URL)
    }

    /// The upload service of our server, found once per connection.
    private func uploadComponent() async throws -> HttpFileUploadModule.UploadComponent {
        if let component { return component }
        let found: [HttpFileUploadModule.UploadComponent]
        do {
            found = try await client.module(.httpFileUpload).findHttpUploadComponents()
        } catch let error as XMPPError {
            if case .item_not_found = error { throw UploadFailure.permanent(SendErrorCode.uploadUnavailable) }
            throw UploadFailure.temporary()
        } catch {
            throw UploadFailure.temporary()
        }
        // The one that takes the biggest files.
        guard let best = found.max(by: { $0.maxSize < $1.maxSize }) else {
            throw UploadFailure.permanent(SendErrorCode.uploadUnavailable)
        }
        component = best
        return best
    }

    func connectionLost() {
        component = nil
    }

    private static func failure(for error: XMPPError) -> UploadFailure {
        switch error {
        case .not_acceptable: return .permanent(SendErrorCode.uploadTooLarge)
        case .forbidden, .not_allowed, .not_authorized, .policy_violation, .resource_constraint, .bad_request,
            .service_unavailable, .item_not_found, .feature_not_implemented, .registration_required:
            return .permanent(SendErrorCode.uploadRejected)
        default: return .temporary()
        }
    }

    /// A file name that can go into a URL path as it is.
    private static func safeFileName(_ name: String?) -> String? {
        guard let name else { return nil }
        let last = (name as NSString).lastPathComponent.filter { !$0.isNewline && $0 != "/" && $0 != "\\" }
        let trimmed = last.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty || trimmed.hasPrefix(".") ? nil : String(trimmed.prefix(120))
    }

    // MARK: Encryption

    /// 12 bytes of IV followed by the 32-byte key, the layout of the `aesgcm://` fragment.
    private nonisolated static func encrypt(fileAt url: URL) throws -> (ciphertext: Data, secret: Data) {
        guard let plain = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            throw UploadFailure.permanent(SendErrorCode.uploadFileMissing)
        }
        var secret = Data(count: 12 + AttachmentLinks.keyLength)
        let status = secret.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!) }
        guard status == errSecSuccess else { throw UploadFailure.permanent(SendErrorCode.uploadFailed) }
        let iv = secret.prefix(12)
        let key = secret.suffix(AttachmentLinks.keyLength)
        guard let sealed = AESGCM.encrypt(iv: Data(iv), key: Data(key), plaintext: plain) else {
            throw UploadFailure.permanent(SendErrorCode.uploadFailed)
        }
        return (sealed.ciphertext + sealed.tag, secret)
    }

    // MARK: Download

    /// Fetches a shared file and stores it on this device, decrypted. Returns the name of the stored file.
    func download(_ attachment: Attachment, maxBytes: Int64) async throws -> String {
        guard AttachmentLinks.isHTTPS(attachment.url), let url = URL(string: attachment.url), isAllowedHost(of: url) else {
            throw FileDownloadError.invalidLink
        }
        let limit = min(maxBytes, Self.maxBytes)
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        let temporary: URL
        let response: HTTPURLResponse
        switch await downloader.download(request, limit: limit) {
        case .file(let file, let result):
            temporary = file
            response = result
        case .tooLarge: throw FileDownloadError.tooLarge
        case .failed: throw FileDownloadError.failed
        }
        defer { try? FileManager.default.removeItem(at: temporary) }
        switch response.statusCode {
        case 200: break
        case 404, 410: throw FileDownloadError.notFound
        default: throw FileDownloadError.failed
        }
        let received = (try? FileManager.default.attributesOfItem(atPath: temporary.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard received <= limit else { throw FileDownloadError.tooLarge }

        let name = files.newName(pathExtension: attachment.fileName.map { ($0 as NSString).pathExtension })
        let destination = files.url(for: name)
        try? files.prepare()
        if let secret = attachment.encryptionSecret {
            let decrypted = try await Task.detached { try Self.decrypt(fileAt: temporary, secret: secret) }.value
            do {
                try decrypted.write(to: destination, options: .atomic)
            } catch {
                throw FileDownloadError.failed
            }
        } else {
            do {
                try FileManager.default.moveItem(at: temporary, to: destination)
            } catch {
                throw FileDownloadError.failed
            }
        }
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: destination.path)
        return name
    }

    /// A sender chooses the link, so it must not lead the device to a private network address or a bare IP. Our own
    /// server's domain is trusted as it is, which keeps a server on a local network working. Redirects stay on the
    /// same host (see `GuardedDownloader`), so checking the first host is enough.
    private func isAllowedHost(of url: URL) -> Bool {
        guard url.user == nil, url.password == nil, let host = url.host?.lowercased() else { return false }
        let domain = client.userBareJid.domain.lowercased()
        return (!domain.isEmpty && (host == domain || host.hasSuffix("." + domain))) || LinkPreviewPolicy.isSafeHost(host)
    }

    private nonisolated static func decrypt(fileAt url: URL, secret: Data) throws -> Data {
        let ivLength = secret.count - AttachmentLinks.keyLength
        guard AttachmentLinks.ivLengths.contains(ivLength), let sealed = try? Data(contentsOf: url, options: .mappedIfSafe),
            let plain = AESGCM.decrypt(
                iv: Data(secret.prefix(ivLength)), key: Data(secret.suffix(AttachmentLinks.keyLength)), ciphertext: sealed)
        else { throw FileDownloadError.decryptionFailed }
        return plain
    }
}
