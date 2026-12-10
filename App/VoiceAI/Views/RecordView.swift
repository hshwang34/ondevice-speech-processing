import SpeakerKit
import SwiftUI

/// Live session: captions grouped into speaker turns, elapsed time, Stop. After Stop it shows the
/// careful pass's progress and closes itself when the session is saved.
struct RecordView: View {
    let engine: LiveDiarizer.Engine

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(RecordingController.self) private var recorder
    @State private var started = false

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Recording")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if case .failed = recorder.state {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close") {
                                recorder.reset()
                                dismiss()
                            }
                        }
                    }
                }
        }
        .interactiveDismissDisabled(recorder.isBusy)
        .task {
            guard !started else { return }
            started = true
            await recorder.start(context: context, engine: engine)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch recorder.state {
        case .idle, .preparing:
            if started && recorder.state == .idle {
                Color.clear.onAppear { dismiss() }
            } else {
                ProgressView("Loading live models…")
            }
        case .recording:
            VStack(spacing: 0) {
                warnings
                captions
                controls
            }
        case .processing(let step):
            VStack(spacing: 16) {
                ProgressView()
                Text("Careful pass").font(.headline)
                Text(step).foregroundStyle(.secondary)
                Text("The corrected transcript replaces the live one when this finishes.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .padding()
        case .failed(let message):
            ContentUnavailableView("Something went wrong", systemImage: "exclamationmark.triangle",
                                   description: Text(message))
        }
    }

    /// Live model failures and lost audio, shown while recording continues.
    @ViewBuilder
    private var warnings: some View {
        if let error = recorder.liveError {
            banner(error + " Recording continues; the careful pass after Stop is not affected.")
        }
        if recorder.droppedAudioSeconds > 0 {
            banner("\(recorder.droppedAudioSeconds.formatted(.number.precision(.fractionLength(1)))) s of audio could not be converted and was replaced by silence.")
        }
    }

    private func banner(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.footnote)
            .foregroundStyle(.orange)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(.orange.opacity(0.12))
    }

    private var turns: [Turn] {
        TranscriptAligner.turns(from: recorder.snapshot?.words ?? [])
    }

    private var captions: some View {
        let names = recorder.snapshot?.names ?? [:]
        return ScrollViewReader { proxy in
            List {
                ForEach(Array(turns.enumerated()), id: \.offset) { index, turn in
                    TurnRow(name: SpeakerStyle.liveName(turn.speaker, names: names),
                            color: SpeakerStyle.color(turn.speaker), start: turn.start, text: turn.text)
                        .id(index)
                }
                if turns.isEmpty {
                    Text("Listening… start talking.").foregroundStyle(.secondary)
                }
            }
            .listStyle(.plain)
            .onChange(of: turns.count + (turns.last?.text.count ?? 0)) {
                if !turns.isEmpty { proxy.scrollTo(turns.count - 1, anchor: .bottom) }
            }
        }
    }

    private var controls: some View {
        VStack(spacing: 8) {
            if let clock = recorder.clock {
                TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                    Text(Duration.seconds(clock.now()), format: .time(pattern: .minuteSecond))
                        .font(.title2.monospacedDigit())
                }
            }
            Button(role: .destructive) {
                Task { await recorder.stop(context: context) }
            } label: {
                Label("Stop", systemImage: "stop.circle.fill")
                    .font(.title3.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            Text(engine.name).font(.caption2).foregroundStyle(.secondary)
        }
        .padding()
        .background(.bar)
    }
}
