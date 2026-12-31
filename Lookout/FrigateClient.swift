import Foundation
import AVFoundation
import Security

struct Segment: Decodable, Identifiable {
    let id: String
    let start_time: Double
    let end_time: Double
    let motion: Int?
    let objects: Int?
}

struct ReviewItem: Decodable, Identifiable {
    struct Detail: Decodable { let objects: [String]?; let zones: [String]? }
    let id: String
    let camera: String
    let start_time: Double
    let end_time: Double?
    let severity: String
    let thumb_path: String?
    var has_been_reviewed: Bool?
    let data: Detail?
}

private struct Config: Decodable {
    struct Camera: Decodable {
        struct Live: Decodable { let streams: [String: String]? }
        struct UI: Decodable { let order: Int? }
        let enabled: Bool?
        let live: Live?
        let ui: UI?
    }
    let cameras: [String: Camera]
}

struct LiveStream: Hashable {
    let label: String
    let name: String
}

struct ServerStats: Decodable {
    struct Service: Decodable {
        struct Disk: Decodable { let total: Double?; let used: Double? }
        let uptime: Double?
        let version: String?
        let storage: [String: Disk]?
    }
    let service: Service?
    /// Detections a second, all cameras together.
    let detection_fps: Double?
}

struct CameraStorage: Decodable { let usage: Double? }

private struct Profile: Decodable { let role: String? }
private struct ServerReply: Decodable { let success: Bool?; let message: String? }

struct FrigateError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@MainActor
final class FrigateClient: ObservableObject {
    @Published var homeURL = UserDefaults.standard.string(forKey: "home") ?? ""
    @Published var awayURL = UserDefaults.standard.string(forKey: "away") ?? ""
    @Published var username = UserDefaults.standard.string(forKey: "user") ?? ""
    @Published var password = Keychain.read()
    @Published var cameras: [String] = []
    @Published var streams: [String: [LiveStream]] = [:]
    @Published var isConnected = false
    @Published var isAdmin = false
    @Published var error: String?
    /// The server's whole configuration, as Frigate reports it.
    @Published var config: JSON = .null
    /// Camera groups from the configuration, in their set order.
    @Published var groups: [String] = []
    /// Object labels the server has seen.
    @Published var labels: [String] = []
    let socket = FrigateSocket()
    /// Every server the app knows, and which one is in use.
    @Published var servers: [ServerEntry] = FrigateClient.storedServers()
    @Published var activeID = UserDefaults.standard.string(forKey: "activeServer") ?? ""
    /// A server certificate waiting for the person to trust it.
    @Published var trustRequest: TrustRequest?

    private(set) var base: URL?
    private var relabel: [String: Bool] = [:]
    /// Cameras whose recordings play without sound (see firstPieceLoads).
    private var silentRecordings: Set<String> = []
    lazy var proxy = VODProxy(session: session)

    let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 20
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        // Trusts Frigate's own certificate on port 8971 once the person agreed to it.
        return URLSession(configuration: c, delegate: CertificateTrust.shared, delegateQueue: nil)
    }()

    init() {
        // The one server from before servers had names: it becomes "Home".
        if servers.isEmpty, !homeURL.isEmpty {
            let first = ServerEntry(name: "Home", home: homeURL, away: awayURL, user: username)
            Keychain.save(password, account: first.id)
            if let order = UserDefaults.standard.stringArray(forKey: "cameraOrder") {
                UserDefaults.standard.set(order, forKey: "cameraOrder.\(first.id)")
            }
            servers = [first]
            activeID = first.id
            storeServers()
        }
        if let current = servers.first(where: { $0.id == activeID }) ?? servers.first { load(current) }
    }

    // MARK: Servers

    /// The Cameras title.
    var serverName: String { servers.first { $0.id == activeID }?.title ?? "Cameras" }

    nonisolated private static func storedServers() -> [ServerEntry] {
        guard let data = UserDefaults.standard.data(forKey: "servers") else { return [] }
        return (try? JSONDecoder().decode([ServerEntry].self, from: data)) ?? []
    }

    private func storeServers() {
        UserDefaults.standard.set(try? JSONEncoder().encode(servers), forKey: "servers")
        UserDefaults.standard.set(activeID, forKey: "activeServer")
    }

    private func load(_ entry: ServerEntry) {
        homeURL = entry.home
        awayURL = entry.away
        username = entry.user
        password = Keychain.read(account: entry.id)
        activeID = entry.id
        UserDefaults.standard.set(activeID, forKey: "activeServer")
    }

    /// Keeps what is typed now in the server in use (or makes the first one).
    private func storeCurrent() {
        if let i = servers.firstIndex(where: { $0.id == activeID }) {
            servers[i].home = homeURL
            servers[i].away = awayURL
            servers[i].user = username
        } else {
            let first = ServerEntry(name: "Home", home: homeURL, away: awayURL, user: username)
            servers.append(first)
            activeID = first.id
        }
        Keychain.save(password, account: activeID)
        storeServers()
    }

    func saveServer(_ entry: ServerEntry, password: String) {
        if let i = servers.firstIndex(where: { $0.id == entry.id }) { servers[i] = entry } else { servers.append(entry) }
        Keychain.save(password, account: entry.id)
        storeServers()
    }

    /// Changes to another server and connects to it.
    func use(_ entry: ServerEntry) async {
        socket.stop()
        clearCookies()
        cameras = []
        config = .null
        groups = []
        labels = []
        relabel = [:]
        silentRecordings = []
        load(entry)
        await connect()
    }

    /// A swipe left on Cameras: the next server in the list.
    func switchToNext() async {
        guard servers.count > 1 else { return }
        let i = servers.firstIndex { $0.id == activeID } ?? -1
        await use(servers[(i + 1) % servers.count])
    }

    /// A swipe right on Cameras: the server before this one.
    func switchToPrevious() async {
        guard servers.count > 1 else { return }
        let i = servers.firstIndex { $0.id == activeID } ?? 0
        await use(servers[(i + servers.count - 1) % servers.count])
    }

    func removeServer(_ entry: ServerEntry) async {
        servers.removeAll { $0.id == entry.id }
        Keychain.delete(account: entry.id)
        UserDefaults.standard.removeObject(forKey: "cameraOrder.\(entry.id)")
        if entry.id == activeID {
            if let next = servers.first {
                storeServers()
                await use(next)
                return
            }
            disconnect()
            activeID = ""
            homeURL = ""
            awayURL = ""
            username = ""
            password = ""
        }
        storeServers()
    }

    /// The person trusted the certificate they were shown: remember it and connect again.
    func trustCertificate(_ request: TrustRequest) async {
        CertificateTrust.shared.trust(request)
        trustRequest = nil
        await connect()
    }

    private func clearCookies() {
        session.configuration.httpCookieStorage?.cookies?.forEach {
            session.configuration.httpCookieStorage?.deleteCookie($0)
        }
    }

    func connect() async {
        error = nil
        let defaults = UserDefaults.standard
        defaults.set(homeURL, forKey: "home")
        defaults.set(awayURL, forKey: "away")
        defaults.set(username, forKey: "user")
        storeCurrent()
        // The widget gets the server and sign-in straight away, even before this connects.
        WidgetShare.save(home: homeURL, away: awayURL, user: username, password: password, cameras: [], titles: [:],
                         server: servers.first { $0.id == activeID }?.title ?? "")

        var last = "Enter a server address."
        for text in [homeURL, awayURL] {
            let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: " /"))
            guard !trimmed.isEmpty, let url = URL(string: trimmed), url.host != nil else { continue }
            base = url
            do {
                if !username.isEmpty { try await login() }
                var configRequest = URLRequest(url: try self.url("api/config"))
                configRequest.timeoutInterval = 6
                let raw = try await send(configRequest)
                let config = try JSONDecoder().decode(Config.self, from: raw)
                self.config = (try? JSON(parsing: raw)) ?? .null
                let groupTable: [String: JSON] = self.config["camera_groups"].object
                func groupRank(_ name: String) -> Double { groupTable[name]?["order"].double ?? 0 }
                groups = groupTable.keys.sorted { (a: String, b: String) -> Bool in
                    let x = groupRank(a), y = groupRank(b)
                    return x != y ? x < y : a < b
                }
                let enabled = config.cameras.filter { $0.value.enabled ?? true }
                func cameraRank(_ name: String) -> Int { enabled[name]?.ui?.order ?? 0 }
                let byConfig: [String] = enabled.keys.sorted { (a: String, b: String) -> Bool in
                    let x = cameraRank(a), y = cameraRank(b)
                    return x != y ? x < y : a < b
                }
                cameras = applySavedOrder(byConfig)
                streams = enabled.reduce(into: [:]) { result, entry in
                    let listed = (entry.value.live?.streams ?? [:]).sorted { $0.key < $1.key }
                        .map { LiveStream(label: $0.key, name: $0.value) }
                    result[entry.key] = listed.isEmpty ? [LiveStream(label: "Main", name: entry.key)] : listed
                }
                labels = ((try? await json("api/labels")) ?? .null).strings.sorted()
                let profile: Profile? = try? await get("api/profile")
                isAdmin = profile?.role == "admin"
                isConnected = true
                // Signed in now, so the live updates can connect (also after a server switch).
                socket.start(self)
                // The Home Screen and CarPlay widget signs in the same way.
                WidgetShare.save(home: homeURL, away: awayURL, user: username, password: password,
                                 cameras: cameras, titles: Dictionary(uniqueKeysWithValues: cameras.map { ($0, title($0)) }),
                                 server: servers.first { $0.id == activeID }?.title ?? "")
                return
            } catch {
                // Frigate's own certificate (port 8971): ask once, then try again.
                if let request = CertificateTrust.shared.unknown(for: url) {
                    trustRequest = request
                    self.error = "Trust the server's certificate to connect."
                    return
                }
                last = error.localizedDescription
            }
        }
        isConnected = false
        error = last
    }

    /// Whether a server answers at all, at its home or away address. Any reply counts, also
    /// "sign in first" or a certificate the iPhone doesn't know yet; nothing is signed in or changed.
    func reachable(_ entry: ServerEntry) async -> Bool {
        for text in [entry.home, entry.away] {
            let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: " /"))
            guard !trimmed.isEmpty, let base = URL(string: trimmed), base.host != nil else { continue }
            var request = URLRequest(url: base.appendingPathComponent("api/version"))
            request.timeoutInterval = 4
            do {
                _ = try await session.data(for: request)
                return true
            } catch let error as URLError {
                switch error.code {
                case .serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateHasBadDate,
                     .serverCertificateNotYetValid, .secureConnectionFailed, .userCancelledAuthentication:
                    return true
                default:
                    continue
                }
            } catch {
                continue
            }
        }
        return false
    }

    /// Reads the configuration again, after it was changed on the server.
    func reloadConfig() async {
        if let raw = try? await data("api/config"), let fresh = try? JSON(parsing: raw) { config = fresh }
    }

    /// The camera's friendly name when it has one.
    func title(_ camera: String) -> String {
        if let name = config["cameras"][camera]["friendly_name"].string, !name.isEmpty { return name }
        return camera.pretty
    }

    /// A switch in the configuration, such as feature("semantic_search").
    func feature(_ key: String) -> Bool { config[key]["enabled"].bool ?? false }

    /// Zone names of a camera, in the configuration's order.
    func zones(of camera: String) -> [String] { config["cameras"][camera]["zones"].object.keys.sorted() }

    /// Saves a server file (picture or video) to a temporary file for sharing.
    func download(_ path: String, query: [String: String] = [:], as name: String) async throws -> URL {
        var request = URLRequest(url: try url(path, query))
        request.timeoutInterval = 300
        let data = try await send(request)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try (name.hasSuffix(".mp4") ? (HEVCLabel.relabelled(data) ?? data) : data).write(to: file, options: .atomic)
        return file
    }

    /// Cameras of a group, in the app's camera order ("" means all cameras).
    func members(of group: String) -> [String] {
        guard !group.isEmpty else { return cameras }
        let listed = config["camera_groups"][group]["cameras"].strings
        return cameras.filter { listed.contains($0) }
    }

    /// Back to the order set in the server's configuration.
    func resetOrder() {
        UserDefaults.standard.removeObject(forKey: "cameraOrder.\(activeID)")
        let table: [String: JSON] = config["cameras"].object
        func rank(_ name: String) -> Double { table[name]?["ui"]["order"].double ?? 0 }
        cameras = cameras.sorted { (a: String, b: String) -> Bool in
            let x = rank(a), y = rank(b)
            return x != y ? x < y : a < b
        }
    }

    func saveOrder(_ list: [String]) {
        cameras = list
        UserDefaults.standard.set(list, forKey: "cameraOrder.\(activeID)")
    }

    private func applySavedOrder(_ list: [String]) -> [String] {
        let saved = UserDefaults.standard.stringArray(forKey: "cameraOrder.\(activeID)") ?? []
        let rank = { (camera: String) -> Int in saved.firstIndex(of: camera) ?? saved.count + (list.firstIndex(of: camera) ?? 0) }
        return list.sorted { rank($0) < rank($1) }
    }

    func disconnect() {
        socket.stop()
        session.configuration.httpCookieStorage?.cookies?.forEach {
            session.configuration.httpCookieStorage?.deleteCookie($0)
        }
        isConnected = false
        cameras = []
    }

    // MARK: Requests

    func url(_ path: String, _ query: [String: String] = [:]) throws -> URL {
        guard let base,
              var parts = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        else { throw FrigateError(message: "Not connected.") }
        if !query.isEmpty { parts.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        guard let url = parts.url else { throw FrigateError(message: "Bad address.") }
        return url
    }

    private func login() async throws {
        var request = URLRequest(url: try url("api/login"))
        request.httpMethod = "POST"
        request.timeoutInterval = 6
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "X-CSRF-TOKEN")
        request.httpBody = try JSONEncoder().encode(["user": username, "password": password])
        let (_, response) = try await session.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        // 404 means authentication is switched off on the server.
        if code != 200 && code != 404 { throw FrigateError(message: "Login failed (\(code)).") }
    }

    func send(_ request: URLRequest, retry: Bool = true) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401, retry, !username.isEmpty {
            try await login()
            return try await send(request, retry: false)
        }
        guard (200..<300).contains(code) else {
            let reply = try? JSONDecoder().decode(ServerReply.self, from: data)
            throw FrigateError(message: reply?.message ?? "Server error \(code).")
        }
        return data
    }

    func data(_ path: String, _ query: [String: String] = [:]) async throws -> Data {
        try await send(URLRequest(url: try url(path, query)))
    }

    private func get<T: Decodable>(_ path: String, _ query: [String: String] = [:], timeout: TimeInterval = 20) async throws -> T {
        var request = URLRequest(url: try url(path, query))
        request.timeoutInterval = timeout
        return try JSONDecoder().decode(T.self, from: try await send(request))
    }

    // MARK: General requests

    func json(_ path: String, _ query: [String: String] = [:]) async throws -> JSON {
        try JSON(parsing: try await data(path, query))
    }

    func text(_ path: String, _ query: [String: String] = [:]) async throws -> String {
        String(decoding: try await data(path, query), as: UTF8.self)
    }

    /// POST, PUT, PATCH or DELETE with an optional JSON body; returns the reply when it is JSON.
    @discardableResult
    func call(_ method: String, _ path: String, _ body: Any? = nil, query: [String: String] = [:],
              timeout: TimeInterval = 30) async throws -> JSON {
        var request = URLRequest(url: try url(path, query))
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue("1", forHTTPHeaderField: "X-CSRF-TOKEN")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let data = try await send(request)
        return (try? JSON(parsing: data)) ?? .null
    }

    /// Like call, but sends plain text (used for the configuration file).
    @discardableResult
    func sendText(_ method: String, _ path: String, _ body: String, query: [String: String] = [:]) async throws -> JSON {
        var request = URLRequest(url: try url(path, query))
        request.httpMethod = method
        request.timeoutInterval = 60
        request.setValue("1", forHTTPHeaderField: "X-CSRF-TOKEN")
        request.setValue("text/plain", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(body.utf8)
        return (try? JSON(parsing: try await send(request))) ?? .null
    }

    func decoded<T: Decodable>(_ path: String, _ query: [String: String] = [:]) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await data(path, query))
    }

    /// Websocket address of a path on the server, such as "ws".
    func webSocketURL(_ path: String) -> URL? {
        guard let http = try? url(path), var parts = URLComponents(url: http, resolvingAgainstBaseURL: false) else { return nil }
        parts.scheme = parts.scheme == "https" ? "wss" : "ws"
        return parts.url
    }

    // MARK: Frigate API

    func segments(camera: String, from: Double, to: Double) async throws -> [Segment] {
        try await get("api/\(camera)/recordings", ["after": "\(from)", "before": "\(to)"])
    }

    /// Always names one camera: without `cameras` the server deletes from all of them.
    func deleteRecordings(camera: String, from: Double, to: Double) async throws -> String {
        guard cameras.contains(camera), from < to else { throw FrigateError(message: "Invalid selection.") }
        var request = URLRequest(url: try url("api/recordings/start/\(from)/end/\(to)", ["cameras": camera]))
        request.httpMethod = "DELETE"
        request.setValue("1", forHTTPHeaderField: "X-CSRF-TOKEN")
        let reply = try JSONDecoder().decode(ServerReply.self, from: try await send(request))
        return reply.message ?? "Deleted."
    }

    func reviews(after: Double, before: Double) async throws -> [ReviewItem] {
        let items: [ReviewItem] = try await get("api/review", ["after": "\(Int(after))", "before": "\(Int(before.rounded(.up)))"])
        return items.sorted { $0.start_time > $1.start_time }
    }

    func stats() async throws -> ServerStats {
        try await get("api/stats")
    }

    func storage() async throws -> [String: CameraStorage] {
        try await get("api/recordings/storage")
    }

    func markReviewed(_ id: String) async throws {
        var request = URLRequest(url: try url("api/reviews/viewed"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "X-CSRF-TOKEN")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["ids": [id], "reviewed": true])
        _ = try await send(request)
    }

    // MARK: Video

    func playerItem(_ url: URL) async -> AVPlayerItem {
        // iOS's player can't reach a server with its own certificate, so it goes through the local proxy.
        if CertificateTrust.shared.isOwnCertificate(url), let local = await proxy.localURL(for: url) {
            return AVPlayerItem(url: local)
        }
        let cookies = session.configuration.httpCookieStorage?.cookies(for: url) ?? []
        return AVPlayerItem(asset: AVURLAsset(url: url, options: [AVURLAssetHTTPCookiesKey: cookies]))
    }

    func recordingItem(camera: String, from: Double, to: Double) async throws -> AVPlayerItem {
        let folder = "vod/\(camera)/start/\(Int(from))/end/\(Int(to.rounded(.up)))/"
        var remote = try url(folder + "index.m3u8")
        if silentRecordings.contains(camera) {
            remote = try url(folder + "index-v1.m3u8")
        } else if await !firstPieceLoads(remote) {
            silentRecordings.insert(camera)
            remote = try url(folder + "index-v1.m3u8")
        }
        if await needsRelabel(camera: camera, playlist: remote), let local = await proxy.localURL(for: remote) {
            return AVPlayerItem(url: local)
        }
        return await playerItem(remote)
    }

    /// Frigate's video server fails the first piece of a recording when a camera's sound
    /// track is nearly empty (Aqara G5 Pro). Only the status is read, not the video.
    private func firstPieceLoads(_ playlist: URL) async -> Bool {
        guard let data = try? await send(URLRequest(url: playlist)) else { return true }
        let text = String(decoding: data, as: UTF8.self)
        guard let line = text.split(whereSeparator: \.isNewline).first(where: { !$0.hasPrefix("#") && !$0.isEmpty }),
              let piece = URL(string: String(line), relativeTo: playlist)?.absoluteURL else { return true }
        var request = URLRequest(url: piece)
        request.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        guard let (bytes, response) = try? await session.bytes(for: request) else { return true }
        bytes.task.cancel()
        return ((response as? HTTPURLResponse)?.statusCode ?? 200) < 500
    }

    /// True when a camera records H.265 labelled 'hev1', which iPhone shows as a black picture.
    /// Checked once per camera from the header of its recordings.
    private func needsRelabel(camera: String, playlist: URL) async -> Bool {
        if let known = relabel[camera] { return known }
        guard let data = try? await send(URLRequest(url: playlist)) else { return false }
        let text = String(decoding: data, as: UTF8.self)
        guard let line = text.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("#EXT-X-MAP:") }),
              let open = line.range(of: "URI=\""),
              let close = line[open.upperBound...].firstIndex(of: "\""),
              let header = URL(string: String(line[open.upperBound..<close]), relativeTo: playlist)?.absoluteURL else {
            relabel[camera] = false
            return false
        }
        guard let head = try? await send(URLRequest(url: header)) else { return false }
        let needed = HEVCLabel.relabelled(head) != nil
        relabel[camera] = needed
        return needed
    }

    /// A clip of a recording for the share sheet. Frigate's clip address is tried up to three times,
    /// because a dropped connection (as on mobile data through a VPN) often works on the next try.
    /// If it still fails, Frigate makes the same part as a short export, which is downloaded and
    /// then deleted again.
    func shareClip(camera: String, from: Double, to: Double) async throws -> URL {
        var problem: Error?
        for attempt in 0..<3 {
            do {
                return try await exportClip(camera: camera, from: from, to: to)
            } catch let error as URLError {
                problem = error
                if Task.isCancelled { throw error }
                try? await Task.sleep(for: .milliseconds(700 * (attempt + 1)))
            } catch let error as FrigateError where error.message == FrigateClient.nothingRecorded {
                throw error
            } catch {
                problem = error
                break
            }
        }
        do {
            return try await clipByExport(camera: camera, from: from, to: to)
        } catch {
            throw problem ?? error
        }
    }

    static let nothingRecorded = "Nothing is recorded in that part yet."

    private func clipByExport(camera: String, from: Double, to: Double) async throws -> URL {
        let tag = "FriXplorer share \(Int(Date().timeIntervalSince1970))"
        let reply = try await call("POST", "api/export/\(camera)/start/\(Int(from))/end/\(Int(to.rounded(.up)))",
                                   ["source": "recordings", "name": tag])
        var id = reply["export_id"].string
        var path: String?
        let deadline = Date().addingTimeInterval(180)
        while path == nil, Date() < deadline {
            try await Task.sleep(for: .seconds(2))
            let list = ((try? await json("api/exports")) ?? .null).array
            guard let found = list.first(where: { (id != nil && $0["id"].string == id) || $0["name"].string == tag }) else { continue }
            id = found["id"].string
            if !(found["in_progress"].bool ?? false) { path = found["video_path"].string }
        }
        guard let path else { throw FrigateError(message: "Frigate took too long to make the clip.") }
        defer {
            // The export was only a way to get the file: take it off the server again.
            if let id {
                Task {
                    do { _ = try await call("POST", "api/exports/delete", ["ids": [id]]) }
                    catch { _ = try? await call("DELETE", "api/export/\(id)") }
                }
            }
        }
        var last: Error?
        for attempt in 0..<3 {
            do { return try await download(mediaPath(path), as: "\(camera)-\(Int(from)).mp4") }
            catch {
                last = error
                try? await Task.sleep(for: .milliseconds(700 * (attempt + 1)))
            }
        }
        throw last ?? FrigateError(message: "The clip could not be downloaded.")
    }

    func exportClip(camera: String, from: Double, to: Double) async throws -> URL {
        var request = URLRequest(url: try url("api/\(camera)/start/\(Int(from))/end/\(Int(to.rounded(.up)))/clip.mp4"))
        request.timeoutInterval = 300
        let data = try await send(request)
        // An almost empty answer means nothing was recorded in that part yet.
        guard data.count > 2048 else { throw FrigateError(message: FrigateClient.nothingRecorded) }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(camera)-\(Int(from)).mp4")
        try (HEVCLabel.relabelled(data) ?? data).write(to: file, options: .atomic)
        return file
    }
}

enum Keychain {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "Lookout",
         kSecAttrAccount as String: "frigate"]
    }

    /// One password per server, under the server's id ("frigate" was the only one before).
    private static func entry(_ account: String) -> [String: Any] {
        var item = query
        item[kSecAttrAccount as String] = account
        return item
    }

    static func save(_ value: String, account: String = "frigate") {
        SecItemDelete(entry(account) as CFDictionary)
        var item = entry(account)
        item[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(item as CFDictionary, nil)
    }

    static func delete(account: String) {
        SecItemDelete(entry(account) as CFDictionary)
    }

    static func read(account: String = "frigate") -> String {
        var item = entry(account)
        item[kSecReturnData as String] = true
        var out: AnyObject?
        guard SecItemCopyMatching(item as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}
