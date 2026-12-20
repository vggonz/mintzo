import SwiftUI

/// The version of Mintzo, its diagnostic log and the licenses of what it is built with.
struct SettingsAboutView: View {
    let model: AppModel

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Version", value: appVersion)
                NavigationLink("Diagnostics") { DiagnosticsView(session: model.session, previews: model.linkPreviews) }
                NavigationLink("Open-source licenses") { LicensesView() }
            }
        }
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
    }
}
