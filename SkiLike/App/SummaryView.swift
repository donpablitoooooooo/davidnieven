import SwiftUI

/// Il verdetto di fine giornata.
struct SummaryView: View {
    let summary: DaySummary
    var exportURL: URL?
    var sessionId: Int64?

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Text(summary.verdict.emoji).font(.system(size: 72))
                Text(summary.verdict.title).font(.largeTitle.bold()).multilineTextAlignment(.center)
                Text("\(summary.verdict.score)/100")
                    .font(.system(size: 56, weight: .heavy, design: .rounded))
                    .foregroundStyle(.tint)
                Text(summary.verdict.comment)
                    .font(.title3).multilineTextAlignment(.center).foregroundStyle(.secondary)

                if let id = sessionId {
                    NavigationLink {
                        DayMapView(sessionId: id)
                    } label: {
                        Label("Vedi la giornata sulla mappa", systemImage: "map")
                            .font(.headline)
                    }
                    .buttonStyle(.borderedProminent)
                }

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    stat("Discese", "\(summary.runs)", "figure.skiing.downhill")
                    stat("Risalite", "\(summary.lifts)", "cablecar")
                    stat("Dislivello", "\(Int(summary.verticalDown)) m", "arrow.down.right")
                    stat("Distanza in pista", String(format: "%.1f km", summary.skiDistance / 1000), "point.topleft.down.curvedto.point.bottomright.up")
                    stat("Velocità max", "\(Int(summary.maxSpeedKmh)) km/h", "speedometer")
                    stat("Velocità media", "\(Int(summary.avgRunSpeedKmh)) km/h", "gauge.with.dots.needle.33percent")
                    stat("Sugli sci", duration(summary.skiTime), "snowflake")
                    stat("Sugli impianti", duration(summary.liftTime), "chair.lounge")
                    stat("Fermo", duration(summary.stoppedTime), "cup.and.saucer")
                    stat("Discesa più lunga", "\(Int(summary.longestRunDrop)) m", "mountain.2")
                }

                Text("\(summary.start.formatted(date: .abbreviated, time: .shortened)) – \(summary.end.formatted(date: .omitted, time: .shortened))")
                    .font(.footnote).foregroundStyle(.secondary)

                if let url = exportURL {
                    ShareLink(item: url) { Label("Esporta GPX", systemImage: "square.and.arrow.up") }
                }
            }
            .padding()
        }
    }

    private func stat(_ label: String, _ value: String, _ icon: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon).foregroundStyle(.secondary)
            Text(value).font(.title3.bold())
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }

    private func duration(_ t: TimeInterval) -> String {
        let m = Int(t / 60)
        return m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m"
    }
}
