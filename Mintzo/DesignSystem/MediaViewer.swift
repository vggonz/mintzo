import Photos
import SwiftUI
import UIKit

/// A picture or video of a message, opened over the chat.
struct MediaViewerItem: Identifiable, Equatable {
    let url: URL
    let isVideo: Bool

    var id: URL { url }
}

/// Full-screen view of a picture or video: pinch or double-tap to zoom, drag down to close, share or save to Photos.
struct MediaViewer: View {
    let item: MediaViewerItem

    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var failedToLoad = false
    @State private var showsChrome = true
    @State private var dragProgress: CGFloat = 0
    @State private var notice: Notice?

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
        .task { await loadImage() }
    }

    @ViewBuilder
    private var content: some View {
        if item.isVideo {
            ViewerVideoPlayer(url: item.url, onDragProgress: reportDrag, onDismiss: close)
        } else if let image {
            ZoomableImage(
                image: image, onTap: { showsChrome.toggle() }, onDragProgress: reportDrag, onDismiss: close
            )
            .accessibilityLabel(Text("Photo"))
        } else if failedToLoad {
            Label("This photo can't be shown.", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.white)
        } else {
            ProgressView().tint(.white)
        }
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

    private func loadImage() async {
        guard !item.isVideo else { return }
        // A small version, usually already made for the chat, shows at once while the full one is prepared.
        image = await Thumbnails.image(at: item.url, maxPixel: 720)
        if let full = await ViewerImages.load(item.url) {
            image = full
        } else if image == nil {
            failedToLoad = true
        }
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
