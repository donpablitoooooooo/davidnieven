import SwiftUI

@main
struct SkiLikeApp: App {
    @StateObject private var tracker = Tracker.makeDefault()
    @StateObject private var areas = AreaStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            TabView {
                ContentView()
                    .tabItem { Label("Giornata", systemImage: "figure.skiing.downhill") }
                ExploreView()
                    .tabItem { Label("Esplora", systemImage: "map") }
            }
            .environmentObject(tracker)
            .environmentObject(areas)
        }
        .onChange(of: scenePhase) { _, newPhase in
            // Scrivi su disco quando l'app esce dal primo piano
            if newPhase == .background { tracker.flush() }
        }
    }
}
