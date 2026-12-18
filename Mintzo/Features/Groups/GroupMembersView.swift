import MintzoCore
import MintzoXMPP
import SwiftUI

/// The people a group remembers by address: its owners, admins, members and those it banned. Owners and admins can
/// add people, change what they may do and ban them (XEP-0045 §9).
struct GroupMembersView: View {
    let model: AppModel
    let room: String
    @State private var members: [RoomMember] = []
    @State private var isLoading = true
    @State private var hasLoaded = false
    @State private var isWorking = false
    @State private var failure: String?
    @State private var showsAdd = false

    private var info: RoomInfo { model.roomInfo(for: room) ?? RoomInfo() }

    var body: some View {
        List {
            ForEach(Self.order, id: \.self) { affiliation in
                let group = members.filter { $0.affiliation == affiliation }
                if !group.isEmpty {
                    Section {
                        ForEach(group) { member in row(member) }
                    } header: {
                        Text(verbatim: Self.title(for: affiliation))
                    }
                }
            }
            if let failure {
                Section { Text(verbatim: failure).foregroundStyle(.red) }
            }
        }
        .overlay {
            if isLoading && !hasLoaded {
                ProgressView()
            } else if hasLoaded && members.isEmpty && failure == nil {
                ContentUnavailableView("No members yet", systemImage: "person.2")
            }
        }
        .navigationTitle("Manage members")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { showsAdd = true } label: { Image(systemName: "person.badge.plus") }
                    .accessibilityLabel(Text("Add person"))
                    .disabled(!info.canManageMembers)
            }
        }
        .sheet(isPresented: $showsAdd) {
            AddMemberSheet(model: model, room: room, rank: info.rank) { await load() }
        }
        .refreshable { await load() }
        .task { await load() }
    }

    private static let order: [RoomAffiliation] = [.owner, .admin, .member, .outcast]

    private static func title(for affiliation: RoomAffiliation) -> String {
        switch affiliation {
        case .owner: String(localized: "Owners")
        case .admin: String(localized: "Admins")
        case .member: String(localized: "Members")
        case .outcast: String(localized: "Banned")
        case .none: ""
        }
    }

    private func row(_ member: RoomMember) -> some View {
        let isMe = member.jid == model.myJid
        let options = changes(for: member)
        return HStack(spacing: 12) {
            AvatarView(name: member.nickname ?? member.jid, seed: member.jid, size: 36)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(verbatim: member.nickname ?? member.jid)
                    if isMe { Text("(you)").foregroundStyle(.secondary) }
                }
                if member.nickname != nil {
                    Text(verbatim: member.jid).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if !isMe && !options.isEmpty {
                Menu {
                    ForEach(options, id: \.self) { option in
                        Button(role: option == .outcast ? .destructive : nil) {
                            Task { await change(member, to: option) }
                        } label: {
                            Label(Self.label(for: option, from: member.affiliation), systemImage: Self.symbol(for: option))
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .disabled(isWorking)
            }
        }
    }

    /// What the signed-in person may turn `member` into.
    private func changes(for member: RoomMember) -> [RoomAffiliation] {
        let rank = info.rank
        guard info.canManageMembers, rank.mayChange(member.affiliation.rank) else { return [] }
        return [RoomAffiliation.owner, .admin, .member, .none, .outcast].filter {
            $0 != member.affiliation && (rank == .owner || $0.rank < .admin)
        }
    }

    private static func label(for target: RoomAffiliation, from current: RoomAffiliation) -> String {
        switch target {
        case .owner: String(localized: "Make owner")
        case .admin: String(localized: "Make admin")
        case .member: String(localized: "Make member")
        case .none: current == .outcast ? String(localized: "Lift ban") : String(localized: "Remove privileges")
        case .outcast: String(localized: "Ban from the group")
        }
    }

    private static func symbol(for target: RoomAffiliation) -> String {
        switch target {
        case .owner: "crown"
        case .admin: "shield"
        case .member: "person"
        case .none: "person.badge.minus"
        case .outcast: "hand.raised"
        }
    }

    private func change(_ member: RoomMember, to affiliation: RoomAffiliation) async {
        guard let rooms = model.rooms else { return }
        isWorking = true
        failure = nil
        defer { isWorking = false }
        var problem: String?
        do {
            try await rooms.setAffiliation(affiliation, of: member.jid, in: room)
        } catch {
            problem = groupErrorText(error)
        }
        await load()
        if let problem { failure = problem }
    }

    private func load() async {
        guard let rooms = model.rooms else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            members = try await rooms.members(of: room)
            failure = nil
        } catch {
            failure = groupErrorText(error)
        }
        hasLoaded = true
    }
}

/// Adds somebody by address with the standing the user picks.
private struct AddMemberSheet: View {
    let model: AppModel
    let room: String
    let rank: RoomRank
    let onAdded: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var affiliation = RoomAffiliation.member
    @State private var isWorking = false
    @State private var failure: String?

    private var choices: [RoomAffiliation] {
        rank == .owner ? [.member, .admin, .owner, .outcast] : [.member, .outcast]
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
                    if let failure { Text(verbatim: failure).foregroundStyle(.red) }
                }

                Section {
                    Picker("Standing", selection: $affiliation) {
                        ForEach(choices, id: \.self) { Text(verbatim: name(of: $0)).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } footer: {
                    Text("Members can join a members-only group. Admins can also add and ban people; owners can change the group's settings too.")
                }
            }
            .navigationTitle("Add person")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isWorking {
                        ProgressView()
                    } else {
                        Button("Add") { Task { await add() } }
                            .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
        .interactiveDismissDisabled(isWorking)
    }

    private func name(of affiliation: RoomAffiliation) -> String {
        switch affiliation {
        case .member: String(localized: "Member")
        case .admin: String(localized: "Admin")
        case .owner: String(localized: "Owner")
        case .outcast: String(localized: "Banned")
        case .none: ""
        }
    }

    private func add() async {
        guard let rooms = model.rooms else { return }
        isWorking = true
        failure = nil
        defer { isWorking = false }
        do {
            try await rooms.setAffiliation(affiliation, of: address, in: room)
            await onAdded()
            dismiss()
        } catch {
            failure = groupErrorText(error)
        }
    }
}
