import AVFoundation
import CallKit
import Foundation
import MintzoCore
import WebRTC

/// The app's one connection to CallKit, which has to exist before anything else does: when a call arrives while the
/// app is closed, the system starts the app and expects it to report the call right away, long before the account
/// has signed in. The `CallManager` of the account takes over from here once it is up.
@MainActor
public final class CallKitHost: NSObject, CXProviderDelegate {
    public static let shared = CallKitHost()

    /// A call the system is ringing for, reported from a call push, which no session of the account stands behind yet.
    struct PushedCall {
        let id: UUID
        let call: PushCall
        /// The user answered or declined on the call screen before the account was ready to act on it.
        var answered = false
        var declined = false
    }

    /// How long such a call may wait for the account to take it over. A call is not worth ringing for longer anyway.
    static let pendingLifetime: TimeInterval = 45

    /// The calls handled so far, shared with the notification extension so it does not ring for them again.
    public var ledger: CallLedger?

    let provider: CXProvider
    let controller = CXCallController()
    private weak var manager: CallManager?
    private var pending: [UUID: PushedCall] = [:]
    private var expiries: [UUID: Task<Void, Never>] = [:]

    private override init() {
        let configuration = CXProviderConfiguration()
        configuration.supportsVideo = true
        configuration.maximumCallGroups = 1
        configuration.maximumCallsPerCallGroup = 1
        configuration.supportedHandleTypes = [.generic]
        configuration.includesCallsInRecents = false
        provider = CXProvider(configuration: configuration)
        super.init()
        provider.setDelegate(self, queue: .main)

        // CallKit decides when the audio session may be used, so WebRTC must not start audio on its own.
        let audio = RTCAudioSession.sharedInstance()
        audio.useManualAudio = true
        audio.isAudioEnabled = false
    }

    /// Creates the provider (and with it the delegate) if it does not exist yet. The app calls this as it launches.
    public func prepare() {}

    func attach(_ manager: CallManager) {
        self.manager = manager
    }

    // MARK: Calls from a push

    /// Rings for a call that the notification extension found. Called when the system hands the call push over, and
    /// it must report a call every time, whatever else is going on, or the system stops waking the app. `nil` stands
    /// for a push that carried no usable call: it is reported and ended at once. Returns whether the call is ringing
    /// and waits for the account to take it over.
    @discardableResult
    public func reportPushedCall(_ call: PushCall?, completion: @escaping @MainActor () -> Void) -> Bool {
        let id = UUID()
        // Ringing twice for the same call, or for one that is over, would be worse than not ringing.
        var endReason: CXCallEndedReason?
        if let call {
            if isKnown(sid: call.sid) {
                endReason = .remoteEnded
            } else if call.isStale() {
                endReason = .unanswered
            } else {
                pending[id] = PushedCall(id: id, call: call)
                expire(id)
            }
        } else {
            endReason = .failed
        }
        let ending = endReason
        provider.reportNewIncomingCall(with: id, update: call.map(Self.update(for:)) ?? Self.unknownCall) { [weak self] error in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let self {
                        if error != nil {
                            // The system refused (Do Not Disturb, for one): nobody saw it ring.
                            self.discard(id)
                        } else if let ending {
                            self.provider.reportCall(with: id, endedAt: Date(), reason: ending)
                        }
                    }
                    completion()
                }
            }
        }
        return ending == nil
    }

    private static var unknownCall: CXCallUpdate {
        let update = CXCallUpdate()
        update.remoteHandle = CXHandle(type: .generic, value: "Mintzo")
        update.localizedCallerName = "Mintzo"
        return update
    }

    private static func update(for call: PushCall) -> CXCallUpdate {
        let update = CXCallUpdate()
        update.remoteHandle = CXHandle(type: .generic, value: call.peer)
        update.localizedCallerName = call.name ?? call.peer
        update.hasVideo = call.media == .video
        update.supportsHolding = false
        update.supportsGrouping = false
        update.supportsUngrouping = false
        update.supportsDTMF = false
        return update
    }

    private func isKnown(sid: String) -> Bool {
        pending.values.contains { $0.call.sid == sid } || manager?.current?.sid == sid
    }

    /// The calls waiting for the account to take them over.
    var pendingCalls: [PushedCall] { Array(pending.values) }

    func isPending(_ id: UUID) -> Bool { pending[id] != nil }

    /// Hands over the pushed call that belongs to a session the account has opened, if there is one.
    func claim(sid: String) -> PushedCall? {
        guard let entry = pending.first(where: { $0.value.call.sid == sid }) else { return nil }
        discard(entry.key)
        return entry.value
    }

    /// Ends a pushed call the account can't take over (it ended, or it can't be answered from here).
    func endPending(_ id: UUID, reason: CXCallEndedReason) {
        guard let entry = pending[id] else { return }
        discard(id)
        // What the user declined is gone from the screen already.
        if !entry.declined { provider.reportCall(with: id, endedAt: Date(), reason: reason) }
    }

    /// Ends every pushed call still waiting, for when there is no account that could take them over.
    public func endAllPending(reason: CXCallEndedReason = .failed) {
        for id in Array(pending.keys) { endPending(id, reason: reason) }
    }

    private func discard(_ id: UUID) {
        pending[id] = nil
        expiries[id]?.cancel()
        expiries[id] = nil
    }

    private func expire(_ id: UUID) {
        expiries[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.pendingLifetime))
            guard !Task.isCancelled else { return }
            self?.endPending(id, reason: .unanswered)
        }
    }

    // MARK: Audio

    /// The category WebRTC needs; CallKit activates the session afterwards.
    static func configureAudioSession(video: Bool) {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(
            .playAndRecord, mode: video ? .videoChat : .voiceChat, options: [.allowBluetoothHFP, .allowBluetoothA2DP])
    }

    // MARK: CXProviderDelegate

    public nonisolated func providerDidReset(_ provider: CXProvider) {
        MainActor.assumeIsolated {
            for id in Array(pending.keys) { discard(id) }
            manager?.didReset()
        }
    }

    public nonisolated func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        MainActor.assumeIsolated {
            guard let manager else {
                action.fail()
                return
            }
            manager.perform(action)
        }
    }

    public nonisolated func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        MainActor.assumeIsolated {
            if var entry = pending[action.callUUID] {
                // The account is not up yet; it answers as soon as it takes the call over.
                entry.answered = true
                pending[action.callUUID] = entry
                Self.configureAudioSession(video: entry.call.media == .video)
                action.fulfill()
            } else if let manager {
                manager.perform(action)
            } else {
                action.fail()
            }
        }
    }

    public nonisolated func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        MainActor.assumeIsolated {
            if var entry = pending[action.callUUID] {
                // Kept until the account takes the call over, so that it can tell the caller.
                entry.declined = true
                pending[action.callUUID] = entry
                action.fulfill()
            } else if let manager {
                manager.perform(action)
            } else {
                action.fulfill()
            }
        }
    }

    public nonisolated func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        MainActor.assumeIsolated {
            if pending[action.callUUID] != nil {
                action.fulfill()
            } else if let manager {
                manager.perform(action)
            } else {
                action.fail()
            }
        }
    }

    public nonisolated func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        let audio = RTCAudioSession.sharedInstance()
        audio.audioSessionDidActivate(audioSession)
        audio.isAudioEnabled = true
    }

    public nonisolated func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        let audio = RTCAudioSession.sharedInstance()
        audio.audioSessionDidDeactivate(audioSession)
        audio.isAudioEnabled = false
    }
}
