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

    /// Called after the app connects: the widget then signs in the same way.
    static func save(home: String, away: String, user: String, password: String,
                     cameras: [String], titles: [String: String], server: String) {
        guard let group, let shared = UserDefaults(suiteName: group) else { return }
        shared.set(home, forKey: "home")
        shared.set(away, forKey: "away")
        shared.set(user, forKey: "user")
        shared.set(cameras, forKey: "cameras")
        shared.set(titles, forKey: "titles")
        shared.set(server, forKey: "server")
        shared.set(UserDefaults.standard.dictionary(forKey: "trustedCertificates") ?? [:], forKey: "trusted")
        savePassword(password, group: group)
        WidgetCenter.shared.reloadAllTimelines()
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

    nonisolated(unsafe) private static var lastReload = Date.distantPast

    /// New or finished alerts: refresh the widget, at most every 30 seconds.
    static func alertsChanged() {
        guard group != nil, Date().timeIntervalSince(lastReload) > 30 else { return }
        lastReload = Date()
        WidgetCenter.shared.reloadAllTimelines()
    }
}
