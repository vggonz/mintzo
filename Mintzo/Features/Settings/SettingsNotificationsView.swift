import MintzoCore
import SwiftUI
import UserNotifications

/// Message previews and push notifications, with what is blocking them when something is.
struct SettingsNotificationsView: View {
    let model: AppModel
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(Preferences.notificationPreviewsKey) private var showsPreviews = false
    @AppStorage(Preferences.pushNotificationsKey) private var usesPush = true
    @AppStorage(Preferences.notifiesMessagesKey) private var notifiesMessages = true
    @AppStorage(Preferences.notifiesMentionsKey) private var notifiesMentions = true
    @AppStorage(Preferences.notifiesRepliesKey) private var notifiesReplies = true
    @AppStorage(Preferences.notifiesReactionsKey) private var notifiesReactions = true
    @State private var alertsDenied = false
    @State private var refreshDenied = false

    private var kinds: Binding<NotificationKinds> {
        Binding(
            get: {
                var kinds: NotificationKinds = []
                if notifiesMessages { kinds.insert(.messages) }
                if notifiesMentions { kinds.insert(.mentions) }
                if notifiesReplies { kinds.insert(.replies) }
                if notifiesReactions { kinds.insert(.reactions) }
                return kinds
            },
            set: {
                notifiesMessages = $0.contains(.messages)
                notifiesMentions = $0.contains(.mentions)
                notifiesReplies = $0.contains(.replies)
                notifiesReactions = $0.contains(.reactions)
            })
    }

    /// What push is doing right now; `nil` while it is switched off.
    private var pushStatusText: String? {
        guard usesPush else { return nil }
        let push = RemotePush.shared
        if RemotePush.serviceJid == nil {
            return String(localized: "Push notifications aren't available in this build of Mintzo.")
        }
        guard push.token != nil else {
            if let failure = push.failure {
                return String(localized: "Push notifications aren't available: \(failure)")
            }
            return String(localized: "Waiting for Apple to issue a push token…")
        }
        switch model.session?.pushStatus ?? .off {
        case .off: return nil
        case .waiting: return String(localized: "Waiting for the connection to your server…")
        case .unsupported: return String(localized: "Your server doesn't offer push notifications.")
        case .active: return String(localized: "On. You'll be alerted to new messages while Mintzo is closed.")
        case .failed(let reason): return String(localized: "Your server refused the registration: \(reason)")
        }
    }

    var body: some View {
        Form {
            Section {
                Toggle("Show message previews", isOn: $showsPreviews)
                if !model.isDemo {
                    Toggle("Push notifications", isOn: $usesPush)
                    if let pushLine = pushStatusText {
                        Text(verbatim: pushLine)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if usesPush, alertsDenied {
                        Button("Allow notifications in iOS Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        }
                    }
                    if refreshDenied {
                        Text("Background App Refresh is off for Mintzo, or Low Power Mode is on. While that lasts, iOS can't wake Mintzo to catch up on messages that push didn't deliver.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        }
                    }
                }
                Text("Mintzo notifies you of new messages while it is open. With push notifications on, your server also tells Mintzo's push server that a message arrived (never who sent it or what it says), so iOS can alert you while Mintzo is closed. That alert is generic.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            NotificationKindsSection(kinds: kinds)
        }
        .navigationTitle("Notifications")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: usesPush) { model.pushSwitchChanged() }
        .task(id: scenePhase) {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            alertsDenied = settings.authorizationStatus == .denied
            refreshDenied = UIApplication.shared.backgroundRefreshStatus == .denied
        }
    }
}
