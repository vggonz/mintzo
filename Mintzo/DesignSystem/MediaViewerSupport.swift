import AVFoundation
import AVKit
import ImageIO
import SwiftUI
import UIKit

/// Lets a view be pulled away vertically to close what shows it: the view follows the finger and shrinks a little,
/// and is let go past a distance or a speed, or springs back.
@MainActor
final class DragToDismiss: NSObject, UIGestureRecognizerDelegate {
    private static let distance: CGFloat = 120
    private static let speed: CGFloat = 900
    /// The drag that counts as "all the way": the background is fully faded by then.
    private static let fullDistance: CGFloat = 300

    let recognizer = UIPanGestureRecognizer()
    private let moving: UIView

    /// Whether a drag that has just started may take over; the view's own gestures get to say no (zoomed in, controls).
    var allowsStart: (UIPanGestureRecognizer) -> Bool = { _ in true }
    /// Lets the view's own gestures keep working during the drag (a player's controls).
    var allowsSimultaneousGestures = false
    /// How far the drag has gone, from 0 (at rest) to 1.
    var onProgress: (CGFloat) -> Void = { _ in }
    var onDismiss: () -> Void = {}

    /// `moving` is the view that follows the finger; `host` is the stable view that receives the gesture.
    init(moving: UIView, host: UIView) {
        self.moving = moving
        super.init()
        recognizer.addTarget(self, action: #selector(handle))
        recognizer.delegate = self
        recognizer.maximumNumberOfTouches = 1
        recognizer.cancelsTouchesInView = false
        host.addGestureRecognizer(recognizer)
    }

    @objc private func handle(_ pan: UIPanGestureRecognizer) {
        let translation = pan.translation(in: pan.view)
        switch pan.state {
        case .changed:
            if pan.numberOfTouches > 1 {
                // A second finger is a pinch, not a drag.
                pan.isEnabled = false
                pan.isEnabled = true
                return
            }
            let progress = min(abs(translation.y) / Self.fullDistance, 1)
            let scale = 1 - 0.15 * progress
            moving.transform = CGAffineTransform(translationX: translation.x, y: translation.y).scaledBy(x: scale, y: scale)
            onProgress(progress)
        case .ended:
            let velocity = pan.velocity(in: pan.view).y
            let flung = abs(velocity) > Self.speed && velocity * translation.y >= 0
            if abs(translation.y) > Self.distance || flung {
                finish(direction: translation.y == 0 ? velocity : translation.y)
            } else {
                springBack()
            }
        case .cancelled, .failed:
            springBack()
        default:
            break
        }
    }

    private func finish(direction: CGFloat) {
        let height = moving.superview?.bounds.height ?? moving.bounds.height
        UIView.animate(
            withDuration: 0.2, delay: 0, options: [.curveEaseIn],
            animations: {
                self.moving.transform = CGAffineTransform(translationX: 0, y: direction < 0 ? -height : height)
                self.onProgress(1)
            },
            completion: { _ in self.onDismiss() })
    }

    private func springBack() {
        UIView.animate(
            withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0,
            options: [.allowUserInteraction],
            animations: { self.moving.transform = .identity })
        onProgress(0)
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        let velocity = pan.velocity(in: pan.view)
        return abs(velocity.y) > abs(velocity.x) && allowsStart(pan)
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        allowsSimultaneousGestures
    }
}

// MARK: - Pictures

/// A picture that can be pinched, double-tapped to zoom and dragged down to close.
struct ZoomableImage: UIViewRepresentable {
    let image: UIImage
    var onTap: () -> Void
    var onDragProgress: (CGFloat) -> Void
    var onDismiss: () -> Void

    func makeUIView(context: Context) -> ZoomContainer { ZoomContainer() }

    func updateUIView(_ view: ZoomContainer, context: Context) {
        view.onTap = onTap
        view.drag.onProgress = onDragProgress
        view.drag.onDismiss = onDismiss
        view.setImage(image)
    }
}

final class ZoomContainer: UIView, UIScrollViewDelegate {
    private let scrollView = UIScrollView()
    private let imageView = UIImageView()
    private var laidOutSize = CGSize.zero
    private(set) var drag: DragToDismiss!
    var onTap: () -> Void = {}

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        scrollView.delegate = self
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.bouncesZoom = true
        addSubview(scrollView)
        scrollView.addSubview(imageView)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped))
        doubleTap.numberOfTapsRequired = 2
        let singleTap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        singleTap.require(toFail: doubleTap)
        scrollView.addGestureRecognizer(doubleTap)
        scrollView.addGestureRecognizer(singleTap)

        drag = DragToDismiss(moving: scrollView, host: self)
        drag.allowsStart = { [weak self] _ in self?.isAtRestZoom ?? false }
        scrollView.panGestureRecognizer.require(toFail: drag.recognizer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private var isAtRestZoom: Bool { scrollView.zoomScale <= scrollView.minimumZoomScale + 0.01 }

    func setImage(_ image: UIImage) {
        guard imageView.image !== image else { return }
        imageView.image = image
        laidOutSize = .zero
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // The scroll view may be moved by a drag, so its frame is set through bounds and center.
        scrollView.bounds.size = bounds.size
        scrollView.center = CGPoint(x: bounds.midX, y: bounds.midY)
        if laidOutSize != bounds.size {
            laidOutSize = bounds.size
            fitImage()
        }
    }

    /// Shows the whole picture, centred.
    private func fitImage() {
        guard let size = imageView.image?.size, size.width > 0, size.height > 0, bounds.width > 0, bounds.height > 0
        else { return }
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 1
        scrollView.zoomScale = 1
        imageView.frame = CGRect(origin: .zero, size: size)
        scrollView.contentSize = size
        let fit = min(bounds.width / size.width, bounds.height / size.height)
        scrollView.minimumZoomScale = fit
        scrollView.maximumZoomScale = max(fit * 4, 1)
        scrollView.zoomScale = fit
        centerContent()
        scrollView.contentOffset = CGPoint(x: -scrollView.contentInset.left, y: -scrollView.contentInset.top)
    }

    /// While the picture is smaller than the screen along an axis, insets keep it in the middle.
    private func centerContent() {
        let size = scrollView.bounds.size
        let content = scrollView.contentSize
        let horizontal = max((size.width - content.width) / 2, 0)
        let vertical = max((size.height - content.height) / 2, 0)
        scrollView.contentInset = UIEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) { centerContent() }

    @objc private func tapped() { onTap() }

    @objc private func doubleTapped(_ gesture: UITapGestureRecognizer) {
        if !isAtRestZoom {
            scrollView.setZoomScale(scrollView.minimumZoomScale, animated: true)
            return
        }
        let target = min(scrollView.maximumZoomScale, scrollView.minimumZoomScale * 2.5)
        let point = gesture.location(in: imageView)
        let size = CGSize(width: scrollView.bounds.width / target, height: scrollView.bounds.height / target)
        scrollView.zoom(
            to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height),
            animated: true)
    }
}

enum ViewerImages {
    /// Larger pictures (a 48-megapixel photo is 8000 pixels wide) are shown reduced, which still holds up to a
    /// generous zoom while keeping memory in check.
    static let maxPixel = 4096

    static func load(_ url: URL) async -> UIImage? {
        await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? maxPixel
            let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? maxPixel
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: min(maxPixel, max(width, height, 1)),
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
        }.value
    }
}

// MARK: - Videos

/// A video with the system's playback controls that can be dragged down to close. It plays as soon as it appears.
struct ViewerVideoPlayer: UIViewControllerRepresentable {
    let url: URL
    var onDragProgress: (CGFloat) -> Void
    var onDismiss: () -> Void

    func makeUIViewController(context: Context) -> VideoViewerController { VideoViewerController(url: url) }

    func updateUIViewController(_ controller: VideoViewerController, context: Context) {
        controller.drag?.onProgress = onDragProgress
        controller.drag?.onDismiss = onDismiss
    }

    static func dismantleUIViewController(_ controller: VideoViewerController, coordinator: ()) {
        controller.stop()
    }
}

final class VideoViewerController: UIViewController {
    private let player: AVPlayer
    private let playerController = AVPlayerViewController()
    private(set) var drag: DragToDismiss?
    private var changedAudioSession = false

    init(url: URL) {
        player = AVPlayer(url: url)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        playerController.player = player
        addChild(playerController)
        playerController.view.frame = view.bounds
        playerController.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(playerController.view)
        playerController.didMove(toParent: self)

        let drag = DragToDismiss(moving: playerController.view, host: view)
        drag.allowsSimultaneousGestures = true
        // The bottom strip holds the scrubber; a vertical drag there is not meant to close the video.
        drag.allowsStart = { [weak self] pan in
            guard let self else { return false }
            return pan.location(in: self.view).y < self.view.bounds.height - 160
        }
        self.drag = drag
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // The default category would keep the sound off with the silent switch on. A call in progress keeps its own.
        let session = AVAudioSession.sharedInstance()
        if session.category != .playAndRecord {
            try? session.setCategory(.playback, mode: .moviePlayback)
            try? session.setActive(true)
            changedAudioSession = true
        }
        player.play()
    }

    func stop() {
        player.pause()
        if changedAudioSession {
            changedAudioSession = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}
