import Foundation
import Security

/// Settings the FriXplorer app shares with its widget: the server, the sign-in and the cameras.
/// They live in an app group, which both the app and the widget can open. The group's name is
/// found at run time, because a sideloading tool may rename it (for example adding the team id).
/// The same logic is in the app's WidgetShare.swift, so both always pick the same group.
enum WidgetStore {
    /// The app's bundle id (the widget's own id ends in ".widget").
    static var appID: String {
        let id = Bundle.main.bundleIdentifier ?? "com.example.lookout"
        return id.hasSuffix(".widget") ? String(id.dropLast(".widget".count)) : id
    }

    /// The signing team, read from where iOS keeps this app's own keychain items.
    static func teamID() -> String? {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: "frixplorer.team",
                                   kSecAttrAccount as String: "frixplorer.team"]
        var query = base
        query[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        var status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            var add = base
            add[kSecValueData as String] = Data("1".utf8)
            add[kSecReturnAttributes as String] = true
            status = SecItemAdd(add as CFDictionary, &result)
        }
        guard status == errSecSuccess, let attributes = result as? [String: Any],
              let group = attributes[kSecAttrAccessGroup as String] as? String,
              let team = group.split(separator: ".").first else { return nil }
        return String(team)
    }

    /// The first app group this build is allowed to open, or nil when sharing isn't available.
    static let group: String? = {
        var names = ["group.\(appID)"]
        if let team = teamID() { names += ["group.\(appID).\(team)", "group.com.example.lookout.\(team)"] }
        names.append("group.com.example.lookout")
        return names.first { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil }
    }()

    static var defaults: UserDefaults? { group.flatMap { UserDefaults(suiteName: $0) } }

    /// The password the app shared, kept in the keychain under the app group.
    static func password() -> String {
        guard let group else { return "" }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: "FriXplorerWidget",
                                    kSecAttrAccount as String: "password",
                                    kSecAttrAccessGroup as String: group,
                                    kSecReturnData as String: true]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// What the widget needs to reach Frigate.
struct WidgetSettings {
    var home: String
    var away: String
    var user: String
    var password: String
    /// Certificates the person trusted in the app, by "host:port".
    var trusted: [String: String]
    var cameras: [String]
    var titles: [String: String]

    /// The app's shared settings; a server address typed into the widget's own settings comes first.
    static func read(server: String?) -> WidgetSettings? {
        let shared = WidgetStore.defaults
        let trusted = shared?.dictionary(forKey: "trusted") as? [String: String] ?? [:]
        let cameras = shared?.stringArray(forKey: "cameras") ?? []
        let titles = shared?.dictionary(forKey: "titles") as? [String: String] ?? [:]
        if let server = server?.trimmingCharacters(in: .whitespaces), !server.isEmpty {
            let address = server.contains("://") ? server : "http://\(server)"
            return WidgetSettings(home: address, away: "", user: "", password: "", trusted: trusted, cameras: cameras, titles: titles)
        }
        guard let shared, let home = shared.string(forKey: "home"), !home.isEmpty else { return nil }
        return WidgetSettings(home: home, away: shared.string(forKey: "away") ?? "", user: shared.string(forKey: "user") ?? "",
                              password: WidgetStore.password(), trusted: trusted, cameras: cameras, titles: titles)
    }

    func title(of camera: String) -> String { titles[camera] ?? camera.prettyName }

    /// The camera id for a name chosen in the widget's settings (which shows names).
    func camera(named name: String?) -> String? {
        guard let name, !name.isEmpty, name != "All cameras" else { return nil }
        return titles.first { $0.value == name }?.key ?? (cameras.contains(name) ? name : nil)
    }
}

extension String {
    /// "front_door" → "Front door", "person-verified" → "Person".
    var prettyName: String {
        let words = replacingOccurrences(of: "-verified", with: "").replacingOccurrences(of: "_", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }
}
