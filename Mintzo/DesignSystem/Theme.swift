import MintzoCore
import SwiftUI
import UIKit

enum Theme {
    enum Radius {
        static let bubble: CGFloat = 18
        static let tight: CGFloat = 5
    }

    /// One color per palette slot, used for names written over a bubble.
    static let avatarPalette: [Color] = (0..<AvatarStyle.paletteSize).map {
        Color(hue: Double($0) / Double(AvatarStyle.paletteSize), saturation: AvatarStyle.paletteSaturation, brightness: AvatarStyle.paletteBrightness)
    }

    /// The same slots for the background of white initials, darkened where needed to keep them legible.
    static let avatarFills: [Color] = (0..<AvatarStyle.paletteSize).map {
        let fill = AvatarStyle.fill(at: $0)
        return Color(hue: fill.hue, saturation: fill.saturation, brightness: fill.brightness)
    }

    /// The brand blue for backgrounds that carry white text or symbols. The accent color is lighter in dark mode so
    /// that blue text stays legible on black, and white would not be on it, so fills use this one in both modes.
    static let brandFill = Color("BrandFill")

    static let incomingBubble = Color(uiColor: .secondarySystemBackground)
    static let outgoingBubble = brandFill

    /// Corners on the sender's side are tight where bubbles of the same run join (and at the tail).
    static func bubbleShape(isOutgoing: Bool, position: ClusterPosition) -> UnevenRoundedRectangle {
        let big = Radius.bubble
        let tight = Radius.tight
        let joinsAbove = position == .middle || position == .last
        let radii: RectangleCornerRadii
        if isOutgoing {
            radii = RectangleCornerRadii(
                topLeading: big, bottomLeading: big, bottomTrailing: tight, topTrailing: joinsAbove ? tight : big)
        } else {
            radii = RectangleCornerRadii(
                topLeading: joinsAbove ? tight : big, bottomLeading: tight, bottomTrailing: big, topTrailing: big)
        }
        return UnevenRoundedRectangle(cornerRadii: radii)
    }
}

/// Time labels shared by the conversation list and the chat.
enum TimeLabel {
    /// Short label for the conversation list: time today, "Yesterday", weekday this week, otherwise a date.
    static func listLabel(for date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if calendar.isDateInYesterday(date) {
            return String(localized: "Yesterday")
        }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days < 7 {
            return date.formatted(.dateTime.weekday(.abbreviated))
        }
        return date.formatted(date: .numeric, time: .omitted)
    }

    static func daySeparator(for date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return String(localized: "Today") }
        if calendar.isDateInYesterday(date) { return String(localized: "Yesterday") }
        return date.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }
}
