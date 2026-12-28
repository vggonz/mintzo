import AVFoundation
import ImageIO
import MintzoCore
import UIKit
import UniformTypeIdentifiers

/// A file the user chose to share, already copied into the attachments directory.
struct PickedFile: Sendable, Equatable {
    var localPath: String
    var mimeType: String
    var fileName: String
    var byteSize: Int64
    var width: Int?
    var height: Int?
    var durationMs: Int?

    /// The outbox entry for the file; the upload fills in the address.
    var draft: AttachmentDraft {
        AttachmentDraft(
            url: "", localPath: localPath, mimeType: mimeType, fileName: fileName, byteSize: byteSize,
            width: width, height: height, durationMs: durationMs)
    }
}

enum MediaImportError: Error, Equatable {
    case unreadable
    case tooLarge

    var message: String {
        switch self {
        case .unreadable: String(localized: "That file couldn't be read.")
        case .tooLarge: String(localized: "That file is too large to send (100 MB at most).")
        }
    }
}

/// Turns what the user picked, or what another app shared, into a file inside the attachments directory.
struct MediaImporter: Sendable {
    static let maxBytes: Int64 = 100 * 1024 * 1024
    /// Photos are scaled down to this many pixels on the long side: far more than a chat needs, and a fraction of the size.
    static let maxPhotoSide = 2048

    let files: AttachmentFiles

    /// A photo from the library or the camera. It is scaled down and re-encoded, which also drops the location and
    /// other metadata stored inside the picture. Animated GIFs are kept as they are.
    func photo(_ data: Data) throws -> PickedFile {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw MediaImportError.unreadable }
        return try photo(from: source, byteCount: Int64(data.count)) { destination in
            try data.write(to: destination, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    /// The same for a picture in a file, which is read piece by piece instead of being loaded whole: what another app
    /// hands to an extension can be large, and an extension has little memory.
    func photo(at url: URL) throws -> PickedFile {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw MediaImportError.unreadable }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init) ?? 0
        return try photo(from: source, byteCount: size) { destination in
            try FileManager.default.copyItem(at: url, to: destination)
            try? FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: destination.path)
        }
    }

    func photo(_ image: UIImage) throws -> PickedFile {
        guard let data = image.jpegData(compressionQuality: 0.95) else { throw MediaImportError.unreadable }
        return try photo(data)
    }

    /// The type to ask a provider for its picture in. Asked as a plain image, a provider may hand over a still copy of
    /// a GIF (the first type it holds that fits, often a PNG), so a GIF is asked for by its own type.
    static func imageType(of provider: NSItemProvider) -> String {
        provider.hasItemConformingToTypeIdentifier(UTType.gif.identifier) ? UTType.gif.identifier : UTType.image.identifier
    }

    /// `keepOriginal` stores the source untouched at the given place; it is used for GIFs, which would lose their animation.
    private func photo(
        from source: CGImageSource, byteCount: Int64, keepOriginal: (URL) throws -> Void
    ) throws -> PickedFile {
        let sourceType = CGImageSourceGetType(source) as String?
        if sourceType == UTType.gif.identifier {
            guard byteCount <= Self.maxBytes else { throw MediaImportError.tooLarge }
            let name = files.newName(pathExtension: "gif")
            do {
                try keepOriginal(files.url(for: name))
            } catch {
                files.remove(name)
                throw MediaImportError.unreadable
            }
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            return PickedFile(
                localPath: name, mimeType: "image/gif", fileName: "image.gif", byteSize: byteCount,
                width: properties?[kCGImagePropertyPixelWidth] as? Int,
                height: properties?[kCGImagePropertyPixelHeight] as? Int, durationMs: nil)
        }

        guard let image = Thumbnail.cgImage(from: source, maxPixel: Self.maxPhotoSide, decodeImmediately: false) else {
            throw MediaImportError.unreadable
        }
        let keepsTransparency = sourceType == UTType.png.identifier
        let type = keepsTransparency ? UTType.png : UTType.jpeg
        let ext = keepsTransparency ? "png" : "jpg"
        let name = files.newName(pathExtension: ext)
        let url = files.url(for: name)
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw MediaImportError.unreadable
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw MediaImportError.unreadable }
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
        return PickedFile(
            localPath: name, mimeType: keepsTransparency ? "image/png" : "image/jpeg",
            fileName: "\(Self.stamp()).\(ext)", byteSize: files.size(of: name) ?? 0,
            width: image.width, height: image.height, durationMs: nil)
    }

    /// A video file; `url` is moved into the attachments directory, or copied when it is not ours to move.
    func movie(at url: URL, copy: Bool = false) async throws -> PickedFile {
        await withDuration(try storeMovie(at: url, copy: copy))
    }

    /// The part of `movie(at:copy:)` that must be done while `url` still exists: what another app hands over is
    /// removed as soon as its callback returns.
    func storeMovie(at url: URL, copy: Bool) throws -> PickedFile {
        let ext = url.pathExtension.isEmpty ? "mov" : url.pathExtension
        let name = files.newName(pathExtension: ext)
        let destination = files.url(for: name)
        if copy {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init) ?? 0
            guard size <= Self.maxBytes else { throw MediaImportError.tooLarge }
        }
        do {
            if copy {
                try FileManager.default.copyItem(at: url, to: destination)
            } else {
                try FileManager.default.moveItem(at: url, to: destination)
            }
        } catch {
            if !copy { try? FileManager.default.removeItem(at: url) }
            throw MediaImportError.unreadable
        }
        let size = files.size(of: name) ?? 0
        guard size <= Self.maxBytes else {
            files.remove(name)
            throw MediaImportError.tooLarge
        }
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: destination.path)
        return PickedFile(
            localPath: name, mimeType: AttachmentLinks.mimeType(forFileName: name) ?? "video/quicktime",
            fileName: "\(Self.stamp()).\(ext)", byteSize: size, width: nil, height: nil, durationMs: nil)
    }

    /// `file`, a stored video, with its length filled in.
    func withDuration(_ file: PickedFile) async -> PickedFile {
        let seconds = (try? await AVURLAsset(url: files.url(for: file.localPath)).load(.duration))?.seconds ?? 0
        var result = file
        result.durationMs = seconds.isFinite && seconds > 0 ? Int(seconds * 1000) : nil
        return result
    }

    /// Any document the user picked in the Files app. The picked file stays where it is; a copy is made.
    func document(at url: URL) async throws -> PickedFile {
        try await Task.detached { try self.copyDocument(at: url) }.value
    }

    /// Copies a document into the attachments directory. It is called directly where the file only exists for the
    /// duration of a callback (what another app hands to an extension).
    func copyDocument(at url: URL) throws -> PickedFile {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init) ?? 0
        guard size <= Self.maxBytes else { throw MediaImportError.tooLarge }
        let name = files.newName(pathExtension: url.pathExtension)
        let destination = files.url(for: name)
        do {
            try FileManager.default.copyItem(at: url, to: destination)
        } catch {
            throw MediaImportError.unreadable
        }
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: destination.path)
        let fileName = url.lastPathComponent.isEmpty ? name : url.lastPathComponent
        let mime = AttachmentLinks.mimeType(forFileName: fileName)
            ?? UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        return PickedFile(
            localPath: name, mimeType: mime, fileName: fileName, byteSize: files.size(of: name) ?? size,
            width: nil, height: nil, durationMs: nil)
    }

    /// A finished voice recording that is already in the attachments directory.
    func voice(named name: String, durationMs: Int) -> PickedFile {
        PickedFile(
            localPath: name, mimeType: "audio/mp4", fileName: "voice-\(Self.stamp()).m4a",
            byteSize: files.size(of: name) ?? 0, width: nil, height: nil, durationMs: durationMs)
    }

    private static func stamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
    }
}
