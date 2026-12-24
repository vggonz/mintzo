import MintzoCore
import SwiftUI

/// Message text whose links (web addresses, `xmpp:` and `mailto:`) open when tapped and whose marked spans
/// (`*strong*`, `_emphasis_`, `~strike~`, `` `monospace` ``) are styled. The marks stay visible, as the styling
/// standard asks of a client that does not hide them. `tint` is the colour of the links: white on the sender's own
/// bubble, where the accent colour would blend in. With `styled` off only the links are applied, which is how quoted
/// text is shown.
struct LinkedText: View {
    let text: String
    var tint: Color = .accentColor
    var styled = true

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
        let key = ((styled ? "s" : "p") + text) as NSString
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
        for link in MessageText.links(in: text) {
            guard let range = attributedRange(link.range, in: result) else { continue }
            result[range].link = link.url
            result[range].underlineStyle = .single
        }
        return result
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
