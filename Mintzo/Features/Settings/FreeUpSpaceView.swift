import MintzoCore
import SwiftUI

/// Chooses what to take off this device — for every chat, or for one — and does it after a confirmation.
struct FreeUpSpaceView: View {
    let storage: StorageModel
    /// The chat to free files of; `nil` for all of them.
    var conversationId: Int64?
    @State private var kinds = Set(AttachmentKind.allCases)
    @State private var age = FreeUpAge.anyAge
    @State private var includesOwn = false
    @State private var confirms = false

    private var criteria: FreeUpCriteria {
        FreeUpCriteria(
            kinds: kinds, olderThan: age.cutoff(now: Date()), includeOwn: includesOwn, conversationId: conversationId)
    }

    private var title: Text {
        if let conversationId, let name = storage.conversation(conversationId)?.name {
            return Text(verbatim: name)
        }
        return Text("Free up space")
    }

    var body: some View {
        let selection = storage.candidates(matching: criteria)
        let totals = StoragePlanner.totals(of: selection)
        let totalsByKind = StoragePlanner.totalsByKind(of: storage.storedFiles(in: conversationId))
        Form {
            if let freed = storage.freedBytes {
                Section {
                    Label("Freed \(StorageFormat.size(freed))", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                }
            }
            Section("File types") {
                ForEach(AttachmentKind.allCases, id: \.self) { kind in
                    Toggle(isOn: binding(for: kind)) {
                        LabeledContent {
                            Text(verbatim: StorageFormat.detail(totalsByKind[kind] ?? .zero))
                        } label: {
                            Label(kind.storageTitle, systemImage: kind.storageIcon)
                        }
                    }
                }
            }
            Section {
                Picker("Older than", selection: $age) {
                    ForEach(FreeUpAge.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Toggle("Include what I sent", isOn: $includesOwn)
            } footer: {
                Text("Files you sent are kept unless this is on.")
            }
            Section {
                if selection.isEmpty {
                    Text("Nothing to free")
                        .foregroundStyle(.secondary)
                } else {
                    LabeledContent("Selected files") { Text(verbatim: StorageFormat.detail(totals)) }
                }
                Button(role: .destructive) {
                    confirms = true
                } label: {
                    HStack {
                        Text("Free up space")
                        if storage.isFreeing {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(selection.isEmpty || storage.isFreeing)
            } footer: {
                Text("Your messages stay; only the files on this device are removed.")
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { storage.dismissResult() }
        .confirmationDialog(
            "Free up \(StorageFormat.size(totals.bytes))?", isPresented: $confirms, titleVisibility: .visible
        ) {
            Button("Free up \(StorageFormat.size(totals.bytes))", role: .destructive) {
                Task { await storage.free(selection) }
            }
        } message: {
            Text("A removed file can be downloaded again by tapping it, but only while the server still has it. What the server has already deleted can't be recovered.")
        }
    }

    private func binding(for kind: AttachmentKind) -> Binding<Bool> {
        Binding(
            get: { kinds.contains(kind) },
            set: { if $0 { kinds.insert(kind) } else { kinds.remove(kind) } })
    }
}
