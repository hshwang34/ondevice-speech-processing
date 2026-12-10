import SwiftUI

/// First launch: download every model once, with progress.
struct SetupView: View {
    @Environment(SetupModel.self) private var setup

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("VoiceAI runs entirely on this iPhone. It needs to download its speech models once (several hundred MB, Wi-Fi recommended). After that it works offline.")
                        .font(.callout)
                }
                Section {
                    ProgressView(value: setup.overallFraction) {
                        Text(setup.running ? "Downloading and preparing models" : "Models")
                    } currentValueLabel: {
                        Text(setup.overallFraction, format: .percent.precision(.fractionLength(0)))
                    }
                    ForEach(Array(setup.stepTitles.enumerated()), id: \.offset) { index, title in
                        HStack {
                            Text(title)
                            Spacer()
                            stepStatus(index)
                        }
                    }
                }
                if let error = setup.errorMessage {
                    Section {
                        Text(error).foregroundStyle(.red)
                        Button("Try again") { Task { await setup.run() } }
                    }
                }
            }
            .navigationTitle("Setup")
            .task { await setup.run() }
        }
    }

    @ViewBuilder
    private func stepStatus(_ index: Int) -> some View {
        if index < setup.stepIndex || (index == setup.stepIndex && setup.stepFraction >= 1) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        } else if index == setup.stepIndex, setup.running {
            Text(setup.stepFraction, format: .percent.precision(.fractionLength(0)))
                .monospacedDigit().foregroundStyle(.secondary)
        } else {
            Image(systemName: "circle").foregroundStyle(.tertiary)
        }
    }
}
