import PhotosUI
import SwiftUI
import UIKit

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
