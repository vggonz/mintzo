import MintzaCore
import SwiftUI

struct ChatView: View {
    @State private var viewModel: ChatViewModel
    @State private var showsAttachments = false

    init(model: AppModel, conversation: Conversation) {
        _viewModel = State(initialValue: ChatViewModel(model: model, conversation: conversation))
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(viewModel.entries) { entry in
                        switch entry {
                        case .daySeparator(let day):
                            DaySeparatorView(day: day)
                        case .message(let item):
                            MessageBubbleView(item: item, isGroup: viewModel.isGroup) { emoji in
                                viewModel.react(emoji, to: item.row)
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: viewModel.entries.last?.id) { _, newValue in
                guard let newValue else { return }
                withAnimation { proxy.scrollTo(newValue, anchor: .bottom) }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            ComposerView(
                text: $viewModel.draft,
                onAttach: { showsAttachments = true },
                onSend: { viewModel.send() })
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .principal) { titleView }
            ToolbarItem(placement: .topBarTrailing) { optionsMenu }
        }
        .sheet(isPresented: $showsAttachments) {
            AttachmentSheet()
                .presentationDetents([.height(240)])
        }
        .task { await viewModel.observe() }
    }

    private var titleView: some View {
        VStack(spacing: 0) {
            Text(verbatim: viewModel.conversation.displayTitle)
                .font(.headline)
            Text(verbatim: subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var subtitle: String {
        let conversation = viewModel.conversation
        if conversation.omemoEnabled { return String(localized: "Encrypted (OMEMO)") }
        if conversation.kind == .groupchat {
            return conversation.subject ?? String(localized: "Group chat")
        }
        return conversation.jid
    }

    private var optionsMenu: some View {
        Menu {
            if viewModel.conversation.isPinned {
                Button { viewModel.togglePinned() } label: { Label("Unpin", systemImage: "pin.slash") }
            } else {
                Button { viewModel.togglePinned() } label: { Label("Pin", systemImage: "pin") }
            }
            if viewModel.conversation.isMuted() {
                Button { viewModel.toggleMuted() } label: { Label("Unmute", systemImage: "bell") }
            } else {
                Button { viewModel.toggleMuted() } label: { Label("Mute for 8 hours", systemImage: "bell.slash") }
            }
            Toggle(isOn: Binding(
                get: { viewModel.conversation.omemoEnabled },
                set: { viewModel.setEncryption($0) }
            )) {
                Label("End-to-end encryption (OMEMO)", systemImage: "lock")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
    }
}

private struct DaySeparatorView: View {
    let day: Date

    var body: some View {
        Text(verbatim: TimeLabel.daySeparator(for: day))
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(.thinMaterial, in: Capsule())
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
    }
}

/// Attachment sources. Wiring to the photo library, camera and document picker arrives with file transfer.
struct AttachmentSheet: View {
    private struct Source: Identifiable {
        let id: String
        let title: LocalizedStringKey
        let symbol: String
    }

    private let sources = [
        Source(id: "photos", title: "Photos", symbol: "photo.on.rectangle"),
        Source(id: "camera", title: "Camera", symbol: "camera"),
        Source(id: "files", title: "Files", symbol: "doc"),
        Source(id: "voice", title: "Voice message", symbol: "mic"),
    ]

    var body: some View {
        VStack(spacing: 16) {
            Text("Attach").font(.headline)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 16) {
                ForEach(sources) { source in
                    VStack(spacing: 6) {
                        Image(systemName: source.symbol)
                            .font(.title2)
                            .frame(width: 56, height: 56)
                            .background(Color(uiColor: .tertiarySystemFill), in: Circle())
                        Text(source.title).font(.caption).multilineTextAlignment(.center)
                    }
                }
            }
            .opacity(0.45)
            Text("Coming soon").font(.footnote).foregroundStyle(.secondary)
        }
        .padding()
    }
}
