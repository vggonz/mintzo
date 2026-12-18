import MintzaCore
import SwiftUI

struct ChatView: View {
    @State private var viewModel: ChatViewModel
    @State private var showsAttachments = false
    @State private var showsEncryptionDetails = false
    @State private var prependAnchor: (first: String, last: String?)?

    init(model: AppModel, conversation: Conversation) {
        _viewModel = State(initialValue: ChatViewModel(model: model, conversation: conversation))
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    if viewModel.canLoadEarlier {
                        loadEarlierButton
                    }
                    ForEach(viewModel.entries) { entry in
                        switch entry {
                        case .daySeparator(let day):
                            DaySeparatorView(day: day)
                        case .message(let item):
                            MessageBubbleView(
                                item: item, isGroup: viewModel.isGroup, allowsReactions: viewModel.model.isDemo,
                                onRetry: { unencrypted in viewModel.retry(item.row, unencrypted: unencrypted) }
                            ) { emoji in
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
            .onChange(of: viewModel.entries.count) { _, _ in
                // Older messages were added above: keep the reader where they were.
                guard let anchor = prependAnchor else { return }
                prependAnchor = nil
                if viewModel.entries.last?.id == anchor.last { proxy.scrollTo(anchor.first, anchor: .top) }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if let notice = viewModel.encryptionNotice {
                    EncryptionNoticeView(text: notice)
                }
                ComposerView(
                    text: $viewModel.draft,
                    onAttach: { showsAttachments = true },
                    onSend: { viewModel.send() })
            }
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
        .task(id: viewModel.visibleLimit) { await viewModel.observe() }
        .task(id: viewModel.model.connectionStatus == .connected) { await viewModel.resolveEncryption() }
        .sheet(isPresented: $showsEncryptionDetails) {
            NavigationStack {
                EncryptionDetailsView(model: viewModel.model, jid: viewModel.conversation.jid)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showsEncryptionDetails = false }
                        }
                    }
            }
        }
        .onChange(of: viewModel.draft) { viewModel.draftChanged() }
        .onAppear { viewModel.model.chatDidAppear(jid: viewModel.conversation.jid) }
        .onDisappear {
            viewModel.disappeared()
            viewModel.model.chatDidDisappear(jid: viewModel.conversation.jid)
        }
    }

    private var loadEarlierButton: some View {
        Button {
            if let first = viewModel.entries.first?.id {
                prependAnchor = (first: first, last: viewModel.entries.last?.id)
            }
            Task { await viewModel.loadEarlier() }
        } label: {
            if viewModel.isLoadingEarlier {
                ProgressView()
            } else {
                Text("Load earlier messages")
            }
        }
        .font(.footnote.weight(.medium))
        .buttonStyle(.bordered)
        .disabled(viewModel.isLoadingEarlier)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    private var titleView: some View {
        VStack(spacing: 0) {
            Text(verbatim: viewModel.conversation.displayTitle)
                .font(.headline)
            Text(verbatim: subtitle)
                .font(.caption)
                .foregroundStyle(viewModel.isPeerTyping ? Color.accentColor : Color.secondary)
        }
    }

    private var subtitle: String {
        let conversation = viewModel.conversation
        if viewModel.isPeerTyping { return String(localized: "typing…") }
        if conversation.omemoEnabled && viewModel.model.supportsEncryption { return String(localized: "Encrypted (OMEMO)") }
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
            if viewModel.model.supportsEncryption && !viewModel.isGroup {
                Toggle(isOn: Binding(
                    get: { viewModel.conversation.omemoEnabled },
                    set: { viewModel.setEncryption($0) }
                )) {
                    Label("End-to-end encryption (OMEMO)", systemImage: "lock")
                }
                if !viewModel.model.isDemo {
                    Button { showsEncryptionDetails = true } label: {
                        Label("Encryption keys", systemImage: "key")
                    }
                }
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

/// A one-line warning above the composer about how messages will be sent.
private struct EncryptionNoticeView: View {
    let text: LocalizedStringKey

    var body: some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: "lock.open")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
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
