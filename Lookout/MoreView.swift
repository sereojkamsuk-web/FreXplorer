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
    /// The last look at Frigate failed, and when the last look was.
    @State private var failed = false
    @State private var checked: Date?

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
                    // The server and how it's doing; tap for the Status page (2.59).
                    NavigationLink { SystemView() } label: {
                        ServerCard(stats: stats, failed: failed, checked: checked)
                    }
                    .buttonStyle(.plain)
                    // Server options first: the servers, how Frigate is doing, and its settings file (2.58).
                    MenuSection(title: "Server") {
                        link("server.rack", "Manage servers", "\(client.serverName) · \(client.isAdmin ? "Admin" : "Viewer")") { ConnectionView() }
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
            .task(id: client.activeID) {
                // Every 10 seconds while More is open, so the card stays up to date.
                stats = nil
                failed = false
                checked = nil
                while !Task.isCancelled {
                    do {
                        stats = try await client.stats()
                        failed = false
                    } catch {
                        if Task.isCancelled { break }
                        failed = true
                    }
                    checked = Date()
                    try? await Task.sleep(for: .seconds(10))
                }
            }
        }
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

/// The top of More: the server, whether Frigate is running, and a few numbers (2.59).
struct ServerCard: View {
    @EnvironmentObject var client: FrigateClient
    let stats: ServerStats?
    let failed: Bool
    let checked: Date?

    private enum Health { case checking, running, unreachable }

    private var state: Health { failed ? .unreachable : stats == nil ? .checking : .running }

    private var colour: Color {
        switch state {
        case .running: Theme.online
        case .unreachable: Theme.danger
        case .checking: Theme.muted
        }
    }

    private var stateText: String {
        switch state {
        case .running: "Running"
        case .unreachable: "Can't reach"
        case .checking: "Checking"
        }
    }

    /// "At home · 192.168.0.226", or "Away · …" when the away address is in use.
    private var whereText: String {
        let home = URL(string: client.homeURL)?.host
        let host = client.base?.host ?? home ?? ""
        let away = !client.awayURL.isEmpty && client.base?.host != nil && client.base?.host != home
        return host.isEmpty ? (away ? "Away" : "At home") : "\(away ? "Away" : "At home") · \(host)"
    }

    private var uptime: String {
        guard let seconds = stats?.service?.uptime else { return "–" }
        let minutes = Int(seconds / 60)
        let days = minutes / 1440, hours = (minutes % 1440) / 60
        return days > 0 ? "\(days)d \(hours)h" : "\(hours)h \(minutes % 60)m"
    }

    private var version: String {
        let text = stats?.service?.version?.components(separatedBy: "-").first ?? ""
        return text.isEmpty ? "–" : text
    }

    private var detections: String {
        guard let fps = stats?.detection_fps else { return "–" }
        return "\(Int(fps.rounded()))/s"
    }

    private func checkedText(_ now: Date) -> String {
        guard let checked else { return "Checking…" }
        let seconds = max(0, Int(now.timeIntervalSince(checked)))
        let ago = seconds < 60 ? "\(seconds) s ago" : "\(seconds / 60) min ago"
        return state == .unreachable ? "Tried \(ago)" : "Checked \(ago)"
    }

    var body: some View {
        let running = state == .running
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                ZStack {
                    Circle().fill(Theme.accent.opacity(0.12))
                    Circle().strokeBorder(colour, lineWidth: 3)
                    Image(systemName: "server.rack")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                }
                .frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(client.serverName)
                            .font(.system(size: 20, weight: .heavy))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        HStack(spacing: 6) {
                            Circle().fill(colour).frame(width: 8, height: 8)
                            Text(stateText)
                        }
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(colour)
                    }
                    Text(whereText)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                }
            }
            HStack(spacing: 0) {
                metric(running ? uptime : "–", "up")
                Theme.line.frame(width: 1, height: 30)
                metric(running ? version : "–", "Frigate")
                Theme.line.frame(width: 1, height: 30)
                metric(running ? detections : "–", "detections")
                Theme.line.frame(width: 1, height: 30)
                metric(client.signedInUser.isEmpty ? "–" : client.signedInUser, client.isAdmin ? "Admin" : "Viewer")
            }
            .padding(.vertical, 10)
            .overlay(alignment: .top) { Theme.line.frame(height: 1) }
            .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
            .padding(.top, 14)
            HStack {
                SwiftUI.TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(checkedText(context.date))
                }
                Spacer()
                Text("Status ›").fontWeight(.semibold).foregroundStyle(Theme.accent)
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Theme.muted)
            .padding(.top, 9)
        }
        .padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 10)
        .background(
            LinearGradient(colors: [Theme.accent.opacity(0.14), Theme.card], startPoint: .topLeading, endPoint: .center),
            in: RoundedRectangle(cornerRadius: 22)
        )
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Theme.line))
        .contentShape(RoundedRectangle(cornerRadius: 22))
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the Status page")
    }

    private func metric(_ value: String, _ label: String) -> some View {
        VStack(spacing: 1) {
            Text(value)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.muted)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }
}
