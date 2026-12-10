import Foundation
import Observation
import SpeakerKit

/// First-launch model download. FluidAudio caches the models, so this runs once; afterwards the app
/// works offline. `ready` is remembered in UserDefaults.
@MainActor
@Observable
final class SetupModel {
    private static let readyKey = "modelsReady.v1"

    private(set) var ready = UserDefaults.standard.bool(forKey: SetupModel.readyKey)
    private(set) var running = false
    private(set) var stepIndex = 0
    private(set) var stepFraction = 0.0
    private(set) var errorMessage: String?

    let stepTitles = ModelSetup.steps.map(\.title)

    var overallFraction: Double {
        guard !stepTitles.isEmpty else { return 1 }
        return (Double(stepIndex) + stepFraction) / Double(stepTitles.count)
    }

    func run() async {
        guard !running else { return }
        running = true
        errorMessage = nil
        defer { running = false }
        do {
            try await ModelSetup.downloadAll { index, fraction in
                Task { @MainActor in
                    self.stepIndex = index
                    self.stepFraction = min(max(fraction, 0), 1)
                }
            }
            UserDefaults.standard.set(true, forKey: Self.readyKey)
            ready = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
