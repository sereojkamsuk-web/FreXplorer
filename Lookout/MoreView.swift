import SwiftUI

/// Everything that does not have its own tab: the desktop app's other pages and the app's settings.
struct MoreView: View {
    @EnvironmentObject var client: FrigateClient
    @EnvironmentObject var socket: FrigateSocket
    @EnvironmentObject var router: Router
    @Environment(\.openURL) private var openURL
    @State private var confirm: Confirmation?
    @State private var notice: String?
    @State private var changingPassword = false
    @State private var openConfig = false
    @AppStorage("themeColour") private var themeColour = "purple"
    /// How many seconds before an alert its recording starts playing (was in Settings).
    @AppStorage("preroll") private var preroll = 2.0
    @State private var stats: ServerStats?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 6) {
                        StatusDot(on: true, trouble: !socket.linked)
                        Text(socket.linked ? "Live updates on" : "Live updates off")
                        Spacer()
                        Text(client.signedInUser).foregroundStyle(Theme.muted)
                    }
                    .font(.system(size: 12))
                    // Server options first: the servers, how Frigate is doing, and its settings file (2.58).
                    MenuSection(title: "Server") {
                        link("server.rack", "Manage servers", "\(client.serverName) · \(client.isAdmin ? "Admin" : "Viewer")") { ConnectionView() }
                        NavigationLink { SystemView() } label: {
                            MenuRow(symbol: "gauge.medium", title: "Status", detail: statusText, badge: stats == nil ? "" : "Running")
                        }
                        .buttonStyle(.plain)
                        if client.isAdmin {
                            // A warning first: a bad edit can stop Frigate.
                            button("doc.badge.gearshape", "Configuration", "Edit Frigate's settings file") {
                                confirm = Confirmation(title: "Edit Frigate's settings file?",
                                                       message: "Changes go straight to Frigate. A mistake can stop cameras recording or stop Frigate from starting. Save a copy first if you're not sure.",
                                                       button: "Open") { openConfig = true }
                            }
                            NavigationLink { StorageView() } label: {
                                MenuRow(symbol: "internaldrive", title: "Storage", detail: storageText, fraction: storageFraction)
                            }
                            .buttonStyle(.plain)
                            link("doc.plaintext", "Logs", "Frigate, go2rtc and web server") { LogsView() }
                            link("person.2", "Users", "Accounts and roles") { UsersView() }
                            link("arrow.counterclockwise", "Debug replay", "Play a recording through detection") { ReplayView() }
                        }
                    }
                    MenuSection(title: "Home") {
                        button("magnifyingglass", "Objects", "Everything the cameras saw, and search") { router.showObjects = true }
                        link("square.grid.2x2", "Overview", "Server and cameras at a glance") { OverviewView() }
                        link("film", "Exports", "Kept recordings and cases") { ExportsView() }
                        if client.isAdmin {
                            link("square.3.layers.3d", "Profiles", "Change several camera settings at once") { ProfilesView() }
                        }
                    }
                    MenuSection(title: "AI") {
                        link("person.crop.square", "Faces", "Recognized faces and who they are") { FacesView() }
                        link("square.on.circle", "Classification", "Models that tell things apart") { ModelsView() }
                        link("bubble.left.and.bubble.right", "Chat", "Ask about your cameras") { ChatView() }
                    }
                    MenuSection(title: "Account") {
                        if !client.username.isEmpty {
                            button("key", "Change my password", "") { changingPassword = true }
                        }
                        if client.isAdmin {
                            button("power", "Restart Frigate", "Cameras stop for a moment") {
                                confirm = Confirmation(title: "Restart Frigate?", message: "Recording and detection stop for a moment.",
                                                       button: "Restart") {
                                    Task {
                                        do {
                                            try await client.call("POST", "api/restart")
                                            notice = "Frigate is restarting"
                                        } catch { notice = error.localizedDescription }
                                    }
                                }
                            }
                        }
                        button("safari", "Open in the browser", "Frigate's own web page") {
                            if let base = client.base { openURL(base) }
                        }
                    }
                    MenuSection(title: "App") {
                        setting("circle.lefthalf.filled", "Appearance", "Dark, light or the same as the iPhone") { AppearancePicker() }
                        setting("drop", "Colour", ThemeColour(rawValue: themeColour)?.title ?? "Purple") { ColourPicker() }
                        setting("play.circle", "Playback", "Reviews start early") {
                            Picker("Seconds", selection: $preroll) {
                                ForEach([0.0, 2.0, 5.0, 10.0], id: \.self) { Text("\(Int($0)) s").tag($0) }
                            }
                        }
                    }
                    MenuSection(title: "About") {
                        link("info.circle", "About FriXplorer", "Version \(AboutView.version)") { AboutView() }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("More")
            .navigationBarTitleDisplayMode(.large)
            // Also opened from other screens, such as "Objects seen here" on a camera.
            .navigationDestination(isPresented: $router.showObjects) { ObjectsView(embedded: true) }
            .navigationDestination(isPresented: $openConfig) { ConfigView() }
            .sheet(isPresented: $changingPassword) { PasswordSheet(user: client.username, own: true) }
            .confirmation($confirm)
            .notice($notice)
            .task(id: client.activeID) { stats = try? await client.stats() }
        }
    }

    /// "Frigate 0.18.4 · up 5 days, 22 hours".
    private var statusText: String {
        guard let service = stats?.service else { return "How Frigate is doing" }
        let version = service.version?.components(separatedBy: "-").first ?? ""
        let name = version.isEmpty ? "Frigate" : "Frigate \(version)"
        guard let seconds = service.uptime else { return name }
        let hours = Int(seconds / 3600)
        return "\(name) · up \(hours / 24) day\(hours / 24 == 1 ? "" : "s"), \(hours % 24) hour\(hours % 24 == 1 ? "" : "s")"
    }

    private var recordingsDisk: ServerStats.Service.Disk? { stats?.service?.storage?["/media/frigate/recordings"] }

    /// "571.01 GB of 1.58 TB"; the bars for each camera are on the Storage page.
    private var storageText: String {
        guard let used = recordingsDisk?.used, let total = recordingsDisk?.total, total > 0 else { return "Disk use and clean-up" }
        let size = { (megabytes: Double) in ByteCountFormatter.string(fromByteCount: Int64(megabytes * 1_048_576), countStyle: .binary) }
        return "\(size(used)) of \(size(total))"
    }

    private var storageFraction: Double? {
        guard let used = recordingsDisk?.used, let total = recordingsDisk?.total, total > 0 else { return nil }
        return used / total
    }

    private func link<Destination: View>(_ symbol: String, _ title: String, _ detail: String,
                                         @ViewBuilder destination: @escaping () -> Destination) -> some View {
        NavigationLink { destination() } label: { MenuRow(symbol: symbol, title: title, detail: detail) }
            .buttonStyle(.plain)
    }

    /// A row with a control on the right instead of an arrow.
    private func setting<Control: View>(_ symbol: String, _ title: String, _ detail: String,
                                        @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.accent).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                Text(detail).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(2)
            }
            Spacer(minLength: 4)
            control()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func button(_ symbol: String, _ title: String, _ detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { MenuRow(symbol: symbol, title: title, detail: detail) }
            .buttonStyle(.plain)
    }
}
