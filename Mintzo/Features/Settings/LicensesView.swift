import SwiftUI

/// The software Mintzo is built on and the licence each part is used under.
struct LicensesView: View {
    private struct Component: Identifiable {
        let name: String
        let license: String
        let address: String
        var id: String { name }
    }

    private let components: [Component] = [
        Component(name: "Mintzo", license: "AGPL-3.0", address: "https://github.com/vggonz/mintzo"),
        Component(name: "Martin (XMPP)", license: "AGPL-3.0", address: "https://github.com/tigase/Martin"),
        Component(name: "MartinOMEMO", license: "GPL-3.0", address: "https://github.com/tigase/MartinOMEMO"),
        Component(name: "libsignal (Tigase)", license: "GPL-3.0", address: "https://github.com/tigase/libsignal"),
        Component(name: "GRDB.swift", license: "MIT", address: "https://github.com/groue/GRDB.swift"),
        Component(name: "WebRTC", license: "BSD-3-Clause", address: "https://github.com/stasel/WebRTC"),
        Component(name: "OpenSSL", license: "Apache-2.0", address: "https://github.com/krzyzanowskim/OpenSSL-Package"),
    ]

    var body: some View {
        List {
            Section {
                ForEach(components) { component in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(verbatim: component.name).font(.headline)
                            Spacer()
                            Text(verbatim: component.license).font(.subheadline).foregroundStyle(.secondary)
                        }
                        if let url = URL(string: component.address) {
                            Link(destination: url) {
                                Text(verbatim: component.address).font(.caption).lineLimit(1)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            } footer: {
                Text("Mintzo is free software. The full licence texts are in each project's repository.")
            }
        }
        .navigationTitle("Open-source licenses")
        .navigationBarTitleDisplayMode(.inline)
    }
}
