import Foundation

/// What the screen shows while recording.
public struct LiveSnapshot: Sendable {
    /// Caption words tagged with live speaker labels.
    public let words: [AttributedWord]
    /// Live label → saved person's name, for live speakers recognized so far.
    public let names: [String: String]
    /// Session time (seconds since `start`).
    public let elapsed: Double
}

/// Everything the live pass produced, kept with the session.
public struct LiveResult: Sendable, Codable {
    public let words: [AttributedWord]
    public let segments: [SpeakerSegment]
    public let names: [String: String]
    public let latency: LatencyLog
    public let captioner: String
    public let diarizer: String
    /// Model load times measured in `prepare` (processingSeconds = load time; audioSeconds = 0).
    public let loadSeconds: [String: Double]
}

/// Runs live captions, live speaker turns and live naming side by side on one audio stream.
///
/// `feed` is safe to call from any thread (e.g. after converting a mic buffer): it only enqueues.
/// Two independent loops consume the audio in order — one for captions, one for speakers + names —
/// so a slow model delays only its own output. Naming attempts run in their own task, at most one at
/// a time and at most once per second, so they never block speaker turns.
///
/// Words older than `freezeAfter` seconds keep their speaker label; newer words are re-tagged on
/// every update because tentative speaker segments can still change.
public actor LivePipeline {
    private let captioner: LiveCaptioner
    private let diarizer: LiveDiarizer
    private let namer: LiveNamer

    private let captionStream: AsyncStream<[Float]>
    private let captionInput: AsyncStream<[Float]>.Continuation
    private let speakerStream: AsyncStream<[Float]>
    private let speakerInput: AsyncStream<[Float]>.Continuation

    private let clock = ContinuousClock()
    private var startInstant: ContinuousClock.Instant?
    private var tasks: [Task<Void, Never>] = []
    private var onUpdate: (@Sendable (LiveSnapshot) -> Void)?

    private var words: [Word] = []
    private var attributed: [AttributedWord] = []
    private var segments: [SpeakerSegment] = []
    private var names: [String: String] = [:]
    private var labeled = Set<Int>()
    private var latency = LatencyLog()
    private var delays = CaptionDelayTracker()
    private var namingInFlight = false
    private var lastNaming = -Double.infinity
    private var loadSeconds: [String: Double] = [:]
    private var receivedSamples = 0
    /// Last error from a model loop (kept so the session can report it).
    public private(set) var lastError: String?

    private let freezeAfter = 30.0

    public init(diarizer engine: LiveDiarizer.Engine = .default, gallery: [String: [Float]]) {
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

    /// Starts the session clock and the processing loops.
    public func start(onUpdate: @escaping @Sendable (LiveSnapshot) -> Void) {
        self.onUpdate = onUpdate
        startInstant = clock.now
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
    public nonisolated func feed(_ samples: [Float]) {
        captionInput.yield(samples)
        speakerInput.yield(samples)
    }

    /// Ends the input, drains both loops, flushes the models and returns the live result.
    public func stop() async -> LiveResult {
        captionInput.finish()
        speakerInput.finish()
        for t in tasks { await t.value }
        tasks.removeAll()

        if let flushed = try? await captioner.flush() { words = flushed }
        latency.captionDelays += delays.finish(words)
        if let final = try? await diarizer.finish() { segments = final }
        if namer.isActive {
            for g in await namer.update(segments: segments) { apply(g) }
        }
        retag(all: true)
        latency.audioSeconds = Double(receivedSamples) / 16_000
        return LiveResult(words: attributed, segments: segments, names: names, latency: latency,
                          captioner: captioner.name, diarizer: diarizer.name, loadSeconds: loadSeconds)
    }

    /// Unloads the live models (call before loading the after-session models).
    public func cleanup() async {
        await captioner.cleanup()
        await diarizer.cleanup()
    }

    // MARK: - Loops

    private func now() -> Double {
        guard let startInstant else { return 0 }
        let c = (clock.now - startInstant).components
        return Double(c.seconds) + Double(c.attoseconds) / 1e18
    }

    private func handleCaptionAudio(_ chunk: [Float]) async {
        do {
            receivedSamples += chunk.count
            let (update, seconds) = try await measure { try await captioner.append(chunk) }
            latency.captionChunkSeconds.append(seconds)
            guard let update else { return }
            words = update
            latency.captionDelays += delays.update(words, now: now())
            retag(all: false)
            publish()
        } catch {
            lastError = "captions: \(error.localizedDescription)"
        }
    }

    private func handleSpeakerAudio(_ chunk: [Float]) async {
        await namer.append(chunk)
        do {
            let (changed, seconds) = try await measure { try await diarizer.append(chunk) }
            latency.diarizerChunkSeconds.append(seconds)
            guard changed else { return }
            segments = await diarizer.segments()
            retag(all: false)
            publish()
            maybeName()
        } catch {
            lastError = "speakers: \(error.localizedDescription)"
        }
    }

    private func maybeName() {
        let t = now()
        guard namer.isActive, !namingInFlight, t - lastNaming >= 1 else { return }
        namingInFlight = true
        lastNaming = t
        let segments = self.segments
        let namer = self.namer
        Task { [weak self] in
            let guesses = await namer.update(segments: segments)
            await self?.finishNaming(guesses)
        }
    }

    private func finishNaming(_ guesses: [LiveNamer.Guess]) {
        namingInFlight = false
        guard !guesses.isEmpty else { return }
        for g in guesses { apply(g) }
        publish()
    }

    private func apply(_ g: LiveNamer.Guess) {
        latency.nameGuessSeconds.append(g.seconds)
        names[g.speaker] = g.match.name
    }

    /// Re-tags recent words (or all of them) with live speakers; records label delays.
    private func retag(all: Bool) {
        let t = now()
        let horizon = all ? -Double.infinity : t - freezeAfter
        var first = min(attributed.count, words.count)
        while first > 0, words[first - 1].end > horizon { first -= 1 }
        let recent = all ? segments : segments.filter { $0.end > horizon - 10 }
        let retagged = LiveAttribution.attribute(Array(words[first...]), recent)
        attributed = Array(attributed[..<first]) + retagged
        for (offset, a) in retagged.enumerated() where a.speaker != nil && labeled.insert(first + offset).inserted {
            latency.speakerLabelDelays.append(t - a.word.end)
        }
    }

    private func publish() {
        onUpdate?(LiveSnapshot(words: attributed, names: names, elapsed: now()))
    }
}
