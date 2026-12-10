import Foundation
import Observation
import SpeakerKit
import SwiftData
import UIKit

/// Drives one session: microphone → live pipeline while recording, then the careful pass after
/// Stop, then storage. One instance for the app; one session at a time.
@MainActor
@Observable
final class RecordingController {
    enum State: Equatable {
        case idle
        case preparing
        case recording
        case processing(String)
        case failed(String)
    }

    /// Compute units for the careful pass: CPU + Neural Engine, so locking the screen mid-pass
    /// doesn't make it fail (iOS refuses GPU work from background apps).
    static let carefulPassComputeUnits = "cpuAndNeuralEngine"

    private(set) var state: State = .idle
    private(set) var snapshot: LiveSnapshot?
    /// Session clock of the running recording (elapsed time on screen).
    private(set) var clock: SessionClock?
    /// Session finished most recently (the record screen opens it when it closes).
    private(set) var lastSessionID: UUID?
    /// Session currently recording or being processed; it can't be deleted.
    private(set) var activeSessionID: UUID?
    /// A live model failure during the running session (shown on the record screen).
    private(set) var liveError: String?
    /// Seconds of microphone audio that could not be converted in the running session.
    private(set) var droppedAudioSeconds = 0.0
    /// Message to show once, e.g. that recording stopped early because the microphone was lost.
    var notice: String?

    private var capture: AudioCapture?
    private var pipeline: LivePipeline?
    private var session: Session?
    private var context: ModelContext?
    /// Bumped whenever a run starts or ends; late snapshot/progress updates from an older run are dropped.
    private var generation = 0

    var isBusy: Bool {
        switch state {
        case .preparing, .recording, .processing: true
        default: false
        }
    }

    // MARK: - Recording

    func start(context: ModelContext, engine: LiveDiarizer.Engine) async {
        guard !isBusy else { return }
        generation += 1
        let gen = generation
        state = .preparing
        snapshot = nil
        liveError = nil
        droppedAudioSeconds = 0
        AudioCapture.reserve(true)
        guard await AudioCapture.requestPermission() else {
            AudioCapture.reserve(false)
            state = .failed(AudioCapture.CaptureError.permissionDenied.localizedDescription)
            return
        }
        let people = (try? context.fetch(FetchDescriptor<Person>())) ?? []
        let pipeline = LivePipeline(diarizer: engine, gallery: Person.gallery(people))
        var session: Session?
        var startedCapture: AudioCapture?
        do {
            try await pipeline.prepare()
            let newSession = Session(liveDiarizer: engine.name)
            session = newSession
            context.insert(newSession)

            // Processing loops first, then the microphone: the clock starts at the first sample.
            await pipeline.start { snapshot in
                Task { @MainActor [weak self] in
                    guard let self, self.generation == gen, self.state == .recording else { return }
                    self.snapshot = snapshot
                    if snapshot.error != self.liveError { self.liveError = snapshot.error }
                }
            }
            let capture = AudioCapture()
            startedCapture = capture
            capture.onAudioDropped = { [weak self] total in
                Task { @MainActor in
                    guard let self, self.generation == gen else { return }
                    self.droppedAudioSeconds = total
                }
            }
            capture.onCaptureLost = { [weak self] reason in
                Task { @MainActor in
                    guard let self, self.generation == gen, self.state == .recording, let ctx = self.context else { return }
                    self.notice = reason
                    await self.stop(context: ctx)
                }
            }
            try capture.start(fileURL: newSession.audioURL) { samples, seconds, capturedAt in
                pipeline.feed(samples, capturedSeconds: seconds, capturedAt: capturedAt)
            }
            try? context.save()
            self.pipeline = pipeline
            self.capture = capture
            self.session = newSession
            self.context = context
            self.clock = pipeline.clock
            activeSessionID = newSession.id
            state = .recording
        } catch {
            await startedCapture?.stop()
            _ = await pipeline.stop()
            await pipeline.cleanup()
            AudioCapture.reserve(false)
            // Don't leave an empty session behind.
            if let session {
                try? FileManager.default.removeItem(at: session.audioURL)
                context.delete(session)
                try? context.save()
            }
            state = .failed(error.localizedDescription)
        }
    }

    func stop(context: ModelContext) async {
        guard state == .recording, let session else { return }
        state = .processing("Finishing live captions")
        UIApplication.shared.isIdleTimerDisabled = true
        await finishLive(session, context: context)
        lastSessionID = session.id
        await runCarefulPass(session, context: context)
    }

    /// Stops the microphone and the live models, saves the live result, and drops every reference
    /// to them so their memory is free before the careful pass loads its models.
    private func finishLive(_ session: Session, context: ModelContext) async {
        guard let capture, let pipeline else { return }
        self.capture = nil
        self.pipeline = nil
        self.session = nil
        clock = nil
        snapshot = nil
        await capture.stop()
        AudioCapture.reserve(false)
        let live = await pipeline.stop()
        liveError = live.error
        droppedAudioSeconds = capture.droppedSeconds
        await pipeline.cleanup()

        session.duration = capture.writtenSeconds > 0 ? capture.writtenSeconds : live.latency.audioSeconds
        session.liveWordsJSON = JSON.encode(live)
        session.timingsJSON = JSON.encode(SessionTimings(
            audioSeconds: session.duration, liveCaptioner: live.captioner, liveDiarizer: live.diarizer,
            live: live.latency, liveLoadSeconds: live.loadSeconds, offlineStages: [],
            offlineDiarizerInternal: [:], offlineWallSeconds: nil,
            settings: Self.settings(captureGapSeconds: live.captureGapSeconds,
                                    droppedAudioSeconds: droppedAudioSeconds)))
        session.errorMessage = Self.liveWarning(liveError: liveError, droppedAudioSeconds: droppedAudioSeconds)
        session.status = .processing
        try? context.save()
    }

    // MARK: - After the session

    /// Runs the careful pass on a stored session (right after Stop, or again from the session screen
    /// when it did not finish) and stores the final transcript, timings and reconciliation.
    ///
    /// The screen is kept awake while it runs. If iOS ends the background time anyway, the pass is
    /// cancelled and the session stays resumable ("Run careful pass").
    func runCarefulPass(_ session: Session, context: ModelContext) async {
        generation += 1
        let gen = generation
        activeSessionID = session.id
        state = .processing("Loading audio")
        UIApplication.shared.isIdleTimerDisabled = true

        let people = (try? context.fetch(FetchDescriptor<Person>())) ?? []
        let gallery = Person.gallery(people)
        let audioURL = session.audioURL
        let work = Task.detached(priority: .userInitiated) {
            try await OfflinePass.run(audioURL: audioURL, gallery: gallery, computeUnits: .cpuAndNeuralEngine) { phase in
                Task { @MainActor [weak self] in
                    guard let self, self.generation == gen, case .processing = self.state else { return }
                    self.state = .processing(Self.title(phase))
                }
            }
        }
        // Out of background time: cancel the pass (the session stays resumable from its screen)
        // and end the task right away, as iOS requires. `endBackground` ends it at most once.
        background = UIApplication.shared.beginBackgroundTask(withName: "careful-pass") { [weak self] in
            work.cancel()
            MainActor.assumeIsolated { self?.endBackground() }
        }

        do {
            let result = try await work.value
            session.finalWordsJSON = JSON.encode(result)

            var timings = session.timings ?? SessionTimings(
                audioSeconds: result.audioSeconds, liveCaptioner: "", liveDiarizer: session.liveDiarizer,
                live: LatencyLog(), liveLoadSeconds: [:], offlineStages: [], offlineDiarizerInternal: [:],
                offlineWallSeconds: nil, settings: Self.settings(captureGapSeconds: nil, droppedAudioSeconds: nil))
            timings.audioSeconds = result.audioSeconds
            timings.offlineStages = result.stages
            timings.offlineDiarizerInternal = result.diarizerInternal
            timings.offlineWallSeconds = result.wallSeconds
            var settings = timings.settings ?? [:]
            settings["carefulPassComputeUnits"] = Self.carefulPassComputeUnits
            timings.settings = settings
            session.timingsJSON = JSON.encode(timings)
            session.duration = result.audioSeconds

            if let live = session.liveResult {
                let rec = Reconciliation.compute(shown: live.shown, final: result.transcript.words,
                                                 finalNames: result.names)
                session.reconciliationJSON = JSON.encode(rec)
            }

            // Keep learning: refresh the voiceprints of people heard clearly (≥ 10 s solo).
            for person in people {
                if let updated = result.galleryUpdates[person.name] { person.vector = updated }
            }
            session.status = .done
            session.errorMessage = Self.liveWarning(session)
            finish(.idle)
        } catch is CancellationError {
            session.status = .processing
            let message = "The careful pass was stopped because the app ran out of background time. Tap Run careful pass to finish it."
            session.errorMessage = Self.joined(message, Self.liveWarning(session))
            finish(.failed(message))
        } catch {
            session.status = .failed
            session.errorMessage = Self.joined(error.localizedDescription, Self.liveWarning(session))
            finish(.failed(error.localizedDescription))
        }
        try? context.save()
        endBackground()
    }

    private var background = UIBackgroundTaskIdentifier.invalid

    private func endBackground() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }

    private func finish(_ final: State) {
        generation += 1  // drop any progress updates still in flight
        state = final
        activeSessionID = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func reset() {
        if !isBusy { state = .idle }
    }

    /// Settings recorded with the timings, so exported numbers say how they were produced.
    /// What went wrong while recording, kept on the session (nil when nothing did).
    static func liveWarning(liveError: String?, droppedAudioSeconds: Double) -> String? {
        var parts: [String] = []
        if let liveError { parts.append(liveError) }
        if droppedAudioSeconds > 0 {
            parts.append(String(format: "%.1f s of microphone audio could not be converted and was replaced by silence.",
                                droppedAudioSeconds))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// The live warning of a stored session (its live result and recorded timings).
    private static func liveWarning(_ session: Session) -> String? {
        let dropped = session.timings?.settings?["droppedAudioSeconds"].flatMap(Double.init) ?? 0
        return liveWarning(liveError: session.liveResult?.error, droppedAudioSeconds: dropped)
    }

    private static func joined(_ a: String, _ b: String?) -> String {
        b.map { a + " " + $0 } ?? a
    }

    private static func settings(captureGapSeconds: Double?, droppedAudioSeconds: Double?) -> [String: String] {
        var s = [
            "liveComputeUnits": "captions, Sortformer, voiceprints: cpuAndNeuralEngine; LS-EEND: cpuOnly",
            "carefulPassComputeUnits": carefulPassComputeUnits,
            "liveCaptionChunk": "320ms",
            "nameThreshold": "\(VoiceprintMatcher.defaultThreshold)",
            "liveNameSwitchMargin": "\(LiveNamer.defaultSwitchMargin)",
        ]
        if let captureGapSeconds { s["captureGapSeconds"] = String(format: "%.2f", captureGapSeconds) }
        if let droppedAudioSeconds { s["droppedAudioSeconds"] = String(format: "%.2f", droppedAudioSeconds) }
        return s
    }

    private static func title(_ phase: OfflinePass.Phase) -> String {
        switch phase {
        case .loadingAudio: "Loading audio"
        case .diarizing: "Finding speakers"
        case .transcribing: "Transcribing"
        case .aligning: "Matching words to speakers"
        case .voiceprints: "Computing voiceprints"
        case .naming: "Naming speakers"
        case .done: "Saving"
        }
    }
}
