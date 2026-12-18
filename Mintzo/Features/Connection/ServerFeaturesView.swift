import MintzoCore
import SwiftUI

/// What the connected server supports, so it's clear which Mintzo features will work.
struct ServerFeaturesView: View {
    let model: AppModel

    private var capabilities: ServerCapabilities { model.session?.capabilities ?? .empty }

    var body: some View {
        List {
            Section {
                ForEach(capabilities.summary) { entry in
                    HStack(spacing: 12) {
                        Image(systemName: entry.isAvailable ? "checkmark.circle.fill" : "minus.circle")
                            .foregroundStyle(entry.isAvailable ? Color.green : Color.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: entry.title)
                            Text(verbatim: entry.xep).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            } footer: {
                if capabilities.features.isEmpty {
                    Text("The server hasn't reported its features yet. Connect and try again.")
                }
            }

            if !capabilities.features.isEmpty {
                Section {
                    Text(verbatim: capabilities.features.sorted().joined(separator: "\n"))
                        .font(.caption2.monospaced())
                        .textSelection(.enabled)
                } header: {
                    Text("All advertised features")
                }
            }
        }
        .navigationTitle("Server features")
        .navigationBarTitleDisplayMode(.inline)
    }
}
