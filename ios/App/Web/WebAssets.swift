import Foundation
import WebKit

/// Bytes waiting for the page: fetched once from the page's own origin at transfer/<token>, or read in
/// Base64 parts. Mirrors the Outbox in android/java/MainActivity.java.
final class Outbox {
    private let lock = NSLock()
    private var bytes: Data?
    private var token: String?

    func offer(_ value: Data) -> String {
        lock.lock(); defer { lock.unlock() }
        bytes = value
        let fresh = UUID().uuidString.lowercased()
        token = fresh
        return fresh
    }

    func take(_ requested: String) -> Data? {
        lock.lock(); defer { lock.unlock() }
        guard let token, token == requested else { return nil }
        let out = bytes
        bytes = nil
        self.token = nil
        return out
    }

    func part(_ offset: Int) throws -> String {
        lock.lock(); defer { lock.unlock() }
        guard let bytes, offset >= 0, offset < bytes.count else { throw HostError("The transfer expired. Retry.") }
        let length = min(196_608, bytes.count - offset)
        let start = bytes.startIndex + offset
        let part = bytes.subdata(in: start..<(start + length)).base64EncodedString()
        if offset + length == bytes.count {
            self.bytes = nil
            token = nil
        }
        return part
    }

    func clear() {
        lock.lock(); defer { lock.unlock() }
        bytes = nil
        token = nil
    }
}

/// The page's single offline origin, eh-app://localhost/. "localhost" makes it a secure context (Web Crypto in
/// the worker). Only the bundled files are served; everything else is refused.
final class WebAssets: NSObject, WKURLSchemeHandler {
    static let scheme = "eh-app"
    static let origin = "eh-app://localhost"
    static let page = URL(string: origin + "/index.html")!
    private static let types = ["index.html": "text/html", "app.css": "text/css", "app.js": "text/javascript",
                                "worker.js": "text/javascript", "analysis.js": "text/javascript", "notices.txt": "text/plain"]
    let outbox: Outbox

    init(outbox: Outbox) {
        self.outbox = outbox
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, url.scheme == Self.scheme, url.host == "localhost",
              (task.request.httpMethod ?? "GET") == "GET" else { return respond(task, status: 403) }
        let path = url.path
        if path.hasPrefix("/transfer/"), let bytes = outbox.take(String(path.dropFirst("/transfer/".count))) {
            return respond(task, status: 200, type: "application/octet-stream", body: bytes)
        }
        let name = String(path.dropFirst())
        if let type = Self.types[name], let file = Bundle.main.url(forResource: name, withExtension: nil, subdirectory: "web"),
           let body = try? Data(contentsOf: file, options: .mappedIfSafe) {
            return respond(task, status: 200, type: type + (type.hasPrefix("text/") ? "; charset=utf-8" : ""), body: body)
        }
        respond(task, status: 403)
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}

    private func respond(_ task: WKURLSchemeTask, status: Int, type: String = "text/plain; charset=utf-8", body: Data = Data()) {
        let url = task.request.url ?? Self.page
        let headers = ["Content-Type": type, "Content-Length": String(body.count), "Cache-Control": "no-store"]
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) else { return }
        task.didReceive(response)
        task.didReceive(body)
        task.didFinish()
    }
}
