import Foundation
import Martin
import MintzoCore

/// One page of the public rooms of a group chat service.
public struct PublicRoomPage: Sendable, Equatable {
    public var rooms: [PublicRoom]
    /// Pass it as `after` to get the next page; `nil` when the listing is complete.
    public var next: String?
    /// When the address is not a group chat service but a server that has some, the services it has.
    public var services: [MUCService] = []
}

extension RoomService {
    private static let infoNamespace = DiscoveryModule.INFO_XMLNS
    /// A server may have many components; only this many are asked whether they host rooms.
    private static let servicesToProbe = 12

    /// The public rooms of a group chat service (service discovery items, paged with XEP-0059). Given a server that
    /// has no rooms of its own, the page lists the group chat services it has instead.
    public func publicRooms(of service: String, after marker: String? = nil, loaded: Int = 0) async throws -> PublicRoomPage {
        guard isConnected else { throw RoomError.offline }
        guard let domain = RoomBrowse.serviceAddress(from: service) else { throw RoomError.invalidAddress }
        let query = Element(name: "query", xmlns: DiscoveryModule.ITEMS_XMLNS)
        let set = Element(name: "set", xmlns: RSM.XMLNS)
        set.addChild(Element(name: "max", cdata: String(RoomBrowse.pageSize)))
        if let marker { set.addChild(Element(name: "after", cdata: marker)) }
        query.addChild(set)
        let iq = Iq()
        iq.type = .get
        iq.to = Martin.JID(domain)
        iq.addChild(query)

        let response: Iq
        do {
            response = try await client.module(.disco).write(iq: iq, timeout: 20)
        } catch {
            throw Self.browseError(error)
        }
        guard let answer = response.findChild(name: "query", xmlns: DiscoveryModule.ITEMS_XMLNS) else {
            return PublicRoomPage(rooms: [], next: nil)
        }
        let items = answer.getChildren(name: "item").filter { $0.getAttribute("node") == nil }
        var rooms: [PublicRoom] = []
        var components: [Martin.JID] = []
        var seenComponents: Set<String> = []
        for item in items {
            guard let address = item.getAttribute("jid"), let jid = MintzoCore.JID(address), jid.resource == nil else { continue }
            if jid.local != nil {
                rooms.append(PublicRoom(jid: jid.bareString, listedName: item.getAttribute("name")))
            } else if seenComponents.insert(jid.bareString).inserted {
                components.append(Martin.JID(jid.bareString))
            }
        }
        // A server's own address lists its components, not rooms: look for the ones that host rooms.
        if rooms.isEmpty, marker == nil, !components.isEmpty {
            return PublicRoomPage(rooms: [], next: nil, services: await roomServices(among: components))
        }
        let paging = answer.findChild(name: "set", xmlns: RSM.XMLNS)
        let next = RoomBrowse.nextPageMarker(
            requested: RoomBrowse.pageSize, received: items.count, last: paging?.findChild(name: "last")?.value,
            previous: marker, total: paging?.findChild(name: "count")?.value.flatMap { Int($0) },
            loaded: loaded + rooms.count)
        return PublicRoomPage(rooms: rooms, next: next)
    }

    /// What a room says about itself, or `nil` when it does not answer.
    public func publicRoomDetails(of room: String) async -> PublicRoomDetails? {
        guard isConnected else { return nil }
        let iq = Iq()
        iq.type = .get
        iq.to = Martin.JID(room)
        iq.addChild(Element(name: "query", xmlns: Self.infoNamespace))
        guard let response = try? await client.module(.disco).write(iq: iq, timeout: 10),
            let query = response.findChild(name: "query", xmlns: Self.infoNamespace)
        else { return nil }
        return Self.roomDetails(in: query)
    }

    nonisolated static func roomDetails(in query: Element) -> PublicRoomDetails {
        let features = query.getChildren(name: "feature").compactMap { $0.getAttribute("var") }
        var fields: [String: [String]] = [:]
        let forms = query.getChildren(name: "x", xmlns: "jabber:x:data")
        // The room's own information form, not another one a server may add.
        let form = forms.first { form in
            form.getChildren(name: "field").contains {
                $0.getAttribute("var") == "FORM_TYPE" && $0.findChild(name: "value")?.value?.hasSuffix("muc#roominfo") == true
            }
        } ?? forms.first
        for field in form?.getChildren(name: "field") ?? [] {
            guard let name = field.getAttribute("var") else { continue }
            fields[name] = field.getChildren(name: "value").compactMap(\.value)
        }
        return PublicRoomDetails.parse(features: features, fields: fields)
    }

    private func roomServices(among components: [Martin.JID]) async -> [MUCService] {
        let disco = client.module(.disco)
        let candidates = Array(components.prefix(Self.servicesToProbe))
        let found = await withTaskGroup(of: (Int, MUCService?).self) { group -> [(Int, MUCService)] in
            for (index, jid) in candidates.enumerated() {
                group.addTask {
                    guard let info = try? await Self.discover(disco, room: jid, timeout: 8),
                        info.identities.contains(where: { $0.category == "conference" })
                    else { return (index, nil) }
                    let name = info.identities.first { $0.category == "conference" }?.name
                    return (index, MUCService(jid: jid.bareJid.description, name: name))
                }
            }
            var result: [(Int, MUCService)] = []
            for await (index, service) in group { if let service { result.append((index, service)) } }
            return result
        }
        return found.sorted { $0.0 < $1.0 }.map(\.1)
    }

    nonisolated static func browseError(_ error: Error) -> Error {
        if error is RoomError || error is CancellationError { return error }
        guard let error = error as? XMPPError else { return RoomError.failed(error.localizedDescription) }
        switch error.errorCondition {
        case .item_not_found, .remote_server_not_found, .remote_server_timeout: return RoomError.serviceNotFound
        case .forbidden, .not_allowed, .not_authorized, .service_unavailable, .feature_not_implemented,
            .registration_required:
            return RoomError.listingNotAvailable
        default: return RoomError.failed(error.message ?? error.localizedDescription)
        }
    }
}
