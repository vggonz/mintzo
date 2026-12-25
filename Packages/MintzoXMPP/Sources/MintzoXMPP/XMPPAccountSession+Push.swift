import Foundation
import Martin
import MintzoCore

/// Push notifications (XEP-0357): while the app is not connected, the server tells a push app server about new
/// messages and that one wakes the phone through APNs.
///
/// The server keeps a registration until it is told otherwise, so two things are tracked: what the server confirmed
/// during this stream (`pushRegistered`, forgotten when a new stream begins so that `<enable/>` is sent again) and what
/// it is believed to hold at all (`heldPush`, kept across launches so that a registration is removed even when the
/// switch is turned off, or the token changes, while no stream was up).
extension XMPPAccountSession {
    /// Tells the session what the server should have registered; `nil` removes the registration. `mutedJids` are the
    /// groups it should not push for, if it can filter (see `PushFilter`).
    /// Safe to call at any time: the server is contacted as soon as the connection and its features allow.
    public func configurePush(_ registration: PushRegistration?, mutedJids: [String] = []) {
        guard registration != pushWanted || mutedJids != pushMutedWanted else { return }
        pushWanted = registration
        pushMutedWanted = mutedJids
        pushFailure = nil
        syncPush()
    }

    /// Removes the registration before the account is signed out, so the server stops waking this phone.
    /// Gives up after a few seconds; nothing can be removed while the stream is down.
    public func removePushRegistration() async {
        pushWanted = nil
        pushFailure = nil
        guard status == .connected, let held = heldPush else {
            refreshPushStatus()
            return
        }
        pushRegistered = nil
        pushGeneration += 1
        pushBusy = false
        refreshPushStatus()
        let answered = await Self.sendDisable(client: client, registration: held, timeout: 4)
        if answered, heldPush == held { heldPush = nil }
        record(answered ? "Push notifications removed from \(held.serviceJid)" : "Push removal was not confirmed")
    }

    func syncPush() {
        let action = PushSync.next(
            wanted: pushWanted, registered: pushRegistered, known: heldPush, connected: status == .connected,
            serverKnown: !capabilities.features.isEmpty, serverSupportsPush: capabilities.supportsPush,
            refused: pushFailure != nil, mutedWanted: pushMutedWanted, mutedRegistered: pushMutedRegistered,
            serverFiltersMuted: capabilities.supportsMutedPushFilter)
        refreshPushStatus()
        guard !pushBusy else { return }
        switch action {
        case .none:
            return
        case .enable(let registration, let replacing):
            pushBusy = true
            let generation = pushGeneration
            let muted = capabilities.supportsMutedPushFilter ? pushMutedWanted : []
            Task { [weak self] in
                await self?.enablePush(registration, replacing: replacing, muted: muted, generation: generation)
            }
        case .disable(let registration):
            pushBusy = true
            let generation = pushGeneration
            Task { [weak self] in await self?.disablePush(registration, generation: generation) }
        }
    }

    func refreshPushStatus() {
        let current = PushSync.status(
            wanted: pushWanted, registered: pushRegistered, connected: status == .connected,
            serverKnown: !capabilities.features.isEmpty, serverSupportsPush: capabilities.supportsPush,
            failure: pushFailure)
        if current != pushStatus { pushStatus = current }
    }

    /// A stream began: what the previous one confirmed no longer counts, and a refusal is tried again.
    func pushStreamStarted(resumed: Bool) {
        pushGeneration += 1
        pushBusy = false
        pushFailure = nil
        if !resumed { pushRegistered = nil }
        syncPush()
    }

    /// The stream ended: requests still in flight will not be answered.
    func pushStreamEnded() {
        pushGeneration += 1
        pushBusy = false
        refreshPushStatus()
    }

    // MARK: Requests

    private func enablePush(
        _ registration: PushRegistration, replacing old: PushRegistration?, muted: [String], generation: Int
    ) async {
        let module = client.module(.push)
        if let old {
            do {
                _ = try await module.disable(serviceJid: Martin.JID(old.serviceJid), node: old.token)
            } catch where Self.isLost(error) {
                requestLost(generation: generation, what: "Removing the earlier push registration")
                return
            } catch {
                // An error reply means the server no longer has it.
            }
            if heldPush == old { heldPush = nil }
            if generation == pushGeneration, pushRegistered == old { pushRegistered = nil }
        }
        do {
            // Registering again with the same service and node replaces the earlier registration, filter included.
            let filter = TigasePushNotificationsModule.Muted(jids: muted.map { BareJID($0) })
            _ = try await module.enable(
                serviceJid: Martin.JID(registration.serviceJid), node: registration.token, extensions: [filter])
        } catch where Self.isLost(error) {
            requestLost(generation: generation, what: "Push registration")
            return
        } catch {
            guard generation == pushGeneration else { return }
            pushFailure = Self.pushFailureText(error)
            pushBusy = false
            record("Push registration with \(registration.serviceJid) failed: \(Self.pushFailureText(error))")
            syncPush()
            return
        }
        // The server holds it now, even if the stream that asked has gone.
        heldPush = registration
        guard generation == pushGeneration else { return }
        pushRegistered = registration
        pushMutedRegistered = muted
        pushFailure = nil
        pushBusy = false
        record(
            "Push notifications registered with \(registration.serviceJid)"
                + (muted.isEmpty ? "" : "; the server leaves out \(muted.count) muted group(s)"))
        syncPush()
    }

    private func disablePush(_ registration: PushRegistration, generation: Int) async {
        let module = client.module(.push)
        do {
            _ = try await module.disable(serviceJid: Martin.JID(registration.serviceJid), node: registration.token)
            record("Push notifications removed from \(registration.serviceJid)")
        } catch where Self.isLost(error) {
            requestLost(generation: generation, what: "Push removal")
            return
        } catch {
            // An error reply means the server does not have it (any more).
            record("Push removal from \(registration.serviceJid) answered: \(Self.pushFailureText(error))")
        }
        if heldPush == registration { heldPush = nil }
        guard generation == pushGeneration else { return }
        if pushRegistered == registration { pushRegistered = nil }
        pushBusy = false
        syncPush()
    }

    /// No answer came: the stream dropped or the server stayed silent. Nothing is concluded from it, and the request is
    /// not repeated at once (the next stream, a feature change or a Settings change does that).
    private func requestLost(generation: Int, what: String) {
        record("\(what) got no answer")
        guard generation == pushGeneration else { return }
        pushBusy = false
        refreshPushStatus()
    }

    // MARK: What the server holds

    private var heldPushKey: String { "mintzo.push.\(jid)" }

    private var heldPush: PushRegistration? {
        get { UserDefaults.standard.string(forKey: heldPushKey).flatMap(PushRegistration.init(storageValue:)) }
        set { UserDefaults.standard.set(newValue?.storageValue, forKey: heldPushKey) }
    }

    // MARK: Errors

    /// Martin completes a request with `remote-server-timeout` when the server stays silent and also when the stream
    /// goes down first, so it says nothing about what the server thinks.
    private nonisolated static func isLost(_ error: Error) -> Bool {
        (error as? XMPPError) == .remote_server_timeout
    }

    /// The server's error condition (such as `service-unavailable`) reads better than Martin's wrapped description.
    private nonisolated static func pushFailureText(_ error: Error) -> String {
        (error as? XMPPError)?.errorCondition.rawValue ?? error.localizedDescription
    }

    /// Whether the server answered (with success or an error) within `timeout` seconds. Martin's IQ continuation
    /// cannot be cancelled, so the request and the timer race through a once-only gate.
    private nonisolated static func sendDisable(
        client: XMPPClient, registration: PushRegistration, timeout: TimeInterval
    ) async -> Bool {
        await raceDeadline(timeout, fallback: false) {
            do {
                _ = try await client.module(.push).disable(
                    serviceJid: Martin.JID(registration.serviceJid), node: registration.token)
                return true
            } catch {
                return !isLost(error)
            }
        }
    }
}
