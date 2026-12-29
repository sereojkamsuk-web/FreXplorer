import Foundation

struct CameraActivity: Equatable {
    var motion = false
    var objects: [String] = []
}

/// Frigate's live updates over /ws: what each camera sees now, server stats,
/// feature switches, and commands such as moving a camera.
@MainActor
final class FrigateSocket: ObservableObject {
    @Published private(set) var activity: [String: CameraActivity] = [:]
    @Published private(set) var stats: JSON = .null
    /// "camera/feature" → on, from the server's "camera/feature/state" messages.
    @Published private(set) var states: [String: Bool] = [:]
    /// Rises whenever review items change on the server.
    @Published private(set) var reviewTick = 0
    @Published private(set) var jobs: JSON = .null
    @Published private(set) var linked = false

    private var task: URLSessionWebSocketTask?
    private var generation = 0

    func start(_ client: FrigateClient) {
        stop()
        let mine = generation
        guard let url = client.webSocketURL("ws") else { return }
        var request = URLRequest(url: url)
        let cookies = client.session.configuration.httpCookieStorage?.cookies(for: client.base ?? url) ?? []
        for (name, value) in HTTPCookie.requestHeaderFields(with: cookies) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        let socket = client.session.webSocketTask(with: request)
        task = socket
        socket.resume()
        send(["topic": "onConnect", "payload": "", "retain": false])
        Task { await receive(socket, mine, client) }
    }

    func stop() {
        generation += 1
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        linked = false
    }

    /// Sends a command, for example ("front/detect/set", "OFF") or ("front/ptz", "MOVE_UP").
    func publish(_ topic: String, _ payload: String) {
        send(["topic": topic, "payload": payload, "retain": false])
    }

    /// Shows a switch's new position at once; the server confirms it a moment later.
    func assume(_ key: String, _ on: Bool) {
        states[key] = on
    }

    private func send(_ message: [String: Any]) {
        guard let task, let data = try? JSONSerialization.data(withJSONObject: message),
              let text = String(data: data, encoding: .utf8) else { return }
        task.send(.string(text)) { _ in }
    }

    private func receive(_ socket: URLSessionWebSocketTask, _ mine: Int, _ client: FrigateClient) async {
        while mine == generation {
            do {
                let message = try await socket.receive()
                guard mine == generation else { return }
                linked = true
                switch message {
                case .string(let text): handle(text)
                case .data(let data): handle(String(decoding: data, as: UTF8.self))
                @unknown default: break
                }
            } catch {
                guard mine == generation else { return }
                linked = false
                try? await Task.sleep(for: .seconds(5))
                if mine == generation, client.isConnected { start(client) }
                return
            }
        }
    }

    private func handle(_ text: String) {
        guard let message = JSON.parse(text), let topic = message["topic"].string else { return }
        let payload = message["payload"]
        let inner = JSON.parse(payload.string) ?? payload
        switch topic {
        case "camera_activity":
            var next: [String: CameraActivity] = [:]
            for (camera, value) in inner.object {
                next[camera] = CameraActivity(motion: value["motion"].bool ?? false,
                                              objects: value["objects"].array.compactMap { $0["label"].string })
            }
            activity = next
        case "stats":
            stats = inner
        case "reviews":
            reviewTick += 1
        case "job_state":
            jobs = inner
        default:
            let parts = topic.split(separator: "/")
            if parts.count == 3, parts[2] == "state", let value = payload.string, value == "ON" || value == "OFF" {
                states["\(parts[0])/\(parts[1])"] = value == "ON"
            }
        }
    }
}
