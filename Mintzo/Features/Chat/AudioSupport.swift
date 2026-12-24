import AVFoundation
import Foundation
import MintzoCore
import Observation

/// Records voice messages as AAC in an `.m4a` file inside the attachments directory.
@MainActor
@Observable
final class VoiceRecorder: NSObject {
    /// Recordings stop by themselves after this long.
    static let maxDuration: TimeInterval = 5 * 60
    /// Shorter recordings are taken as an accidental tap and dropped.
    static let minDuration: TimeInterval = 0.8

    enum Failure: Equatable {
        case permissionDenied
        case unavailable
    }

    private(set) var isRecording = false
    private(set) var elapsed: TimeInterval = 0
    /// Called when a recording ends on its own (time limit, interruption) so the message can still be sent.
    @ObservationIgnored var onAutoStop: (() -> Void)?

    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var fileName: String?
    @ObservationIgnored private var files: AttachmentFiles?
    @ObservationIgnored private var ticker: Task<Void, Never>?

    /// Starts recording. Returns why it couldn't when it didn't start.
    func start(files: AttachmentFiles) async -> Failure? {
        guard !isRecording else { return nil }
        guard await AVAudioApplication.requestRecordPermission() else { return .permissionDenied }
        AudioPlayback.shared.stop(releasingSession: false)
        let session = AVAudioSession.sharedInstance()
        let name = files.newName(pathExtension: "m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 32_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 48_000,
        ]
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try session.setActive(true)
            let recorder = try AVAudioRecorder(url: files.url(for: name), settings: settings)
            recorder.delegate = self
            guard recorder.record(forDuration: Self.maxDuration) else { throw CocoaError(.fileWriteUnknown) }
            self.recorder = recorder
        } catch {
            files.remove(name)
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            return .unavailable
        }
        self.files = files
        fileName = name
        elapsed = 0
        isRecording = true
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, let recorder = self.recorder else { return }
                self.elapsed = recorder.currentTime
            }
        }
        return nil
    }

    /// Ends the recording. Returns the file and its length, or `nil` when it was too short to keep.
    func finish() -> (name: String, durationMs: Int)? {
        guard isRecording, let name = fileName else { return nil }
        let duration = recorder?.currentTime ?? elapsed
        teardown()
        if duration < Self.minDuration {
            files?.remove(name)
            return nil
        }
        return (name, Int(duration * 1000))
    }

    func cancel() {
        guard isRecording, let name = fileName else { return }
        teardown()
        files?.remove(name)
    }

    private func teardown() {
        recorder?.stop()
        recorder = nil
        ticker?.cancel()
        ticker = nil
        isRecording = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

extension VoiceRecorder: AVAudioRecorderDelegate {
    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        Task { @MainActor in
            guard self.isRecording, self.recorder === recorder else { return }
            self.onAutoStop?()
        }
    }
}

/// Plays voice messages and other audio, one at a time.
@MainActor
@Observable
final class AudioPlayback: NSObject {
    static let shared = AudioPlayback()

    private(set) var playingURL: URL?
    private(set) var isPaused = false
    private(set) var progress = 0.0

    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    /// Whether this player activated the audio session and has not given it back yet.
    @ObservationIgnored private var holdsSession = false

    func isPlaying(_ url: URL) -> Bool { playingURL == url && !isPaused }
    func progress(of url: URL) -> Double { playingURL == url ? progress : 0 }

    func toggle(_ url: URL) {
        if playingURL == url, let player {
            if isPaused {
                player.play()
                isPaused = false
                startTicker()
            } else {
                player.pause()
                isPaused = true
                ticker?.cancel()
            }
            return
        }
        stop(releasingSession: false)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true)
        holdsSession = true
        guard let player = try? AVAudioPlayer(contentsOf: url) else {
            stop()
            return
        }
        player.delegate = self
        guard player.play() else {
            stop()
            return
        }
        self.player = player
        playingURL = url
        isPaused = false
        progress = 0
        startTicker()
    }

    /// Stops playing. The audio session is given back too, unless the caller is about to use it itself.
    func stop(releasingSession: Bool = true) {
        ticker?.cancel()
        ticker = nil
        player?.stop()
        player = nil
        playingURL = nil
        isPaused = false
        progress = 0
        if releasingSession { releaseSession() }
        holdsSession = false
    }

    private func releaseSession() {
        guard holdsSession else { return }
        let session = AVAudioSession.sharedInstance()
        // A call, a recording or a video that took the session over since keeps it.
        guard session.category == .playback, session.mode == .default else { return }
        do {
            try session.setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            ExtensionLog.add("audio: couldn't release the session (\(type(of: error)))")
        }
    }

    private func startTicker() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, let player = self.player, player.duration > 0 else { return }
                self.progress = player.currentTime / player.duration
            }
        }
    }
}

extension AudioPlayback: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            if self.player === player { self.stop() }
        }
    }
}
