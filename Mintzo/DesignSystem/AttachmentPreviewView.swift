import AVFoundation
import MintzoCore
import MintzoXMPP
import SwiftUI
import UIKit

/// What a row does to show a file at full size. The screen owns the presentation (the document viewer and Mintzo's
/// media viewer), because a row may be rebuilt or reused while it is open.
struct AttachmentViewer {
    var openFile: (URL) -> Void
    var openMedia: (MediaViewerItem) -> Void
}

private struct AttachmentViewerKey: EnvironmentKey {
    static let defaultValue: AttachmentViewer? = nil
}

extension EnvironmentValues {
    var attachmentViewer: AttachmentViewer? {
        get { self[AttachmentViewerKey.self] }
        set { self[AttachmentViewerKey.self] = newValue }
    }
}

/// A file shared in a message: a picture or video thumbnail, an audio player or a file card. Files that are not on
/// this device yet show what they are and wait for a tap (or come by themselves when they are small and from the
/// user's own server).
struct AttachmentPreviewView: View {
    let attachment: Attachment
    let coordinator: AttachmentCoordinator
    /// Our own file waiting to be uploaded.
    var isUploading = false

    @Environment(\.attachmentViewer) private var viewer

    private var localURL: URL? { coordinator.localURL(for: attachment) }

    private var aspectRatio: CGFloat? {
        guard let width = attachment.width, let height = attachment.height, width > 0, height > 0 else { return nil }
        return CGFloat(width) / CGFloat(height)
    }

    private var sizeLabel: String? {
        attachment.byteSize.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
    }

    private var title: String { attachment.fileName ?? String(localized: "File") }

    var body: some View {
        content
            .taskWhenVisible {
                if coordinator.shouldFetchAutomatically(attachment) {
                    coordinator.download(attachment, automatic: true)
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        if let url = localURL {
            switch attachment.kind {
            case .image:
                Button { viewer?.openMedia(MediaViewerItem(url: url, isVideo: false)) } label: {
                    MediaThumbnail(source: .image(url), aspectRatio: aspectRatio, isUploading: isUploading)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Photo"))
            case .video:
                Button { viewer?.openMedia(MediaViewerItem(url: url, isVideo: true)) } label: {
                    MediaThumbnail(source: .video(url), aspectRatio: aspectRatio, isUploading: isUploading)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Video"))
            case .audio:
                AudioAttachmentView(url: url, durationMs: attachment.durationMs, isUploading: isUploading)
            case .file:
                Button { viewer?.openFile(url) } label: {
                    FileCard(
                        symbol: "doc.fill", title: title, subtitle: sizeLabel, accessory: isUploading ? .progress : .none)
                }
                .buttonStyle(.plain)
            }
        } else {
            remoteContent
        }
    }

    /// The file is only on the server.
    @ViewBuilder
    private var remoteContent: some View {
        let isFetching = coordinator.isFetching(attachment)
        let failure = coordinator.phase(of: attachment)
        let accessory: FileCard.Accessory = {
            if isFetching { return .progress }
            if case .failed = failure { return .retry }
            return coordinator.canDownload ? .download : .none
        }()
        VStack(alignment: .leading, spacing: 4) {
            Button {
                coordinator.download(attachment)
            } label: {
                if attachment.kind == .image, let ratio = aspectRatio {
                    RemoteImagePlaceholder(aspectRatio: ratio, accessory: accessory, sizeLabel: sizeLabel)
                } else {
                    FileCard(symbol: symbol(for: attachment.kind), title: title, subtitle: sizeLabel, accessory: accessory)
                }
            }
            .buttonStyle(.plain)
            .disabled(isFetching || !coordinator.canDownload)
            if case .failed(let error) = failure {
                Text(Self.text(for: error))
                    .font(.caption2)
                    .multilineTextAlignment(.leading)
            } else if attachment.freedAt != nil, !isFetching {
                Text("Removed from this device")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func symbol(for kind: AttachmentKind) -> String {
        switch kind {
        case .image: "photo"
        case .video: "video.fill"
        case .audio: "waveform"
        case .file: "doc.fill"
        }
    }

    static func text(for error: FileDownloadError) -> LocalizedStringKey {
        switch error {
        case .invalidLink: "This file's link isn't safe to open."
        case .tooLarge: "This file is too large to download."
        case .notFound: "The server no longer has this file."
        case .decryptionFailed: "The file couldn't be decrypted. Tap to try again."
        case .failed: "The download failed. Tap to try again."
        }
    }
}

// MARK: - Pieces

private struct FileCard: View {
    enum Accessory { case none, download, progress, retry }

    let symbol: String
    let title: String
    let subtitle: String?
    var accessory: Accessory = .none

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.title2)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: title).font(.subheadline).lineLimit(1)
                if let subtitle { Text(verbatim: subtitle).font(.caption).opacity(0.7) }
            }
            .frame(maxWidth: 200, alignment: .leading)
            switch accessory {
            case .none: EmptyView()
            case .download: Image(systemName: "arrow.down.circle")
            case .progress: ProgressView().controlSize(.small)
            case .retry: Image(systemName: "arrow.clockwise.circle")
            }
        }
        .frame(minHeight: 36)
    }
}

private struct RemoteImagePlaceholder: View {
    let aspectRatio: CGFloat
    let accessory: FileCard.Accessory
    let sizeLabel: String?

    var body: some View {
        Color.clear
            .aspectRatio(min(max(aspectRatio, 0.6), 1.8), contentMode: .fit)
            .frame(maxWidth: 240)
            .background(.quaternary)
            .overlay {
                VStack(spacing: 6) {
                    switch accessory {
                    case .progress:
                        ProgressView()
                    case .retry:
                        Image(systemName: "arrow.clockwise.circle.fill").font(.largeTitle)
                    default:
                        Image(systemName: "arrow.down.circle.fill").font(.largeTitle)
                    }
                    if let sizeLabel { Text(verbatim: sizeLabel).font(.caption) }
                }
                .foregroundStyle(.secondary)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

private struct MediaThumbnail: View {
    enum Source: Equatable {
        case image(URL)
        case video(URL)
    }

    let source: Source
    let aspectRatio: CGFloat?
    let isUploading: Bool

    @State private var image: UIImage?
    /// The playing animation of a GIF, held only while the row is on the screen.
    @State private var animation: UIImage?
    @State private var isGIF = false
    @State private var isOnScreen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// A thumbnail already made is there from the first frame, so that the row doesn't change size when it comes back
    /// into view.
    init(source: Source, aspectRatio: CGFloat?, isUploading: Bool) {
        self.source = source
        self.aspectRatio = aspectRatio
        self.isUploading = isUploading
        _image = State(initialValue: Thumbnails.cachedImage(for: source))
    }

    /// The size the sender gave is used before the picture is read, so the row doesn't change size when the thumbnail
    /// arrives.
    private var ratio: CGFloat {
        var natural: CGFloat = 4.0 / 3.0
        if let aspectRatio {
            natural = aspectRatio
        } else if let image {
            natural = image.size.width / max(image.size.height, 1)
        }
        return min(max(natural, 0.6), 1.8)
    }

    private var isVideo: Bool {
        if case .video = source { return true }
        return false
    }

    private var imageURL: URL? {
        if case .image(let url) = source { return url }
        return nil
    }

    /// A GIF plays in the chat while it is on the screen, unless the person asked for less motion or for saving power;
    /// it then shows its first frame, and plays in the viewer.
    private var playsGIF: Bool { !reduceMotion && !ProcessInfo.processInfo.isLowPowerModeEnabled }

    private struct PlaybackKey: Equatable {
        var url: URL?
        var isOnScreen: Bool
        var plays: Bool
    }

    var body: some View {
        Color.clear
            .aspectRatio(ratio, contentMode: .fit)
            .frame(maxWidth: 240)
            .background(.quaternary)
            .overlay {
                if let animation {
                    AnimatedImageView(image: animation)
                } else if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                }
            }
            .overlay {
                if isUploading {
                    ProgressView().padding(10).background(.ultraThinMaterial, in: Circle())
                } else if isVideo {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(.white.opacity(0.9))
                        .shadow(radius: 4)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if isGIF, animation == nil {
                    Text(verbatim: "GIF")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.55), in: Capsule())
                        .padding(6)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .onScrollVisibilityChange(threshold: 0.3) { isOnScreen = $0 }
            .taskWhenVisible(id: source) {
                switch source {
                case .image(let url): image = await Thumbnails.image(at: url, maxPixel: 720)
                case .video(let url): image = await Thumbnails.poster(forVideoAt: url)
                }
            }
            .task(id: PlaybackKey(url: imageURL, isOnScreen: isOnScreen, plays: playsGIF)) {
                guard let url = imageURL, isOnScreen else {
                    animation = nil
                    return
                }
                guard await AnimatedImages.isAnimated(at: url), !Task.isCancelled else { return }
                isGIF = true
                let playing = playsGIF ? await AnimatedImages.forChat(at: url) : nil
                // A row that left the screen meanwhile must not keep the frames.
                if !Task.isCancelled { animation = playing }
            }
    }
}

private struct AudioAttachmentView: View {
    let url: URL
    let durationMs: Int?
    let isUploading: Bool

    private var playback: AudioPlayback { AudioPlayback.shared }

    var body: some View {
        HStack(spacing: 10) {
            if isUploading {
                ProgressView().frame(width: 34, height: 34)
            } else {
                Button { playback.toggle(url) } label: {
                    Image(systemName: playback.isPlaying(url) ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 34))
                }
                .accessibilityLabel(Text(playback.isPlaying(url) ? "Pause" : "Play"))
            }
            VStack(alignment: .leading, spacing: 4) {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().opacity(0.3)
                        Capsule().frame(width: max(4, geometry.size.width * playback.progress(of: url)))
                    }
                }
                .frame(width: 140, height: 4)
                if let durationMs {
                    Text(verbatim: Self.format(seconds: durationMs / 1000)).font(.caption2).monospacedDigit().opacity(0.8)
                }
            }
        }
    }

    static func format(seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

// MARK: - Thumbnails

/// Small pictures made off the main thread and kept in memory while they fit.
enum Thumbnails {
    private static let cache = NSCache<NSURL, UIImage>()

    fileprivate static func cachedImage(for source: MediaThumbnail.Source) -> UIImage? {
        switch source {
        case .image(let url), .video(let url): cache.object(forKey: url as NSURL)
        }
    }

    static func image(at url: URL, maxPixel: Int) async -> UIImage? {
        if let cached = cache.object(forKey: url as NSURL) { return cached }
        let image = await Task.detached(priority: .utility) { () -> UIImage? in
            Thumbnail.cgImage(at: url, maxPixel: maxPixel).map { UIImage(cgImage: $0) }
        }.value
        if let image { cache.setObject(image, forKey: url as NSURL) }
        return image
    }

    static func poster(forVideoAt url: URL) async -> UIImage? {
        if let cached = cache.object(forKey: url as NSURL) { return cached }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 720, height: 720)
        guard let result = try? await generator.image(at: .zero) else { return nil }
        let image = UIImage(cgImage: result.image)
        cache.setObject(image, forKey: url as NSURL)
        return image
    }
}
