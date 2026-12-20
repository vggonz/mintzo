import MintzoCore
import SwiftUI

/// What is known about a contact: availability and status, the time on their device when they share it, and the
/// details of their vCard.
struct ContactProfileView: View {
    let model: AppModel
    let jid: String
    @State private var card: ContactCard?
    @State private var cardFailure: String?
    @State private var time: EntityTime?
    @State private var isLoading = false
    @State private var showsRename = false

    private var title: String { model.displayName(for: jid) }
    private var presence: ContactPresence? { model.presence(of: jid) }
    private var canRename: Bool { !model.isDemo && model.isRosterContact(jid) }

    var body: some View {
        List {
            Section {
                VStack(spacing: 10) {
                    AvatarView(
                        name: title, seed: jid, size: 96, isOnline: presence != nil, availability: presence?.availability)
                    Text(verbatim: title).font(.title2.weight(.semibold))
                    Text(verbatim: jid).font(.subheadline).foregroundStyle(.secondary)
                    availabilityLine
                    if canRename {
                        Button { showsRename = true } label: { Label("Rename", systemImage: "pencil") }
                            .buttonStyle(.bordered)
                            .padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowBackground(Color.clear)
            }

            if let time {
                Section {
                    LabeledContent("Local time") {
                        TimelineView(.everyMinute) { context in
                            Text(verbatim: time.localTimeText(at: context.date))
                        }
                    }
                    LabeledContent("Time zone", value: "UTC" + EntityTime.offsetText(time.offset))
                }
            }

            if let card, !card.isEmpty {
                details(of: card)
            } else if isLoading {
                Section { ProgressView().frame(maxWidth: .infinity) }
            } else if card != nil {
                Section {
                    Text("This contact hasn't shared any details.").foregroundStyle(.secondary)
                }
            } else if let cardFailure {
                Section {
                    Text(verbatim: cardFailure).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Contact info")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: presence != nil) { await load() }
        .sheet(isPresented: $showsRename) {
            RenameContactSheet(model: model, jid: jid)
        }
    }

    @ViewBuilder
    private var availabilityLine: some View {
        if let presence {
            VStack(spacing: 2) {
                HStack(spacing: 6) {
                    Circle().fill(presence.availability.color).frame(width: 9, height: 9)
                    Text(verbatim: presence.status ?? presence.availability.localizedText)
                        .font(.subheadline)
                        .multilineTextAlignment(.center)
                }
                if presence.idleSince != nil {
                    TimelineView(.everyMinute) { context in
                        if let seen = presence.lastSeenText(now: context.date) {
                            Text(verbatim: seen).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } else if !model.isDemo {
            Text("Offline").font(.subheadline).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func details(of card: ContactCard) -> some View {
        Section {
            row("Full name", card.fullName)
            row("Nickname", card.nickname)
            row("Birthday", card.birthday)
        }
        Section {
            if !card.email.isEmpty {
                LabeledContent("Email") {
                    if let url = URL(string: "mailto:\(card.email)") {
                        Link(card.email, destination: url)
                    } else {
                        Text(verbatim: card.email)
                    }
                }
            }
            if !card.phone.isEmpty {
                LabeledContent("Phone") {
                    if let url = URL(string: "tel:\(card.phone.filter { $0.isNumber || $0 == "+" })") {
                        Link(card.phone, destination: url)
                    } else {
                        Text(verbatim: card.phone)
                    }
                }
            }
            if !card.website.isEmpty {
                LabeledContent("Website") {
                    if let url = card.websiteURL {
                        Link(card.website, destination: url)
                    } else {
                        Text(verbatim: card.website)
                    }
                }
            }
        }
        Section {
            row("Organization", card.organization)
            row("Job title", card.title)
        }
        if !card.note.isEmpty {
            Section {
                Text(verbatim: card.note).textSelection(.enabled)
            } header: {
                Text("About")
            }
        }
    }

    @ViewBuilder
    private func row(_ label: LocalizedStringKey, _ value: String) -> some View {
        if !value.isEmpty {
            LabeledContent(label) { Text(verbatim: value).textSelection(.enabled) }
        }
    }

    private func load() async {
        if model.supportsProfiles, card == nil {
            isLoading = true
            cardFailure = nil
            do {
                card = try await model.card(of: jid)
            } catch {
                cardFailure = accountErrorText(error)
            }
            isLoading = false
        }
        // Only a device that is online can say what time it is there.
        time = presence == nil ? nil : await model.time(of: jid)
    }
}
