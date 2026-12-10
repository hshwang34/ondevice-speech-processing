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
            if let start = recorder.startDate {
                TimelineView(.periodic(from: start, by: 1)) { context in
                    Text(Duration.seconds(context.date.timeIntervalSince(start)), format: .time(pattern: .minuteSecond))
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
