import Foundation

/// What the screen shows while recording.
public struct LiveSnapshot: Sendable {
    /// Caption words tagged with live speaker labels.
    public let words: [AttributedWord]
    /// Live label → saved person's name, for live speakers recognized so far.
    public let names: [String: String]
    /// Session time (seconds on `SessionClock`).
    public let elapsed: Double
    /// Last failure of a live model (captions or speakers), nil while everything works.
    public let error: String?
}

/// Everything the live pass produced, kept with the session.
public struct LiveResult: Sendable, Codable {
    /// Live words as last shown on screen (labels from the last update the screen received), plus
    /// any words that only came out when the caption model was flushed at Stop.
    public let words: [AttributedWord]
    /// The same words with the name each one was shown with; what live-vs-final compares.
    public let shown: [ShownWord]
    /// How many of `words` were never on screen (decoded at Stop).
    public let wordsAddedAtStop: Int
    /// Live segments after the diarizer was finalized.
    public let segments: [SpeakerSegment]
    /// Live label → name, as last shown.
    public let names: [String: String]
    public let latency: LatencyLog
    public let captioner: String
    public let diarizer: String
    /// Model load times measured in `prepare`, seconds by model name.
    public let loadSeconds: [String: Double]
    /// Capture gaps (interruptions) left out of the session clock.
    public let captureGapSeconds: Double
    /// Every live naming attempt with its best score (nil in sessions recorded before it was kept).
    public let nameAttempts: [LiveNamer.Attempt]?
    /// Last failure of a live model during the session (nil when none, and in older sessions).
    public let error: String?
}

/// Runs live captions, live speaker turns and live naming side by side on one audio stream.
///
/// `feed` is safe to call from any thread: it updates the session clock and enqueues. Two
/// independent loops consume the audio in order — one for captions, one for speakers + names —
/// so a slow model delays only its own output. Naming attempts run in their own task, at most one at
/// a time and at most once per second, so they never block speaker turns.
///
/// Words older than `freezeAfter` seconds keep their speaker label; newer words are re-tagged on
/// every update because tentative speaker segments can still change. Live-vs-final compares the
/// labels as last shown, so Stop does not re-tag what was on screen.
public actor LivePipeline {
    private let captioner: LiveCaptioner
    private let diarizer: LiveDiarizer
    private let namer: LiveNamer
    /// The session clock; t = 0 at the first captured sample.
    public nonisolated let clock = SessionClock()

    private let captionStream: AsyncStream<[Float]>
    private let captionInput: AsyncStream<[Float]>.Continuation
    private let speakerStream: AsyncStream<[Float]>
    private let speakerInput: AsyncStream<[Float]>.Continuation

    private var tasks: [Task<Void, Never>] = []
    private var onUpdate: (@Sendable (LiveSnapshot) -> Void)?

    private var words: [Word] = []
    private var attributed: [AttributedWord] = []
    private var segments: [SpeakerSegment] = []
    private var names: [String: String] = [:]
    private var published: [AttributedWord] = []
    private var publishedNames: [String: String] = [:]
    private var labeled = Set<Int>()
    private var latency = LatencyLog()
    private var delays = CaptionDelayTracker()
    private var namingInFlight = false
    private var namingTask: Task<Void, Never>?
    private var lastNaming = -Double.infinity
    private var loadSeconds: [String: Double] = [:]
    private var receivedSamples = 0
    /// 16 kHz samples the speaker loop has processed (the audio clock in replay).
    private var speakerSamples = 0
    private let audioClock: Bool
    /// Last error from a model loop (kept so the session can report it).
    public private(set) var lastError: String?

    private let freezeAfter = 30.0

    /// - Parameter audioClock: replay mode (no microphone): "now" is the audio position the loops have
    ///   processed instead of the wall clock, so naming runs once per second of audio and delays are
    ///   in audio time (model look-ahead, no compute time). The app leaves it off.
    public init(diarizer engine: LiveDiarizer.Engine = .default, gallery: [String: [Float]],
                audioClock: Bool = false) {
        self.audioClock = audioClock
        captioner = LiveCaptioner()
        diarizer = LiveDiarizer(engine: engine)
        namer = LiveNamer(gallery: gallery)
        (captionStream, captionInput) = AsyncStream.makeStream(of: [Float].self)
        (speakerStream, speakerInput) = AsyncStream.makeStream(of: [Float].self)
    }

    /// Loads the live models (from cache after the first download), timing each.
    public func prepare() async throws {
        let (_, c) = try await measure { try await captioner.prepare() }
        loadSeconds[captioner.name] = c
        let (_, d) = try await measure { try await diarizer.prepare() }
        loadSeconds[diarizer.name] = d
        let (_, n) = try await measure { try await namer.prepare() }
        if namer.isActive { loadSeconds["wespeaker"] = n }
    }

    /// Starts the processing loops. Call before the microphone starts.
    public func start(onUpdate: @escaping @Sendable (LiveSnapshot) -> Void) {
        self.onUpdate = onUpdate
        let captionStream = self.captionStream
        let speakerStream = self.speakerStream
        tasks.append(Task { [weak self] in
            for await chunk in captionStream { await self?.handleCaptionAudio(chunk) }
        })
        tasks.append(Task { [weak self] in
            for await chunk in speakerStream { await self?.handleSpeakerAudio(chunk) }
        })
    }

    /// Enqueues 16 kHz mono samples for both loops. Never blocks.
    /// - Parameters:
    ///   - capturedSeconds: duration of the microphone buffer these samples came from (0 for the
    ///     resampler's tail at Stop, which does not move the clock).
    ///   - capturedAt: when that buffer's first sample was captured (drives the session clock).
    public nonisolated func feed(_ samples: [Float], capturedSeconds: Double, capturedAt: ContinuousClock.Instant) {
        if capturedSeconds > 0 { clock.observe(seconds: capturedSeconds, capturedAt: capturedAt) }
        guard !samples.isEmpty else { return }
        captionInput.yield(samples)
        speakerInput.yield(samples)
    }

    /// Seconds of audio both loops have taken in (for a replay that feeds faster than real time and
    /// wants to keep the queues short).
    public func processedSeconds() -> Double {
        Double(min(receivedSamples, speakerSamples)) / 16_000
    }

    /// Ends the input, drains both loops, flushes the models and returns the live result.
    public func stop() async -> LiveResult {
        captionInput.finish()
        speakerInput.finish()
        for t in tasks { await t.value }
        tasks.removeAll()
        // A naming attempt still running finishes first, so its result is part of what was shown.
        await namingTask?.value

        // Caption delays: words as the tracker last saw them (the flush below is not on screen).
        latency.captionDelays += delays.finish(words)
        if let flushed = try? await captioner.flush() { words = flushed }
        // Speakers that first appear in this final flush (their speech was still in the model's
        // look-ahead at Stop) stay unnamed in the live result: naming only runs while recording.
        // The careful pass names them.
        if let final = try? await diarizer.finish() { segments = final }

        // What was on screen, plus words decoded only now (tagged with the final live segments,
        // no delays recorded for them).
        var shownWords = published
        let added = words.count > published.count ? Array(words[published.count...]) : []
        shownWords += LiveAttribution.attribute(added, segments)
        let shown = shownWords.enumerated().map { i, a in
            ShownWord(word: a.word, speaker: a.speaker,
                      name: a.speaker.flatMap { i < published.count ? publishedNames[$0] : names[$0] })
        }
        latency.audioSeconds = Double(receivedSamples) / 16_000
        let attempts = await namer.attempts
        return LiveResult(words: shownWords, shown: shown, wordsAddedAtStop: added.count, segments: segments,
                          names: publishedNames, latency: latency, captioner: captioner.name,
                          diarizer: diarizer.name, loadSeconds: loadSeconds, captureGapSeconds: clock.gapSeconds,
                          nameAttempts: attempts, error: lastError)
    }

    /// Unloads every live model (captions, speakers, voiceprints). Call before the careful pass.
    public func cleanup() async {
        await captioner.cleanup()
        await diarizer.cleanup()
        await namer.cleanup()
    }

    // MARK: - Loops

    private func now() -> Double {
        // Replay: the audio both loops have reached, so a delay is the models' look-ahead in audio time.
        audioClock ? Double(min(receivedSamples, speakerSamples)) / 16_000 : clock.now()
    }

    private func handleCaptionAudio(_ chunk: [Float]) async {
        do {
            receivedSamples += chunk.count
            let (result, seconds) = try await measure { try await captioner.append(chunk) }
            if result.decoded { latency.captionChunkSeconds.append(seconds) }
            guard let update = result.words else { return }
            words = update
            latency.captionDelays += delays.update(words, now: now())
            retag()
            publish()
        } catch {
            fail("Live captions failed: \(error.localizedDescription)")
        }
    }

    private func handleSpeakerAudio(_ chunk: [Float]) async {
        speakerSamples += chunk.count
        await namer.append(chunk)
        do {
            let (changed, seconds) = try await measure { try await diarizer.append(chunk) }
            latency.diarizerChunkSeconds.append(seconds)
            guard changed else { return }
            segments = await diarizer.segments()
            retag()
            publish()
            maybeName()
        } catch {
            fail("Live speaker labels failed: \(error.localizedDescription)")
        }
    }

    private func maybeName() {
        let t = now()
        guard namer.isActive, !namingInFlight, t - lastNaming >= 1 else { return }
        namingInFlight = true
        lastNaming = t
        let segments = self.segments
        let namer = self.namer
        namingTask = Task { [weak self] in
            let guesses = await namer.update(segments: segments)
            await self?.finishNaming(guesses)
        }
    }

    private func finishNaming(_ guesses: [LiveNamer.Guess]) {
        namingInFlight = false
        guard !guesses.isEmpty else { return }
        for g in guesses {
            latency.nameGuessSeconds.append(g.seconds)
            names[g.speaker] = g.name
        }
        publish()
    }

    /// Re-tags recent words with live speakers; records when a word is first shown with a label.
    private func retag() {
        let t = now()
        let horizon = t - freezeAfter
        var first = min(attributed.count, words.count)
        while first > 0, words[first - 1].end > horizon { first -= 1 }
        let recent = segments.filter { $0.end > horizon - 10 }
        let retagged = LiveAttribution.attribute(Array(words[first...]), recent)
        attributed = Array(attributed[..<first]) + retagged
        for (offset, a) in retagged.enumerated() where a.speaker != nil && labeled.insert(first + offset).inserted {
            latency.speakerLabelDelays.append(t - a.word.end)
        }
    }

    /// Records a model failure and shows it at once (only when the message changes, since a broken
    /// model fails on every chunk).
    private func fail(_ message: String) {
        guard message != lastError else { return }
        lastError = message
        publish()
    }

    private func publish() {
        published = attributed
        publishedNames = names
        onUpdate?(LiveSnapshot(words: attributed, names: names, elapsed: now(), error: lastError))
    }
}
