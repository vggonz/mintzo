import ImageIO
import MintzoCore
import SwiftUI

/// The share sheet: a short preview of what is being shared, an optional message and the list of people to send it to.
struct ShareView: View {
    @Bindable var model: ShareModel
    let cancel: () -> Void
    let close: () -> Void

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Mintzo")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", role: .cancel, action: cancel).disabled(model.isWorking)
                    }
                    ToolbarItem(placement: .confirmationAction) { confirmation }
                }
        }
        .task { await model.load() }
    }

    @ViewBuilder
    private var confirmation: some View {
        switch model.stage {
        case .choosing:
            Button("Send") { Task { await model.send(close: close) } }
                .fontWeight(.semibold)
                .disabled(!model.canSend)
        case .finished:
            Button("Done", action: close).fontWeight(.semibold)
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.stage {
        case .loading:
            ProgressView()
        case .unavailable(let reason):
            unavailable(reason)
        case .choosing:
            chooser
        case .working(let work):
            VStack(spacing: 16) {
                ProgressView()
                Text(progress(work)).foregroundStyle(.secondary)
            }
        case .finished(let finish):
            finished(finish)
        }
    }

    // MARK: Choosing

    private var chooser: some View {
        List {
            Section {
                ForEach(summaryRows) { row in
                    LabeledContent {
                        if let detail = row.detail { Text(detail).lineLimit(2).multilineTextAlignment(.trailing) }
                    } label: {
                        Label(row.title, systemImage: row.icon)
                    }
                }
                TextField("Add a message (optional)", text: $model.note, axis: .vertical).lineLimit(1...4)
            }
            Section {
                if model.visibleTargets.isEmpty {
                    if model.search.isEmpty {
                        Text("Add contacts in Mintzo to share with them.").foregroundStyle(.secondary)
                    } else {
                        Text("No results").foregroundStyle(.secondary)
                    }
                }
                ForEach(model.visibleTargets) { target in
                    Button {
                        model.selected = target.jid
                    } label: {
                        HStack(spacing: 12) {
                            TargetAvatar(
                                title: model.title(of: target), file: model.avatarURL(of: target), isGroup: target.isGroup)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: model.title(of: target)).foregroundStyle(.primary)
                                if !target.isSelf {
                                    Text(verbatim: target.jid).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if model.selected == target.jid {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(model.selected == target.jid ? .isSelected : [])
                }
            } header: {
                Text("Send to")
            } footer: {
                if model.selectedIsGroup {
                    Text("Mintzo joins the group for a moment to send this, so its members may see you come and go.")
                }
            }
        }
        .searchable(text: $model.search, prompt: "Search")
    }

    private struct SummaryRow: Identifiable {
        let id: String
        let icon: String
        let title: LocalizedStringKey
        let detail: String?
    }

    private var summaryRows: [SummaryRow] {
        let items = model.items
        var rows: [SummaryRow] = []
        func add(_ id: String, _ icon: String, _ title: LocalizedStringKey, count: Int) {
            guard count > 0 else { return }
            rows.append(SummaryRow(id: id, icon: icon, title: title, detail: count > 1 ? "\(count)" : nil))
        }
        add("photos", "photo", "Photos", count: items.count(.image))
        add("videos", "video", "Videos", count: items.count(.video))
        add("files", "doc", "Files", count: items.count(.file))
        if !items.texts.isEmpty {
            rows.append(SummaryRow(id: "text", icon: "text.alignleft", title: "Text", detail: items.texts.joined(separator: " ")))
        }
        if !items.links.isEmpty {
            rows.append(SummaryRow(id: "link", icon: "link", title: "Link", detail: items.links.joined(separator: " ")))
        }
        return rows
    }

    // MARK: Working and results

    private func progress(_ work: ShareModel.Work) -> LocalizedStringKey {
        switch work {
        case .preparing: "Preparing…"
        case .connecting: "Connecting…"
        case .sending(let done, let total): "Sending \(min(done + 1, total)) of \(total)…"
        }
    }

    @ViewBuilder
    private func unavailable(_ reason: ShareModel.Unavailable) -> some View {
        switch reason {
        case .needsApp:
            ContentUnavailableView(
                "Open Mintzo first", systemImage: "person.crop.circle.badge.exclamationmark",
                description: Text("Sign in to Mintzo before sharing with it."))
        case .locked:
            ContentUnavailableView(
                "Mintzo can't read its data right now", systemImage: "lock",
                description: Text("Unlock your phone and try again."))
        case .nothingToShare:
            ContentUnavailableView(
                "Nothing to share", systemImage: "square.and.arrow.up.trianglebadge.exclamationmark",
                description: Text("Mintzo can't send these items."))
        }
    }

    private func finished(_ finish: ShareModel.Finish) -> some View {
        let title: LocalizedStringKey
        let icon: String
        if finish.sent == 0 && finish.queued == 0 && finish.failed == 0 {
            title = "Nothing was sent"
            icon = "exclamationmark.triangle"
        } else if finish.failed > 0 {
            title = "Some items couldn't be sent"
            icon = "exclamationmark.triangle"
        } else if finish.queued > 0 {
            title = "Saved to send later"
            icon = "clock"
        } else {
            title = "Sent"
            icon = "checkmark.circle.fill"
        }
        return ContentUnavailableView {
            Label(title, systemImage: icon)
        } description: {
            VStack(spacing: 4) {
                if finish.notQueued { Text("Mintzo couldn't prepare the message. Open the app and try again.") }
                if finish.queued > 0 { Text("Mintzo will send it when you open the app.") }
                if finish.failed > 0 { Text("Open the chat in Mintzo to see why.") }
                if finish.unreadable > 0 { Text("Some files couldn't be read.") }
                if finish.tooLarge > 0 { Text("Some files are too large to send (100 MB at most).") }
                if finish.omittedFiles > 0 { Text("Only the first 10 files were shared.") }
                if finish.skippedLongText { Text("A text longer than 20,000 characters was left out.") }
            }
        }
    }
}

/// A round picture of the person, or their initials when they have none; a group has an icon.
private struct TargetAvatar: View {
    let title: String
    let file: URL?
    var isGroup = false
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else if isGroup {
                Color.accentColor.opacity(0.18)
                Image(systemName: "person.2.fill").font(.subheadline).foregroundStyle(.tint)
            } else {
                Color.accentColor.opacity(0.18)
                Text(verbatim: initials).font(.subheadline.weight(.semibold)).foregroundStyle(.tint)
            }
        }
        .frame(width: 40, height: 40)
        .clipShape(Circle())
        .accessibilityHidden(true)
        .task(id: file) { image = await Self.thumbnail(at: file) }
    }

    private var initials: String {
        title.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
    }

    private static func thumbnail(at url: URL?) async -> UIImage? {
        guard let url else { return nil }
        return await Task.detached(priority: .utility) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: 120,
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
        }.value
    }
}
