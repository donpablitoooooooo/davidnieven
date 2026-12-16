import SwiftUI

@main
struct SkiTrackerApp: App {
    @StateObject private var tracker = SkiTracker.makeDefault()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(tracker)
        }
        .onChange(of: scenePhase) { _, newPhase in
            // Scrivi su disco quando l'app esce dal primo piano
            if newPhase == .background { tracker.flush() }
        }
    }
}
