import SwiftUI
import WebKit

/// Mappa 3D offline: MapLibre GL JS (BSD) in una WKWebView.
/// La pagina e i dati arrivano solo da file locali, serviti sullo schema `skimap://local/…`:
///   /app/…   → pagina e libreria nel bundle (cartella Web)
///   /area/…  → aree scaricate (AreaStore.baseDir)
///   /tmp/…   → tracce delle giornate (AreaStore.tmpDir)
struct SkiMapView: UIViewRepresentable {
    let areaId: UUID
    var trackFile: String?
    var threeD: Bool = true
    var onMessage: (String) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(onMessage: onMessage) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(LocalFileSchemeHandler(), forURLScheme: LocalFileSchemeHandler.scheme)
        config.userContentController.add(WeakMessageHandler(context.coordinator), name: "skimap")

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.isOpaque = false
        webView.backgroundColor = .systemBackground
        if #available(iOS 16.4, *) { webView.isInspectable = true }   // debug da Safari → Sviluppo

        var c = URLComponents()
        c.scheme = LocalFileSchemeHandler.scheme
        c.host = "local"
        c.path = "/app/index.html"
        c.queryItems = [
            URLQueryItem(name: "area", value: areaId.uuidString),
            URLQueryItem(name: "mode", value: threeD ? "3d" : "2d"),
            URLQueryItem(name: "root", value: "\(LocalFileSchemeHandler.scheme)://local")
        ] + (trackFile.map { [URLQueryItem(name: "track", value: $0)] } ?? [])
        if let url = c.url { webView.load(URLRequest(url: url)) }
        context.coordinator.lastThreeD = threeD
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        guard context.coordinator.lastThreeD != threeD else { return }
        context.coordinator.lastThreeD = threeD
        webView.evaluateJavaScript("window.setMode3D && window.setMode3D(\(threeD))")
    }

    final class Coordinator: NSObject, WKScriptMessageHandler {
        var lastThreeD = true
        let onMessage: (String) -> Void
        init(onMessage: @escaping (String) -> Void) { self.onMessage = onMessage }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            let text = "\(message.body)"
            print("[skimap] \(text)")
            onMessage(text)
        }
    }
}

/// Evita il ciclo di riferimenti tra WKUserContentController e il coordinator.
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        target?.userContentController(c, didReceive: m)
    }
}

/// Serve file locali alla WebView. Un solo host, così tutto è "stessa origine".
final class LocalFileSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "skimap"

    private static var roots: [String: URL] {
        var r = ["area": AreaStore.baseDir, "tmp": AreaStore.tmpDir]
        if let web = Bundle.main.url(forResource: "Web", withExtension: nil) { r["app"] = web }
        return r
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        let parts = url.path.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2, let root = Self.roots[parts[0]] else {
            return respond(task, url: url, status: 404, data: Data())
        }
        let rootPath = root.standardizedFileURL.path
        let file = root.appendingPathComponent(parts[1]).standardizedFileURL
        guard file.path.hasPrefix(rootPath + "/"),               // niente "../"
              let data = try? Data(contentsOf: file) else {
            return respond(task, url: url, status: 404, data: Data())
        }
        respond(task, url: url, status: 200, data: data, mime: Self.mime(file.pathExtension))
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}

    private func respond(_ task: WKURLSchemeTask, url: URL, status: Int, data: Data,
                         mime: String = "text/plain") {
        let headers = ["Content-Type": mime,
                       "Content-Length": "\(data.count)",
                       "Access-Control-Allow-Origin": "*",
                       "Cache-Control": "no-cache"]
        guard let response = HTTPURLResponse(url: url, statusCode: status,
                                             httpVersion: "HTTP/1.1", headerFields: headers) else { return }
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    private static func mime(_ ext: String) -> String {
        switch ext.lowercased() {
        case "html": return "text/html; charset=utf-8"
        case "js": return "application/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json", "geojson": return "application/json"
        case "png": return "image/png"
        default: return "application/octet-stream"
        }
    }
}
