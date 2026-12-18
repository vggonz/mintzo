import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// What the user picked in the attachment sheet.
enum AttachmentChoice {
    case library(PhotosPickerItem)
    case capture(CameraCapture)
    case document(URL)
    case voice
    case location
}

/// Where a file can come from: the photo library, the camera, the Files app, a new voice message, or the user's position.
struct AttachmentSheet: View {
    let onChoose: (AttachmentChoice) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var libraryItem: PhotosPickerItem?
    @State private var showsCamera = false
    @State private var showsDocuments = false

    private let hasCamera = UIImagePickerController.isSourceTypeAvailable(.camera)
    /// The sheet is exactly as tall as its choices, whatever the text size.
    @State private var contentHeight: CGFloat = 300

    var body: some View {
        Grid(horizontalSpacing: 12, verticalSpacing: 24) {
            GridRow {
                PhotosPicker(selection: $libraryItem, matching: .any(of: [.images, .videos])) {
                    tile(title: "Photos", symbol: "photo.on.rectangle", color: .indigo)
                }
                Button { showsCamera = true } label: {
                    tile(title: "Camera", symbol: "camera.fill", color: .pink)
                }
                .disabled(!hasCamera)
                .opacity(hasCamera ? 1 : 0.4)
                Button { showsDocuments = true } label: {
                    tile(title: "Files", symbol: "doc.fill", color: .blue)
                }
            }
            GridRow {
                Button {
                    choose(.voice)
                } label: {
                    tile(title: "Voice message", symbol: "mic.fill", color: .orange)
                }
                Button {
                    choose(.location)
                } label: {
                    tile(title: "Location", symbol: "location.fill", color: .green)
                }
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20)
        .padding(.top, 32)
        .padding(.bottom, 28)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        .presentationDetents([.height(contentHeight)])
        .presentationDragIndicator(.visible)
        .onChange(of: libraryItem) { _, item in
            if let item { choose(.library(item)) }
        }
        .fullScreenCover(isPresented: $showsCamera) {
            CameraPicker(
                onCapture: { capture in
                    showsCamera = false
                    choose(.capture(capture))
                },
                onCancel: { showsCamera = false }
            )
            .ignoresSafeArea()
        }
        .fileImporter(isPresented: $showsDocuments, allowedContentTypes: [.item]) { result in
            if case .success(let url) = result { choose(.document(url)) }
        }
    }

    private func choose(_ choice: AttachmentChoice) {
        onChoose(choice)
        dismiss()
    }

    private func tile(title: LocalizedStringKey, symbol: String, color: Color) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 30, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 76, height: 76)
                .background(color.gradient, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            Text(title)
                .font(.subheadline.weight(.medium))
                .multilineTextAlignment(.center)
                .lineLimit(2, reservesSpace: true)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .foregroundStyle(.primary)
    }
}

/// The system camera, for photos and short videos.
struct CameraPicker: UIViewControllerRepresentable {
    let onCapture: (CameraCapture) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = [UTType.image.identifier, UTType.movie.identifier]
        picker.videoQuality = .typeMedium
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        private let parent: CameraPicker

        init(_ parent: CameraPicker) { self.parent = parent }

        func imagePickerController(
            _ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let url = info[.mediaURL] as? URL {
                parent.onCapture(.movie(url))
            } else if let image = info[.originalImage] as? UIImage {
                parent.onCapture(.photo(image))
            } else {
                parent.onCancel()
            }
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.onCancel()
        }
    }
}
