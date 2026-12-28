import MintzoCore
import QuickLook
import SwiftUI
import UIKit

/// Everything shared in a chat: pictures and videos in a grid, grouped by month, and the other files (audio too) as a
/// list. A file that is not on this device shows what it is and comes with a tap.
struct ChatMediaView: View {
    let model: AppModel
    let conversationId: Int64

    @State private var items: [GalleryItem] = []
    @State private var hasLoaded = false
    @State private var category = GalleryCategory.media
    @State private var viewing: MediaViewerSelection?
    @State private var viewingFile: URL?

    private var coordinator: AttachmentCoordinator { model.attachments }
    private var months: [GalleryMonth] { MediaGallery.months(of: items, in: category) }

    var body: some View {
        content
            .navigationTitle("Media and files")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .top, spacing: 0) {
                Picker("Media and files", selection: $category) {
                    Text("Media").tag(GalleryCategory.media)
                    Text("Files").tag(GalleryCategory.files)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal)
                .padding(.vertical, 8)
                .background(.bar)
            }
            .quickLookPreview($viewingFile)
            .fullScreenCover(item: $viewing) { MediaViewer(items: $0.items, start: $0.start) }
            .task { await observe() }
    }

    @ViewBuilder
    private var content: some View {
        if months.isEmpty {
            if hasLoaded {
                ContentUnavailableView(
                    "Nothing shared yet", systemImage: category == .media ? "photo.on.rectangle" : "doc")
            } else {
                Color.clear
            }
        } else if category == .media {
            grid
        } else {
            list
        }
    }

    // MARK: Pictures and videos

    private var grid: some View {
        ScrollView {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 100), spacing: 2)], spacing: 2, pinnedViews: [.sectionHeaders]
            ) {
                ForEach(months) { month in
                    Section {
                        ForEach(month.items) { item in
                            GalleryCell(item: item, coordinator: coordinator) { open(item) }
                        }
                    } header: {
                        Text(month.start, format: .dateTime.month(.wide).year())
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal)
                            .padding(.vertical, 6)
                            .background(.bar)
                    }
                }
            }
        }
    }

    // MARK: Files

    private var list: some View {
        List {
            ForEach(months) { month in
                Section {
                    ForEach(month.items) { item in
                        GalleryFileRow(item: item, coordinator: coordinator) { open(item) }
                    }
                } header: {
                    Text(month.start, format: .dateTime.month(.wide).year())
                }
            }
        }
    }

    // MARK: Behaviour

    private func open(_ item: GalleryItem) {
        guard let url = coordinator.localURL(for: item.attachment) else {
            coordinator.download(item.attachment)
            return
        }
        switch item.attachment.kind {
        case .image, .video:
            let playable = months.flatMap(\.items).compactMap { entry -> MediaViewerItem? in
                guard let url = coordinator.localURL(for: entry.attachment) else { return nil }
                return MediaViewerItem(url: url, isVideo: entry.attachment.kind == .video)
            }
            let start = playable.firstIndex { $0.url == url } ?? 0
            viewing = MediaViewerSelection(items: playable, start: start)
        case .audio, .file:
            viewingFile = url
        }
    }

    private func observe() async {
        let store = model.store, conversationId = conversationId
        do {
            try await StoreObservation.follow({ store.galleryStream(conversationId: conversationId) }) { list in
                items = list
                hasLoaded = true
            }
        } catch {}
    }
}

// MARK: - Pieces

/// What a file that is not on the device offers: fetching it, or trying again.
@MainActor
private func remoteAccessory(of attachment: Attachment, _ coordinator: AttachmentCoordinator) -> String? {
    if coordinator.isFetching(attachment) { return nil }
    if case .failed = coordinator.phase(of: attachment) { return "arrow.clockwise.circle" }
    return coordinator.canDownload ? "arrow.down.circle" : nil
}

private struct GalleryCell: View {
    let item: GalleryItem
    let coordinator: AttachmentCoordinator
    let onTap: () -> Void

    @State private var image: UIImage?

    private var attachment: Attachment { item.attachment }
    private var url: URL? { coordinator.localURL(for: attachment) }
    private var isVideo: Bool { attachment.kind == .video }

    var body: some View {
        Button(action: onTap) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .background(.quaternary)
                .overlay { thumbnail }
                .overlay(alignment: .bottomLeading) { videoBadge }
                .clipped()
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isVideo ? Text("Video") : Text("Photo"))
        .task(id: url) { await loadThumbnail() }
    }

    @ViewBuilder
    private var thumbnail: some View {
        if let image, url != nil {
            Image(uiImage: image).resizable().scaledToFill()
        } else if url == nil {
            VStack(spacing: 4) {
                if coordinator.isFetching(attachment) {
                    ProgressView()
                } else if let symbol = remoteAccessory(of: attachment, coordinator) {
                    Image(systemName: symbol).font(.title2)
                }
                if let size = attachment.byteSize {
                    Text(verbatim: ByteCountFormatter.string(fromByteCount: size, countStyle: .file)).font(.caption2)
                }
            }
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var videoBadge: some View {
        if isVideo {
            HStack(spacing: 3) {
                Image(systemName: "play.fill")
                if let durationMs = attachment.durationMs {
                    Text(Duration.seconds(durationMs / 1000), format: .time(pattern: .minuteSecond))
                        .monospacedDigit()
                }
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.white)
            .shadow(radius: 2)
            .padding(5)
        }
    }

    private func loadThumbnail() async {
        guard let url else {
            image = nil
            return
        }
        // The same size the chat uses, which is what the shared cache keeps.
        let loaded = isVideo
            ? await Thumbnails.poster(forVideoAt: url)
            : await Thumbnails.image(at: url, maxPixel: 720)
        if !Task.isCancelled { image = loaded }
    }
}

private struct GalleryFileRow: View {
    let item: GalleryItem
    let coordinator: AttachmentCoordinator
    let onTap: () -> Void

    private var attachment: Attachment { item.attachment }
    private var url: URL? { coordinator.localURL(for: attachment) }

    private var subtitle: String {
        var parts: [String] = []
        if let size = attachment.byteSize {
            parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
        }
        parts.append(item.sentAt.formatted(date: .abbreviated, time: .omitted))
        return parts.joined(separator: " · ")
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                Image(systemName: attachment.kind == .audio ? "waveform" : "doc.fill")
                    .font(.title2)
                    .frame(width: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: attachment.fileName ?? String(localized: "File")).lineLimit(1)
                    Text(verbatim: subtitle).font(.caption).foregroundStyle(.secondary)
                    if url == nil, attachment.freedAt != nil, !coordinator.isFetching(attachment) {
                        Text("Removed from this device").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                if url == nil {
                    if coordinator.isFetching(attachment) {
                        ProgressView().controlSize(.small)
                    } else if let symbol = remoteAccessory(of: attachment, coordinator) {
                        Image(systemName: symbol).foregroundStyle(.secondary)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            if let url { ShareLink(item: url) }
        }
    }
}
