import MintzaCore
import SwiftUI

/// Placeholder for an attachment. Downloading and rendering the real media arrives with file transfer.
struct AttachmentPreviewView: View {
    let attachment: Attachment

    private var isImage: Bool { attachment.mimeType?.hasPrefix("image/") == true }

    private var aspectRatio: CGFloat {
        guard let width = attachment.width, let height = attachment.height, width > 0, height > 0 else { return 4.0 / 3.0 }
        return CGFloat(width) / CGFloat(height)
    }

    private var sizeLabel: String? {
        attachment.byteSize.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
    }

    var body: some View {
        if isImage {
            RoundedRectangle(cornerRadius: 12)
                .fill(.quaternary)
                .aspectRatio(aspectRatio, contentMode: .fit)
                .frame(maxWidth: 240)
                .overlay {
                    VStack(spacing: 4) {
                        Image(systemName: "photo").font(.largeTitle)
                        if let name = attachment.fileName { Text(verbatim: name).font(.caption) }
                    }
                    .foregroundStyle(.secondary)
                }
        } else {
            HStack(spacing: 10) {
                Image(systemName: "doc.fill").font(.title2)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: attachment.fileName ?? attachment.url).font(.subheadline).lineLimit(1)
                    if let sizeLabel { Text(verbatim: sizeLabel).font(.caption).opacity(0.7) }
                }
            }
        }
    }
}
