import AVFoundation
import ImageIO
import MintzoCore
import PhotosUI
import SwiftUI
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

/// What the camera returned.
enum CameraCapture {
    case photo(UIImage)
    /// A recording in a temporary file.
    case movie(URL)
}

/// A video handed over by the photo picker, copied out of the picker's temporary storage.
struct PickedMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let copy = FileManager.default.temporaryDirectory
                .appending(path: "\(UUID().uuidString).\(received.file.pathExtension)", directoryHint: .notDirectory)
            try FileManager.default.copyItem(at: received.file, to: copy)
            return PickedMovie(url: copy)
        }
    }
}

/// Turns what the user picked into a file inside the attachments directory.
struct MediaImporter: Sendable {
    static let maxBytes: Int64 = 100 * 1024 * 1024
    /// Photos are scaled down to this many pixels on the long side: far more than a chat needs, and a fraction of the size.
    static let maxPhotoSide = 2048

    let files: AttachmentFiles

    /// The first selection from the photo picker: a picture or a video.
    func libraryItem(_ item: PhotosPickerItem) async throws -> PickedFile {
        if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
            guard let movie = try await item.loadTransferable(type: PickedMovie.self) else {
                throw MediaImportError.unreadable
            }
            return try await self.movie(at: movie.url)
        }
        guard let data = try await item.loadTransferable(type: Data.self) else { throw MediaImportError.unreadable }
        return try await Task.detached { try self.photo(data) }.value
    }

    func captured(_ capture: CameraCapture) async throws -> PickedFile {
        switch capture {
        case .photo(let image):
            return try await Task.detached { try self.photo(image) }.value
        case .movie(let url):
            return try await movie(at: url)
        }
    }

    /// A photo from the library or the camera. It is scaled down and re-encoded, which also drops the location and
    /// other metadata stored inside the picture. Animated GIFs are kept as they are.
    func photo(_ data: Data) throws -> PickedFile {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw MediaImportError.unreadable }
        let sourceType = CGImageSourceGetType(source) as String?
        if sourceType == UTType.gif.identifier {
            guard Int64(data.count) <= Self.maxBytes else { throw MediaImportError.tooLarge }
            let name = files.newName(pathExtension: "gif")
            try data.write(to: files.url(for: name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return PickedFile(
                localPath: name, mimeType: "image/gif", fileName: "image.gif", byteSize: Int64(data.count),
                width: nil, height: nil, durationMs: nil)
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Self.maxPhotoSide,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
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

    func photo(_ image: UIImage) throws -> PickedFile {
        guard let data = image.jpegData(compressionQuality: 0.95) else { throw MediaImportError.unreadable }
        return try photo(data)
    }

    /// A video file; `url` is moved into the attachments directory.
    func movie(at url: URL) async throws -> PickedFile {
        let ext = url.pathExtension.isEmpty ? "mov" : url.pathExtension
        let name = files.newName(pathExtension: ext)
        let destination = files.url(for: name)
        do {
            try FileManager.default.moveItem(at: url, to: destination)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw MediaImportError.unreadable
        }
        let size = files.size(of: name) ?? 0
        guard size <= Self.maxBytes else {
            files.remove(name)
            throw MediaImportError.tooLarge
        }
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: destination.path)
        let asset = AVURLAsset(url: destination)
        let seconds = (try? await asset.load(.duration))?.seconds ?? 0
        return PickedFile(
            localPath: name, mimeType: AttachmentLinks.mimeType(forFileName: name) ?? "video/quicktime",
            fileName: "\(Self.stamp()).\(ext)", byteSize: size, width: nil, height: nil,
            durationMs: seconds.isFinite && seconds > 0 ? Int(seconds * 1000) : nil)
    }

    /// Any document the user picked in the Files app. The picked file stays where it is; a copy is made.
    func document(at url: URL) async throws -> PickedFile {
        try await Task.detached { try self.copyDocument(at: url) }.value
    }

    private func copyDocument(at url: URL) throws -> PickedFile {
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
