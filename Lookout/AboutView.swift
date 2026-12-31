import SwiftUI

/// The app's name and version, and which Frigate server it is talking to.
struct AboutView: View {
    @EnvironmentObject var client: FrigateClient
    @Environment(\.openURL) private var openURL
    @State private var stats: ServerStats?
    @State private var widgetSharing = WidgetShare.sharing

    static var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let short = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    private var frigate: String { stats?.service?.version?.components(separatedBy: "-").first ?? "…" }

    private var server: String {
        guard let base = client.base, let host = base.host else { return "…" }
        return base.port.map { "\(host):\($0)" } ?? host
    }

    var body: some View {
        Page(title: "About") {
            VStack(spacing: 6) {
                Image("AboutLogo")
                    .resizable().scaledToFit()
                    .frame(width: 96, height: 96)
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .shadow(color: .black.opacity(0.18), radius: 9, y: 4)
                    .accessibilityHidden(true)
                Text("FriXplorer").font(.system(size: 24, weight: .heavy)).padding(.top, 6)
                Text("Version \(AboutView.version)").font(.system(size: 14)).foregroundStyle(Theme.muted)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)

            VStack(spacing: 0) {
                info("Frigate", frigate)
                info("Server", server)
                info("Signed in as", client.signedInUser)
                info("Cameras", "\(client.cameras.count)")
                widgetRow
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
            Text(LocalizedStringKey(widgetNote))
                .font(.system(size: 12)).foregroundStyle(Theme.muted)
                .padding(.horizontal, 14).padding(.top, -8)

            widgetCheck

            VStack(spacing: 0) {
                link("Frigate documentation", "https://docs.frigate.video")
                link("FriXplorer on GitHub", "https://github.com/sereojkamsuk-web/FreXplorer", last: true)
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16))

            Text("FriXplorer is an independent app for Frigate NVR.\nIt is not made by the Frigate team.")
                .font(.system(size: 12)).foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
        .task {
            stats = try? await client.stats()
            // The widget reports back after it reads the app's settings, which takes a moment.
            try? await Task.sleep(for: .seconds(4))
            widgetSharing = WidgetShare.sharing
        }
    }

    /// Under the Widget row: where the widget gets its server from.
    private var widgetNote: String {
        if widgetSharing { return "The widget uses this server and sign-in, at home and away, the same as the app." }
        guard let address = WidgetShare.builtInAddress else {
            return "This install can't share the sign-in with the widget, and this version has no address built in for it."
        }
        let cameras = WidgetShare.builtInCamera.map { "the \($0.replacingOccurrences(of: "_", with: " ")) camera" } ?? "all cameras"
        return "This install can't share the sign-in with the widget, so the widget uses the address built into this version: \(address), \(cameras)."
    }

    /// Whether the Home Screen and CarPlay widget can use the app's server and sign-in, or its built-in address.
    private var widgetRow: some View {
        let ready = widgetSharing || WidgetShare.builtInAddress != nil
        return HStack {
            Text("Widget").foregroundStyle(Theme.text)
            Spacer()
            Circle().fill(ready ? Theme.online : Color.orange).frame(width: 8, height: 8)
            Text(widgetSharing ? "Sharing with the app" : ready ? "Built-in address" : "Not set up").foregroundStyle(Theme.muted).lineLimit(1)
        }
        .font(.system(size: 15))
        .padding(.horizontal, 14).padding(.vertical, 13)
        .accessibilityElement(children: .combine)
    }

    /// What Sideloadly gave this install. Kept for 2.54 to confirm the widget fix, removed after.
    private var widgetCheck: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("WIDGET CHECK")
                .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.muted)
                .padding(.horizontal, 14)
            VStack(spacing: 0) {
                info("Team", WidgetShare.team ?? "Unknown", colour: WidgetShare.team == nil ? .orange : Theme.muted)
                info("App group", WidgetShare.group ?? "Not allowed", colour: WidgetShare.group == nil ? .orange : Theme.online, last: true)
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
            Text("Stays for this version, goes in the next one.")
                .font(.system(size: 12)).foregroundStyle(Theme.muted)
                .padding(.horizontal, 14)
        }
    }

    private func info(_ title: String, _ value: String, colour: Color = Theme.muted, last: Bool = false) -> some View {
        HStack {
            Text(title).foregroundStyle(Theme.text)
            Spacer()
            Text(value).foregroundStyle(colour).lineLimit(1).truncationMode(.middle).minimumScaleFactor(0.75)
        }
        .font(.system(size: 15))
        .padding(.horizontal, 14).padding(.vertical, 13)
        .overlay(alignment: .bottom) { if !last { Theme.line.frame(height: 1) } }
        .accessibilityElement(children: .combine)
    }

    private func link(_ title: String, _ address: String, last: Bool = false) -> some View {
        Button {
            if let url = URL(string: address) { openURL(url) }
        } label: {
            HStack {
                Text(title)
                Spacer()
                Image(systemName: "arrow.up.right.square")
            }
            .font(.system(size: 15))
            .foregroundStyle(Theme.accent)
            .padding(.horizontal, 14).padding(.vertical, 13)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) { if !last { Theme.line.frame(height: 1) } }
    }
}

/// "Automatic, Light, Dark", used in More and Settings.
struct AppearancePicker: View {
    @AppStorage("appearance") private var appearance = "dark"

    var body: some View {
        Picker("Appearance", selection: $appearance) {
            Text("Automatic").tag("system")
            Text("Light").tag("light")
            Text("Dark").tag("dark")
        }
        .pickerStyle(.menu)
        .labelsHidden()
    }
}

/// The five colour dots; the chosen one has a ring.
struct ColourPicker: View {
    @AppStorage("themeColour") private var themeColour = "purple"

    var body: some View {
        HStack(spacing: 6) {
            ForEach(ThemeColour.allCases) { colour in
                let on = colour.rawValue == themeColour
                Button { themeColour = colour.rawValue } label: {
                    Circle().fill(colour.swatch)
                        .frame(width: on ? 18 : 22, height: on ? 18 : 22)
                        .frame(width: 26, height: 26)
                        .overlay(Circle().strokeBorder(on ? colour.swatch : .clear, lineWidth: 2))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(colour.title)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}
