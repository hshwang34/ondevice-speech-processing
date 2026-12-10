import SpeakerKit
import SwiftData
import SwiftUI

/// Sessions list: record a new one, open or delete past ones.
struct SessionsView: View {
    @Environment(\.modelContext) private var context
    @Environment(RecordingController.self) private var recorder
    @Query(sort: \Session.date, order: .reverse) private var sessions: [Session]
    @AppStorage("liveDiarizer") private var liveDiarizer = LiveEngineChoice.lseend.rawValue
    @State private var path: [UUID] = []
    @State private var recording = false

    var body: some View {
        NavigationStack(path: $path) {
            List {
                ForEach(sessions) { session in
                    NavigationLink(value: session.id) { SessionRow(session: session) }
                        .deleteDisabled(recorder.activeSessionID == session.id)
                }
                .onDelete(perform: delete)
            }
            .overlay {
                if sessions.isEmpty {
                    ContentUnavailableView("No sessions yet", systemImage: "waveform",
                                           description: Text("Tap Record to capture a conversation."))
                }
            }
            .navigationTitle("Sessions")
            .navigationDestination(for: UUID.self) { id in
                if let session = sessions.first(where: { $0.id == id }) {
                    SessionDetailView(session: session)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Picker("Live speakers", selection: $liveDiarizer) {
                            ForEach(LiveEngineChoice.allCases) { Text($0.title).tag($0.rawValue) }
                        }
                    } label: {
                        Label("Live speaker model", systemImage: "slider.horizontal.3")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        recording = true
                    } label: {
                        Label("Record", systemImage: "record.circle")
                    }
                    .disabled(recorder.isBusy)
                }
            }
            .alert("Recording stopped early", isPresented: Binding(
                get: { recorder.notice != nil && !recording },
                set: { if !$0 { recorder.notice = nil } })
            ) {
                Button("OK", role: .cancel) { recorder.notice = nil }
            } message: {
                Text(recorder.notice ?? "")
            }
            .fullScreenCover(isPresented: $recording, onDismiss: openLastSession) {
                RecordView(engine: (LiveEngineChoice(rawValue: liveDiarizer) ?? .lseend).engine)
            }
        }
    }

    private func openLastSession() {
        if let id = recorder.lastSessionID, sessions.contains(where: { $0.id == id }) {
            path = [id]
        }
    }

    private func delete(_ offsets: IndexSet) {
        for i in offsets {
            let session = sessions[i]
            // Never delete the session being recorded or processed (its file is still in use).
            guard session.id != recorder.activeSessionID else { continue }
            try? FileManager.default.removeItem(at: session.audioURL)
            context.delete(session)
        }
        try? context.save()
    }
}

/// The live speaker model to use, stored in settings.
enum LiveEngineChoice: String, CaseIterable, Identifiable {
    case lseend, sortformer

    var id: String { rawValue }
    var title: String {
        switch self {
        case .lseend: "LS-EEND (up to 10 speakers)"
        case .sortformer: "Sortformer (up to 4 speakers)"
        }
    }
    var engine: LiveDiarizer.Engine {
        switch self {
        case .lseend: .default
        case .sortformer: .sortformer
        }
    }
}

private struct SessionRow: View {
    let session: Session

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(session.date, format: .dateTime.day().month().hour().minute())
            HStack(spacing: 6) {
                Text(Duration.seconds(session.duration), format: .time(pattern: .minuteSecond))
                    .monospacedDigit()
                Text("·")
                Text(statusText)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private var statusText: String {
        switch session.status {
        case .recording: "Recording interrupted"
        case .processing: "Careful pass not finished"
        case .done: "Done"
        case .failed: "Failed"
        }
    }
}
