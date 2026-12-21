import MintzoCore
import SwiftUI

/// How much space the app takes, by what it is, and where to free some.
struct SettingsStorageView: View {
    let model: AppModel
    @State private var storage: StorageModel
    @State private var confirmsClearingPreviews = false

    init(model: AppModel) {
        self.model = model
        _storage = State(initialValue: StorageModel(app: model))
    }

    var body: some View {
        Form {
            if storage.isLoading {
                Section {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Loading…")
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                filesSection
                if storage.total.count > 0 {
                    Section {
                        NavigationLink("Free up space") { FreeUpSpaceView(storage: storage) }
                        NavigationLink("By chat") { StorageByChatView(storage: storage) }
                    }
                }
                otherSection
            }
        }
        .navigationTitle("Storage")
        .navigationBarTitleDisplayMode(.inline)
        .task { await storage.load() }
        .confirmationDialog("Clear link previews?", isPresented: $confirmsClearingPreviews, titleVisibility: .visible) {
            Button("Clear", role: .destructive) { Task { await storage.clearLinkPreviews() } }
        } message: {
            Text("They are fetched again the next time a message with a link is shown.")
        }
    }

    private var filesSection: some View {
        Section {
            ForEach(AttachmentKind.allCases, id: \.self) { kind in
                let totals = storage.totalsByKind[kind] ?? .zero
                LabeledContent {
                    Text(verbatim: StorageFormat.detail(totals))
                } label: {
                    Label(kind.storageTitle, systemImage: kind.storageIcon)
                }
            }
        } header: {
            HStack {
                Text("Files in chats")
                Spacer()
                Text(verbatim: StorageFormat.size(storage.total.bytes))
            }
        } footer: {
            Text("Photos, videos, audio and files from your chats are kept on this device so they open without downloading again. Freeing them keeps your messages.")
        }
    }

    private var otherSection: some View {
        Section {
            LabeledContent("Messages and data") { Text(verbatim: StorageFormat.size(storage.databaseBytes)) }
            LabeledContent("Profile pictures") { Text(verbatim: StorageFormat.size(storage.avatarBytes)) }
            LabeledContent("Link previews") { Text(verbatim: StorageFormat.size(storage.linkPreviews.bytes)) }
            if storage.linkPreviews.count > 0 {
                Button("Clear link previews", role: .destructive) { confirmsClearingPreviews = true }
            }
        } header: {
            Text("Other data")
        } footer: {
            Text("Messages and profile pictures aren't cleared here.")
        }
    }
}

/// Sizes and counts as the storage screens write them.
enum StorageFormat {
    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// "12 · 34 MB", or only the size when there is nothing to count.
    static func detail(_ totals: StorageTotals) -> String {
        totals.count == 0 ? size(0) : "\(totals.count.formatted()) · \(size(totals.bytes))"
    }
}

extension AttachmentKind {
    var storageTitle: LocalizedStringKey {
        switch self {
        case .image: return "Photos"
        case .video: return "Videos"
        case .audio: return "Audio"
        case .file: return "Files"
        }
    }

    var storageIcon: String {
        switch self {
        case .image: return "photo"
        case .video: return "video"
        case .audio: return "waveform"
        case .file: return "doc"
        }
    }
}

extension FreeUpAge {
    var title: LocalizedStringKey {
        switch self {
        case .anyAge: return "Any age"
        case .oneMonth: return "1 month"
        case .threeMonths: return "3 months"
        case .sixMonths: return "6 months"
        case .oneYear: return "1 year"
        }
    }
}
