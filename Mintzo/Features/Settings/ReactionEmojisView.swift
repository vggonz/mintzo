import MintzoCore
import SwiftUI

/// Chooses which emojis the long-press menu of a message offers for reacting, and in what order.
struct ReactionEmojisView: View {
    @AppStorage(Preferences.reactionPaletteKey) private var storedPalette = Data()
    @State private var draft = ""

    private var palette: ReactionPalette { ReactionPalette(encoded: storedPalette) }

    private var trimmedDraft: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var draftIsInvalid: Bool { !trimmedDraft.isEmpty && ReactionPalette.normalize(trimmedDraft) == nil }
    private var canAddDraft: Bool { palette.adding(draft) != nil }
    private var remainingSuggestions: [String] { ReactionPalette.suggestions.filter { !palette.contains($0) } }

    var body: some View {
        Form {
            Section {
                ForEach(palette.emojis, id: \.self) { emoji in
                    Text(verbatim: emoji).font(.title)
                }
                .onDelete { offsets in
                    var updated = palette
                    for index in offsets.sorted(by: >) where index < updated.emojis.count {
                        updated = updated.removing(updated.emojis[index])
                    }
                    save(updated)
                }
                .onMove { source, destination in save(palette.moving(from: source, to: destination)) }
            } header: {
                Text("Your reactions")
            } footer: {
                Text("Touch and hold a message to react with these. Drag to reorder, swipe to remove. You can keep up to \(ReactionPalette.maxCount).")
            }

            Section {
                HStack {
                    TextField("Type or paste an emoji", text: $draft)
                        .submitLabel(.done)
                        .onSubmit { add(draft) }
                    Button("Add") { add(draft) }
                        .buttonStyle(.borderless)
                        .disabled(!canAddDraft)
                }
                if draftIsInvalid {
                    Text("Enter a single emoji.").font(.footnote).foregroundStyle(.red)
                } else if palette.isFull {
                    Text("The list is full. Remove an emoji to add another.").font(.footnote).foregroundStyle(.secondary)
                }
                if !palette.isFull, !remainingSuggestions.isEmpty {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 14) {
                        ForEach(remainingSuggestions, id: \.self) { emoji in
                            Button { add(emoji) } label: {
                                Text(verbatim: emoji).font(.title2).frame(maxWidth: .infinity, minHeight: 36)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text("Add \(emoji)"))
                        }
                    }
                    .padding(.vertical, 6)
                }
            } header: {
                Text("Add an emoji")
            }

            Section {
                Button("Restore default emojis") { save(.standard) }
                    .disabled(palette.isDefault)
            }
        }
        .navigationTitle("Reaction emojis")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { EditButton() }
        .scrollDismissesKeyboard(.interactively)
    }

    private func add(_ text: String) {
        guard let updated = palette.adding(text) else { return }
        save(updated)
        draft = ""
    }

    private func save(_ updated: ReactionPalette) {
        storedPalette = updated.isDefault ? Data() : (updated.encoded ?? Data())
    }
}
