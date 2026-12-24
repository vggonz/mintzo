import SwiftUI

/// A screen shown in a sheet, in a navigation stack of its own, with a "Done" button that closes it.
struct DoneSheet<Content: View>: View {
    private let onDone: () -> Void
    private let content: Content

    init(onDone: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.onDone = onDone
        self.content = content()
    }

    var body: some View {
        NavigationStack {
            content.toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: onDone)
                }
            }
        }
    }
}

extension Binding where Value == Bool {
    /// True while `item` holds a value; setting it to false clears the item. For dialogs and alerts that are shown
    /// for an optional value.
    static func isPresent<Item>(_ item: Binding<Item?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }
}
