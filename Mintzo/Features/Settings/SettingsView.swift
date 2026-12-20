import MintzoCore
import SwiftUI
import UserNotifications

struct SettingsView: View {
    let model: AppModel
    let launch: AppLaunch
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(Preferences.omemoByDefaultKey) private var omemoByDefault = true
    @AppStorage(Preferences.readMarkersKey) private var sendsReadMarkers = true
    @AppStorage(Preferences.typingStateKey) private var sendsTypingState = true
    @AppStorage(Preferences.notificationPreviewsKey) private var showsPreviews = true
    @AppStorage(Preferences.pushNotificationsKey) private var usesPush = true
    @AppStorage(Preferences.sharesLocalTimeKey) private var sharesLocalTime = false
    @AppStorage(Preferences.linkPreviewsKey) private var showsLinkPreviews = false
    @State private var confirmsSignOut = false
    @State private var alertsDenied = false
    @State private var refreshDenied = false
    private let donations = DonationStore.shared

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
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

    private var profileHeader: some View {
        HStack(spacing: 14) {
            AvatarView(name: model.ownName ?? model.myJid, seed: model.myJid, size: 56)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: model.ownName ?? model.myJid).font(.headline)
                Text(verbatim: model.myJid).font(.subheadline).foregroundStyle(.secondary)
                DonationBadge(summary: donations.summary).padding(.top, 2)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var profileRow: some View {
        if model.isDemo {
            profileHeader
        } else {
            NavigationLink { ProfileView(model: model) } label: { profileHeader }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    profileRow

                    if model.isDemo {
                        Button("Sign in with your account") { launch.leaveDemo() }
                    } else {
                        HStack(spacing: 8) {
                            Circle().fill(model.connectionStatus.indicatorColor).frame(width: 9, height: 9)
                            Text(verbatim: model.connectionStatus.label).font(.subheadline)
                        }
                        .accessibilityElement(children: .combine)
                        if model.canSetStatus {
                            NavigationLink { StatusView(model: model) } label: {
                                LabeledContent("Status") {
                                    HStack(spacing: 6) {
                                        Circle().fill(model.ownStatus.availability.color).frame(width: 9, height: 9)
                                        Text(verbatim: model.ownStatus.statusText ?? model.ownStatus.availability.localizedText)
                                            .lineLimit(1)
                                    }
                                }
                            }
                        }
                        NavigationLink("Server features") { ServerFeaturesView(model: model) }
                        if model.supportsBlocking {
                            NavigationLink("Blocked contacts") { BlockedContactsView(model: model) }
                        }
                        if model.supportsEncryption {
                            NavigationLink("Encryption keys") { EncryptionDetailsView(model: model, jid: model.myJid) }
                        }
                        if model.supportsAccountManagement {
                            NavigationLink("Manage account") { ManageAccountView(model: model, launch: launch) }
                        }
                        Button("Sign out", role: .destructive) { confirmsSignOut = true }
                            .disabled(launch.isSigningOut)
                    }
                } header: {
                    Text("Account")
                } footer: {
                    if model.isDemo {
                        Text("You are viewing sample data. Sign in to use your own XMPP account.")
                    }
                }

                Section {
                    Toggle("Use OMEMO by default", isOn: $omemoByDefault)
                    Toggle("Send read receipts", isOn: $sendsReadMarkers)
                    Toggle("Send typing notifications", isOn: $sendsTypingState)
                    if !model.isDemo {
                        Toggle("Share my local time", isOn: $sharesLocalTime)
                    }
                    if model.canSetArchivePolicy {
                        NavigationLink("Message archive") { ArchiveSettingsView(model: model) }
                    }
                } header: {
                    Text("Privacy")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("New chats are end-to-end encrypted with OMEMO when your contact supports it.")
                        if !model.supportsEncryption {
                            Text("OMEMO couldn't be set up on this device, so messages are protected only by the connection to your server.")
                        }
                        Text("Read receipts and typing notifications are only sent to contacts you share presence with.")
                        if !model.isDemo {
                            Text("Sharing your local time lets contacts see what time it is for you.")
                        }
                    }
                }

                Section {
                    NavigationLink("Reaction emojis") { ReactionEmojisView() }
                    Toggle("Link previews", isOn: $showsLinkPreviews)
                } header: {
                    Text("Chats")
                } footer: {
                    Text("A preview shows the title and picture of a linked page. To make one, this device contacts the site the link points to, which can see your address and the time. Previews load by themselves only in chats with your contacts and in groups; elsewhere you tap to load them.")
                }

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
                } header: {
                    Text("Notifications")
                }

                Section {
                    NavigationLink {
                        SupportView()
                    } label: {
                        HStack {
                            Label {
                                Text("Support Mintzo")
                            } icon: {
                                Image(systemName: "heart.fill").foregroundStyle(.pink)
                            }
                            Spacer()
                            DonationBadge(summary: donations.summary)
                        }
                    }
                }

                Section {
                    LabeledContent("Version", value: appVersion)
                    NavigationLink("Diagnostics") { DiagnosticsView(session: model.session, previews: model.linkPreviews) }
                    NavigationLink("Open-source licenses") { LicensesView() }
                } header: {
                    Text("About")
                }
            }
            .navigationTitle("Settings")
            .onChange(of: sendsReadMarkers) { model.applyPrivacy() }
            .onChange(of: sendsTypingState) { model.applyPrivacy() }
            .onChange(of: sharesLocalTime) { model.applyTimeSharing() }
            .onChange(of: usesPush) { model.pushSwitchChanged() }
            .onChange(of: showsLinkPreviews) { if !showsLinkPreviews { Task { await model.linkPreviews.clear() } } }
            .task(id: scenePhase) {
                let settings = await UNUserNotificationCenter.current().notificationSettings()
                alertsDenied = settings.authorizationStatus == .denied
                refreshDenied = UIApplication.shared.backgroundRefreshStatus == .denied
            }
            .confirmationDialog("Sign out of \(model.myJid)?", isPresented: $confirmsSignOut, titleVisibility: .visible) {
                Button("Sign out", role: .destructive) { Task { await launch.signOut() } }
            } message: {
                Text("Chats and contacts stored on this device will be removed. Your server keeps your account.")
            }
        }
    }
}
