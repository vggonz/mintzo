import MintzoCore
import MintzoXMPP
import PhotosUI
import SwiftUI

/// Lets the user choose the picture contacts see next to their name.
struct ProfileView: View {
    let model: AppModel
    @State private var item: PhotosPickerItem?
    @State private var isWorking = false
    @State private var failure: String?
    @State private var confirmsRemoval = false

    private var hasPicture: Bool { model.avatars.image(for: model.myJid) != nil }
    private var canChange: Bool { model.connectionStatus.isConnected && !isWorking }

    var body: some View {
        Form {
            Section {
                VStack(spacing: 14) {
                    AvatarView(name: model.ownName ?? model.myJid, seed: model.myJid, size: 132)
                        .overlay { if isWorking { ProgressView().controlSize(.large).tint(.white) } }
                    Text(verbatim: model.myJid).font(.subheadline).foregroundStyle(.secondary)
                    DonationBadge(summary: DonationStore.shared.summary, font: .subheadline.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowBackground(Color.clear)
            }

            if model.supportsProfiles {
                Section {
                    NavigationLink("Personal details") { ProfileDetailsView(model: model) }
                } footer: {
                    Text("Optional information your contacts can see, such as your name and email.")
                }
            }

            Section {
                PhotosPicker(selection: $item, matching: .images, photoLibrary: .shared()) {
                    Label(hasPicture ? "Choose another photo" : "Choose a photo", systemImage: "photo.on.rectangle")
                }
                .disabled(!canChange)
                if hasPicture {
                    Button(role: .destructive) { confirmsRemoval = true } label: {
                        Label("Remove photo", systemImage: "trash")
                    }
                    .disabled(!canChange)
                }
            } footer: {
                if !model.connectionStatus.isConnected {
                    Text("Connect to the server to change your photo.")
                } else if let failure {
                    Text(verbatim: failure).foregroundStyle(.red)
                } else {
                    Text("Your contacts see this photo in their chats and contact lists.")
                }
            }
        }
        .navigationTitle("Profile")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: item) { _, newItem in
            guard let newItem else { return }
            Task { await publish(newItem) }
        }
        .confirmationDialog("Remove your photo?", isPresented: $confirmsRemoval, titleVisibility: .visible) {
            Button("Remove photo", role: .destructive) { Task { await remove() } }
        }
    }

    private func publish(_ picked: PhotosPickerItem) async {
        guard let session = model.session else { return }
        isWorking = true
        failure = nil
        defer {
            isWorking = false
            item = nil
        }
        guard let data = try? await picked.loadTransferable(type: Data.self),
            let encoded = AvatarImageEncoder.encode(data, maxBytes: XMPPAccountSession.maxAvatarBytes)
        else {
            failure = String(localized: "That image can't be used as a photo.")
            return
        }
        do {
            try await session.publishAvatar(png: encoded.png, width: encoded.side, height: encoded.side)
        } catch {
            failure = String(localized: "Couldn't update your photo. Check your connection and try again.")
        }
    }

    private func remove() async {
        guard let session = model.session else { return }
        isWorking = true
        failure = nil
        defer { isWorking = false }
        do {
            try await session.removeAvatar()
        } catch {
            failure = String(localized: "Couldn't remove your photo. Check your connection and try again.")
        }
    }
}
