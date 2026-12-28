import Foundation
import MintzoCore

/// Copies a photo or video that has just arrived to the photo library, when the user asked for that in Settings or in
/// the chat it came from.
@MainActor
struct MediaLibrarySaver {
    let store: ChatStore
    let files: AttachmentFiles

    /// Does nothing unless the file is wanted there and the user already allowed adding to the library: a file that
    /// arrives on its own never raises the permission prompt.
    func saveIfWanted(_ attachment: Attachment) async {
        guard let id = attachment.id, PhotoLibrary.isAllowed,
            let candidate = try? await store.librarySaveCandidate(attachmentId: id),
            candidate.isWanted(settingsOn: Preferences.savesMediaToLibrary),
            let path = candidate.attachment.localPath, files.exists(path)
        else { return }
        do {
            try await PhotoLibrary.add(fileAt: files.url(for: path), isVideo: candidate.attachment.kind == .video)
            try await store.markSavedToLibrary(attachmentId: id)
        } catch {
            // Left unmarked, so that the next time the file is fetched it is tried again.
        }
    }
}
