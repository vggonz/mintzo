import MintzoCore
import SwiftUI

/// What Mintzo tells the people you talk to, and how new chats are protected.
struct SettingsPrivacyView: View {
    let model: AppModel
    @AppStorage(Preferences.omemoByDefaultKey) private var omemoByDefault = true
    @AppStorage(Preferences.readMarkersKey) private var sendsReadMarkers = true
    @AppStorage(Preferences.typingStateKey) private var sendsTypingState = true
    @AppStorage(Preferences.sharesLocalTimeKey) private var sharesLocalTime = false
    @AppStorage(Preferences.sharesLastSeenKey) private var sharesLastSeen = false

    var body: some View {
        Form {
            Section {
                Toggle("Use OMEMO by default", isOn: $omemoByDefault)
                Toggle("Send read receipts", isOn: $sendsReadMarkers)
                Toggle("Send typing notifications", isOn: $sendsTypingState)
                if !model.isDemo {
                    Toggle("Share my local time", isOn: $sharesLocalTime)
                    Toggle("Show last seen", isOn: $sharesLastSeen)
                }
                if model.canSetArchivePolicy {
                    NavigationLink("Message archive") { ArchiveSettingsView(model: model) }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("New chats are end-to-end encrypted with OMEMO when your contact supports it.")
                    if !model.supportsEncryption {
                        Text("OMEMO couldn't be set up on this device, so messages are protected only by the connection to your server.")
                    }
                    Text("Read receipts and typing notifications are only sent to contacts you share presence with.")
                    if !model.isDemo {
                        Text("Sharing your local time lets contacts see what time it is for you.")
                        Text("Showing when you were last seen lets contacts see since when you haven't used Mintzo, for as long as your server keeps you online.")
                    }
                }
            }
        }
        .navigationTitle("Privacy")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: sendsReadMarkers) { model.applyPrivacy() }
        .onChange(of: sendsTypingState) { model.applyPrivacy() }
        .onChange(of: sharesLocalTime) { model.applyTimeSharing() }
        .onChange(of: sharesLastSeen) { model.applyLastSeenSharing() }
    }
}
