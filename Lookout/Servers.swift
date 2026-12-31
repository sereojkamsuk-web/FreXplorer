import SwiftUI
import CryptoKit
import WebKit

/// One Frigate server the app knows. Its password is in the keychain under its id.
struct ServerEntry: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var name: String
    var home: String
    var away = ""
    var user = ""

    /// The name shown as the Cameras title.
    var title: String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { return trimmed }
        return URL(string: home)?.host ?? "Server"
    }

    var detail: String {
        let address = URL(string: home).map { url in [url.host, url.port.map { String($0) }].compactMap { $0 }.joined(separator: ":") } ?? home
        return user.isEmpty ? address : "\(address) · \(user)"
    }
}

/// A certificate the person is asked to trust.
struct TrustRequest: Identifiable, Equatable {
    let host: String
    let port: Int
    let fingerprint: String
    var id: String { "\(host):\(port)" }

    /// The fingerprint in rows of eight pairs, easier to compare by eye.
    var rows: String {
        let pairs = fingerprint.split(separator: ":")
        return stride(from: 0, to: pairs.count, by: 8).map { pairs[$0..<min($0 + 8, pairs.count)].joined(separator: ":") }
            .joined(separator: "\n")
    }
}

/// Frigate's secure port (8971) uses a certificate it makes for itself, which iOS does not trust.
/// After the person agrees once, only that exact certificate is trusted for that address.
final class CertificateTrust: NSObject, URLSessionDelegate, @unchecked Sendable {
    static let shared = CertificateTrust()
    private let lock = NSLock()
    private var trusted: [String: String] = UserDefaults.standard.dictionary(forKey: "trustedCertificates") as? [String: String] ?? [:]
    /// Certificates seen but not trusted yet, by address.
    private var seen: [String: String] = [:]

    private static func key(_ host: String, _ port: Int) -> String { "\(host.lowercased()):\(port)" }

    private static func fingerprint(of trust: SecTrust) -> String? {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first else { return nil }
        let data = SecCertificateCopyData(leaf) as Data
        return SHA256.hash(data: data).map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    /// iOS trusts the certificate, or the person trusted this exact one: go ahead. Anything else stops.
    func evaluate(_ challenge: URLAuthenticationChallenge) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = space.serverTrust else {
            return (.performDefaultHandling, nil)
        }
        if SecTrustEvaluateWithError(trust, nil) { return (.performDefaultHandling, nil) }
        guard let print = Self.fingerprint(of: trust) else { return (.cancelAuthenticationChallenge, nil) }
        let key = Self.key(space.host, space.port)
        lock.lock()
        defer { lock.unlock() }
        if trusted[key] == print { return (.useCredential, URLCredential(trust: trust)) }
        seen[key] = print
        return (.cancelAuthenticationChallenge, nil)
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        evaluate(challenge)
    }

    /// The untrusted certificate last seen at this address, if any.
    func unknown(for url: URL) -> TrustRequest? {
        guard let host = url.host else { return nil }
        let port = url.port ?? (url.scheme == "https" ? 443 : 80)
        lock.lock()
        defer { lock.unlock() }
        guard let print = seen[Self.key(host, port)] else { return nil }
        return TrustRequest(host: host, port: port, fingerprint: print)
    }

    func trust(_ request: TrustRequest) {
        lock.lock()
        trusted[Self.key(request.host, request.port)] = request.fingerprint
        seen[Self.key(request.host, request.port)] = nil
        let copy = trusted
        lock.unlock()
        UserDefaults.standard.set(copy, forKey: "trustedCertificates")
    }

    /// Whether this address uses a certificate the person trusted (so iOS's own video player cannot reach it).
    func isOwnCertificate(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host else { return false }
        lock.lock()
        defer { lock.unlock() }
        return trusted[Self.key(host, url.port ?? 443)] != nil
    }
}

/// Lets the live web player reach a server whose certificate the person trusted.
final class TrustingNavigation: NSObject, WKNavigationDelegate {
    static let shared = TrustingNavigation()

    func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        CertificateTrust.shared.evaluate(challenge)
    }
}

// MARK: - Screens

/// The list of servers, in Settings; before the first one is added, the form to add it.
/// Each server has a dot: green when it answers, red when this iPhone can't reach it.
struct ConnectionView: View {
    @EnvironmentObject var client: FrigateClient
    /// By server id; missing while it is being checked.
    @State private var online: [String: Bool] = [:]
    @State private var retrying = false

    var body: some View {
        if client.servers.isEmpty {
            ServerForm(entry: nil)
        } else {
            Form {
                Section {
                    ForEach(client.servers) { entry in
                        NavigationLink { ServerForm(entry: entry) } label: { row(entry) }
                    }
                } header: {
                    Text("Servers")
                } footer: {
                    Text("A green dot means the server answers, red means this iPhone can't reach it. "
                         + "With two or more servers, the switch button on the right of the Cameras title moves between them.")
                }
                Section {
                    NavigationLink { ServerForm(entry: nil) } label: { Label("Add server", systemImage: "plus") }
                }
                if let error = client.error, !client.isConnected {
                    Section {
                        Text(problem(error)).foregroundStyle(Theme.danger)
                        Button { Task { await retry() } } label: {
                            HStack(spacing: 10) {
                                if retrying { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                                Text(retrying ? "Connecting…" : "Try again").fontWeight(.semibold)
                            }
                        }
                        .disabled(retrying)
                    }
                }
                if client.isConnected {
                    Section { Button("Sign out", role: .destructive) { client.disconnect() } }
                }
            }
            .navigationTitle("Servers")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { Task { await retry() } } label: { Image(systemName: "arrow.clockwise") }
                        .disabled(retrying)
                        .accessibilityLabel(client.isConnected ? "Check the servers again" : "Try again")
                }
            }
            // Checks every server now and every 15 seconds while this screen is open.
            .task(id: client.servers.map(\.id)) {
                while !Task.isCancelled {
                    await check()
                    try? await Task.sleep(for: .seconds(15))
                }
            }
        }
    }

    private func row(_ entry: ServerEntry) -> some View {
        let state = online[entry.id]
        let colour = state == nil ? Theme.muted : (state == true ? Theme.online : Theme.danger)
        let word = state == nil ? "Checking" : (state == true ? "Online" : "Offline")
        return HStack(spacing: 12) {
            Circle().fill(colour).frame(width: 10, height: 10)
                .overlay(Circle().stroke(colour.opacity(0.25), lineWidth: 3))
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title).font(.system(size: 16, weight: .semibold))
                HStack(spacing: 0) {
                    Text("\(entry.detail) · ").foregroundStyle(Theme.muted)
                    Text(word).foregroundStyle(colour)
                }
                .font(.system(size: 12)).lineLimit(1)
            }
            Spacer()
            if entry.id == client.activeID {
                Image(systemName: "checkmark").foregroundStyle(Theme.accent)
                    .accessibilityLabel("In use")
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// "Home can't be reached: the request timed out." when the server in use doesn't answer.
    private func problem(_ error: String) -> String {
        guard let active = client.servers.first(where: { $0.id == client.activeID }), online[active.id] == false else { return error }
        return "\(active.title) can't be reached: \(error.prefix(1).lowercased())\(error.dropFirst())"
    }

    private func check() async {
        let entries = client.servers
        let client = self.client
        let found = await withTaskGroup(of: (String, Bool).self) { group in
            for entry in entries {
                group.addTask { (entry.id, await client.reachable(entry)) }
            }
            var result: [String: Bool] = [:]
            for await (id, up) in group { result[id] = up }
            return result
        }
        if !Task.isCancelled { online = found }
    }

    /// Connects again to the server in use (when it isn't connected) and checks every dot.
    private func retry() async {
        retrying = true
        defer { retrying = false }
        online = [:]
        if !client.isConnected { await client.connect() }
        await check()
    }
}

/// Adding or changing one server.
struct ServerForm: View {
    @EnvironmentObject var client: FrigateClient
    @Environment(\.dismiss) private var dismiss
    let entry: ServerEntry?
    @State private var name = ""
    @State private var home = ""
    @State private var away = ""
    @State private var user = ""
    @State private var password = ""
    @State private var busy = false
    @State private var removing = false
    @State private var filled = false

    var body: some View {
        Form {
            Section("Name") {
                TextField("Home", text: $name)
            }
            Section {
                TextField("Home, e.g. https://192.168.1.10:8971", text: $home)
                TextField("Away (optional)", text: $away)
            } header: {
                Text("Addresses")
            } footer: {
                Text("Port 8971 is Frigate's secure, signed-in port. Port 5000 needs no sign-in.")
            }
            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            Section {
                TextField("User", text: $user).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Password", text: $password)
            } header: {
                Text("Sign in")
            } footer: {
                Text("The password is kept in the iPhone's keychain.")
            }
            Section {
                Button {
                    Task { await save() }
                } label: {
                    Label("Sign in and connect", systemImage: "lock")
                }
                .disabled(busy || home.trimmingCharacters(in: .whitespaces).isEmpty)
                if busy { ProgressView() }
                if let error = client.error, !busy { Text(error).foregroundStyle(Theme.danger) }
            }
            if entry != nil {
                Section { Button("Remove server", role: .destructive) { removing = true } }
            }
        }
        .navigationTitle(entry?.title ?? "Add server")
        .onAppear {
            guard !filled else { return }
            filled = true
            if let entry {
                name = entry.name
                home = entry.home
                away = entry.away
                user = entry.user
                password = Keychain.read(account: entry.id)
            }
        }
        .confirmationDialog("Remove \(entry?.title ?? "this server")?", isPresented: $removing, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                guard let entry else { return }
                Task {
                    await client.removeServer(entry)
                    dismiss()
                }
            }
        } message: {
            Text("Its address and password are taken off this iPhone. Nothing changes on the server.")
        }
    }

    private func save() async {
        busy = true
        var server = entry ?? ServerEntry(name: "", home: "")
        server.name = name.trimmingCharacters(in: .whitespaces)
        server.home = home.trimmingCharacters(in: .whitespaces)
        server.away = away.trimmingCharacters(in: .whitespaces)
        server.user = user.trimmingCharacters(in: .whitespaces)
        client.saveServer(server, password: password)
        await client.use(server)
        busy = false
        if client.isConnected, client.trustRequest == nil { dismiss() }
    }
}
