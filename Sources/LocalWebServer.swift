import Foundation
import Network

final class LocalWebServer {
    static let shared = LocalWebServer()
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.redfront.localweb", qos: .userInitiated)
    private(set) var port: UInt16 = 18765
    private var rootURL: URL?
    private var otaIndexURL: URL?

    func setOtaIndexURL(_ url: URL?) {
        self.otaIndexURL = url
    }

    func start(rootURL: URL, completion: @escaping (UInt16) -> Void) {
        self.rootURL = rootURL
        if listener != nil {
            completion(port)
            return
        }
        startOnPort(18765, fallbackAny: true, completion: completion)
    }

    private func startOnPort(_ desiredPort: UInt16, fallbackAny: Bool, completion: @escaping (UInt16) -> Void) {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let nwPort: NWEndpoint.Port = desiredPort == 0 ? .any : (NWEndpoint.Port(rawValue: desiredPort) ?? .any)

        do {
            let l = try NWListener(using: params, on: nwPort)
            var didComplete = false
            l.stateUpdateHandler = { [weak self] state in
                guard let self = self else { return }
                switch state {
                case .ready:
                    if let actualPort = l.port?.rawValue {
                        self.port = actualPort
                        if !didComplete {
                            didComplete = true
                            DispatchQueue.main.async { completion(actualPort) }
                        }
                    }
                case .failed:
                    l.cancel()
                    self.listener = nil
                    if fallbackAny && !didComplete {
                        didComplete = true
                        self.startOnPort(0, fallbackAny: false, completion: completion)
                    }
                default:
                    break
                }
            }
            l.newConnectionHandler = { [weak self] conn in
                self?.handle(conn)
            }
            self.listener = l
            l.start(queue: queue)
        } catch {
            if fallbackAny {
                startOnPort(0, fallbackAny: false, completion: completion)
            }
        }
    }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, _, _ in
            guard let self = self, let data = data, !data.isEmpty,
                  let reqStr = String(data: data, encoding: .utf8) else {
                conn.cancel()
                return
            }
            self.respond(reqStr: reqStr, conn: conn)
        }
    }

    private func respond(reqStr: String, conn: NWConnection) {
        let lines = reqStr.components(separatedBy: "\r\n")
        guard let first = lines.first else { conn.cancel(); return }
        let parts = first.components(separatedBy: " ")
        guard parts.count >= 2 else { conn.cancel(); return }

        var path = parts[1].components(separatedBy: "?").first ?? "/"
        if path == "/" || path.isEmpty { path = "/index.html" }
        path = path.removingPercentEncoding ?? path
        while path.hasPrefix("/") { path.removeFirst() }
        if path.contains("..") { sendNotFound(conn); return }

        var fileURL: URL?
        if path == "index.html", let ota = otaIndexURL, FileManager.default.fileExists(atPath: ota.path) {
            fileURL = ota
        } else if let root = rootURL {
            fileURL = root.appendingPathComponent(path)
        }
        guard let targetURL = fileURL, let fileData = try? Data(contentsOf: targetURL) else {
            sendNotFound(conn)
            return
        }

        let mime = mimeType(for: targetURL.pathExtension.lowercased())
        var rangeHeader: String? = nil
        for line in lines.dropFirst() {
            if line.lowercased().hasPrefix("range:") {
                rangeHeader = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                break
            }
        }

        let total = fileData.count
        var headerStr: String
        var body: Data

        if let rh = rangeHeader, rh.hasPrefix("bytes=") {
            let spec = String(rh.dropFirst(6)).components(separatedBy: ",").first ?? ""
            let bounds = spec.components(separatedBy: "-")
            let start = Int(bounds.first ?? "") ?? 0
            let end = min((bounds.count > 1 && !bounds[1].isEmpty) ? (Int(bounds[1]) ?? (total - 1)) : (total - 1), total - 1)
            if start >= 0 && start <= end && end < total {
                body = fileData.subdata(in: start..<(end + 1))
                headerStr = "HTTP/1.1 206 Partial Content\r\nContent-Type: \(mime)\r\nAccept-Ranges: bytes\r\nContent-Range: bytes \(start)-\(end)/\(total)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store, no-cache, must-revalidate\r\nConnection: close\r\n\r\n"
            } else {
                body = fileData
                headerStr = "HTTP/1.1 200 OK\r\nContent-Type: \(mime)\r\nAccept-Ranges: bytes\r\nContent-Length: \(total)\r\nCache-Control: no-store, no-cache, must-revalidate\r\nConnection: close\r\n\r\n"
            }
        } else {
            body = fileData
            headerStr = "HTTP/1.1 200 OK\r\nContent-Type: \(mime)\r\nAccept-Ranges: bytes\r\nContent-Length: \(total)\r\nCache-Control: no-store, no-cache, must-revalidate\r\nConnection: close\r\n\r\n"
        }

        var response = Data(headerStr.utf8)
        response.append(body)
        conn.send(content: response, completion: .contentProcessed { _ in
            conn.cancel()
        })
    }

    private func sendNotFound(_ conn: NWConnection) {
        let resp = Data("HTTP/1.1 404 Not Found\r\nContent-Length: 9\r\nCache-Control: no-store, no-cache, must-revalidate\r\nConnection: close\r\n\r\nNot Found".utf8)
        conn.send(content: resp, completion: .contentProcessed { _ in conn.cancel() })
    }

    private func mimeType(for ext: String) -> String {
        switch ext {
        case "html", "htm": return "text/html; charset=utf-8"
        case "js": return "application/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json": return "application/json; charset=utf-8"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "mp4": return "video/mp4"
        case "svg": return "image/svg+xml"
        default: return "application/octet-stream"
        }
    }
}
