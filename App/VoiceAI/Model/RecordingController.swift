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

    private(set) var state: State = .idle
    private(set) var snapshot: LiveSnapshot?
    private(set) var startDate: Date?
    /// Session finished most recently (the record screen opens it when it closes).
    private(set) var lastSessionID: UUID?
    private(set) var liveError: String?

    private var capture: AudioCapture?
    private var pipeline: LivePipeline?
    private var session: Session?

    var isBusy: Bool {
        switch state {
        case .preparing, .recording, .processing: true
        default: false
        }
    }

    // MARK: - Recording

    func start(context: ModelContext, engine: LiveDiarizer.Engine) async {
        guard !isBusy else { return }
        state = .preparing
        snapshot = nil
        liveError = nil
        guard await AudioCapture.requestPermission() else {
            state = .failed(AudioCapture.CaptureError.permissionDenied.localizedDescription)
            return
        }
        let people = (try? context.fetch(FetchDescriptor<Person>())) ?? []
        let pipeline = LivePipeline(diarizer: engine, gallery: Person.gallery(people))
        do {
            try await pipeline.prepare()
            let session = Session(liveDiarizer: engine.name)
            context.insert(session)
            try? context.save()

            let capture = AudioCapture()
            try capture.start(fileURL: session.audioURL) { samples in pipeline.feed(samples) }
            await pipeline.start { snapshot in
                Task { @MainActor [weak self] in self?.snapshot = snapshot }
            }
            self.pipeline = pipeline
            self.capture = capture
            self.session = session
            startDate = .now
            state = .recording
        } catch {
            await pipeline.cleanup()
            state = .failed(error.localizedDescription)
        }
    }

    func stop(context: ModelContext) async {
        guard state == .recording, let capture, let pipeline, let session else { return }
        state = .processing("Finishing live captions")
        await capture.stop()
        let live = await pipeline.stop()
        liveError = await pipeline.lastError
        await pipeline.cleanup()  // free the live models before the careful pass loads its own
        self.capture = nil
        self.pipeline = nil
        self.session = nil

        session.duration = capture.writtenSeconds > 0 ? capture.writtenSeconds : live.latency.audioSeconds
        session.liveWordsJSON = JSON.encode(live)
        session.timingsJSON = JSON.encode(SessionTimings(
            audioSeconds: session.duration, liveCaptioner: live.captioner, liveDiarizer: live.diarizer,
            live: live.latency, liveLoadSeconds: live.loadSeconds, offlineStages: [],
            offlineDiarizerInternal: [:], offlineWallSeconds: nil))
        session.status = .processing
        try? context.save()

        lastSessionID = session.id
        await runCarefulPass(session, context: context)
    }

    // MARK: - After the session

    /// Runs the careful pass on a stored session (right after Stop, or again from the session screen
    /// when it did not finish) and stores the final transcript, timings and reconciliation.
    func runCarefulPass(_ session: Session, context: ModelContext) async {
        state = .processing("Loading audio")
        let background = UIApplication.shared.beginBackgroundTask(withName: "careful-pass")
        defer { UIApplication.shared.endBackgroundTask(background) }

        let people = (try? context.fetch(FetchDescriptor<Person>())) ?? []
        let gallery = Person.gallery(people)
        do {
            let result = try await OfflinePass.run(audioURL: session.audioURL, gallery: gallery) { phase in
                Task { @MainActor [weak self] in self?.state = .processing(Self.title(phase)) }
            }
            session.finalWordsJSON = JSON.encode(result)

            var timings = session.timings ?? SessionTimings(
                audioSeconds: result.audioSeconds, liveCaptioner: "", liveDiarizer: session.liveDiarizer,
                live: LatencyLog(), liveLoadSeconds: [:], offlineStages: [], offlineDiarizerInternal: [:],
                offlineWallSeconds: nil)
            timings.audioSeconds = result.audioSeconds
            timings.offlineStages = result.stages
            timings.offlineDiarizerInternal = result.diarizerInternal
            timings.offlineWallSeconds = result.wallSeconds
            session.timingsJSON = JSON.encode(timings)
            session.duration = result.audioSeconds

            if let live = session.liveResult {
                let rec = Reconciliation.compute(live: live.words, final: result.transcript.words,
                                                 liveNames: live.names, finalNames: result.names)
                session.reconciliationJSON = JSON.encode(rec)
            }

            // Keep learning: refresh the voiceprints of people heard clearly (≥ 10 s solo).
            for person in people {
                if let updated = result.galleryUpdates[person.name] { person.vector = updated }
            }
            session.status = .done
            session.errorMessage = nil
            state = .idle
        } catch {
            session.status = .failed
            session.errorMessage = error.localizedDescription
            state = .failed(error.localizedDescription)
        }
        try? context.save()
    }

    func reset() {
        if !isBusy { state = .idle }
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
