import AVFoundation
import Observation

/// Plays a few seconds of a session's audio (an unknown speaker's sample).
@MainActor
@Observable
final class SamplePlayer {
    private(set) var playingID: String?
    /// A short message for the screen (e.g. playback refused while recording); clears itself.
    private(set) var notice: String?
    private var noticeTask: Task<Void, Never>?
    private var player: AVAudioPlayer?
    private var stopTask: Task<Void, Never>?

    /// The audio session configuration before playback started, restored when it ends.
    private var previous: (category: AVAudioSession.Category, mode: AVAudioSession.Mode,
                           options: AVAudioSession.CategoryOptions)?

    func toggle(id: String, url: URL, range: ClosedRange<Double>) {
        if playingID == id {
            stop()
            return
        }
        stop()
        // Never touch the audio session while a recording owns it.
        guard !AudioCapture.isRunning else {
            show("Can't play while recording")
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            previous = (session.category, session.mode, session.categoryOptions)
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
            let p = try AVAudioPlayer(contentsOf: url)
            p.currentTime = range.lowerBound
            p.play()
            player = p
            playingID = id
            let length = range.upperBound - range.lowerBound
            stopTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(length))
                if !Task.isCancelled { self?.stop() }
            }
        } catch {
            playingID = nil
            restoreSession()
        }
    }

    private func show(_ message: String) {
        notice = message
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { self?.notice = nil }
        }
    }

    func stop() {
        stopTask?.cancel()
        stopTask = nil
        let wasPlaying = player != nil
        player?.stop()
        player = nil
        playingID = nil
        if wasPlaying { restoreSession() }
    }

    /// Puts the audio session back as it was and lets other apps' audio resume. Skipped while a
    /// recording runs: it has set the session up for itself.
    private func restoreSession() {
        guard let previous else { return }
        self.previous = nil
        guard !AudioCapture.isRunning else { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        try? session.setCategory(previous.category, mode: previous.mode, options: previous.options)
    }
}
