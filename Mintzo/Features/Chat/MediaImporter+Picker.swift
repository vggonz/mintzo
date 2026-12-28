import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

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

/// What the photo picker and the camera hand over, turned into files.
extension MediaImporter {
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
}

/// Pictures and videos taken from the pasteboard. They only cross to the importer's task once, so sharing them is safe.
struct PastedProviders: @unchecked Sendable {
    let providers: [NSItemProvider]
}

/// The result of copying what was pasted.
struct PastedBatch: Sendable {
    var files: [PickedFile] = []
    var unreadable = 0
    var tooLarge = 0
    /// Items beyond what one paste takes.
    var omitted = 0
}

extension MediaImporter {
    /// Copies up to `limit` pasted pictures and videos into the attachments directory, one after the other (a video
    /// can be large). What can't be read or is too large is counted instead of failing the rest.
    func pasted(_ items: PastedProviders, limit: Int) async -> PastedBatch {
        var batch = PastedBatch(omitted: max(0, items.providers.count - limit))
        for provider in items.providers.prefix(limit) {
            do {
                batch.files.append(try await pastedFile(from: provider))
            } catch MediaImportError.tooLarge {
                batch.tooLarge += 1
            } catch {
                batch.unreadable += 1
            }
        }
        return batch
    }

    private func pastedFile(from provider: NSItemProvider) async throws -> PickedFile {
        if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) {
            let stored = try await Self.representation(of: provider, type: UTType.movie.identifier) {
                try self.storeMovie(at: $0, copy: true)
            }
            return await withDuration(stored)
        }
        guard provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) else {
            throw MediaImportError.unreadable
        }
        return try await Self.representation(of: provider, type: Self.imageType(of: provider)) { try self.photo(at: $0) }
    }

    /// The file the pasteboard offers lives in a temporary place that is removed when the callback returns, so `work`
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
}
