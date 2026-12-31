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

    /// The keychain group of the app itself ("TEAMID.bundle id"). When this install lets the widget
    /// read it (a wildcard keychain permission from the signing profile), the app's settings come this way.
    static var appKeychainGroup: String? { teamID().map { "\($0).\(appID)" } }

    /// Settings the app left in its own keychain group, if the widget may read them.
    static func keychainSettings() -> [String: Any]? {
        guard let group = appKeychainGroup else { return nil }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: "FriXplorerWidgetSettings",
                                    kSecAttrAccount as String: "settings",
                                    kSecAttrAccessGroup as String: group,
                                    kSecReturnData as String: true]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data,
              let settings = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return settings
    }

    /// Tells the app (shown in More, About) that the widget could read its settings.
    static func reportSeen(_ how: String) {
        guard let group = how == "group" ? WidgetStore.group : appKeychainGroup else { return }
        let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: "FriXplorerWidgetSeen",
                                   kSecAttrAccount as String: "seen",
                                   kSecAttrAccessGroup as String: group]
        SecItemDelete(item as CFDictionary)
        var add = item
        add[kSecValueData as String] = Data("\(how) \(Int(Date().timeIntervalSince1970))".utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    /// Cameras the widget found itself, through its own Server address.
    static var ownCameras: [String] {
        get { UserDefaults.standard.stringArray(forKey: "ownCameras") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "ownCameras") }
    }
    static var ownTitles: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: "ownTitles") as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "ownTitles") }
    }

    /// The camera list for the widget's settings: from the app, else what the widget found itself.
    static func cameraList() -> (cameras: [String], titles: [String: String]) {
        if let shared = defaults, let cameras = shared.stringArray(forKey: "cameras"), !cameras.isEmpty {
            return (cameras, shared.dictionary(forKey: "titles") as? [String: String] ?? [:])
        }
        if let settings = keychainSettings(), let cameras = settings["cameras"] as? [String], !cameras.isEmpty {
            return (cameras, settings["titles"] as? [String: String] ?? [:])
        }
        return (ownCameras, ownTitles)
    }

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

    /// Where the settings came from: "group", "keychain" or "address".
    var source = "address"

    /// The app's shared settings (app group, or the app's keychain group) when this install allows them,
    /// otherwise the address built into this version.
    static func read(server: String?) -> WidgetSettings? {
        let list = WidgetStore.cameraList()
        if let shared = shared(list) { return shared }
        if let server = server?.trimmingCharacters(in: .whitespaces), !server.isEmpty {
            let address = server.contains("://") ? server : "http://\(server)"
            return WidgetSettings(home: address, away: "", user: "", password: "", trusted: [:],
                                  cameras: list.cameras, titles: list.titles, source: "address")
        }
        return nil
    }

    private static func shared(_ list: (cameras: [String], titles: [String: String])) -> WidgetSettings? {
        if let shared = WidgetStore.defaults, let home = shared.string(forKey: "home"), !home.isEmpty {
            return WidgetSettings(home: home, away: shared.string(forKey: "away") ?? "", user: shared.string(forKey: "user") ?? "",
                                  password: WidgetStore.password(), trusted: shared.dictionary(forKey: "trusted") as? [String: String] ?? [:],
                                  cameras: list.cameras, titles: list.titles, source: "group")
        }
        if let settings = WidgetStore.keychainSettings(), let home = settings["home"] as? String, !home.isEmpty {
            return WidgetSettings(home: home, away: settings["away"] as? String ?? "", user: settings["user"] as? String ?? "",
                                  password: settings["password"] as? String ?? "", trusted: settings["trusted"] as? [String: String] ?? [:],
                                  cameras: list.cameras, titles: list.titles, source: "keychain")
        }
        return nil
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
