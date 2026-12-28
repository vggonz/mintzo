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
            } else if isTextFile(provider), dataType(of: provider) != nil {
                result.files.append(FileItem(provider: provider, kind: .file))
            } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                if let url = await loadURL(provider) { result.links.append(url.absoluteString) }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.text.identifier) {
                if let text = await loadText(provider) { result.texts.append(text) }
            } else if dataType(of: provider) != nil {
                result.files.append(FileItem(provider: provider, kind: .file))
            }
        }
        // Some apps hand over a text only as the text of the item, with nothing attached.
        if result.isEmpty {
            for item in items {
                let text = item.attributedContentText?.string ?? ""
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { result.texts.append(text) }
            }
            if !result.isEmpty { ExtensionLog.add("share: text taken from the item, not from an attachment") }
        }
        if result.isEmpty { ExtensionLog.add("share: nothing readable. " + describe(items)) }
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
            return try await representation(of: item.provider, type: MediaImporter.imageType(of: item.provider)) {
                try importer.photo(at: $0)
            }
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
            guard let url = await loadURL(item.provider), url.isFileURL, !refuses(url) else {
                throw MediaImportError.unreadable
            }
            return try importer.copyDocument(at: url)
        }
    }

    /// Whether `url` lies inside the App Group container, which holds the database and the keys. Another app could
    /// name such a file and have the extension read it and send it away, so a file there is never read. What the system
    /// hands over lives in the extension's own temporary directory, outside the container.
    private static func refuses(_ url: URL) -> Bool {
        guard let root = SharedContainer.groupURL else { return false }
        func components(_ url: URL) -> [String] {
            url.resolvingSymlinksInPath().standardizedFileURL.pathComponents.map { $0.lowercased() }
        }
        let container = components(root)
        let target = components(url)
        let inside = target.count >= container.count && Array(target.prefix(container.count)) == container
        if inside { ExtensionLog.add("share: a file inside the app's own storage was refused") }
        return inside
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
                guard !refuses(url) else {
                    continuation.resume(throwing: MediaImportError.unreadable)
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

    /// A text document (a ".txt" log, say) is sent as the file it is, not read into a message: a text that long would be
    /// left out.
    private static func isTextFile(_ provider: NSItemProvider) -> Bool {
        guard let name = provider.suggestedName else { return false }
        let ext = (name as NSString).pathExtension
        return !ext.isEmpty && UTType(filenameExtension: ext)?.conforms(to: .text) == true
    }

    /// Reads a text offered by another app. The way an app registers its text varies (a string, the bytes of a UTF-8
    /// text, a small file), so each way is tried in turn; when none works the line in the log says which failed and why.
    private static func loadText(_ provider: NSItemProvider) async -> String? {
        var attempts: [String] = []

        let object = await withCheckedContinuation { (continuation: CheckedContinuation<(String?, String?), Never>) in
            _ = provider.loadObject(ofClass: String.self) { text, error in
                continuation.resume(returning: (text, error.map { String(describing: $0) }))
            }
        }
        if let text = object.0 { return text }
        attempts.append("string: \(object.1 ?? "nothing")")

        let types = provider.registeredTypeIdentifiers.filter { UTType($0)?.conforms(to: .text) == true }
        for type in types {
            let result = await withCheckedContinuation { (continuation: CheckedContinuation<(Data?, String?), Never>) in
                _ = provider.loadDataRepresentation(forTypeIdentifier: type) { data, error in
                    continuation.resume(returning: (data, error.map { String(describing: $0) }))
                }
            }
            if let data = result.0, let text = SharedText.decode(data) {
                ExtensionLog.add("share: text read as data of \(type) after: " + attempts.joined(separator: "; "))
                return text
            }
            attempts.append("data \(type): \(result.0 == nil ? result.1 ?? "nothing" : "not text, \(result.0?.count ?? 0) bytes")")
        }

        for type in types {
            let text = await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
                provider.loadItem(forTypeIdentifier: type, options: nil) { item, _ in
                    switch item {
                    case let text as String:
                        continuation.resume(returning: text)
                    case let data as Data:
                        continuation.resume(returning: SharedText.decode(data))
                    case let url as URL where url.isFileURL && !refuses(url):
                        continuation.resume(returning: (try? Data(contentsOf: url)).flatMap(SharedText.decode))
                    default:
                        continuation.resume(returning: nil)
                    }
                }
            }
            if let text {
                ExtensionLog.add("share: text read as an item of \(type) after: " + attempts.joined(separator: "; "))
                return text
            }
            attempts.append("item \(type): nothing")
        }

        ExtensionLog.add("share: a text could not be read. " + describe(provider) + " Tried " + attempts.joined(separator: "; "))
        return nil
    }

    // MARK: Describing (for the log: kinds and types, never the content)

    private static func describe(_ provider: NSItemProvider) -> String {
        let types = provider.registeredTypeIdentifiers.joined(separator: ",")
        return "types=[\(types)] named=\(provider.suggestedName != nil)."
    }

    private static func describe(_ items: [NSExtensionItem]) -> String {
        let providers = items.flatMap { $0.attachments ?? [] }
        let text = items.contains { !($0.attributedContentText?.string ?? "").isEmpty }
        return "items=\(items.count) attachments=\(providers.count) contentText=\(text) "
            + providers.map(describe).joined(separator: " ")
    }
}
