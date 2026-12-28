import Photos
import SwiftUI
import UIKit

/// A picture or video of a message, opened over the chat.
struct MediaViewerItem: Identifiable, Equatable {
    let url: URL
    let isVideo: Bool

    var id: URL { url }
}

/// Several pictures and videos to page through, opened at one of them. `items` is never empty.
struct MediaViewerSelection: Identifiable {
    let id = UUID()
    let items: [MediaViewerItem]
    let start: Int
}

/// Full-screen view of a picture or video: pinch or double-tap to zoom, drag down to close, share or save to Photos.
/// With more than one item, swiping sideways moves between them.
struct MediaViewer: View {
    let items: [MediaViewerItem]

    @Environment(\.dismiss) private var dismiss
    @State private var index: Int
    @State private var showsChrome = true
    @State private var dragProgress: CGFloat = 0
    @State private var notice: Notice?

    init(item: MediaViewerItem) {
        self.init(items: [item], start: 0)
    }

    init(items: [MediaViewerItem], start: Int) {
        self.items = items
        _index = State(initialValue: min(max(start, 0), items.count - 1))
    }

    private var item: MediaViewerItem { items[min(index, items.count - 1)] }

    private enum Notice: Equatable {
        case saved, denied, failed

        var text: LocalizedStringKey {
            switch self {
            case .saved: "Saved to Photos"
            case .denied: "Allow Mintzo to add to Photos in Settings to save."
            case .failed: "It couldn't be saved to Photos."
            }
        }
    }

    /// Videos keep their buttons on screen: a tap belongs to the player's own controls.
    private var showsButtons: Bool { (item.isVideo || showsChrome) && dragProgress == 0 }

    var body: some View {
        ZStack {
            Color.black.opacity(1 - Double(dragProgress)).ignoresSafeArea()
            content.ignoresSafeArea()
            if showsButtons { buttons.transition(.opacity) }
            if let notice {
                Text(notice.text)
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 32)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .transition(.opacity)
                    .task(id: notice) {
                        try? await Task.sleep(for: .seconds(2.5))
                        withAnimation { self.notice = nil }
                    }
            }
        }
        .presentationBackground(.clear)
        .preferredColorScheme(.dark)
        .statusBarHidden(!item.isVideo && !showsChrome)
        .animation(.easeInOut(duration: 0.2), value: showsButtons)
        .animation(.easeInOut(duration: 0.2), value: notice)
    }

    @ViewBuilder
    private var content: some View {
        if items.count == 1 {
            page(at: 0)
        } else {
            TabView(selection: $index) {
                ForEach(items.indices, id: \.self) { position in
                    page(at: position).tag(position)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
        }
    }

    private func page(at position: Int) -> some View {
        MediaViewerPage(
            item: items[position], isCurrent: position == index, isNear: abs(position - index) <= 1,
            onTap: { showsChrome.toggle() }, onDragProgress: reportDrag, onDismiss: close)
    }

    private var buttons: some View {
        VStack {
            HStack(spacing: 12) {
                Button { dismiss() } label: { ViewerButtonIcon(systemImage: "xmark") }
                    .accessibilityLabel(Text("Close"))
                Spacer()
                ShareLink(item: item.url) { ViewerButtonIcon(systemImage: "square.and.arrow.up") }
                    .accessibilityLabel(Text("Share"))
                Button { Task { await save() } } label: { ViewerButtonIcon(systemImage: "arrow.down.to.line") }
                    .accessibilityLabel(Text("Save to Photos"))
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            Spacer()
        }
    }

    // MARK: Behaviour

    /// The drag follows the finger; letting go animates the way back to rest.
    private func reportDrag(_ progress: CGFloat) {
        if progress == 0 {
            withAnimation(.easeOut(duration: 0.25)) { dragProgress = 0 }
        } else {
            dragProgress = progress
        }
    }

    /// The drag already took the picture off the screen, so the cover goes without a second animation.
    private func close() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { dismiss() }
    }

    private func save() async {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            notice = .denied
            return
        }
        let url = item.url
        let isVideo = item.isVideo
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: isVideo ? .video : .photo, fileURL: url, options: nil)
            }
            notice = .saved
        } catch {
            notice = .failed
        }
    }
}

/// One picture or video of the viewer. Only the page on the screen plays a video, and only it and its neighbours hold
/// a picture, so paging through a long list keeps memory in check.
private struct MediaViewerPage: View {
    let item: MediaViewerItem
    let isCurrent: Bool
    let isNear: Bool
    var onTap: () -> Void
    var onDragProgress: (CGFloat) -> Void
    var onDismiss: () -> Void

    @State private var image: UIImage?
    /// Whether `image` is the full-size one rather than the small preview.
    @State private var hasFullImage = false
    @State private var failedToLoad = false

    private struct Load: Equatable {
        var isNear: Bool
        var isCurrent: Bool
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: Load(isNear: isNear, isCurrent: isCurrent)) { await loadImage() }
    }

    @ViewBuilder
    private var content: some View {
        if item.isVideo {
            if isCurrent {
                ViewerVideoPlayer(url: item.url, onDragProgress: onDragProgress, onDismiss: onDismiss)
            } else {
                Color.clear
            }
        } else if let image {
            ZoomableImage(image: image, onTap: onTap, onDragProgress: onDragProgress, onDismiss: onDismiss)
                .accessibilityLabel(Text("Photo"))
        } else if failedToLoad {
            Label("This photo can't be shown.", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.white)
        } else if isNear {
            ProgressView().tint(.white)
        }
    }

    /// The small preview, usually made for the chat already, is all a neighbour of the page on screen holds; the
    /// full-size picture is only decoded for the page the person is on, so flipping through many does not decode them all.
    private func loadImage() async {
        guard !item.isVideo else { return }
        guard isNear else {
            image = nil
            hasFullImage = false
            return
        }
        if image == nil {
            let preview = await Thumbnails.image(at: item.url, maxPixel: 720)
            guard !Task.isCancelled else { return }
            image = preview
        }
        guard isCurrent, !hasFullImage else { return }
        if let full = await ViewerImages.load(item.url) {
            // The page was left behind while the picture loaded: it is not kept.
            guard !Task.isCancelled else { return }
            image = full
            hasFullImage = true
        } else if image == nil, !Task.isCancelled {
            failedToLoad = true
        }
    }
}

/// A round button over the picture.
private struct ViewerButtonIcon: View {
    let systemImage: String

    var body: some View {
        Image(systemName: systemImage)
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
            .frame(width: 40, height: 40)
            .background(.ultraThinMaterial, in: Circle())
            .contentShape(Circle())
    }
}
