import Foundation
import Network

/// iPhone only plays H.265 labelled 'hvc1'. Many cameras' recordings are
/// labelled 'hev1', which shows a black picture. This changes the label
/// inside the file header ('moov'); the video itself is not touched.
enum HEVCLabel {
    /// The fixed data, or nil when there was nothing to change.
    static func relabelled(_ data: Data) -> Data? {
        var bytes = [UInt8](data)
        var offset = 0
        var changed = false
        while offset + 8 <= bytes.count {
            var size = Int(read32(bytes, offset))
            var header = 8
            if size == 1 {
                guard offset + 16 <= bytes.count else { break }
                size = Int(clamping: read64(bytes, offset + 8))
                header = 16
            } else if size == 0 {
                size = bytes.count - offset
            }
            guard size >= header, size <= bytes.count - offset else { break }
            if bytes[offset + 4] == 0x6D, bytes[offset + 5] == 0x6F, bytes[offset + 6] == 0x6F, bytes[offset + 7] == 0x76 {
                changed = relabel(&bytes, from: offset + header, to: offset + size) || changed
            }
            offset += size
        }
        return changed ? Data(bytes) : nil
    }

    /// Changes each 'hev1' box inside one 'moov' box into 'hvc1'.
    private static func relabel(_ bytes: inout [UInt8], from start: Int, to end: Int) -> Bool {
        var changed = false
        var index = start + 4
        while index + 4 <= end {
            if bytes[index] == 0x68, bytes[index + 1] == 0x65, bytes[index + 2] == 0x76, bytes[index + 3] == 0x31 {
                let size = Int(read32(bytes, index - 4))
                if size >= 8, size <= end - (index - 4) {
                    bytes[index + 1] = 0x76
                    bytes[index + 2] = 0x63
                    changed = true
                }
            }
            index += 1
        }
        return changed
    }

    private static func read32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
        bytes[at..<at + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }

    private static func read64(_ bytes: [UInt8], _ at: Int) -> UInt64 {
        bytes[at..<at + 8].reduce(0) { $0 << 8 | UInt64($1) }
    }
}

/// Serves Frigate recordings to the player from 127.0.0.1 on this phone,
/// relabelling H.265 headers on the way. Only used for cameras that need it.
final class VODProxy: @unchecked Sendable {
    private let session: URLSession
    private let queue = DispatchQueue(label: "frexplorer.vod")
    private var listener: NWListener?
    private var port: UInt16?
    private var waiting: [CheckedContinuation<UInt16?, Never>] = []
    private var upstream: URL?

    init(session: URLSession) {
        self.session = session
    }

    /// The same address as `remote`, served through this phone.
    func localURL(for remote: URL) async -> URL? {
        guard let port = await ready(),
              var parts = URLComponents(url: remote, resolvingAgainstBaseURL: false) else { return nil }
        var origin = URLComponents()
        origin.scheme = parts.scheme
        origin.host = parts.host
        origin.port = parts.port
        let server = origin.url
        queue.sync { upstream = server }
        parts.scheme = "http"
        parts.host = "127.0.0.1"
        parts.port = Int(port)
        return parts.url
    }

    // MARK: Listening

    private func ready() async -> UInt16? {
        await withCheckedContinuation { continuation in
            queue.async {
                if let port = self.port {
                    continuation.resume(returning: port)
                    return
                }
                self.waiting.append(continuation)
                if self.listener == nil { self.listen() }
            }
        }
    }

    private func finish(_ port: UInt16?) {
        let waiting = self.waiting
        self.waiting = []
        waiting.forEach { $0.resume(returning: port) }
    }

    private func listen() {
        do {
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
            let listener = try NWListener(using: parameters)
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.port = listener?.port?.rawValue
                    self.finish(self.port)
                case .failed, .cancelled:
                    if self.listener === listener {
                        self.listener = nil
                        self.port = nil
                    }
                    listener?.cancel()
                    self.finish(nil)
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
            self.listener = listener
            listener.start(queue: queue)
        } catch {
            finish(nil)
        }
    }

    // MARK: Serving

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        readHead(connection, Data())
    }

    private func readHead(_ connection: NWConnection, _ received: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, complete, error in
            guard let self else { connection.cancel(); return }
            var received = received
            if let data { received.append(data) }
            if let end = received.range(of: Data("\r\n\r\n".utf8)) {
                self.serve(connection, head: String(decoding: received[..<end.lowerBound], as: UTF8.self))
            } else if complete || error != nil || received.count > 65536 {
                connection.cancel()
            } else {
                self.readHead(connection, received)
            }
        }
    }

    private func serve(_ connection: NWConnection, head: String) {
        let lines = head.components(separatedBy: "\r\n")
        let first = lines.first?.split(separator: " ") ?? []
        guard first.count >= 2, let upstream,
              let target = URL(string: String(first[1]), relativeTo: upstream)?.absoluteURL else {
            reply(connection, status: 400, type: "text/plain", range: nil, body: Data(), headOnly: false)
            return
        }
        let headOnly = first[0] == "HEAD"
        var request = URLRequest(url: target)
        request.httpMethod = headOnly ? "HEAD" : "GET"
        for line in lines.dropFirst() {
            let pair = line.split(separator: ":", maxSplits: 1)
            if pair.count == 2, pair[0].lowercased() == "range" {
                request.setValue(pair[1].trimmingCharacters(in: .whitespaces), forHTTPHeaderField: "Range")
            }
        }
        let local = "http://127.0.0.1:\(port ?? 0)"
        let remote = upstream.absoluteString.hasSuffix("/") ? String(upstream.absoluteString.dropLast()) : upstream.absoluteString
        Task {
            do {
                let (data, response) = try await self.session.data(for: request)
                let http = response as? HTTPURLResponse
                let body = Self.rewrite(data, name: target.lastPathComponent.lowercased(), remote: remote, local: local)
                self.queue.async {
                    self.reply(connection, status: http?.statusCode ?? 502,
                               type: http?.value(forHTTPHeaderField: "Content-Type"),
                               range: http?.value(forHTTPHeaderField: "Content-Range"),
                               body: body, headOnly: headOnly)
                }
            } catch {
                self.queue.async {
                    self.reply(connection, status: 502, type: "text/plain", range: nil, body: Data(), headOnly: false)
                }
            }
        }
    }

    private static func rewrite(_ data: Data, name: String, remote: String, local: String) -> Data {
        if name.hasSuffix(".m3u8") {
            let text = String(decoding: data, as: UTF8.self)
                .replacingOccurrences(of: "hev1.", with: "hvc1.")
                .replacingOccurrences(of: remote, with: local)
            return Data(text.utf8)
        }
        // Only the small header file (init) holds the label; video segments pass straight through.
        if name.hasSuffix(".mp4"), data.count < 1_000_000 {
            return HEVCLabel.relabelled(data) ?? data
        }
        return data
    }

    private func reply(_ connection: NWConnection, status: Int, type: String?, range: String?, body: Data, headOnly: Bool) {
        var text = "HTTP/1.1 \(status) \((200..<300).contains(status) ? "OK" : "Error")\r\n"
        text += "Content-Length: \(body.count)\r\n"
        if let type { text += "Content-Type: \(type)\r\n" }
        if let range { text += "Content-Range: \(range)\r\n" }
        text += "Cache-Control: no-cache\r\nConnection: close\r\n\r\n"
        var packet = Data(text.utf8)
        if !headOnly { packet.append(body) }
        connection.send(content: packet, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { _ in connection.cancel() })
    }
}
