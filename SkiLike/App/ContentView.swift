import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var tracker: Tracker
    @EnvironmentObject private var areas: AreaStore
    @State private var exportURL: URL?
    @State private var showSummary = false

    var body: some View {
        VStack(spacing: 24) {
            Text("Ski Like")
                .font(.headline)
                .foregroundStyle(.secondary)

            Text(phaseLabel)
                .font(.largeTitle.bold())

            if tracker.isTracking {
                VStack(spacing: 8) {
                    Label(String(format: "%.2f m/s verticali", tracker.verticalSpeed),
                          systemImage: "arrow.up.arrow.down")
                    Label("\(tracker.pointCount) punti", systemImage: "point.topleft.down.curvedto.point.bottomright.up")
                }
                .font(.title3)
                .foregroundStyle(.secondary)
            }

            Button(tracker.isTracking ? "Fine giornata" : "Inizia la giornata") {
                if tracker.isTracking {
                    tracker.stop()
                } else {
                    exportURL = nil
                    tracker.start()
                }
            }
            .font(.title2.bold())
            .buttonStyle(.borderedProminent)
            .tint(tracker.isTracking ? .red : .blue)

            if !tracker.isTracking, let s = tracker.lastSummary {
                Button {
                    showSummary = true
                } label: {
                    Label("\(s.verdict.emoji) Ultimo verdetto: \(s.verdict.score)/100", systemImage: "rosette")
                }
            }

            if let err = tracker.lastError {
                Text(err).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
            }
        }
        .padding()
        .sheet(isPresented: $showSummary) {
            if let s = tracker.lastSummary {
                NavigationStack {
                    SummaryView(summary: s, exportURL: exportURL, sessionId: tracker.lastSummarySession)
                }
                .environmentObject(tracker)
                .environmentObject(areas)
                .presentationDragIndicator(.visible)
            }
        }
        // Appena la giornata si chiude (a mano o in automatico) mostra il verdetto
        .onChange(of: tracker.lastFinishedSession) { _, id in
            guard id != nil else { return }
            prepareExport()
            showSummary = tracker.lastSummary != nil
        }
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
