import Foundation

/// What a file is, for choosing an icon, a preview and a short description.
public enum AttachmentKind: String, Sendable, Equatable {
    case image
    case video
    case audio
    case file

    public init(mimeType: String?, fileName: String? = nil) {
        let mime = mimeType ?? fileName.flatMap { AttachmentLinks.mimeType(forFileName: $0) } ?? ""
        if mime.hasPrefix("image/") {
            self = .image
        } else if mime.hasPrefix("video/") {
            self = .video
        } else if mime.hasPrefix("audio/") {
            self = .audio
        } else {
            self = .file
        }
    }
}

/// A file link found in a message, ready to be stored as an attachment.
struct ParsedAttachment: Equatable {
    var draft: AttachmentDraft
    /// What is left of the body once the link is taken out: empty when the body was only the link.
    var remainingBody: String
}

/// Reading and writing the links that carry files in messages: plain HTTPS links announced with out-of-band data
/// (XEP-0066) and `aesgcm://` links, the way Conversations, Dino and Monal share encrypted files over OMEMO.
public enum AttachmentLinks {
    /// Bytes of the AES-256 key that follow the IV in the `aesgcm://` fragment.
    public static let keyLength = 32
    /// IV lengths found in the wild: 12 bytes (Conversations, Dino, Monal) and 16 bytes (older clients).
    public static let ivLengths = [12, 16]

    /// Reads a message's body and out-of-band URL. Returns `nil` when the message is not a file share. Only HTTPS
    /// links qualify: a file fetched over plain HTTP could be replaced on the way.
    static func parse(body: String?, oobUrl: String?) -> ParsedAttachment? {
        let text = (body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty, !text.contains(where: \.isWhitespace), let link = aesgcmLink(text) {
            return ParsedAttachment(draft: draft(url: link.url, secret: link.secret), remainingBody: "")
        }
        guard let oob = oobUrl?.trimmingCharacters(in: .whitespacesAndNewlines), isHTTPS(oob) else { return nil }
        let remaining = text == oob ? "" : text
        return ParsedAttachment(draft: draft(url: oob, secret: nil), remainingBody: remaining)
    }

    /// The text to put in the body of the message that shares the file.
    public static func shareLink(url: String, secret: Data?) -> String {
        guard let secret, var components = URLComponents(string: url) else { return url }
        components.scheme = "aesgcm"
        components.fragment = secret.map { String(format: "%02x", $0) }.joined()
        return components.string ?? url
    }

    /// `aesgcm://host/path#<hex IV><hex key>` becomes the HTTPS URL plus the IV and key.
    static func aesgcmLink(_ text: String) -> (url: String, secret: Data)? {
        guard var components = URLComponents(string: text), components.scheme?.lowercased() == "aesgcm",
            let host = components.host, !host.isEmpty, let fragment = components.fragment,
            let secret = data(fromHex: fragment), ivLengths.contains(secret.count - keyLength)
        else { return nil }
        components.scheme = "https"
        components.fragment = nil
        guard let url = components.string else { return nil }
        return (url, secret)
    }

    public static func isHTTPS(_ text: String) -> Bool {
        guard let components = URLComponents(string: text), components.scheme?.lowercased() == "https",
            let host = components.host, !host.isEmpty, !text.contains(where: \.isWhitespace)
        else { return false }
        return true
    }

    private static func draft(url: String, secret: Data?) -> AttachmentDraft {
        let name = fileName(fromURL: url)
        return AttachmentDraft(url: url, mimeType: name.flatMap { mimeType(forFileName: $0) }, fileName: name, encryptionSecret: secret)
    }

    /// The last part of the path, decoded; `nil` when there is none.
    static func fileName(fromURL url: String) -> String? {
        guard let components = URLComponents(string: url) else { return nil }
        let name = (components.path as NSString).lastPathComponent
        return name.isEmpty || name == "/" ? nil : name
    }

    static func data(fromHex hex: String) -> Data? {
        guard hex.count % 2 == 0, !hex.isEmpty else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return Data(bytes)
    }

    private static let mimeTypes: [String: String] = [
        "jpg": "image/jpeg", "jpeg": "image/jpeg", "png": "image/png", "gif": "image/gif", "webp": "image/webp",
        "heic": "image/heic", "heif": "image/heif", "bmp": "image/bmp", "svg": "image/svg+xml",
        "mp4": "video/mp4", "m4v": "video/mp4", "mov": "video/quicktime", "webm": "video/webm", "3gp": "video/3gpp",
        "mkv": "video/x-matroska",
        "m4a": "audio/mp4", "aac": "audio/aac", "mp3": "audio/mpeg", "ogg": "audio/ogg", "oga": "audio/ogg",
        "opus": "audio/opus", "wav": "audio/wav", "caf": "audio/x-caf", "flac": "audio/flac",
        "pdf": "application/pdf", "txt": "text/plain", "zip": "application/zip", "json": "application/json",
        "doc": "application/msword", "docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "xls": "application/vnd.ms-excel", "xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        "ppt": "application/vnd.ms-powerpoint", "pptx": "application/vnd.openxmlformats-officedocument.presentationml.presentation",
    ]

    /// A media type guessed from the extension of the name, for the usual file kinds.
    public static func mimeType(forFileName name: String) -> String? {
        mimeTypes[(name as NSString).pathExtension.lowercased()]
    }
}

extension Attachment {
    /// The text that shares this file in a message body; only meaningful once the file is uploaded.
    public var shareLink: String { AttachmentLinks.shareLink(url: url, secret: encryptionSecret) }
    public var kind: AttachmentKind { AttachmentKind(mimeType: mimeType, fileName: fileName) }
    public var isUploaded: Bool { !url.isEmpty }
}
