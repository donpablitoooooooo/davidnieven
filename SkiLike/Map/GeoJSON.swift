import Foundation

/// Conversione in GeoJSON per la mappa web. Coordinate in ordine [lon, lat].
enum GeoJSON {
    static func pistes(_ features: [SkiFeature]) -> Data {
        collection(features.map { f in
            var props: [String: Any] = ["kind": f.kind.rawValue]
            if let n = f.name { props["name"] = n }
            if let d = f.difficulty { props["difficulty"] = d }
            if let l = f.liftType { props["liftType"] = l }
            return feature(props, ["type": "LineString", "coordinates": f.coords.map { [$0.lon, $0.lat] }])
        })
    }

    static func land(_ features: [LandFeature]) -> Data {
        collection(features.map { f in
            feature(["kind": f.kind.rawValue],
                    ["type": "Polygon", "coordinates": [f.ring.map { [$0.lon, $0.lat] }]])
        })
    }

    static func labels(_ labels: [LabelFeature]) -> Data {
        collection(labels.map { l in
            var props: [String: Any] = ["kind": l.kind.rawValue, "name": l.name]
            if let e = l.ele { props["ele"] = e }
            if let r = l.rank { props["rank"] = r }
            return feature(props, ["type": "Point", "coordinates": [l.coord.lon, l.coord.lat]])
        })
    }

    /// La traccia di una giornata, un LineString per ogni discesa o risalita.
    static func track(_ points: [TrackPoint]) -> Data {
        let segments = DayAnalyzer.segments(points).filter { $0.phase != .stationary && $0.points.count > 1 }
        return collection(segments.map { seg in
            feature(["phase": seg.phase == .lift ? "lift" : "downhill"],
                    ["type": "LineString", "coordinates": seg.points.map { [$0.longitude, $0.latitude] }])
        })
    }

    private static func feature(_ props: [String: Any], _ geometry: [String: Any]) -> [String: Any] {
        ["type": "Feature", "properties": props, "geometry": geometry]
    }

    private static func collection(_ features: [[String: Any]]) -> Data {
        let obj: [String: Any] = ["type": "FeatureCollection", "features": features]
        return (try? JSONSerialization.data(withJSONObject: obj)) ?? Data()
    }
}
