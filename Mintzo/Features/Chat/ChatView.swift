import MintzoCalls
import MintzoCore
import MintzoXMPP
import QuickLook
import SwiftUI

struct ChatView: View {
    @State private var viewModel: ChatViewModel
    private let focusMessageId: Int64?
    @State private var showsAttachments = false
    @State private var showsEncryptionDetails = false
    @State private var showsGroupInfo = false
    @State private var showsContactProfile = false
    @State private var confirmsBlock = false
    @State private var deletion: PendingDeletion?
    @State private var callFailure: CallManager.StartFailure?
    @State private var prependAnchor: (first: String, last: String?)?
    @State private var isNearBottom = true
    @State private var scrollPosition = ScrollPosition(edge: .bottom)
    /// A finger is on the conversation (scrolling it, or pulling the keyboard down).
    @State private var isDragging = false
    /// A chat with unread messages stays hidden until it has been placed on the first of them, so that it opens there
    /// instead of scrolling there.
    @State private var awaitsLanding: Bool
    @State private var composerFocused = false
    @AppStorage(Preferences.reactionPaletteKey) private var reactionPaletteData = Data()
    @AppStorage(Preferences.linkPreviewsKey) private var showsLinkPreviews = false
    @AppStorage(Preferences.chatListModeKey) private var listMode = ChatListMode.full
    /// A document opened from a message, shown by the system's preview.
    @State private var viewingFile: URL?
    /// A picture or video opened from a message, shown by Mintzo's own viewer.
    @State private var viewingMedia: MediaViewerItem?
    @State private var timeline = ChatTimelineHandle()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.legibilityWeight) private var legibilityWeight
    @Environment(\.layoutDirection) private var layoutDirection

    private struct ScrollMetrics: Equatable {
        var contentHeight: CGFloat
        var viewportHeight: CGFloat
        /// How far the end of the content is below the bottom edge of the viewport, counting the inset that covers the
        /// end: 0 when the last row sits right above the composer, negative when the scroll went past it.
        var distanceFromBottom: CGFloat
        var contentOffsetY: CGFloat
        /// What covers the end of the content: the composer, and the keyboard when it is up.
        var bottomInset: CGFloat
    }

    /// What the logic that keeps the chat at its end reads. A class so that updating it on every scroll event doesn't
    /// redraw the conversation.
    @MainActor private final class ScrollTracker {
        var latest: ScrollMetrics?
        /// Where the reader was before the last change of layout; only a scroll moves it.
        var isAtEnd = true
        var isIdle = true
        var correction: Task<Void, Never>?
        /// How many lines about how this chat is placed have been written to the diagnostics log since it appeared.
        var logged = 0
        /// The empty space under the last row when it was last written to the diagnostics log.
        var loggedGap: CGFloat = 0
        /// When the chat appeared, to date the lines of the diagnostics log.
        var began = Date()
    }

    @State private var tracker = ScrollTracker()

    private var lastEntryIsOutgoing: Bool {
        if case .message(let item) = viewModel.entries.last { return item.row.message.direction == .outgoing }
        return false
    }

    /// `focusMessageId` opens the chat scrolled to that message (a search hit).
    init(model: AppModel, conversation: Conversation, focusMessageId: Int64? = nil) {
        _viewModel = State(initialValue: ChatViewModel(model: model, conversation: conversation))
        _awaitsLanding = State(initialValue: focusMessageId == nil && conversation.unreadCount > 0)
        self.focusMessageId = focusMessageId
    }

    /// The messages in the scroll view of SwiftUI, in a lazy stack or in one that builds every row.
    private var classicList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                rowStack
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
            }
            .defaultScrollAnchor(.bottom)
            .scrollPosition($scrollPosition)
            .scrollDismissesKeyboard(.interactively)
            .disablesScrollToTop()
            .onScrollPhaseChange { _, phase in
                isDragging = phase == .interacting
                tracker.isIdle = phase == .idle
            }
            // Tapping the conversation takes the keyboard away. Simultaneous, so links, buttons and the long press on
            // a bubble keep working.
            .simultaneousGesture(TapGesture().onEnded { composerFocused = false })
            // Stay hidden until the messages are read and the chat is in place, so it opens already at its first
            // unread message (or its end) instead of scrolling there.
            .opacity(viewModel.hasLoaded && !awaitsLanding ? 1 : 0)
            .onScrollGeometryChange(for: ScrollMetrics.self) { geometry in
                ScrollMetrics(
                    contentHeight: geometry.contentSize.height,
                    viewportHeight: geometry.visibleRect.height,
                    distanceFromBottom: geometry.contentSize.height + geometry.contentInsets.bottom
                        - geometry.visibleRect.maxY,
                    contentOffsetY: geometry.contentOffset.y,
                    bottomInset: geometry.contentInsets.bottom)
            } action: { old, new in
                tracker.latest = new
                let insetChanged = abs(old.bottomInset - new.bottomInset) >= 1
                let contentChanged = abs(old.contentHeight - new.contentHeight) >= 1
                let viewportChanged = abs(old.viewportHeight - new.viewportHeight) >= 1
                if contentChanged { logContentChange(from: old, to: new) }
                let emptySpace = ScrollEnd.emptySpaceBelow(
                    contentHeight: new.contentHeight, viewportHeight: new.viewportHeight,
                    distanceFromBottom: new.distanceFromBottom)
                logGap(emptySpace, new)
                // The composer grew or the keyboard moved: someone at the end of the chat stays at the end instead of
                // finding the last message under the field.
                if insetChanged, isNearBottom, !isDragging, !awaitsLanding, viewModel.scrollTarget == nil {
                    scrollToEnd(animated: true, reason: "inset")
                    keepAtEnd()
                    return
                }
                // Content growing (a new message, an image arriving) doesn't mean the reader moved away from the end.
                if !contentChanged { isNearBottom = new.distanceFromBottom < 200 }
                if contentChanged || insetChanged || viewportChanged {
                    // The layout moved under the reader: whoever was at the end stays there.
                    if tracker.isAtEnd { keepAtEnd() }
                } else {
                    tracker.isAtEnd = ScrollEnd.isAtEnd(distanceFromBottom: new.distanceFromBottom)
                    // A scroll that came to rest past the end leaves empty space under the last message.
                    if tracker.correction == nil, tracker.isIdle, emptySpace > ScrollEnd.tolerance { keepAtEnd() }
                }
            }
            .onChange(of: viewModel.entries.last?.id) { old, newValue in
                // While a message is being brought into view, the end of the chat must not take the scroll back.
                guard newValue != nil, viewModel.scrollTarget == nil else { return }
                guard old != nil else {
                    // The chat has just been loaded: open it on its first unread message, or on its newest one, without
                    // a visible scroll. A search hit is brought into view by its own request instead.
                    if focusMessageId == nil, let landing = viewModel.landingEntryId {
                        landOnFirstUnread(landing, proxy)
                    } else {
                        scrollToEnd(animated: false, reason: "opened")
                        keepAtEnd(after: [60, 140, 300])
                        awaitsLanding = false
                    }
                    logPlacement()
                    return
                }
                trace("last row changed near=\(isNearBottom) outgoing=\(lastEntryIsOutgoing)")
                // Someone reading older messages is not pulled away from them by a new arrival.
                guard isNearBottom || lastEntryIsOutgoing else { return }
                scrollToEnd(animated: true, reason: "last row")
            }
            .onChange(of: viewModel.scrollTarget) { scrollToTarget(proxy) }
            .onChange(of: viewModel.entries.count) { old, _ in
                if tracker.latest != nil, old > 0 { trace("rows were \(old)") }
                scrollToTarget(proxy)
                // Older messages were added above: keep the reader where they were.
                guard let anchor = prependAnchor else { return }
                prependAnchor = nil
                if viewModel.entries.last?.id == anchor.last { proxy.scrollTo(anchor.first, anchor: .top) }
            }
        }
    }

    /// The messages in the list of UIKit that measures every row before showing it.
    private var timelineList: some View {
        GeometryReader { proxy in
            ChatTimeline(
                rows: timelineRows, signature: timelineSignature, layoutSignature: timelineLayoutSignature,
                topInset: proxy.safeAreaInsets.top, bottomInset: proxy.safeAreaInsets.bottom,
                landingId: focusMessageId == nil ? viewModel.landingEntryId : nil,
                handle: timeline,
                onPlaced: {
                    awaitsLanding = false
                    logPlacement()
                },
                onTap: { composerFocused = false },
                content: { timelineRowView($0) })
        }
        // The list scrolls under the bars and works out for itself what they cover.
        .ignoresSafeArea(.container)
        .opacity(viewModel.hasLoaded && !awaitsLanding ? 1 : 0)
        .onChange(of: viewModel.scrollTarget) { scrollTimelineToTarget() }
        .onChange(of: viewModel.entries.count) { scrollTimelineToTarget() }
    }

    @ViewBuilder
    private var list: some View {
        if listMode == .uikit {
            timelineList
        } else {
            classicList
        }
    }

    var body: some View {
        list
        .environment(\.attachmentViewer, attachmentViewer)
        .quickLookPreview($viewingFile)
        .fullScreenCover(item: $viewingMedia) { MediaViewer(item: $0) }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if let notice = viewModel.encryptionNotice {
                    EncryptionNoticeView(text: notice)
                }
                if let info = viewModel.roomInfo {
                    GroupStatusView(phase: info.phase, onRetry: { viewModel.rejoin() }, onDetails: { showsGroupInfo = true })
                }
                if viewModel.isBlocked {
                    BlockedBannerView { viewModel.unblock() }
                }
                ComposerView(
                    text: $viewModel.draft,
                    isFocused: $composerFocused,
                    isEnabled: viewModel.canCompose,
                    recorder: viewModel.recorder,
                    onAttach: {
                        composerFocused = false
                        showsAttachments = true
                    },
                    onSend: { viewModel.send() },
                    onRecord: { viewModel.startRecording() },
                    onSendRecording: { viewModel.finishRecording() },
                    onCancelRecording: { viewModel.cancelRecording() },
                    isEditing: viewModel.isEditing,
                    onCancelEdit: { viewModel.cancelEdit() },
                    reply: viewModel.composerReply,
                    onCancelReply: { viewModel.cancelReply() },
                    onPasteMedia: viewModel.canPasteMedia ? { viewModel.paste($0) } : nil)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) { titleView }
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !viewModel.isGroup, !viewModel.isSelfChat, viewModel.model.calls != nil { callMenu }
                optionsMenu
            }
        }
        .callFailureAlert($callFailure)
        .confirmationDialog("Block this contact?", isPresented: $confirmsBlock, titleVisibility: .visible) {
            Button("Block", role: .destructive) { viewModel.block() }
        } message: {
            Text("The server stops delivering their messages and calls. They are not told.")
        }
        .confirmationDialog(
            "Delete this message?", isPresented: .isPresent($deletion),
            titleVisibility: .visible, presenting: deletion
        ) { pending in
            Button("Delete", role: .destructive) {
                switch pending.kind {
                case .own: viewModel.retract(pending.row)
                case .moderation: viewModel.moderate(pending.row)
                }
            }
        } message: { pending in
            switch pending.kind {
            case .own: Text("It disappears here at once. Contacts whose app supports it will no longer see it.")
            case .moderation: Text("As a moderator you remove it for everyone in the group.")
            }
        }
        .overlay(alignment: .top) {
            if viewModel.isLocating || viewModel.isPreparingPaste {
                HStack(spacing: 8) {
                    ProgressView()
                    if viewModel.isLocating {
                        Text("Finding your location…").font(.subheadline)
                    } else {
                        Text("Loading…").font(.subheadline)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.regularMaterial, in: Capsule())
                .padding(.top, 8)
            }
        }
        .sheet(isPresented: Binding(
            get: { viewModel.pendingLocation != nil },
            set: { if !$0 { viewModel.pendingLocation = nil } })
        ) {
            if let place = viewModel.pendingLocation {
                LocationShareSheet(
                    place: place,
                    onSend: { viewModel.sendPendingLocation() },
                    onCancel: { viewModel.pendingLocation = nil })
            }
        }
        .sheet(isPresented: Binding(
            get: { !viewModel.pastedFiles.isEmpty },
            set: { if !$0 { viewModel.discardPasted() } })
        ) {
            PastedMediaSheet(
                files: viewModel.pastedFiles, urls: viewModel.model.attachments.files,
                skippedSome: viewModel.pastedSkippedSome,
                onSend: { viewModel.sendPasted() },
                onCancel: { viewModel.discardPasted() })
        }
        .sheet(isPresented: $showsAttachments) {
            AttachmentSheet { viewModel.attach($0) }
        }
        .task(id: viewModel.visibleLimit) { await viewModel.observe() }
        .task {
            // Never leave the chat hidden if the landing doesn't happen (nothing to land on, a slow read).
            guard awaitsLanding else { return }
            try? await Task.sleep(for: .milliseconds(800))
            awaitsLanding = false
        }
        .task {
            if let focusMessageId { await viewModel.reveal(messageId: focusMessageId) }
        }
        .task(id: viewModel.encryptionKey) { await viewModel.resolveEncryption() }
        .task(id: viewModel.isConnected) { await viewModel.syncWithArchive() }
        .sheet(isPresented: $showsEncryptionDetails) {
            DoneSheet(onDone: { showsEncryptionDetails = false }) {
                EncryptionDetailsView(model: viewModel.model, jid: viewModel.conversation.jid)
            }
        }
        .sheet(isPresented: $showsGroupInfo) {
            DoneSheet(onDone: { showsGroupInfo = false }) {
                GroupInfoView(model: viewModel.model, conversation: viewModel.conversation) { dismiss() }
            }
        }
        .sheet(isPresented: $showsContactProfile) {
            DoneSheet(onDone: { showsContactProfile = false }) {
                ContactProfileView(model: viewModel.model, jid: viewModel.conversation.jid)
            }
        }
        .onChange(of: viewModel.draft) { viewModel.draftChanged() }
        .onAppear {
            tracker.began = Date()
            tracker.logged = 0
            tracker.loggedGap = 0
            viewModel.model.chatDidAppear(jid: viewModel.conversation.jid)
        }
        .onDisappear {
            viewModel.disappeared()
            viewModel.model.chatDidDisappear(jid: viewModel.conversation.jid)
        }
    }

    @ViewBuilder
    private func bubble(for item: TimelineMessage) -> some View {
        let row = item.row
        let conversation = viewModel.conversation
        let canEdit = row.id == viewModel.editableMessageId && viewModel.canCompose
        let deleteKind: PendingDeletion.Kind? =
            row.canRetract ? .own : viewModel.model.canModerate(row, in: conversation) ? .moderation : nil
        let onEdit: (() -> Void)? = canEdit ? { viewModel.beginEdit(row) } : nil
        let onDelete: (() -> Void)? = deleteKind.map { kind in { deletion = PendingDeletion(row: row, kind: kind) } }
        let onReply: (() -> Void)? = viewModel.canReply(to: row) ? {
            viewModel.beginReply(row)
            composerFocused = true
        } : nil
        MessageBubbleView(
            item: item, isGroup: viewModel.isGroup, attachments: viewModel.model.attachments,
            linkPreviews: showsLinkPreviews ? viewModel.model.linkPreviews : nil,
            linkPreview: viewModel.linkPreviewModel(for: row.id),
            peerName: conversation.displayTitle, peerJid: conversation.jid, myJid: viewModel.model.myJid,
            conversationIsEncrypted: conversation.omemoEnabled,
            allowsReactions: viewModel.model.canReact(to: row, in: conversation),
            reactionEmojis: ReactionPalette(encoded: reactionPaletteData).emojis,
            onRetry: { unencrypted in viewModel.retry(row, unencrypted: unencrypted) },
            onEdit: onEdit, onDelete: onDelete, onReply: onReply,
            onShowReplied: { id in Task { await viewModel.reveal(messageId: id) } },
            onShowRepliedText: { text in Task { await viewModel.revealQuote(text, inMessage: row.id, source: "reply") } },
            onShowQuote: { quote in Task { await viewModel.revealQuote(quote, inMessage: row.id) } }
        ) { emoji in
            viewModel.react(emoji, to: row)
        }
    }

    /// Scrolls to the very end of the conversation, past the composer. Unlike scrolling to the last row, this counts
    /// what covers the end of the content and doesn't depend on how tall the rows not yet drawn are guessed to be.
    private func scrollToEnd(animated: Bool, reason: String) {
        trace("scroll to end \(reason) animated=\(animated)", tracker.latest)
        if animated {
            withAnimation(.easeOut(duration: 0.25)) { scrollPosition.scrollTo(edge: .bottom) }
        } else {
            withTransaction(Transaction(animation: nil)) { scrollPosition.scrollTo(edge: .bottom) }
        }
    }

    /// Writes a line to the diagnostics log about how the chat is being placed, as numbers only, for any chat and at
    /// most 40 lines each time it appears. Logging never moves the chat: taking the end again from the update that
    /// measured the content left the window blank until the reader scrolled, because the scroll was already at the end
    /// and nothing was drawn after it.
    private func trace(_ event: @autoclosure () -> String, _ metrics: ScrollMetrics? = nil) {
        guard ExtensionLog.isDetailed, tracker.logged < 40 else { return }
        tracker.logged += 1
        let elapsed = Int(Date().timeIntervalSince(tracker.began) * 1000)
        var line = "chat: \(event()) ms=\(elapsed) rows=\(viewModel.entries.count)"
        if let metrics {
            line += " offset=\(Int(metrics.contentOffsetY)) content=\(Int(metrics.contentHeight)) "
                + "viewport=\(Int(metrics.viewportHeight)) fromBottom=\(Int(metrics.distanceFromBottom)) "
                + "inset=\(Int(metrics.bottomInset))"
        }
        line += " idle=\(tracker.isIdle)"
        ExtensionLog.detail(line)
    }

    /// Logs a jump of the content height.
    private func logContentChange(from old: ScrollMetrics, to new: ScrollMetrics) {
        guard ExtensionLog.isDetailed, abs(new.contentHeight - old.contentHeight) >= 150 else { return }
        trace("content old=\(Int(old.contentHeight))", new)
    }

    /// Logs empty space appearing under the last row, and going away, without logging every point it moves through.
    private func logGap(_ space: CGFloat, _ metrics: ScrollMetrics) {
        guard ExtensionLog.isDetailed else { return }
        let appeared = space > ScrollEnd.tolerance && abs(space - tracker.loggedGap) >= 100
        let closed = space <= ScrollEnd.tolerance && tracker.loggedGap > ScrollEnd.tolerance
        guard appeared || closed else { return }
        tracker.loggedGap = space
        trace("gap space=\(Int(space))", metrics)
    }

    /// Keeps the chat at its end: after a change of layout, whoever was at the end is put back there, and a scroll that
    /// went past the end (empty space under the last message) is undone. Rows are measured as they come into view, so
    /// the first jump to the end can fall short. Each pause is followed by a check, and nothing moves while the reader
    /// is scrolling, a message is being brought into view or the chat is still being placed; a new request replaces
    /// the one in progress.
    private func keepAtEnd(after pauses: [Int] = [350, 450]) {
        tracker.correction?.cancel()
        tracker.correction = Task { @MainActor in
            for pause in pauses {
                try? await Task.sleep(for: .milliseconds(pause))
                guard !Task.isCancelled else { return }
                guard tracker.isIdle, !awaitsLanding, viewModel.scrollTarget == nil, let metrics = tracker.latest else {
                    continue
                }
                if ScrollEnd.needsCorrection(
                    contentHeight: metrics.contentHeight, viewportHeight: metrics.viewportHeight,
                    distanceFromBottom: metrics.distanceFromBottom, wasAtEnd: tracker.isAtEnd)
                {
                    scrollToEnd(animated: false, reason: "keep")
                }
            }
            tracker.correction = nil
        }
    }

    /// Opens the chat on its oldest unread message. The list stays hidden until the position is taken, so there is no
    /// visible scroll. Rows are measured as they come into view, so the first jump can fall short; it is repeated unless
    /// the reader has already moved.
    private func landOnFirstUnread(_ id: String, _ proxy: ScrollViewProxy) {
        tracker.isAtEnd = false
        Task { @MainActor in
            for (attempt, pause) in [0, 80, 170].enumerated() {
                if pause > 0 { try? await Task.sleep(for: .milliseconds(pause)) }
                guard !isDragging, viewModel.scrollTarget == nil else { break }
                withTransaction(Transaction(animation: nil)) { proxy.scrollTo(id, anchor: .top) }
                if attempt == 1 { awaitsLanding = false }
            }
            awaitsLanding = false
            // Once the last jump has been measured, close the space it left under the last message, if any. When the
            // unread messages fill the screen, or the reader has moved, there is nothing to correct.
            try? await Task.sleep(for: .milliseconds(80))
            if let metrics = tracker.latest { tracker.isAtEnd = ScrollEnd.isAtEnd(distanceFromBottom: metrics.distanceFromBottom) }
            keepAtEnd(after: [0, 200])
        }
    }

    /// Writes to the diagnostics log where a chat ends up after it opens, as numbers only. It never moves the chat: a
    /// scroll set from here (to an offset worked out before a tall row was measured) threw the reader to the start of
    /// the message and left the window blank.
    private func logPlacement() {
        guard ExtensionLog.isDetailed else { return }
        var opened = "opened group=\(viewModel.isGroup)"
        if let longest = viewModel.longestMessage {
            opened += " longest=\(longest.bytes) stretches=\(longest.segments)"
        }
        trace(opened)
        Task { @MainActor in
            var elapsed = 0
            for time in [300, 1_000, 2_500, 5_000] {
                try? await Task.sleep(for: .milliseconds(time - elapsed))
                elapsed = time
                guard let metrics = tracker.latest else { continue }
                trace("placed t=\(time) atEnd=\(tracker.isAtEnd) landing=\(awaitsLanding)", metrics)
            }
        }
    }

    /// Scrolls to the message asked for, once it is among the messages shown. The jump is repeated afterwards because
    /// the rows on the way are measured as they come into view, which can leave the first one short of its target.
    private func scrollToTarget(_ proxy: ScrollViewProxy) {
        guard let target = viewModel.scrollTarget, viewModel.entries.contains(where: { $0.id == "msg-\(target)" }) else { return }
        viewModel.scrollTarget = nil
        let id = "msg-\(target)"
        withAnimation { proxy.scrollTo(id, anchor: .center) }
        Task { @MainActor in
            for pause in [450, 350] {
                try? await Task.sleep(for: .milliseconds(pause))
                guard !isDragging else { return }
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }

    private func startCall(_ media: CallMediaKind) {
        guard let calls = viewModel.model.calls else { return }
        let jid = viewModel.conversation.jid
        Task { callFailure = await calls.startCall(to: jid, media: media) }
    }

    private func loadEarlier() {
        // The list of SwiftUI needs to be told where the reader was; the one of UIKit keeps it by itself.
        if listMode != .uikit, let first = viewModel.entries.first?.id {
            prependAnchor = (first: first, last: viewModel.entries.last?.id)
            // The messages added above move the reader away from the end; the end must not pull them back.
            tracker.isAtEnd = false
        }
        Task { await viewModel.loadEarlier() }
    }

    private func loadEarlierButton(isBusy: Bool) -> some View {
        Button {
            loadEarlier()
        } label: {
            if isBusy {
                ProgressView()
            } else {
                Text("Load earlier messages")
            }
        }
        .font(.footnote.weight(.medium))
        .buttonStyle(.bordered)
        .disabled(isBusy)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    // MARK: Rows

    /// The rows in a lazy stack (what the chat used before) or in one that builds them all, so that every row has its
    /// real height from the start and nothing is estimated.
    @ViewBuilder
    private var rowStack: some View {
        if listMode == .lazy {
            LazyVStack(spacing: 2) { stackRows }
        } else {
            VStack(spacing: 2) { stackRows }
                .frame(maxWidth: .infinity)
                .environment(\.defersRowWork, true)
        }
    }

    @ViewBuilder
    private var stackRows: some View {
        if viewModel.canLoadEarlier {
            loadEarlierButton(isBusy: viewModel.isLoadingEarlier)
        }
        ForEach(viewModel.entries) { entry in
            entryRow(entry)
        }
    }

    @ViewBuilder
    private func entryRow(_ entry: TimelineEntry) -> some View {
        switch entry {
        case .daySeparator(let day):
            DaySeparatorView(day: day)
        case .unreadSeparator:
            UnreadSeparatorView()
        case .message(let item):
            bubble(for: item)
        }
    }

    private var attachmentViewer: AttachmentViewer {
        AttachmentViewer(openFile: { viewingFile = $0 }, openMedia: { viewingMedia = $0 })
    }

    // MARK: Rows of the list of UIKit

    private var timelineRows: [ChatTimelineRow] {
        var rows: [ChatTimelineRow] = []
        rows.reserveCapacity(viewModel.entries.count + 1)
        if viewModel.canLoadEarlier {
            rows.append(
                ChatTimelineRow(id: "load-earlier", entry: nil, isOutgoing: false, isBusy: viewModel.isLoadingEarlier))
        }
        for entry in viewModel.entries {
            var isOutgoing = false
            if case .message(let item) = entry { isOutgoing = item.row.message.direction == .outgoing }
            rows.append(ChatTimelineRow(id: entry.id, entry: entry, isOutgoing: isOutgoing))
        }
        return rows
    }

    /// What the rows depend on besides the entry itself: a change redraws the ones on screen.
    private var timelineSignature: Int {
        var hasher = Hasher()
        hasher.combine(reactionPaletteData)
        hasher.combine(showsLinkPreviews)
        hasher.combine(viewModel.editableMessageId)
        hasher.combine(viewModel.canCompose)
        hasher.combine(viewModel.conversation.omemoEnabled)
        hasher.combine(viewModel.isConnected)
        hasher.combine(viewModel.isBlocked)
        hasher.combine(viewModel.isEditing)
        return hasher.finalize()
    }

    /// What changes how tall the rows are besides their content, as they are hosted outside this screen.
    private var timelineLayoutSignature: Int {
        var hasher = Hasher()
        hasher.combine(dynamicTypeSize)
        hasher.combine(legibilityWeight)
        hasher.combine(layoutDirection)
        return hasher.finalize()
    }

    /// A row of the list of UIKit is hosted outside this screen, so what it reads from the environment is given again.
    private func timelineRowView(_ row: ChatTimelineRow) -> AnyView {
        let content: AnyView
        if let entry = row.entry {
            content = AnyView(entryRow(entry))
        } else {
            content = AnyView(loadEarlierButton(isBusy: row.isBusy))
        }
        return AnyView(
            content
                .environment(viewModel.model.avatars)
                .environment(\.attachmentViewer, attachmentViewer)
                .environment(\.dynamicTypeSize, dynamicTypeSize)
                .environment(\.legibilityWeight, legibilityWeight)
                .environment(\.layoutDirection, layoutDirection))
    }

    /// Brings the message asked for into view, once it is among the rows.
    private func scrollTimelineToTarget() {
        guard let target = viewModel.scrollTarget, viewModel.entries.contains(where: { $0.id == "msg-\(target)" }) else {
            return
        }
        viewModel.scrollTarget = nil
        timeline.scroll(toRow: "msg-\(target)", animated: true)
    }

    /// One button for both kinds of call, so the title keeps the room it needs.
    private var callMenu: some View {
        Menu {
            Button { startCall(.audio) } label: { Label("Voice call", systemImage: "phone") }
            Button { startCall(.video) } label: { Label("Video call", systemImage: "video") }
        } label: {
            Image(systemName: "phone")
        }
        .accessibilityLabel(Text("Call"))
    }

    /// The title is left at its own size, so that the bar keeps it centred; a little room at each side makes it easier
    /// to hit. A tap on the empty part of the bar does nothing: the conversation doesn't scroll to the top from it.
    private var titleView: some View {
        Button {
            if viewModel.isGroup { showsGroupInfo = true } else { showsContactProfile = true }
        } label: {
            VStack(spacing: 0) {
                Text(verbatim: viewModel.conversation.displayTitle)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                TimelineView(.everyMinute) { context in
                    Text(verbatim: subtitle(now: context.date))
                        .font(.caption)
                        .foregroundStyle(viewModel.isPeerTyping ? Color.accentColor : Color.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func subtitle(now: Date) -> String {
        let conversation = viewModel.conversation
        if viewModel.isPeerTyping { return String(localized: "typing…") }
        if conversation.kind == .chat, viewModel.isSelfChat { return String(localized: "Notes to yourself") }
        if conversation.kind == .chat, let presence = viewModel.model.presence(of: conversation.jid) {
            if let seen = presence.lastSeenText(now: now) { return seen }
            if let line = presence.summary { return line }
        }
        if conversation.omemoEnabled && viewModel.model.supportsEncryption { return String(localized: "Encrypted (OMEMO)") }
        if conversation.kind == .groupchat {
            switch viewModel.roomInfo?.phase {
            case .joining: return String(localized: "Joining…")
            case .failed: return String(localized: "Not in the group")
            default: break
            }
            if let subject = conversation.subject, !subject.isEmpty { return subject }
            if let count = viewModel.roomInfo?.occupants.count, count > 0 {
                return String(localized: "\(count) in the group")
            }
            return String(localized: "Group chat")
        }
        return conversation.jid
    }

    private var optionsMenu: some View {
        Menu {
            if viewModel.isGroup {
                Button { showsGroupInfo = true } label: { Label("Group info", systemImage: "info.circle") }
            } else {
                Button { showsContactProfile = true } label: { Label("Contact info", systemImage: "person.crop.circle") }
            }
            if viewModel.conversation.isPinned {
                Button { viewModel.togglePinned() } label: { Label("Unpin", systemImage: "pin.slash") }
            } else {
                Button { viewModel.togglePinned() } label: { Label("Pin", systemImage: "pin") }
            }
            Menu {
                MuteChoices(isMuted: viewModel.conversation.isMuted()) { viewModel.setMuted($0) }
            } label: {
                viewModel.conversation.isMuted()
                    ? Label("Muted", systemImage: "bell.slash.fill")
                    : Label("Mute", systemImage: "bell.slash")
            }
            if viewModel.model.supportsEncryption && (!viewModel.isGroup || viewModel.canToggleGroupEncryption) {
                Toggle(isOn: Binding(
                    get: { viewModel.conversation.omemoEnabled },
                    set: { viewModel.setEncryption($0) }
                )) {
                    Label("End-to-end encryption (OMEMO)", systemImage: "lock")
                }
                if !viewModel.model.isDemo && !viewModel.isGroup {
                    Button { showsEncryptionDetails = true } label: {
                        Label("Encryption keys", systemImage: "key")
                    }
                }
            }
            if viewModel.canBlock {
                if viewModel.isBlocked {
                    Button { viewModel.unblock() } label: { Label("Unblock contact", systemImage: "hand.raised.slash") }
                } else {
                    Button(role: .destructive) { confirmsBlock = true } label: {
                        Label("Block contact", systemImage: "hand.raised")
                    }
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
    }
}

/// A deletion waiting for the user's confirmation: our own message taken back, or somebody else's taken down by a moderator.
private struct PendingDeletion {
    enum Kind { case own, moderation }
    let row: MessageRow
    let kind: Kind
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

/// Marks where the messages read for the first time begin.
private struct UnreadSeparatorView: View {
    var body: some View {
        HStack(spacing: 10) {
            rule
            Text("New messages")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .fixedSize()
            rule
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var rule: some View {
        Rectangle()
            .fill(Color.accentColor.opacity(0.35))
            .frame(height: 1)
    }
}

/// A line above the composer about the state of a group the user is trying to be in.
private struct GroupStatusView: View {
    let phase: RoomPhase
    let onRetry: () -> Void
    let onDetails: () -> Void

    var body: some View {
        switch phase {
        case .joining:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Joining the group…")
                Spacer()
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.bar)
        case .failed(let failure):
            VStack(alignment: .leading, spacing: 6) {
                Label {
                    Text(verbatim: failure.localizedText)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                HStack(spacing: 8) {
                    Button("Try again", action: onRetry)
                    Button("Details", action: onDetails)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .font(.caption)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.bar)
        case .idle, .joined:
            EmptyView()
        }
    }
}

/// Tells the user why they cannot write, and lets them undo it.
private struct BlockedBannerView: View {
    let onUnblock: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Label("You blocked this contact", systemImage: "nosign")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Button("Unblock", action: onUnblock)
                .font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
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
