import MintzoCore
import UIKit
import UniformTypeIdentifiers

/// What another app handed to the extension, sorted by how each item is sent. Texts and links are small and are read
/// right away; files are only copied once the user has chosen to send, so that cancelling leaves nothing behind.
struct SharedItems {
    enum Kind: Sendable {
        case image
        case video
        case file
    }

    struct FileItem: @unchecked Sendable {
        let provider: NSItemProvider
        let kind: Kind
    }

    /// The result of copying the files.
    struct Imported {
        var files: [PickedFile] = []
        var unreadable = 0
        var tooLarge = 0
        /// Files beyond what one share takes.
        var omitted = 0
    }

    private(set) var files: [FileItem] = []
    private(set) var texts: [String] = []
    private(set) var links: [String] = []

    var isEmpty: Bool { files.isEmpty && texts.isEmpty && links.isEmpty }

    func count(_ kind: Kind) -> Int { files.filter { $0.kind == kind }.count }

    static func load(from items: [NSExtensionItem]) async -> SharedItems {
        var result = SharedItems()
        for provider in items.flatMap({ $0.attachments ?? [] }) {
            if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) {
                result.files.append(FileItem(provider: provider, kind: .video))
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                result.files.append(FileItem(provider: provider, kind: .image))
            } else if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                result.files.append(FileItem(provider: provider, kind: .file))
            } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                if let url = await loadURL(provider) { result.links.append(url.absoluteString) }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.text.identifier) {
                if let text = await loadText(provider) { result.texts.append(text) }
            } else if dataType(of: provider) != nil {
                result.files.append(FileItem(provider: provider, kind: .file))
            }
        }
        return result
    }

    /// Copies up to `limit` files into the attachments directory, one after the other (the extension has little memory).
    func importFiles(with importer: MediaImporter, limit: Int) async -> Imported {
        var imported = Imported(omitted: max(0, files.count - limit))
        for item in files.prefix(limit) {
            do {
                imported.files.append(try await Self.copy(item, with: importer))
            } catch MediaImportError.tooLarge {
                imported.tooLarge += 1
            } catch {
                imported.unreadable += 1
            }
        }
        return imported
    }

    // MARK: Reading

    private static func copy(_ item: FileItem, with importer: MediaImporter) async throws -> PickedFile {
        switch item.kind {
        case .image:
            return try await representation(of: item.provider, type: UTType.image.identifier) { try importer.photo(at: $0) }
        case .video:
            let stored = try await representation(of: item.provider, type: UTType.movie.identifier) {
                try importer.storeMovie(at: $0, copy: true)
            }
            return await importer.withDuration(stored)
        case .file:
            if let type = dataType(of: item.provider) {
                return try await representation(of: item.provider, type: type) { try importer.copyDocument(at: $0) }
            }
            // Only the address of a file: read it where it is.
            guard let url = await loadURL(item.provider), url.isFileURL else { throw MediaImportError.unreadable }
            return try importer.copyDocument(at: url)
        }
    }

    /// The file another app offers lives in a temporary place that is removed when the callback returns, so `work`
    /// (which copies it) runs inside the callback.
    private static func representation(
        of provider: NSItemProvider, type: String, work: @escaping @Sendable (URL) throws -> PickedFile
    ) async throws -> PickedFile {
        try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                guard let url else {
                    continuation.resume(throwing: error ?? MediaImportError.unreadable)
                    return
                }
                do {
                    continuation.resume(returning: try work(url))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// The type to read a file from: one that stands for the content, not for its address.
    private static func dataType(of provider: NSItemProvider) -> String? {
        provider.registeredTypeIdentifiers.first { identifier in
            guard let type = UTType(identifier) else { return false }
            return type.conforms(to: .data) && !type.conforms(to: .url)
        }
    }

    private static func loadURL(_ provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
        }
    }

    private static func loadText(_ provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: String.self) { text, _ in continuation.resume(returning: text) }
        }
    }
}
