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

    var body: some View {
        VStack(spacing: 20) {
            Text("Attach").font(.headline)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 5), spacing: 16) {
                PhotosPicker(selection: $libraryItem, matching: .any(of: [.images, .videos])) {
                    tile(title: "Photos", symbol: "photo.on.rectangle")
                }
                Button { showsCamera = true } label: {
                    tile(title: "Camera", symbol: "camera")
                }
                .disabled(!hasCamera)
                Button { showsDocuments = true } label: {
                    tile(title: "Files", symbol: "doc")
                }
                Button {
                    choose(.voice)
                } label: {
                    tile(title: "Voice message", symbol: "mic")
                }
                Button {
                    choose(.location)
                } label: {
                    tile(title: "Location", symbol: "location")
                }
            }
            .buttonStyle(.plain)
        }
        .padding()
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

    private func tile(title: LocalizedStringKey, symbol: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.title2)
                .frame(width: 56, height: 56)
                .background(Color(uiColor: .tertiarySystemFill), in: Circle())
            Text(title).font(.caption).multilineTextAlignment(.center)
        }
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
