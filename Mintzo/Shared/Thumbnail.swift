import CoreGraphics
import Foundation
import ImageIO

/// Reduced copies of pictures made with ImageIO: upright (the orientation stored in the file is applied), never
/// larger than `maxPixel` on the longer side, and decoded without loading the whole file first. Used by the app and
/// by the extensions, which have little memory.
enum Thumbnail {
    /// A reduced copy of the picture an image source holds (of its frame number `index`, for an animation).
    /// `decodeImmediately` decodes the pixels now, which is what work done off the main thread wants; otherwise ImageIO
    /// decodes when the image is first drawn.
    static func cgImage(
        from source: CGImageSource, index: Int = 0, maxPixel: Int, decodeImmediately: Bool = true
    ) -> CGImage? {
        var options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        if decodeImmediately { options[kCGImageSourceShouldCacheImmediately] = true }
        return CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary)
    }

    /// The same for a picture in a file, which is read piece by piece. `nil` when the file is not a picture.
    static func cgImage(at url: URL, maxPixel: Int, decodeImmediately: Bool = true) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return cgImage(from: source, maxPixel: maxPixel, decodeImmediately: decodeImmediately)
    }
}
