import MintzoCore
import SwiftUI

/// Message text whose web addresses open in the browser when tapped. `tint` is the colour of the links: white on
/// the sender's own bubble, where the accent colour would blend in.
struct LinkedText: View {
    let text: String
    var tint: Color = .accentColor

    var body: some View {
        Text(attributed)
            .tint(tint)
            .multilineTextAlignment(.leading)
    }

    private var attributed: AttributedString {
        var result = AttributedString(text)
        for link in MessageText.links(in: text) {
            guard let lower = AttributedString.Index(link.range.lowerBound, within: result),
                let upper = AttributedString.Index(link.range.upperBound, within: result)
            else { continue }
            result[lower..<upper].link = link.url
            result[lower..<upper].underlineStyle = .single
        }
        return result
    }
}
