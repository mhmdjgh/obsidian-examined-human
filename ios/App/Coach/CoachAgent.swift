import Foundation

/// The coach's network access (android/kotlin/.../CoachAgent.kt). The page never sees an API key: the person
/// types it into a native dialog, it is kept in the keychain, and it is attached only to requests for the
/// exact https origin it was saved for. The web view itself stays offline.
enum CoachAgent {
    private static let maxBody = 4 * 1024 * 1024
    private static let maxError = 64 * 1024
    private static let maxReply = 16 * 1024 * 1024
    private static let lock = NSLock()
    private static var open: [Int: Task<Void, Never>] = [:]
    private static var cancelled: Set<Int> = []

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.waitsForConnectivity = false
        // Idle time while waiting for the reply or between streamed parts, like Android's read timeout.
        configuration.timeoutIntervalForRequest = 90
        configuration.timeoutIntervalForResource = 15 * 60
        return URLSession(configuration: configuration)
    }()

    /// https://host[:port], or an error for anything else.
    static func origin(_ raw: String) throws -> String {
        guard let parts = URLComponents(string: DatabaseFiles.javaTrim(raw)), parts.scheme?.lowercased() == "https",
              var host = parts.host?.lowercased(), !host.trimmingCharacters(in: .whitespaces).isEmpty,
              parts.user == nil, parts.password == nil else { throw HostError("Use an https address.") }
        if host.contains(":") && !host.hasPrefix("[") { host = "[\(host)]" }
        let port = parts.port.flatMap { $0 == 443 ? nil : $0 }
        return "https://" + host + (port.map { ":\($0)" } ?? "")
    }

    /// Which origins have a key, with the key's last four characters so the person can tell keys apart.
    static func state() -> [String: Any] {
        ["keys": KeyStore.hints()]
    }

    static func saveKey(_ typed: String, for target: String) throws -> Any {
        let key = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (8...4096).contains(key.utf16.count), !key.unicodeScalars.contains(where: { $0.properties.isWhitespace || $0.value < 32 }) else {
            throw HostError("That does not look like an API key.")
        }
        try KeyStore.save(key, origin: target)
        return state()
    }

    static func forget(_ msg: [String: Any]) throws -> Any {
        let target = msg["baseUrl"] as? String ?? ""
        if target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { KeyStore.remove(nil) } else { KeyStore.remove(try origin(target)) }
        return state()
    }

    static func cancel(_ msg: [String: Any]) -> Bool {
        let stream = Bridge.int(msg["stream"]) ?? 0
        lock.lock()
        cancelled.insert(stream)
        let task = open.removeValue(forKey: stream)
        lock.unlock()
        task?.cancel()
        return true
    }

    /// Posts one request to the provider and streams the reply: each SSE `data:` payload goes to the page
    /// through `event`; `done` gets {status} at the end, {status, body} for an HTTP error, or an error text.
    static func send(_ msg: [String: Any], event: @escaping (Int, String) -> Void, done: @escaping (Any?, String?) -> Void) {
        guard let stream = Bridge.int(msg["stream"]) else { return done(nil, "Could not reach the provider.") }
        lock.lock()
        defer { lock.unlock() }
        open[stream] = Task.detached(priority: .userInitiated) {
            do {
                done(try await run(stream, msg, event), nil)
            } catch {
                lock.lock()
                let stopped = cancelled.contains(stream)
                lock.unlock()
                done(nil, stopped || error is CancellationError || (error as? URLError)?.code == .cancelled ? "Stopped." : describe(error))
            }
            lock.lock()
            open.removeValue(forKey: stream)
            cancelled.remove(stream)
            lock.unlock()
        }
    }

    private static func describe(_ error: Error) -> String {
        if let host = error as? HostError { return host.message }
        switch (error as? URLError)?.code {
        case .notConnectedToInternet?, .networkConnectionLost?, .dataNotAllowed?: return "No internet connection. Try again when online."
        case .timedOut?: return "The provider did not answer in time."
        case .serverCertificateUntrusted?, .serverCertificateHasBadDate?, .serverCertificateHasUnknownRoot?, .serverCertificateNotYetValid?,
             .secureConnectionFailed?: return "Could not make a secure connection to the provider."
        default: return "Could not reach the provider."
        }
    }

    private static func run(_ stream: Int, _ msg: [String: Any], _ event: @escaping (Int, String) -> Void) async throws -> [String: Any] {
        guard let raw = msg["url"] as? String, let url = URL(string: DatabaseFiles.javaTrim(raw)) else { throw HostError("Use an https address.") }
        let target = try origin(raw)
        let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? ""
        guard path.hasSuffix("/chat/completions") || path.hasSuffix("/messages") else { throw HostError("Unsupported provider endpoint.") }
        guard let key = KeyStore.read(target) else {
            throw HostError("Add an API key for \(target.dropFirst("https://".count)) in Settings → Coach.")
        }
        let body = Data((msg["body"] as? String ?? "").utf8)
        guard body.count <= maxBody else { throw HostError("The request is too large.") }
        let sse = Nudges.bool(msg["sse"]) == true
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(sse ? "text/event-stream" : "application/json", forHTTPHeaderField: "accept")
        if msg["dialect"] as? String == "anthropic" {
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            let version = msg["version"] as? String ?? ""
            let valid = version.range(of: "\\A\\d{4}-\\d{2}-\\d{2}\\z", options: .regularExpression) != nil
            request.setValue(valid ? version : "2026-10-21", forHTTPHeaderField: "anthropic-version")
        } else {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "authorization")
        }

        lock.lock()
        let early = cancelled.contains(stream)
        lock.unlock()
        if early { throw CancellationError() }

        let (bytes, response) = try await session.bytes(for: request, delegate: NoRedirects.shared)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else {
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count >= maxError { break }
            }
            return ["status": status, "body": String(decoding: data, as: UTF8.self)]
        }
        if !sse {
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count > maxReply { throw HostError("The provider's reply is too large.") }
            }
            event(stream, String(decoding: data, as: UTF8.self))
            return ["status": status]
        }
        // Server-sent events, read line by line as Java's readLine does ("\n", "\r" or "\r\n").
        var line = Data(), payload = "", afterReturn = false, received = 0
        func endLine() {
            let text = String(decoding: line, as: UTF8.self)
            line.removeAll(keepingCapacity: true)
            if text.isEmpty {
                if !payload.isEmpty { event(stream, payload); payload = "" }
            } else if text.hasPrefix("data:") {
                if !payload.isEmpty { payload += "\n" }
                payload += String(text.dropFirst(5)).drop(while: { $0.isWhitespace })
            }
        }
        for try await byte in bytes {
            received += 1
            if received > maxReply { throw HostError("The provider's reply is too large.") }
            if afterReturn {
                afterReturn = false
                if byte == 0x0A { continue }
            }
            if byte == 0x0A { endLine() } else if byte == 0x0D { endLine(); afterReturn = true } else { line.append(byte) }
        }
        if !line.isEmpty { endLine() }
        if !payload.isEmpty { event(stream, payload) }
        return ["status": status]
    }
}

/// Provider requests never follow redirects: a key is sent only to the origin it was saved for.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    static let shared = NoRedirects()
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}
