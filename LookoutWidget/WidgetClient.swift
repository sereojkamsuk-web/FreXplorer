import Foundation
import CryptoKit
import UIKit

struct WidgetProblem: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// A small Frigate client for the widget: signs in, then reads alerts and pictures.
final class WidgetClient: NSObject, URLSessionDelegate {
    private let settings: WidgetSettings
    private var base: URL?
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        config.httpCookieAcceptPolicy = .always
        config.httpShouldSetCookies = true
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    init(_ settings: WidgetSettings) { self.settings = settings }

    deinit { session.finishTasksAndInvalidate() }

    /// Tries the home address, then the away one.
    func connect() async throws {
        var last: Error = WidgetProblem(message: "No server address.")
        for text in [settings.home, settings.away] {
            let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: " /"))
            guard !trimmed.isEmpty, let url = URL(string: trimmed), url.host != nil else { continue }
            base = url
            do {
                if !settings.user.isEmpty { try await login() }
                _ = try await data("api/version")
                return
            } catch {
                last = error
            }
        }
        base = nil
        throw last
    }

    private func login() async throws {
        var request = URLRequest(url: try url("api/login"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "X-CSRF-TOKEN")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["user": settings.user, "password": settings.password])
        let (_, response) = try await session.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        // 404: sign-in is switched off on this server.
        if code != 200 && code != 404 { throw WidgetProblem(message: code == 401 ? "Sign-in failed." : "Sign-in failed (\(code)).") }
    }

    private func url(_ path: String, _ query: [String: String] = [:]) throws -> URL {
        guard let base, var parts = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false) else {
            throw WidgetProblem(message: "Not connected.")
        }
        if !query.isEmpty { parts.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        guard let url = parts.url else { throw WidgetProblem(message: "Bad address.") }
        return url
    }

    func data(_ path: String, _ query: [String: String] = [:]) async throws -> Data {
        let (data, response) = try await session.data(from: try url(path, query))
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw WidgetProblem(message: "Frigate answered \(code).") }
        return data
    }

    func json(_ path: String, _ query: [String: String] = [:]) async throws -> Any {
        try JSONSerialization.jsonObject(with: try await data(path, query))
    }

    /// A picture, made small enough for a widget.
    func picture(_ path: String, _ query: [String: String] = [:]) async -> UIImage? {
        guard let data = try? await data(path, query), let image = UIImage(data: data) else { return nil }
        // Big enough to stay sharp in the wide widget (about 513 × 480 pixels), small enough for its memory.
        let longest = max(image.size.width, image.size.height)
        guard longest > 960 else { return image }
        let scale = 960 / longest
        let size = CGSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }

    /// Frigate's own certificate on port 8971: only the exact one the person trusted in the app.
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = space.serverTrust else {
            return (.performDefaultHandling, nil)
        }
        if SecTrustEvaluateWithError(trust, nil) { return (.performDefaultHandling, nil) }
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first else {
            return (.cancelAuthenticationChallenge, nil)
        }
        let print = SHA256.hash(data: SecCertificateCopyData(leaf) as Data).map { String(format: "%02X", $0) }.joined(separator: ":")
        if settings.trusted["\(space.host.lowercased()):\(space.port)"] == print { return (.useCredential, URLCredential(trust: trust)) }
        return (.cancelAuthenticationChallenge, nil)
    }
}
