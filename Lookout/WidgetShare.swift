import Foundation
import Security
import WidgetKit

/// Shares the server, sign-in and cameras with the FriXplorer widget (Home Screen and CarPlay),
/// and asks the widget to refresh when new alerts come in. The widget uses the same
/// group-finding logic (LookoutWidget/WidgetStore.swift), so both open the same app group.
enum WidgetShare {
    private static var appID: String {
        let id = Bundle.main.bundleIdentifier ?? "com.example.lookout"
        return id.hasSuffix(".widget") ? String(id.dropLast(".widget".count)) : id
    }

    private static func teamID() -> String? {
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

    /// The app group both sides can open, or nil when this install doesn't allow sharing.
    static let group: String? = {
        var names = ["group.\(appID)"]
        if let team = teamID() { names += ["group.\(appID).\(team)", "group.com.example.lookout.\(team)"] }
        names.append("group.com.example.lookout")
        return names.first { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil }
    }()

    /// The app's own keychain group, which a widget may read when the install allows it.
    private static var keychainGroup: String? { teamID().map { "\($0).\(appID)" } }

    /// Called when the app opens and after it connects: the widget then signs in the same way.
    /// Cameras are only replaced when the app has them (after connecting).
    static func save(home: String, away: String, user: String, password: String,
                     cameras: [String], titles: [String: String], server: String) {
        let trusted = UserDefaults.standard.dictionary(forKey: "trustedCertificates") as? [String: String] ?? [:]
        var keptCameras = cameras, keptTitles = titles
        if let group, let shared = UserDefaults(suiteName: group) {
            shared.set(home, forKey: "home")
            shared.set(away, forKey: "away")
            shared.set(user, forKey: "user")
            if !cameras.isEmpty {
                shared.set(cameras, forKey: "cameras")
                shared.set(titles, forKey: "titles")
            } else {
                keptCameras = shared.stringArray(forKey: "cameras") ?? []
                keptTitles = shared.dictionary(forKey: "titles") as? [String: String] ?? [:]
            }
            shared.set(server, forKey: "server")
            shared.set(trusted, forKey: "trusted")
            savePassword(password, group: group)
        } else if cameras.isEmpty, let old = keychainSettings() {
            keptCameras = old["cameras"] as? [String] ?? []
            keptTitles = old["titles"] as? [String: String] ?? [:]
        }
        // The second way: everything in one item in the app's own keychain group.
        if let keychainGroup {
            let settings: [String: Any] = ["home": home, "away": away, "user": user, "password": password,
                                           "cameras": keptCameras, "titles": keptTitles, "trusted": trusted, "server": server]
            if let data = try? JSONSerialization.data(withJSONObject: settings) {
                let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                           kSecAttrService as String: "FriXplorerWidgetSettings",
                                           kSecAttrAccount as String: "settings",
                                           kSecAttrAccessGroup as String: keychainGroup]
                SecItemDelete(item as CFDictionary)
                var add = item
                add[kSecValueData as String] = data
                add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
                SecItemAdd(add as CFDictionary, nil)
            }
        }
        WidgetCenter.shared.reloadAllTimelines()
    }

    private static func keychainSettings() -> [String: Any]? {
        guard let keychainGroup else { return nil }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: "FriXplorerWidgetSettings",
                                    kSecAttrAccount as String: "settings",
                                    kSecAttrAccessGroup as String: keychainGroup,
                                    kSecReturnData as String: true]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    /// Whether the widget can use the app's settings, for More, About.
    /// The app group counts straight away; the keychain route counts once the widget reported reading it.
    static var sharing: Bool {
        if group != nil { return true }
        guard let keychainGroup else { return false }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: "FriXplorerWidgetSeen",
                                    kSecAttrAccount as String: "seen",
                                    kSecAttrAccessGroup as String: keychainGroup,
                                    kSecReturnData as String: true]
        var result: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess
    }

    private static func savePassword(_ password: String, group: String) {
        let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: "FriXplorerWidget",
                                   kSecAttrAccount as String: "password",
                                   kSecAttrAccessGroup as String: group]
        SecItemDelete(item as CFDictionary)
        guard !password.isEmpty else { return }
        var add = item
        add[kSecValueData as String] = Data(password.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    /// The address built into the widget, used when this install can't share (FriXplorerServer in its Info.plist).
    static var builtInAddress: String? {
        guard let plugins = Bundle.main.builtInPlugInsURL,
              let widget = Bundle(url: plugins.appendingPathComponent("LookoutWidget.appex")),
              let server = (widget.object(forInfoDictionaryKey: "FriXplorerServer") as? String)?.trimmingCharacters(in: .whitespaces),
              !server.isEmpty else { return nil }
        return server
    }

    /// The camera built into the widget, or nil for all cameras.
    static var builtInCamera: String? {
        guard let plugins = Bundle.main.builtInPlugInsURL,
              let widget = Bundle(url: plugins.appendingPathComponent("LookoutWidget.appex")),
              let camera = (widget.object(forInfoDictionaryKey: "FriXplorerCamera") as? String)?.trimmingCharacters(in: .whitespaces),
              !camera.isEmpty else { return nil }
        return camera
    }

    // MARK: Widget check, in More, About

    /// The signing team, as iOS shows it in the app's own keychain group.
    static var team: String? { teamID() }

    /// Whether the settings for the widget are in the app's keychain group.
    static var keychainItem: (text: String, good: Bool) {
        guard let keychainGroup else { return ("No team found", false) }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: "FriXplorerWidgetSettings",
                                    kSecAttrAccount as String: "settings",
                                    kSecAttrAccessGroup as String: keychainGroup,
                                    kSecReturnData as String: true]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return status == errSecSuccess ? ("Saved", true) : ("Not saved (\(status))", false)
    }

    /// What the signing profile allows: its keychain and app group entitlements only, never its device list.
    static var signing: String {
        guard let data = try? Data(contentsOf: Bundle.main.bundleURL.appendingPathComponent("embedded.mobileprovision")),
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let profile = try? PropertyListSerialization.propertyList(from: data[start.lowerBound..<end.upperBound], format: nil) as? [String: Any],
              let entitlements = profile["Entitlements"] as? [String: Any] else { return "No profile found" }
        let keychain = (entitlements["keychain-access-groups"] as? [String])?.first ?? "no keychain"
        let groups = entitlements["com.apple.security.application-groups"] as? [String] ?? []
        return "\(keychain) · " + (groups.isEmpty ? "no groups" : groups.joined(separator: ", "))
    }

    nonisolated(unsafe) private static var lastReload = Date.distantPast

    /// New or finished alerts: refresh the widget, at most every 30 seconds.
    /// This works with or without sharing: the widget then looks at Frigate again itself.
    static func alertsChanged() {
        guard Date().timeIntervalSince(lastReload) > 30 else { return }
        lastReload = Date()
        WidgetCenter.shared.reloadAllTimelines()
    }
}
