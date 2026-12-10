import AVFoundation
import Observation

/// Plays a few seconds of a session's audio (an unknown speaker's sample).
@MainActor
@Observable
final class SamplePlayer {
    private(set) var playingID: String?
    private var player: AVAudioPlayer?
    private var stopTask: Task<Void, Never>?

    func toggle(id: String, url: URL, range: ClosedRange<Double>) {
        if playingID == id {
            stop()
            return
        }
        stop()
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)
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
        }
    }

    func stop() {
        stopTask?.cancel()
        stopTask = nil
        player?.stop()
        player = nil
        playingID = nil
    }
}
