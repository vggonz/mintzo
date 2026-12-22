import MintzoCore
import MintzoXMPP
import SwiftUI

/// Browsing one group chat service: its public rooms, loaded page after page, and what each room says about itself.
@MainActor
@Observable
final class GroupBrowser {
    private let model: AppModel
    /// The service being listed.
    private(set) var service = ""
    private(set) var rooms: [PublicRoom] = []
    /// When the address was a server rather than a service, the group services it has.
    private(set) var services: [MUCService] = []
    private(set) var details: [String: PublicRoomDetails] = [:]
    private(set) var isLoading = false
    private(set) var hasLoaded = false
    private(set) var errorText: String?

    private var generation = 0
    private var loadTask: Task<Void, Never>?
    /// Servers already resolved to their group service in this listing, so two that point at each other cannot loop.
    private var followed: Set<String> = []
    private var queue: [String] = []
    private var asked: Set<String> = []
    private var inFlight = 0
    private static let parallelDetails = 4

    init(model: AppModel) {
        self.model = model
    }

    var isTruncated: Bool { rooms.count >= RoomBrowse.maxRooms }

    /// The listed rooms that match what was typed, with what each one said about itself.
    func shown(query: String) -> [PublicRoom] {
        rooms.compactMap { listed in
            var room = listed
            room.details = details[listed.jid]
            return RoomBrowse.matches(room, query: query) ? room : nil
        }
    }

    func browse(_ input: String) {
        followed = []
        start(input)
    }

    private func start(_ input: String) {
        cancel()
        let current = generation
        rooms = []
        services = []
        errorText = nil
        hasLoaded = false
        guard let domain = RoomBrowse.serviceAddress(from: input) else {
            errorText = groupErrorText(RoomError.invalidAddress)
            return
        }
        service = domain
        isLoading = true
        loadTask = Task { await load(domain, generation: current) }
    }

    /// Lists the group service of the user's own server, and returns its address.
    func browseOwnServer() async -> String? {
        guard let rooms = model.rooms else {
            errorText = groupErrorText(RoomError.offline)
            return nil
        }
        errorText = nil
        isLoading = true
        do {
            let address = try await rooms.findService().jid
            browse(address)
            return address
        } catch is CancellationError {
            isLoading = false
            return nil
        } catch {
            isLoading = false
            errorText = groupErrorText(error)
            return nil
        }
    }

    /// Stops loading; what was loaded stays.
    func cancel() {
        generation += 1
        loadTask?.cancel()
        loadTask = nil
        isLoading = false
        queue.removeAll()
    }

    private func load(_ domain: String, generation: Int) async {
        var marker: String?
        var usedMarkers: Set<String> = []
        var stagnantPages = 0
        repeat {
            guard let rooms = model.rooms else { return finish(RoomError.offline, generation) }
            do {
                let page = try await rooms.publicRooms(of: domain, after: marker, loaded: self.rooms.count)
                guard generation == self.generation else { return }
                if !page.services.isEmpty {
                    followed.insert(domain)
                    if page.services.count == 1, let only = page.services.first, !followed.contains(only.jid) {
                        start(only.jid)
                    } else {
                        services = page.services.count > 1 ? page.services : []
                        isLoading = false
                        hasLoaded = true
                    }
                    return
                }
                let before = self.rooms.count
                self.rooms = RoomBrowse.sorted(RoomBrowse.merged(self.rooms, with: page.rooms))
                // A server that keeps returning rooms already listed, or a marker already used, would never finish.
                stagnantPages = self.rooms.count == before ? stagnantPages + 1 : 0
                marker = page.next
                if stagnantPages >= 2 || marker.map({ !usedMarkers.insert($0).inserted }) == true { marker = nil }
            } catch is CancellationError {
                return
            } catch {
                return finish(error, generation)
            }
        } while marker != nil
        guard generation == self.generation else { return }
        isLoading = false
        hasLoaded = true
    }

    private func finish(_ error: Error, _ generation: Int) {
        guard generation == self.generation else { return }
        errorText = groupErrorText(error)
        isLoading = false
        hasLoaded = true
    }

    // MARK: What each room says about itself

    /// Rooms on screen are asked about themselves a few at a time, the ones the user is looking at first.
    func rowAppeared(_ jid: String) {
        guard details[jid] == nil, !asked.contains(jid), !queue.contains(jid) else { return }
        queue.append(jid)
        pump()
    }

    func rowDisappeared(_ jid: String) {
        queue.removeAll { $0 == jid }
    }

    private func pump() {
        while inFlight < Self.parallelDetails, let jid = queue.popLast() {
            guard let rooms = model.rooms else {
                queue.removeAll()
                return
            }
            asked.insert(jid)
            inFlight += 1
            Task {
                let info = await rooms.publicRoomDetails(of: jid)
                inFlight -= 1
                if let info { details[jid] = info }
                pump()
            }
        }
    }
}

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
