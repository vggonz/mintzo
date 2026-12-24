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
