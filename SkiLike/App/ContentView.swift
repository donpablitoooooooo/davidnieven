import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var tracker: Tracker
    @State private var exportURL: URL?

    var body: some View {
        VStack(spacing: 24) {
            Text("Ski Like")
                .font(.headline)
                .foregroundStyle(.secondary)

            Text(phaseLabel)
                .font(.largeTitle.bold())

            VStack(spacing: 8) {
                Label(String(format: "%.2f m/s verticali", tracker.verticalSpeed),
                      systemImage: "arrow.up.arrow.down")
                Label("\(tracker.pointCount) punti", systemImage: "point.topleft.down.curvedto.point.bottomright.up")
            }
            .font(.title3)
            .foregroundStyle(.secondary)

            Button(tracker.isTracking ? "Stop" : "Start") {
                if tracker.isTracking {
                    tracker.stop()
                    prepareExport()
                } else {
                    exportURL = nil
                    tracker.start()
                }
            }
            .font(.title2.bold())
            .buttonStyle(.borderedProminent)
            .tint(tracker.isTracking ? .red : .blue)

            if let url = exportURL {
                ShareLink(item: url) { Label("Esporta GPX", systemImage: "square.and.arrow.up") }
            }

            if let err = tracker.lastError {
                Text(err).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
            }
        }
        .padding()
    }

    private var phaseLabel: String {
        guard tracker.isTracking else { return "Pronto" }
        switch tracker.phase {
        case .downhill: return "⛷️ In pista"
        case .lift: return "🚡 Impianto"
        case .stationary: return "⏸️ Fermo"
        case .unknown: return "📡 Avvio…"
        }
    }

    private func prepareExport() {
        guard let id = tracker.lastFinishedSession else { return }
        do { exportURL = try tracker.exportGPX(session: id) }
        catch { tracker.lastError = "Export: \(error)" }
    }
}
