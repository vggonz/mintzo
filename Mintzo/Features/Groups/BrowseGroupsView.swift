import MintzoCore
import MintzoXMPP
import SwiftUI

/// Lists the public groups of a group chat service so the user can pick one to join.
struct BrowseGroupsView: View {
    let model: AppModel
    let onPick: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var browser: GroupBrowser
    @State private var input: String
    @State private var query = ""
    @FocusState private var inputFocused: Bool

    init(model: AppModel, initialService: String = "", onPick: @escaping (String) -> Void) {
        self.model = model
        self.onPick = onPick
        _browser = State(initialValue: GroupBrowser(model: model))
        _input = State(initialValue: initialService)
    }

    private var canList: Bool {
        !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        List {
            serviceSection
            if browser.services.count > 1 { servicesSection }
            statusSection
            roomsSections
        }
        .navigationTitle("Browse channels and groups")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { browser.cancel() }
    }

    private var serviceSection: some View {
        Section {
            TextField("conference.example.org", text: $input)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .submitLabel(.go)
                .focused($inputFocused)
                .onSubmit(listGroups)
            Button("List groups", action: listGroups)
                .disabled(!canList)
            Button("Use my server's groups") {
                inputFocused = false
                Task {
                    if let address = await browser.browseOwnServer() { input = address }
                }
            }
        } header: {
            Text("Group service")
        } footer: {
            Text("Enter the address of a group chat service, such as conference.example.org, or of a server that has one.")
        }
    }

    private var servicesSection: some View {
        Section {
            ForEach(browser.services, id: \.jid) { service in
                Button {
                    input = service.jid
                    browser.browse(service.jid)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        if let name = service.name, !name.isEmpty {
                            Text(verbatim: name).foregroundStyle(Color(uiColor: .label))
                        }
                        Text(verbatim: service.jid).font(.caption).foregroundStyle(Color(uiColor: .secondaryLabel))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        } header: {
            Text("Choose a service")
        } footer: {
            Text("This server has more than one group service.")
        }
    }

    @ViewBuilder private var statusSection: some View {
        if browser.isLoading || browser.errorText != nil || browser.isTruncated
            || (browser.hasLoaded && browser.rooms.isEmpty && browser.services.isEmpty)
        {
            Section {
                if browser.isLoading {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Loading groups…").foregroundStyle(.secondary)
                    }
                }
                if let errorText = browser.errorText {
                    Text(verbatim: errorText).foregroundStyle(.red)
                } else if browser.hasLoaded, browser.rooms.isEmpty, browser.services.isEmpty {
                    Text("No public groups found").foregroundStyle(.secondary)
                }
                if browser.isTruncated {
                    Text("Only the first groups are listed. If you know the address of the one you want, enter it to join directly.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private var roomsSections: some View {
        if !browser.rooms.isEmpty {
            let shown = browser.shown(query: query)
            Section {
                TextField("Filter by name or topic", text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                if shown.isEmpty {
                    Text("No groups match your filter").foregroundStyle(.secondary)
                }
            }
            Section {
                ForEach(shown) { room in row(room) }
            } header: {
                Text(verbatim: browser.service).textCase(nil)
            }
        }
    }

    private func row(_ room: PublicRoom) -> some View {
        Button {
            onPick(room.jid)
            dismiss()
        } label: {
            HStack(alignment: .top, spacing: 12) {
                AvatarView(name: room.title, seed: room.jid, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: room.title).font(.headline).foregroundStyle(Color(uiColor: .label)).lineLimit(1)
                        Spacer(minLength: 8)
                        if let occupants = room.occupants {
                            Label {
                                Text(verbatim: "\(occupants)")
                            } icon: {
                                Image(systemName: "person.2")
                            }
                            .font(.caption)
                            .foregroundStyle(Color(uiColor: .secondaryLabel))
                            .accessibilityLabel(Text("\(occupants) in the group"))
                        }
                    }
                    Text(verbatim: room.jid).font(.caption).foregroundStyle(Color(uiColor: .secondaryLabel)).lineLimit(1)
                    if let about = room.details?.description ?? room.details?.subject {
                        Text(verbatim: about).font(.footnote).foregroundStyle(Color(uiColor: .secondaryLabel)).lineLimit(2)
                    }
                    badges(of: room)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        // The default style tints the label with the accent color, which the secondary text styles then inherit:
        // dim blue on a dark background. Plain keeps the system label colors.
        .buttonStyle(.plain)
        .onAppear { browser.rowAppeared(room.jid) }
        .onDisappear { browser.rowDisappeared(room.jid) }
    }

    @ViewBuilder private func badges(of room: PublicRoom) -> some View {
        if let details = room.details,
            details.kind == .channel || details.isMembersOnly || details.isPasswordProtected
        {
            HStack(spacing: 6) {
                if details.kind == .channel { badge(Text("Channel"), systemImage: "number") }
                if details.isMembersOnly { badge(Text("Members only"), systemImage: "person.badge.shield.checkmark") }
                if details.isPasswordProtected { badge(Text("Password"), systemImage: "key.fill") }
            }
            .padding(.top, 2)
        }
    }

    private func badge(_ text: Text, systemImage: String) -> some View {
        Label {
            text
        } icon: {
            Image(systemName: systemImage)
        }
        .font(.caption2)
        .foregroundStyle(Color(uiColor: .secondaryLabel))
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
    }

    private func listGroups() {
        guard canList else { return }
        inputFocused = false
        browser.browse(input)
    }
}
