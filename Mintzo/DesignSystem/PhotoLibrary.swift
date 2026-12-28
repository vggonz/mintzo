import Photos

/// The photo library as Mintzo uses it: adding photos and videos, never reading what is in it.
enum PhotoLibrary {
    /// Whether the user already allowed adding to the library. Asking is left to the caller, so that a file arriving
    /// in the background never raises a prompt.
    static var isAllowed: Bool {
        isAuthorized(PHPhotoLibrary.authorizationStatus(for: .addOnly))
    }

    /// Asks for permission to add if it has not been asked yet, and says whether adding is allowed.
    static func requestAccess() async -> Bool {
        isAuthorized(await PHPhotoLibrary.requestAuthorization(for: .addOnly))
    }

    static func add(fileAt url: URL, isVideo: Bool) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: isVideo ? .video : .photo, fileURL: url, options: nil)
        }
    }

    private static func isAuthorized(_ status: PHAuthorizationStatus) -> Bool {
        status == .authorized || status == .limited
    }
}
