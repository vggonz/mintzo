import MintzoCore
import SwiftUI
import UIKit

/// Shows the pictures and videos pasted into the composer so the user can confirm sending them.
struct PastedMediaSheet: View {
    let files: [PickedFile]
    let urls: AttachmentFiles
    var skippedSome = false
    let onSend: () -> Void
    let onCancel: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                if skippedSome {
                    Text("Some items couldn't be added.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal)
                        .padding(.top, 8)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 8)], spacing: 8) {
                    ForEach(files, id: \.localPath) { file in
                        PastedTile(file: file, url: urls.url(for: file.localPath))
                    }
                }
                .padding()
            }
            .safeAreaInset(edge: .bottom) {
                Button(action: onSend) {
                    Text("Send").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.brandFill)
                .controlSize(.large)
                .padding()
            }
            .navigationTitle(files.count == 1 && files[0].mimeType.hasPrefix("video/") ? Text("Video") : Text("Photo"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct PastedTile: View {
    let file: PickedFile
    let url: URL
    @State private var image: UIImage?

    private var isVideo: Bool { file.mimeType.hasPrefix("video/") }

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Color(uiColor: .secondarySystemFill)
                        .overlay { ProgressView() }
                }
            }
            .overlay {
                if isVideo {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 36))
                        .foregroundStyle(.white)
                        .shadow(radius: 3)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if isVideo, let durationMs = file.durationMs {
                    Text(verbatim: Self.format(seconds: durationMs / 1000))
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.55), in: Capsule())
                        .padding(6)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .accessibilityElement()
            .accessibilityLabel(isVideo ? Text("Video") : Text("Photo"))
            .task(id: file.localPath) {
                image = isVideo
                    ? await Thumbnails.poster(forVideoAt: url)
                    : await Thumbnails.image(at: url, maxPixel: 400)
            }
    }

    private static func format(seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
