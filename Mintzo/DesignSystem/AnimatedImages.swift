import ImageIO
import SwiftUI
import UIKit

/// Animated GIFs. Every frame is decoded, reduced so that all of them together fit in a budget of memory, and played
/// by UIKit. A picture that is not animated, or has too many frames to keep at a useful size, is left to its still
/// thumbnail.
enum AnimatedImages {
    /// What the frames of one animation may take once decoded, in a chat and in the viewer.
    static let chatBudget = 24 * 1024 * 1024
    static let viewerBudget = 64 * 1024 * 1024
    static let chatMaxPixel = 480
    static let viewerMaxPixel = 1280
    /// Below this many pixels on the long side a frame is too blurry to be worth playing.
    private static let minPixel = 200
    private static let maxFrames = 600
    /// The most entries the player is given: a frame that lasts long is repeated, which costs a reference, not pixels.
    private static let maxEntries = 3000

    private static let cache: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.totalCostLimit = 48 * 1024 * 1024
        return cache
    }()
    private static let notAnimated = NSCache<NSURL, NSNumber>()

    /// Whether the file holds a GIF with more than one frame. Only its header is read.
    static func isAnimated(at url: URL) async -> Bool {
        if notAnimated.object(forKey: url as NSURL) != nil { return false }
        if cache.object(forKey: url as NSURL) != nil { return true }
        let animated = await Task.detached(priority: .utility) { isAnimatedGIF(at: url) }.value
        if !animated { notAnimated.setObject(NSNumber(value: true), forKey: url as NSURL) }
        return animated
    }

    /// The animation for a message in the chat, kept in memory while it fits. One decode runs at a time, and a row that
    /// asks again for a file already decoded, or gives up while waiting, costs nothing.
    static func forChat(at url: URL) async -> UIImage? {
        if let cached = cache.object(forKey: url as NSURL) { return cached }
        let task = Task.detached(priority: .utility) { () -> UIImage? in
            await gate.enter()
            var image: UIImage?
            if !Task.isCancelled {
                image = cache.object(forKey: url as NSURL)
                    ?? load(at: url, budget: chatBudget, maxPixel: chatMaxPixel)
                if let image { cache.setObject(image, forKey: url as NSURL, cost: cost(of: image)) }
            }
            await gate.leave()
            return image
        }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    /// The animation for the viewer, larger and not kept.
    static func forViewer(at url: URL) async -> UIImage? {
        let task = Task.detached(priority: .userInitiated) {
            load(at: url, budget: viewerBudget, maxPixel: viewerMaxPixel)
        }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    private static let gate = DecodeGate()

    private actor DecodeGate {
        private var busy = false
        private var waiting: [CheckedContinuation<Void, Never>] = []

        func enter() async {
            guard busy else {
                busy = true
                return
            }
            await withCheckedContinuation { waiting.append($0) }
        }

        func leave() {
            if waiting.isEmpty {
                busy = false
            } else {
                waiting.removeFirst().resume()
            }
        }
    }

    private static func isAnimatedGIF(at url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 1,
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return false }
        return properties[kCGImagePropertyGIFDictionary] != nil
    }

    private static func cost(of image: UIImage) -> Int {
        let frames = image.images ?? []
        let unique = Set(frames.map { ObjectIdentifier($0) }).count
        guard let first = frames.first else { return 0 }
        return unique * Int(first.size.width * first.size.height) * 4
    }

    static func load(at url: URL, budget: Int, maxPixel: Int) -> UIImage? {
        guard isAnimatedGIF(at: url), let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count <= maxFrames,
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0
        else { return nil }
        let side = pixelSide(frames: count, width: width, height: height, budget: budget, maxPixel: maxPixel)
        guard side >= min(minPixel, max(width, height)) else { return nil }

        var frames: [UIImage] = []
        var delays: [Double] = []
        for index in 0..<count {
            if Task.isCancelled { return nil }
            guard let frame = Thumbnail.cgImage(from: source, index: index, maxPixel: side) else { return nil }
            frames.append(UIImage(cgImage: frame))
            delays.append(delay(of: source, at: index))
        }
        return animation(frames: frames, delays: delays)
    }

    /// The longest side the frames can have so that `frames` of them take at most `budget` bytes (4 bytes a pixel).
    static func pixelSide(frames: Int, width: Int, height: Int, budget: Int, maxPixel: Int) -> Int {
        let longest = max(width, height)
        let shortest = min(width, height)
        let ratio = Double(shortest) / Double(longest)
        let fitting = (Double(budget) / (4 * Double(max(frames, 1)) * ratio)).squareRoot()
        return min(maxPixel, longest, Int(fitting))
    }

    /// How long a frame stays, as browsers read it: a delay under 20 ms means "as fast as you can", shown as 100 ms.
    private static func delay(of source: CGImageSource, at index: Int) -> Double {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let value = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
            ?? (gif?[kCGImagePropertyGIFDelayTime] as? Double) ?? 0
        return value < 0.02 ? 0.1 : value
    }

    /// UIKit plays every entry for the same time, so a frame that lasts longer than another appears several times.
    static func animation(frames: [UIImage], delays: [Double]) -> UIImage? {
        guard frames.count == delays.count, !frames.isEmpty else { return nil }
        let total = delays.reduce(0, +)
        let unit = max(0.01, total / Double(maxEntries))
        var entries: [UIImage] = []
        for (frame, delay) in zip(frames, delays) {
            entries.append(contentsOf: repeatElement(frame, count: max(1, Int((delay / unit).rounded()))))
        }
        return UIImage.animatedImage(with: entries, duration: unit * Double(entries.count))
    }
}

/// A picture that is already an animation, played in a view that takes the space it is given and fills it.
struct AnimatedImageView: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> UIImageView {
        let view = UIImageView()
        view.contentMode = .scaleAspectFill
        view.clipsToBounds = true
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: UIImageView, context: Context) {
        if view.image !== image { view.image = image }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIImageView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }
}
