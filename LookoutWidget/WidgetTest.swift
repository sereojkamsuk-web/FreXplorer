import WidgetKit
import SwiftUI
import Security

// A settings-free test widget (2.53). It shows whether iOS ever asks the Latest alert widget for
// its content, and what this install lets the widget share with the app. Only for finding the
// problem; it goes away in the fixed version.

/// What the Latest alert widget did last, kept in the widget's own settings.
/// Both widgets run in the same extension, so the test widget can read it.
enum WidgetLog {
    private static func clock(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    /// Steps: "outline" (placeholder), "preview" (gallery preview), "content" (asked for real content), "result".
    static func note(_ step: String, _ detail: String = "") {
        let text = detail.isEmpty ? clock(Date()) : "\(clock(Date())) · \(detail)"
        UserDefaults.standard.set(text, forKey: "log.\(step)")
    }

    static func read(_ step: String) -> String? { UserDefaults.standard.string(forKey: "log.\(step)") }

    /// One line for the test widget.
    static var summary: (text: String, good: Bool) {
        if let result = read("result") {
            return ("content \(result)", result.hasSuffix("alert shown") || result.hasSuffix("picture shown"))
        }
        if let content = read("content") { return ("asked \(content) · no answer yet", false) }
        var parts = [read("outline").map { "outline \($0)" } ?? "outline never"]
        if let preview = read("preview") { parts.append("preview \(preview)") }
        parts.append("content never")
        return (parts.joined(separator: " · "), false)
    }
}

extension Shot {
    /// A few words for the log: what the widget ended up showing.
    var summary: String {
        switch kind {
        case .alert: return "alert shown"
        case .quiet: return image == nil ? "no alerts, no picture" : "no alerts, picture shown"
        case .setup: return "not set up (no address)"
        case .problem: return "\(title): \(text)"
        }
    }
}

/// What this install gives the widget: read from the keychain and the signing profile.
enum InstallCheck {
    /// The keychain group iOS gives the widget by default ("TEAM.bundle id"), and the status of asking for it.
    static func keychainDefault() -> (group: String?, status: OSStatus) {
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
        let group = (result as? [String: Any])?[kSecAttrAccessGroup as String] as? String
        return (group, status)
    }

    /// Whether the widget can read the settings the app saved in the app's own keychain group.
    static func appSettings() -> (text: String, good: Bool) {
        guard let group = WidgetStore.appKeychainGroup else { return ("no team found", false) }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: "FriXplorerWidgetSettings",
                                    kSecAttrAccount as String: "settings",
                                    kSecAttrAccessGroup as String: group,
                                    kSecReturnData as String: true]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess: return ("read OK", true)
        case errSecItemNotFound: return ("not there (\(status))", false)
        default: return ("can't read (\(status))", false)
        }
    }

    /// What the signing profile allows: its keychain and app group entitlements only.
    static func signing(_ bundle: URL = Bundle.main.bundleURL) -> (text: String, good: Bool) {
        guard let data = try? Data(contentsOf: bundle.appendingPathComponent("embedded.mobileprovision")),
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let profile = try? PropertyListSerialization.propertyList(from: data[start.lowerBound..<end.upperBound], format: nil) as? [String: Any],
              let entitlements = profile["Entitlements"] as? [String: Any] else { return ("no profile found", false) }
        let keychain = (entitlements["keychain-access-groups"] as? [String])?.first ?? "no keychain"
        let groups = entitlements["com.apple.security.application-groups"] as? [String] ?? []
        return ("\(keychain) · " + (groups.isEmpty ? "no groups" : groups.joined(separator: ", ")), !groups.isEmpty)
    }
}

struct TestLine: Hashable {
    let label: String
    let value: String
    let good: Bool
}

struct TestEntry: TimelineEntry {
    let date: Date
    let lines: [TestLine]

    static func now() -> TestEntry {
        let latest = WidgetLog.summary
        let keychain = InstallCheck.keychainDefault()
        let team = keychain.group?.split(separator: ".").first.map(String.init)
        let address: (text: String, good: Bool)
        if WidgetStore.group != nil || WidgetStore.keychainSettings() != nil {
            address = ("shared with the app", true)
        } else if let server = BuiltIn.server {
            let host = URL(string: server.contains("://") ? server : "http://\(server)").map { url in
                url.port.map { "\(url.host ?? server):\($0)" } ?? (url.host ?? server)
            } ?? server
            address = ("built in: \(host)" + (BuiltIn.camera.map { " · \($0)" } ?? ""), true)
        } else {
            address = ("none", false)
        }
        return TestEntry(date: Date(), lines: [
            TestLine(label: "Latest alert", value: latest.text, good: latest.good),
            TestLine(label: "Widget ID", value: Bundle.main.bundleIdentifier ?? "unknown", good: true),
            TestLine(label: "Team", value: team ?? "unknown (\(keychain.status))", good: team != nil),
            TestLine(label: "Address", value: address.text, good: address.good),
        ])
    }
}

struct TestProvider: TimelineProvider {
    func placeholder(in context: Context) -> TestEntry { .now() }

    func getSnapshot(in context: Context, completion: @escaping (TestEntry) -> Void) { completion(.now()) }

    func getTimeline(in context: Context, completion: @escaping (Timeline<TestEntry>) -> Void) {
        completion(Timeline(entries: [.now()], policy: .after(Date().addingTimeInterval(900))))
    }
}

private let testGreen = Color(red: 0.204, green: 0.78, blue: 0.349)
private let testOrange = Color(red: 0.984, green: 0.573, blue: 0.235)
private let testMuted = Color(red: 0.663, green: 0.678, blue: 0.722)

struct TestView: View {
    let entry: TestEntry

    private var ran: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: entry.date)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Circle().fill(testGreen).frame(width: 8, height: 8)
                Text("Widget test").font(.system(size: 14, weight: .heavy)).foregroundStyle(.white)
                Spacer(minLength: 4)
                Text("Ran \(ran)").font(.system(size: 12, weight: .semibold)).foregroundStyle(testGreen)
            }
            .padding(.bottom, 4)
            ForEach(entry.lines, id: \.self) { line in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(line.label)
                        .font(.system(size: 11))
                        .foregroundStyle(testMuted)
                        .frame(width: 78, alignment: .leading)
                    Text(line.value)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(line.good ? .white : testOrange)
                        .lineLimit(line.label == "Latest alert" ? 2 : 1)
                        .truncationMode(.middle)
                        .minimumScaleFactor(0.7)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct TestWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "WidgetTest", provider: TestProvider()) { entry in
            TestView(entry: entry)
                .containerBackground(for: .widget) { Color(red: 0.086, green: 0.094, blue: 0.122) }
        }
        .configurationDisplayName("FriXplorer test")
        .description("Shows where the Latest alert widget stops. Only for finding the problem.")
        .supportedFamilies([.systemMedium])
        .contentMarginsDisabled()
    }
}
