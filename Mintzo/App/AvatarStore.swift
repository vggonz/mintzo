import ImageIO
import MintzoCore
import Observation
import UIKit

/// The largest picture size the UI needs, in pixels.
private let avatarThumbnailPixels = 384

/// The pictures people published for themselves, ready to draw. Files are decoded once, at a size that is enough for
/// the largest place an avatar appears, and kept in memory by address.
@MainActor
@Observable
final class AvatarStore {
    private let files: AttachmentFiles?
    private(set) var images: [String: UIImage] = [:]
    @ObservationIgnored private var loadedHashes: [String: String] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?

    /// `files` is `nil` where nobody has a picture (demo mode).
    init(files: AttachmentFiles?) {
        self.files = files
    }

    func start(store: ChatStore, accountId: Int64) {
        guard task == nil, let files else { return }
        let stream = store.avatarsStream(accountId: accountId)
        task = Task { [weak self] in
            do {
                for try await records in stream {
                    guard let self else { return }
                    await apply(records, files: files)
                }
            } catch {}
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        images = [:]
        loadedHashes = [:]
    }

    /// The picture of a person, or `nil` when they have none (the caller then draws their initials).
    func image(for address: String) -> UIImage? {
        if let image = images[address] { return image }
        // A full address (with a resource) belongs to the account without it.
        if let slash = address.firstIndex(of: "/"), address.contains("@") { return images[String(address[..<slash])] }
        return nil
    }

    /// Where the picture of a person or a room is stored, or `nil` when it has none.
    func fileURL(for address: String) -> URL? {
        guard let files, let hash = loadedHashes[address] else { return nil }
        return files.url(for: hash)
    }

    private func apply(_ records: [AvatarRecord], files: AttachmentFiles) async {
        let current = Dictionary(records.map { ($0.jid, $0.hash) }, uniquingKeysWith: { $1 })
        var updated = images
        var changed = false
        for jid in updated.keys where current[jid] == nil {
            updated[jid] = nil
            loadedHashes[jid] = nil
            changed = true
        }
        for (jid, hash) in current where loadedHashes[jid] != hash {
            let url = files.url(for: hash)
            let image = await Task.detached(priority: .utility) { Self.thumbnail(at: url) }.value
            if Task.isCancelled { return }
            changed = true
            if let image {
                updated[jid] = image
                loadedHashes[jid] = hash
            } else {
                updated[jid] = nil
                loadedHashes[jid] = nil
            }
        }
        // Every avatar view reads `images`; leave it alone when nothing about the pictures changed.
        if changed { images = updated }
    }

    private nonisolated static func thumbnail(at url: URL) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: avatarThumbnailPixels,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

/// Turns a photo into the small square PNG published as our picture.
enum AvatarImageEncoder {
    /// Tried in turn until the result is small enough.
    private static let sides = [256, 192, 128, 96]

    static func encode(_ data: Data, maxBytes: Int) -> (png: Data, side: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1024,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let image = UIImage(cgImage: cgImage)
        for side in sides {
            if let png = render(image, side: side), png.count <= maxBytes { return (png, side) }
        }
        return nil
    }

    /// Fills the square with the middle of the image.
    private static func render(_ image: UIImage, side: Int) -> Data? {
        guard image.size.width > 0, image.size.height > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let target = CGFloat(side)
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: target, height: target), format: format)
        return renderer.pngData { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: target, height: target))
            let scale = target / min(image.size.width, image.size.height)
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            image.draw(in: CGRect(x: (target - size.width) / 2, y: (target - size.height) / 2, width: size.width, height: size.height))
        }
    }
}
