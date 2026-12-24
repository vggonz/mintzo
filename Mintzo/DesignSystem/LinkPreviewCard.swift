import MintzoCore
import SwiftUI
import UIKit

/// What the preview of one message is doing. It lives with the bubble rather than in the card because the card draws
/// nothing until there is something to show, and a view that draws nothing never gets to start the work: the bubble
/// starts it from the message text, which is always on screen.
@MainActor
@Observable
final class LinkPreviewModel {
    struct Loaded {
        let title: String?
        let summary: String?
        let site: String?
        let image: UIImage?
    }

    enum Phase {
        case checking
        /// `isPrivate`: the name leads into a private network, which is never contacted without asking.
        case askToLoad(isPrivate: Bool)
        case loading
        case ready(Loaded)
        case hidden
        case unavailable
    }

    private(set) var phase = Phase.checking

    func reset() {
        phase = .checking
    }

    /// Works out what to show for `url`: a preview already kept, nothing for a page known to have none, the page
    /// itself when the sender is trusted, and otherwise a button that asks first.
    func start(url: URL, messageId: Int64, previews: LinkPreviews) async {
        if let settled = previews.settledPhase(url) {
            phase = settled
            return
        }
        let known = await previews.cached(url)
        if Task.isCancelled { return }
        switch known {
        case .ready(let record):
            phase = .ready(Self.loaded(record))
            previews.settle(url, phase)
        case .failed:
            phase = .hidden
            previews.settle(url, phase)
        case .missing:
            if await previews.isTrusted(messageId: messageId) {
                await load(url: url, requested: false, previews: previews)
            } else {
                if Task.isCancelled { return }
                previews.note(url, "waiting for a tap, sender not trusted")
                phase = .askToLoad(isPrivate: false)
            }
        }
    }

    /// `requested` is a tap on the button: it may reach a private network and, if nothing comes of it, says so.
    func load(url: URL, requested: Bool, previews: LinkPreviews) async {
        phase = .loading
        switch await previews.preview(for: url, allowPrivate: requested) {
        case .ready(let record):
            phase = .ready(Self.loaded(record))
            previews.settle(url, phase)
        case .nothing: phase = requested ? .unavailable : .hidden
        case .privateAddress: phase = .askToLoad(isPrivate: true)
        }
    }

    static func loaded(_ record: LinkPreviewRecord) -> Loaded {
        Loaded(
            title: record.title, summary: record.summary, site: record.siteName,
            image: record.imageData.flatMap { UIImage(data: $0) })
    }
}

/// The preview of the page a message links to, shown under the text. It loads by itself only when the sender is
/// trusted (a contact, a group, the user) and the link leads to the public internet; otherwise a button asks first,
/// since loading lets the linked site see this device's address. When nothing can be shown the card is left out,
/// except after the person asked for it, which says so.
struct LinkPreviewCard: View {
    let url: URL
    let isOutgoing: Bool
    let previews: LinkPreviews
    let model: LinkPreviewModel

    @Environment(\.openURL) private var openURL

    private static let width: CGFloat = 260

    /// What to draw: a card kept in memory is there from the first frame, before the model has looked it up, so the
    /// row it belongs to doesn't grow once it is on screen.
    private var phase: LinkPreviewModel.Phase {
        if case .checking = model.phase, let settled = previews.settledPhase(url) { return settled }
        return model.phase
    }

    var body: some View {
        content
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .checking, .hidden:
            EmptyView()
        case .askToLoad(let isPrivate):
            VStack(alignment: .leading, spacing: 4) {
                Button {
                    Task { await model.load(url: url, requested: true, previews: previews) }
                } label: {
                    Label("Load link preview", systemImage: "link")
                        .font(.footnote.weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(tint, in: Capsule())
                }
                .buttonStyle(.plain)
                if isPrivate {
                    Text("This link leads to an address on a private network.")
                        .font(.caption2)
                        .opacity(0.7)
                }
            }
            .frame(width: Self.width, alignment: .leading)
        case .unavailable:
            Text("No preview available")
                .font(.caption)
                .opacity(0.7)
                .frame(width: Self.width, alignment: .leading)
        case .loading:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(verbatim: domain).font(.caption).opacity(0.75)
            }
            .frame(width: Self.width, alignment: .leading)
            .accessibilityElement(children: .combine)
        case .ready(let page):
            card(page)
        }
    }

    private func card(_ page: LinkPreviewModel.Loaded) -> some View {
        Button {
            openURL(url)
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                if let image = page.image {
                    Color.clear
                        .frame(height: 120)
                        .overlay { Image(uiImage: image).resizable().scaledToFill() }
                        .clipped()
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: page.site ?? domain).font(.caption2).opacity(0.7).lineLimit(1)
                    if let title = page.title {
                        Text(verbatim: title).font(.footnote.weight(.semibold)).lineLimit(2)
                    }
                    if let summary = page.summary {
                        Text(verbatim: summary).font(.caption).opacity(0.85).lineLimit(3)
                    }
                }
                .multilineTextAlignment(.leading)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(width: Self.width)
            .background(tint)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint(Text("Opens the link"))
    }

    private var tint: Color { isOutgoing ? Color.white.opacity(0.18) : Color.black.opacity(0.06) }

    private var domain: String {
        let host = url.host(percentEncoded: false) ?? url.absoluteString
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}
