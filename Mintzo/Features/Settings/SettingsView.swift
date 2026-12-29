import MintzoCore
import SwiftUI

/// The root of the settings: the account at the top and one row for each group of settings.
struct SettingsView: View {
    let model: AppModel
    let launch: AppLaunch
    private let donations = DonationStore.shared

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

    /// Sample data is announced on this screen, except when a screenshot is being taken: there it looks like a real account.
    private var isSample: Bool { model.isDemo && !ScreenshotMode.isActive }

    @ViewBuilder
    private var profileRow: some View {
        if isSample {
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

                    if isSample {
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
                    }
                } footer: {
                    if isSample {
                        Text("You are viewing sample data. Sign in to use your own XMPP account.")
                    }
                }

                Section {
                    if !isSample {
                        NavigationLink { SettingsAccountView(model: model, launch: launch) } label: {
                            category("Account", systemImage: "person.crop.circle", tint: .blue)
                        }
                    }
                    NavigationLink { SettingsPrivacyView(model: model) } label: {
                        category("Privacy", systemImage: "hand.raised.fill", tint: .indigo)
                    }
                    NavigationLink { SettingsChatsView(model: model) } label: {
                        category("Chats", systemImage: "bubble.left.and.bubble.right.fill", tint: .green)
                    }
                    NavigationLink { SettingsNotificationsView(model: model) } label: {
                        category("Notifications", systemImage: "bell.badge.fill", tint: .red)
                    }
                    if !isSample {
                        NavigationLink { SettingsStorageView(model: model) } label: {
                            category("Storage", systemImage: "internaldrive.fill", tint: .orange)
                        }
                    }
                }

                Section {
                    NavigationLink {
                        SupportView()
                    } label: {
                        HStack {
                            category("Support Mintzo", systemImage: "heart.fill", tint: .pink)
                            Spacer()
                            DonationBadge(summary: donations.summary)
                        }
                    }
                    NavigationLink { SettingsAboutView(model: model) } label: {
                        category("About", systemImage: "info.circle.fill", tint: .gray)
                    }
                }
            }
            .navigationTitle("Settings")
            .mintzoTabBar(model: model)
        }
    }

    /// A row of the list of settings: a tinted icon and a name.
    private func category(_ title: LocalizedStringKey, systemImage: String, tint: Color) -> some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: systemImage)
                .font(.footnote)
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(tint, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
    }
}
