import MintzoCore
import SwiftUI

/// Message text whose web addresses open in the browser when tapped and whose marked spans (`*strong*`, `_emphasis_`,
/// `~strike~`, `` `monospace` ``) are styled. The marks stay visible, as the styling standard asks of a client that
/// does not hide them. `tint` is the colour of the links: white on the sender's own bubble, where the accent colour
/// would blend in.
struct LinkedText: View {
    let text: String
    var tint: Color = .accentColor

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
        var result = AttributedString(text)
        for run in MessageStyling.runs(in: text) {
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
