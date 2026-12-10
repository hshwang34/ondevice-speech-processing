import CoreTransferable
import SpeakerKit
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// One session: final transcript by speaker (or the live one until the careful pass has run),
/// live-vs-final comparison, unknown speakers to name, and the Timing tab with export.
struct SessionDetailView: View {
    let session: Session

    @Environment(\.modelContext) private var context
    @Environment(RecordingController.self) private var recorder
    @Query private var people: [Person]
    @State private var tab = Tab.transcript
    @State private var live: LiveResult?
    @State private var final: OfflineResult?
    @State private var player = SamplePlayer()
    @State private var draftNames: [String: String] = [:]

    enum Tab: String, CaseIterable { case transcript = "Transcript", timing = "Timing" }

    /// Solo speech an unknown speaker needs before it can be named (and their voice saved).
    static let minNamingSeconds = 3.0

    var body: some View {
        List {
            Picker("View", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)

            switch tab {
            case .transcript: transcriptSections
            case .timing: TimingSections(timings: session.timings, reconciliation: session.reconciliation)
            }
        }
        .navigationTitle(session.date.formatted(date: .abbreviated, time: .shortened))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                // The file is written only when the share sheet asks for it.
                ShareLink(item: TimingsExport(session), preview: SharePreview("VoiceAI timings")) {
                    Label("Export timings", systemImage: "square.and.arrow.up")
                }
            }
        }
        .overlay(alignment: .bottom) {
            if let notice = player.notice {
                Text(notice)
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.thinMaterial, in: Capsule())
                    .padding(.bottom, 24)
                    .transition(.opacity)
            }
        }
        .animation(.default, value: player.notice)
        .task(id: session.finalWordsJSON) { load() }
        .onDisappear { player.stop() }
    }

    private func load() {
        live = session.liveResult
        final = session.finalResult
    }

    // MARK: - Transcript

    @ViewBuilder
    private var transcriptSections: some View {
        if let final {
            if let warning = session.errorMessage {
                Section {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote).foregroundStyle(.orange)
                }
            }
            if let rec = session.reconciliation {
                Section {
                    Text("Live vs final: \(rec.percentChanged, format: .number.precision(.fractionLength(1)))% of words changed speaker")
                        .font(.headline)
                    Text("\(rec.changedWords) of \(rec.comparedWords) compared words · \(rec.unpairedLiveWords) live-only, \(rec.unpairedFinalWords) final-only · \(rec.splitFinalSpeakers) speaker(s) shown under two live labels")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            speakersSection(final)
            Section("Transcript") {
                ForEach(Array(final.transcript.turns.enumerated()), id: \.offset) { _, turn in
                    TurnRow(name: displayName(turn.speaker, final), color: SpeakerStyle.color(turn.speaker),
                            start: turn.start, text: turn.text)
                }
            }
        } else {
            Section {
                switch recorder.state {
                case .processing(let step) where recorder.activeSessionID == session.id:
                    HStack { ProgressView(); Text("Careful pass: \(step)") }
                default:
                    if let error = session.errorMessage { Text(error).foregroundStyle(.red) }
                    Button("Run careful pass") {
                        Task {
                            await recorder.runCarefulPass(session, context: context)
                            load()
                        }
                    }
                    .disabled(recorder.isBusy || !FileManager.default.fileExists(atPath: session.audioURL.path))
                }
            } footer: {
                Text("Showing the live transcript. The careful pass corrects speakers and words.")
            }
            if let live {
                Section("Live transcript") {
                    ForEach(Array(TranscriptAligner.turns(from: live.words).enumerated()), id: \.offset) { _, turn in
                        TurnRow(name: SpeakerStyle.liveName(turn.speaker, names: live.names),
                                color: SpeakerStyle.color(turn.speaker), start: turn.start, text: turn.text)
                    }
                }
            }
        }
    }

    private func speakersSection(_ final: OfflineResult) -> some View {
        Section {
            ForEach(final.speakers, id: \.label) { speaker in
                speakerRow(speaker)
            }
        } header: {
            Text("Speakers")
        } footer: {
            if let note = Self.oneVoiceNote(finalSpeakers: final.speakers.count,
                                            liveSpeakers: Set(live?.segments.map(\.speaker) ?? []).count) {
                Text(note)
            }
        }
    }

    /// Explains a single-speaker result, which surprises people who know two of them talked.
    static func oneVoiceNote(finalSpeakers: Int, liveSpeakers: Int) -> String? {
        switch finalSpeakers {
        case 0:
            return "No speech was found in this recording."
        case 1 where liveSpeakers > 1:
            return "Only one voice was found, but the live pass heard \(liveSpeakers). Two people can be merged into one when their voices are similar, one of them spoke only briefly, or the audio came through a loudspeaker."
        case 1:
            return "Only one voice was found. If more people spoke, they may have spoken too briefly or sounded too alike to separate."
        default:
            return nil
        }
    }

    @ViewBuilder
    private func speakerRow(_ speaker: FinalSpeaker) -> some View {
        let assigned = session.assignedNames[speaker.label]
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                SpeakerChip(name: assigned ?? speaker.displayName, color: SpeakerStyle.color(speaker.label))
                Text("\(speaker.soloSeconds, format: .number.precision(.fractionLength(0))) s solo")
                    .font(.caption).foregroundStyle(.secondary)
                if let score = speaker.score {
                    Text("match \(score, format: .number.precision(.fractionLength(2)))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let sample = speaker.sample {
                    Button {
                        player.toggle(id: speaker.label, url: session.audioURL, range: sample)
                    } label: {
                        Image(systemName: player.playingID == speaker.label ? "stop.circle" : "play.circle")
                            .font(.title2)
                    }
                    .buttonStyle(.borderless)
                }
            }
            if speaker.person == nil, assigned == nil {
                if speaker.voiceprint != nil, speaker.soloSeconds >= Self.minNamingSeconds {
                    HStack {
                        TextField("Name", text: binding(speaker.label))
                            .textFieldStyle(.roundedBorder)
                            .textInputAutocapitalization(.words)
                            .submitLabel(.done)
                            .onSubmit { save(speaker) }
                        Button("Save") { save(speaker) }
                            .buttonStyle(.bordered)
                            .disabled((draftNames[speaker.label] ?? "").trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                } else {
                    Text("Too little solo speech to learn this voice (needs 3 s).")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func binding(_ label: String) -> Binding<String> {
        Binding(get: { draftNames[label] ?? "" }, set: { draftNames[label] = $0 })
    }

    /// Saves the voice under the typed name (merging into an existing person of that name).
    private func save(_ speaker: FinalSpeaker) {
        let name = (draftNames[speaker.label] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let vp = speaker.voiceprint else { return }
        if let existing = people.first(where: { $0.name == name }), existing.vector.count == vp.count {
            existing.vector = Chunking.average([existing.vector, vp])
        } else {
            context.insert(Person(name: name, voiceprint: vp))
        }
        var names = session.assignedNames
        names[speaker.label] = name
        session.assignedNames = names
        try? context.save()
        draftNames[speaker.label] = nil
    }

    private func displayName(_ label: String?, _ final: OfflineResult) -> String {
        guard let label else { return "…" }
        if let assigned = session.assignedNames[label] { return assigned }
        return final.speakers.first { $0.label == label }?.displayName ?? label
    }

}

/// The Share button's JSON file, built only when the share sheet requests it.
struct TimingsExport: Transferable {
    let export: SessionExport

    init(_ session: Session) {
        export = SessionExport(date: session.date, audioSeconds: session.duration, timings: session.timings,
                               reconciliation: session.reconciliation,
                               percentWordsChangedSpeaker: session.reconciliation?.percentChanged)
    }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .json) { item in
            SentTransferredFile(try item.write())
        }
    }

    private func write() throws -> URL {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(export)
        let stamp = export.date.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))
            .replacingOccurrences(of: ":", with: "")
        let url = URL.temporaryDirectory.appending(path: "voiceai-timings-\(stamp).json")
        try data.write(to: url)
        return url
    }
}

/// Timing tab: live latencies, live model loading, after-session stages and real-time factor.
private struct TimingSections: View {
    let timings: SessionTimings?
    let reconciliation: Reconciliation?

    var body: some View {
        if let t = timings {
            Section {
                ForEach(liveRows(t.live), id: \.title) { row in
                    summaryRow(row.title, row.summary)
                }
            } header: {
                Text("Live (\(t.liveCaptioner), \(t.liveDiarizer))")
            } footer: {
                Text("Median · p90 · max, in seconds. Caption and speaker-label delays are measured from the end of each word.")
            }
            if !t.liveLoadSeconds.isEmpty {
                Section("Live model loading") {
                    ForEach(t.liveLoadSeconds.sorted(by: { $0.key < $1.key }), id: \.key) { name, seconds in
                        LabeledContent(name, value: seconds, format: .number.precision(.fractionLength(2)))
                    }
                }
            }
            Section {
                if t.offlineStages.isEmpty {
                    Text("Careful pass has not run.").foregroundStyle(.secondary)
                }
                ForEach(t.offlineStages, id: \.stage) { stage in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(stage.stage.capitalized)
                            Spacer()
                            Text("\(stage.processingSeconds, format: .number.precision(.fractionLength(2))) s")
                                .monospacedDigit()
                        }
                        HStack {
                            if let load = stage.loadSeconds {
                                Text("load \(load, format: .number.precision(.fractionLength(2))) s")
                            }
                            Spacer()
                            if stage.processingSeconds > 0 {
                                Text("\(stage.rtfx, format: .number.precision(.fractionLength(0)))× real time")
                            }
                        }
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                if let speedup = t.offlineSpeedup {
                    LabeledContent("All stages",
                                   value: "\(t.offlineProcessingSeconds.formatted(.number.precision(.fractionLength(1)))) s · \(speedup.formatted(.number.precision(.fractionLength(0))))× real time")
                }
                if let wall = t.offlineWallSeconds {
                    LabeledContent("Wall clock incl. loading", value: "\(wall.formatted(.number.precision(.fractionLength(1)))) s")
                }
            } header: {
                Text("After the session (\(t.audioSeconds.formatted(.number.precision(.fractionLength(0)))) s of audio)")
            }
            if let settings = t.settings, !settings.isEmpty {
                Section("Settings") {
                    ForEach(settings.sorted(by: { $0.key < $1.key }), id: \.key) { key, value in
                        LabeledContent(key, value: value)
                    }
                }
            }
            if let r = reconciliation {
                Section("Live vs final") {
                    LabeledContent("Words that changed speaker", value: "\(r.percentChanged.formatted(.number.precision(.fractionLength(1))))%")
                    LabeledContent("Compared words", value: "\(r.comparedWords) of \(r.pairedWords) matched")
                    LabeledContent("Final speakers split across live labels", value: "\(r.splitFinalSpeakers)")
                    LabeledContent("Live words / final words", value: "\(r.liveWords) / \(r.finalWords)")
                }
            }
        } else {
            Section { Text("No timings recorded.").foregroundStyle(.secondary) }
        }
    }

    private struct Row { let title: String; let summary: LatencyLog.Summary? }

    private func liveRows(_ log: LatencyLog) -> [Row] {
        [
            Row(title: "Caption delay", summary: LatencyLog.summarize(log.captionDelays)),
            Row(title: "Speaker-label delay", summary: LatencyLog.summarize(log.speakerLabelDelays)),
            Row(title: "Name guess time", summary: LatencyLog.summarize(log.nameGuessSeconds)),
            Row(title: "Caption model per buffer", summary: LatencyLog.summarize(log.captionChunkSeconds)),
            Row(title: "Speaker model per buffer", summary: LatencyLog.summarize(log.diarizerChunkSeconds)),
        ]
    }

    @ViewBuilder
    private func summaryRow(_ title: String, _ s: LatencyLog.Summary?) -> some View {
        HStack {
            Text(title)
            Spacer()
            if let s {
                Text("\(f(s.median)) · \(f(s.p90)) · \(f(s.max))").monospacedDigit().foregroundStyle(.secondary)
            } else {
                Text("—").foregroundStyle(.secondary)
            }
        }
    }

    private func f(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(2))) }
}
