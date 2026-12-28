import MintzoCore
import SwiftUI

/// Who a chat's messages may mention, so that `@nickname` is marked where it is shown: the user's own nickname, which
/// counts with or without the `@`, and the nicknames of the others, which count with it.
struct MentionHighlight: Hashable {
    var own: String?
    var others: [String] = []

    static let none = MentionHighlight()
    var isEmpty: Bool { own == nil && others.isEmpty }
}

private struct MentionHighlightKey: EnvironmentKey {
    static let defaultValue = MentionHighlight.none
}

extension EnvironmentValues {
    var mentionHighlight: MentionHighlight {
        get { self[MentionHighlightKey.self] }
        set { self[MentionHighlightKey.self] = newValue }
    }
}

/// Message text whose links (web addresses, `xmpp:` and `mailto:`) open when tapped and whose marked spans
/// (`*strong*`, `_emphasis_`, `~strike~`, `` `monospace` ``) are styled. The marks stay visible, as the styling
/// standard asks of a client that does not hide them. `tint` is the colour of the links: white on the sender's own
/// bubble, where the accent colour would blend in. With `styled` off only the links are applied, which is how quoted
/// text is shown. Styled text also has the mentions of the chat marked.
struct LinkedText: View {
    let text: String
    var tint: Color = .accentColor
    var styled = true

    @Environment(\.mentionHighlight) private var highlight

    var body: some View {
        Text(attributed)
            .tint(tint)
            .multilineTextAlignment(.leading)
            .environment(\.openURL, OpenURLAction { url in
                // `xmpp:` links are Mintzo's own to act on, with the same questions as one opened from another app.
                guard url.scheme?.lowercased() == "xmpp" else { return .systemAction }
                MainActor.assumeIsolated { AppLaunch.shared.open(url: url) }
                return .handled
            })
    }

    private var attributed: AttributedString {
        // Styling and finding the links take time in proportion to the text, and a long message is drawn again each
        // time it scrolls back into view.
        guard text.utf8.count >= AttributedCache.minimumLength else { return build() }
        let key = ((styled ? "s\(highlight.hashValue)\(String(describing: tint))" : "p") + text) as NSString
        if let cached = AttributedCache.shared.object(forKey: key) { return cached.value }
        let result = build()
        AttributedCache.shared.setObject(AttributedCache.Box(result), forKey: key)
        return result
    }

    private func build() -> AttributedString {
        var result = AttributedString(text)
        for run in styled ? MessageStyling.runs(in: text) : [] {
            guard let range = attributedRange(run.range, in: result) else { continue }
            var intent: InlinePresentationIntent = []
            if run.style.contains(.strong) { intent.insert(.stronglyEmphasized) }
            if run.style.contains(.emphasis) { intent.insert(.emphasized) }
            if run.style.contains(.monospace) { intent.insert(.code) }
            if !intent.isEmpty { result[range].inlinePresentationIntent = intent }
            if run.style.contains(.strike) { result[range].strikethroughStyle = .single }
        }
        for mention in mentions() {
            guard let range = attributedRange(mention.range, in: result) else { continue }
            result[range].backgroundColor = tint.opacity(mention.isOwn ? 0.28 : 0.16)
        }
        for link in MessageText.links(in: text) {
            guard let range = attributedRange(link.range, in: result) else { continue }
            result[range].link = link.url
            result[range].underlineStyle = .single
        }
        return result
    }

    private func mentions() -> [(range: Range<String.Index>, isOwn: Bool)] {
        guard styled, !highlight.isEmpty else { return [] }
        var found: [(range: Range<String.Index>, isOwn: Bool)] = []
        if let own = highlight.own {
            found += Mentions.ranges(of: [own], in: text, allowBare: true).map { ($0, true) }
        }
        // The others only count with their `@`, so a text without one has none to look for.
        if !highlight.others.isEmpty, text.contains("@") {
            found += Mentions.ranges(of: highlight.others, in: text).map { ($0, false) }
        }
        return found
    }

    private func attributedRange(_ range: Range<String.Index>, in string: AttributedString) -> Range<AttributedString.Index>? {
        guard let lower = AttributedString.Index(range.lowerBound, within: string),
            let upper = AttributedString.Index(range.upperBound, within: string)
        else { return nil }
        return lower..<upper
    }
}

/// The styled text of the longer messages, kept so that it is not worked out again.
private enum AttributedCache {
    final class Box {
        let value: AttributedString
        init(_ value: AttributedString) { self.value = value }
    }

    static let minimumLength = 400
    nonisolated(unsafe) static let shared: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = 400
        return cache
    }()
}
