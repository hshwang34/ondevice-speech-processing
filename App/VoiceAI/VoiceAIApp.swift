import SwiftData
import SwiftUI

@main
struct VoiceAIApp: App {
    @State private var setup = SetupModel()
    @State private var recorder = RecordingController()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(setup)
                .environment(recorder)
        }
        .modelContainer(for: [Session.self, Person.self])
    }
}

struct RootView: View {
    @Environment(SetupModel.self) private var setup

    var body: some View {
        if setup.ready {
            TabView {
                SessionsView()
                    .tabItem { Label("Sessions", systemImage: "waveform") }
                PeopleView()
                    .tabItem { Label("People", systemImage: "person.2") }
            }
        } else {
            SetupView()
        }
    }
}
