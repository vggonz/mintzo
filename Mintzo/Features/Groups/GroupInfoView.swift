import MintzoCore
import MintzoXMPP
import SwiftUI

/// Everything about one group: its subject, who is in it, inviting people, and leaving.
struct GroupInfoView: View {
    let model: AppModel
    let conversation: Conversation
    /// Called after the user left the group, so the chat screen can close.
    let onLeft: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var showsSubjectEditor = false
    @State private var subjectDraft = ""
    @State private var showsInvite = false
    @State private var showsJoinSettings = false
    @State private var confirmsLeaving = false
    @State private var confirmsDeleting = false
    @State private var pendingRemoval: OccupantRemoval?
    @State private var isWorking = false
    @State private var errorText: String?

    private struct OccupantRemoval: Identifiable {
        let occupant: RoomOccupant
        /// Whether the person is also kept out for good, rather than removed for now.
        let isBan: Bool
        var id: String { occupant.nickname + (isBan ? "-ban" : "") }
    }

    private var info: RoomInfo { model.roomInfo(for: conversation.jid) ?? RoomInfo() }
    private var isLive: Bool { model.rooms != nil }

    var body: some View {
        List {
            header
            if isLive { statusSection }
            if let subject = conversation.subject, !subject.isEmpty {
                Section("Subject") { LinkedText(text: subject) }
            }
            if isLive { actionsSection }
            notificationsSection
            if isLive {
                leaveSection
                membersSection
            }
            if let errorText {
                Section { Text(verbatim: errorText).foregroundStyle(.red) }
            }
        }
        .navigationTitle("Group info")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Group subject", isPresented: $showsSubjectEditor) {
            TextField("Subject", text: $subjectDraft)
            Button("Save") { saveSubject() }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Leave this group?", isPresented: $confirmsLeaving, titleVisibility: .visible) {
            Button("Leave group", role: .destructive, action: leave)
        } message: {
            Text("You will stop receiving its messages, and they are removed from this device.")
        }
        .confirmationDialog("Delete this group for everyone?", isPresented: $confirmsDeleting, titleVisibility: .visible) {
            Button("Delete group", role: .destructive, action: deleteGroup)
        } message: {
            Text("The group closes for all its members and nobody can join it again. This can't be undone.")
        }
        .confirmationDialog(
            Text(verbatim: removalTitle(pendingRemoval)),
            isPresented: .isPresent($pendingRemoval),
            titleVisibility: .visible, presenting: pendingRemoval
        ) { removal in
            Button(role: .destructive) {
                remove(removal)
            } label: {
                Text(verbatim: removalButton(removal))
            }
        } message: { removal in
            if removal.isBan {
                Text("They are removed from the group and can't come back until an owner or admin lifts the ban.")
            } else {
                Text("They are removed from the group now, but can join again.")
            }
        }
        .sheet(isPresented: $showsInvite) {
            InviteToGroupSheet(model: model, room: conversation.jid)
        }
        .sheet(isPresented: $showsJoinSettings) {
            JoinGroupSheet(
                model: model, initialAddress: conversation.jid, initialNickname: info.nickname,
                lockedAddress: true
            ) { _ in }
        }
    }

    private var header: some View {
        Section {
            VStack(spacing: 8) {
                AvatarView(name: conversation.displayTitle, seed: conversation.jid, size: 84)
                Text(verbatim: conversation.displayTitle).font(.title2.weight(.semibold))
                Text(verbatim: conversation.jid).font(.footnote).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .listRowBackground(Color.clear)
        }
    }

    @ViewBuilder
    private var statusSection: some View {
        Section {
            switch info.phase {
            case .joined:
                Label {
                    Text("You're in this group")
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
                if let nickname = info.nickname {
                    LabeledContent("Your nickname") { Text(verbatim: nickname) }
                }
            case .joining:
                Label {
                    Text("Joining…")
                } icon: {
                    ProgressView()
                }
            case .idle:
                Label {
                    Text("Not connected to the group")
                } icon: {
                    Image(systemName: "bolt.slash").foregroundStyle(.secondary)
                }
                Button("Join again") { rejoin() }.disabled(isWorking)
            case .failed(let failure):
                Label {
                    Text(verbatim: failure.localizedText)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                Button("Try again") { rejoin() }.disabled(isWorking)
                Button("Change nickname or password") { showsJoinSettings = true }
            }
        }
    }

    @ViewBuilder
    private var actionsSection: some View {
        if info.isJoined {
            Section {
                Button {
                    subjectDraft = conversation.subject ?? ""
                    showsSubjectEditor = true
                } label: {
                    Label("Change subject", systemImage: "text.bubble")
                }
                if info.canInvite {
                    Button { showsInvite = true } label: {
                        Label("Invite someone", systemImage: "person.badge.plus")
                    }
                }
                Button { showsJoinSettings = true } label: {
                    Label("Nickname and password", systemImage: "person.text.rectangle")
                }
                if info.canConfigure {
                    NavigationLink {
                        GroupSettingsView(model: model, room: conversation.jid)
                    } label: {
                        Label("Group settings", systemImage: "gearshape")
                    }
                }
                if info.canManageMembers {
                    NavigationLink {
                        GroupMembersView(model: model, room: conversation.jid)
                    } label: {
                        Label("Manage members", systemImage: "person.2.badge.gearshape")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var membersSection: some View {
        if !info.occupants.isEmpty {
            Section("In the group now (\(info.occupants.count))") {
                ForEach(info.occupants) { occupant in
                    HStack(spacing: 12) {
                        AvatarView(name: occupant.nickname, seed: occupant.realJid ?? occupant.nickname, size: 36)
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 4) {
                                Text(verbatim: occupant.nickname)
                                if occupant.nickname == info.nickname {
                                    Text("(you)").foregroundStyle(.secondary)
                                }
                            }
                            if let realJid = occupant.realJid {
                                Text(verbatim: realJid).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if let badge = occupant.affiliation.localizedText ?? occupant.role.localizedText {
                            Text(verbatim: badge)
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        if canRemove(occupant) {
                            Button { pendingRemoval = OccupantRemoval(occupant: occupant, isBan: false) } label: {
                                Label("Remove", systemImage: "person.badge.minus")
                            }
                            .tint(.orange)
                        }
                        if canBan(occupant) {
                            Button { pendingRemoval = OccupantRemoval(occupant: occupant, isBan: true) } label: {
                                Label("Ban", systemImage: "hand.raised")
                            }
                            .tint(.red)
                        }
                    }
                }
            }
        }
    }

    private var notificationsSection: some View {
        Section {
            Menu {
                MuteChoices(isMuted: conversation.isMuted()) { duration in
                    guard let id = conversation.id else { return }
                    Task { await model.setMuted(duration, conversationId: id) }
                }
            } label: {
                HStack {
                    Label("Mute", systemImage: conversation.isMuted() ? "bell.slash.fill" : "bell.slash")
                        .foregroundStyle(.primary)
                    Spacer()
                    (conversation.muteStatus ?? Text("Notifications on"))
                        .foregroundStyle(.secondary)
                }
            }
            NavigationLink {
                ChatNotificationsView(model: model, conversation: conversation)
            } label: {
                Label("Notifications", systemImage: "bell.badge")
            }
            NavigationLink {
                ChatSavedMediaView(model: model, conversation: conversation)
            } label: {
                Label("Save to Photos", systemImage: "square.and.arrow.down")
            }
        }
    }

    private var leaveSection: some View {
        Section {
            Button(role: .destructive) { confirmsLeaving = true } label: {
                Label("Leave group", systemImage: "rectangle.portrait.and.arrow.right")
            }
            .disabled(isWorking)
            if info.canConfigure {
                Button(role: .destructive) { confirmsDeleting = true } label: {
                    Label("Delete group for everyone", systemImage: "trash")
                }
                .disabled(isWorking)
            }
        }
    }

    private func canRemove(_ occupant: RoomOccupant) -> Bool {
        info.canRemoveOccupants && occupant.nickname != info.nickname && info.rank.mayRemove(occupant.affiliation.rank)
    }

    /// Banning needs the person's address, which only some rooms show.
    private func canBan(_ occupant: RoomOccupant) -> Bool {
        occupant.realJid != nil && occupant.nickname != info.nickname && info.canManageMembers
            && info.rank.mayChange(occupant.affiliation.rank)
    }

    private func removalTitle(_ removal: OccupantRemoval?) -> String {
        removal?.isBan == true ? String(localized: "Ban this person?") : String(localized: "Remove this person?")
    }

    private func removalButton(_ removal: OccupantRemoval) -> String {
        removal.isBan
            ? String(localized: "Ban \(removal.occupant.nickname)")
            : String(localized: "Remove \(removal.occupant.nickname)")
    }

    private func remove(_ removal: OccupantRemoval) {
        guard let rooms = model.rooms else { return }
        let jid = conversation.jid
        isWorking = true
        errorText = nil
        Task {
            defer { isWorking = false }
            do {
                if removal.isBan, let address = removal.occupant.realJid {
                    try await rooms.setAffiliation(.outcast, of: address, in: jid)
                } else {
                    try await rooms.remove(nickname: removal.occupant.nickname, from: jid)
                }
            } catch {
                errorText = groupErrorText(error)
            }
        }
    }

    private func deleteGroup() {
        guard let rooms = model.rooms else { return }
        let jid = conversation.jid
        isWorking = true
        errorText = nil
        Task {
            defer { isWorking = false }
            do {
                try await rooms.destroy(room: jid)
                ConversationDonor.forget(jid: jid)
                dismiss()
                onLeft()
            } catch {
                errorText = groupErrorText(error)
            }
        }
    }

    private func saveSubject() {
        guard let rooms = model.rooms else { return }
        let jid = conversation.jid
        let text = subjectDraft
        errorText = nil
        Task {
            do {
                try await rooms.setSubject(text, in: jid)
            } catch {
                errorText = groupErrorText(error)
            }
        }
    }

    private func rejoin() {
        guard let rooms = model.rooms else { return }
        let jid = conversation.jid
        isWorking = true
        errorText = nil
        Task {
            defer { isWorking = false }
            do {
                try await rooms.rejoin(room: jid)
            } catch {
                errorText = groupErrorText(error)
            }
        }
    }

    private func leave() {
        guard let rooms = model.rooms else { return }
        let jid = conversation.jid
        isWorking = true
        errorText = nil
        Task {
            defer { isWorking = false }
            do {
                try await rooms.leave(room: jid)
                ConversationDonor.forget(jid: jid)
                dismiss()
                onLeft()
            } catch {
                errorText = groupErrorText(error)
            }
        }
    }
}

/// Invites contacts, or anyone by address, to a group the user is in.
struct InviteToGroupSheet: View {
    let model: AppModel
    let room: String

    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<String> = []
    @State private var address = ""
    @State private var isSending = false
    @State private var errorText: String?

    private var targets: [String] {
        var list = model.contacts.map(\.jid).filter(selected.contains)
        let extra = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if !extra.isEmpty { list.append(extra) }
        return list
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("user@example.org", text: $address)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.emailAddress)
                } header: {
                    Text("Address")
                } footer: {
                    if let errorText {
                        Text(verbatim: errorText).foregroundStyle(.red)
                    }
                }

                if !model.contacts.isEmpty {
                    Section("Contacts") {
                        ForEach(model.contacts) { contact in
                            Button {
                                if selected.contains(contact.jid) { selected.remove(contact.jid) } else { selected.insert(contact.jid) }
                            } label: {
                                HStack(spacing: 12) {
                                    AvatarView(name: contact.displayName, seed: contact.jid, size: 36)
                                    Text(verbatim: contact.displayName).foregroundStyle(.primary)
                                    Spacer()
                                    Image(systemName: selected.contains(contact.jid) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selected.contains(contact.jid) ? Color.accentColor : Color.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Invite")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSending {
                        ProgressView()
                    } else {
                        Button("Send", action: send).disabled(targets.isEmpty)
                    }
                }
            }
        }
        .interactiveDismissDisabled(isSending)
    }

    private func send() {
        guard let rooms = model.rooms else { return }
        let people = targets
        isSending = true
        errorText = nil
        Task {
            defer { isSending = false }
            var firstError: Error?
            for person in people {
                do {
                    try await rooms.invite(person, to: room, reason: nil)
                } catch {
                    firstError = firstError ?? error
                }
            }
            if let firstError {
                errorText = groupErrorText(firstError)
            } else {
                dismiss()
            }
        }
    }
}
