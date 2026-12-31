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
    @State private var showingStatus = false
    /// When a restart was sent; cleared once Frigate answers with a fresh up time (2.61).
    @State private var restartSent: Date?
    @State private var pollNow = false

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
                    // The server and how it's doing; tap for the Status page (2.59), Restart beside Status (2.61).
                    ServerCard(stats: stats, failed: failed, checked: checked, restartSent: restartSent,
                               onRestart: askRestart, onStatus: { showingStatus = true })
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
            .navigationDestination(isPresented: $showingStatus) { SystemView() }
            .sheet(isPresented: $changingPassword) { PasswordSheet(user: client.username, own: true) }
            .confirmation($confirm)
            .notice($notice)
            .task(id: client.activeID) {
                // Every 10 seconds while More is open, so the card stays up to date; every 3 while restarting.
                stats = nil
                failed = false
                checked = nil
                restartSent = nil
                while !Task.isCancelled {
                    do {
                        let fresh = try await client.stats()
                        stats = fresh
                        failed = false
                        // Back once its up time is shorter than the time since the restart was sent.
                        if let sent = restartSent, let up = fresh.service?.uptime, up < Date().timeIntervalSince(sent) + 2 {
                            restartSent = nil
                            notice = "Frigate is running again"
                        }
                    } catch {
                        if Task.isCancelled { break }
                        failed = true
                    }
                    checked = Date()
                    if let sent = restartSent, Date().timeIntervalSince(sent) > 300 { restartSent = nil }
                    let wait = restartSent == nil ? 10 : 3
                    for _ in 0..<wait {
                        try? await Task.sleep(for: .seconds(1))
                        if Task.isCancelled || pollNow { break }
                    }
                    pollNow = false
                }
            }
        }
    }

    private func askRestart() {
        confirm = Confirmation(title: "Restart Frigate on \(client.serverName)?",
                               message: "Recording and live view stop for about a minute while Frigate starts again.",
                               button: "Restart") { Task { await restart() } }
    }

    private func restart() async {
        do {
            try await client.call("POST", "api/restart", timeout: 15)
        } catch let error as FrigateError {
            notice = error.message
            return
        } catch {
            // Frigate can drop the connection as it goes down; carry on as restarting.
        }
        restartSent = Date()
        pollNow = true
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
    var restartSent: Date? = nil
    var onRestart: () -> Void = {}
    var onStatus: () -> Void = {}
    @State private var spin = false

    private enum Health { case checking, running, unreachable, restarting }

    private var state: Health {
        restartSent != nil ? .restarting : failed ? .unreachable : stats == nil ? .checking : .running
    }

    private var colour: Color {
        switch state {
        case .running: Theme.online
        case .unreachable: Theme.danger
        case .checking: Theme.muted
        case .restarting: Theme.alert
        }
    }

    private var stateText: String {
        switch state {
        case .running: "Running"
        case .unreachable: "Can't reach"
        case .checking: "Checking"
        case .restarting: "Restarting"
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
        if let restartSent {
            let seconds = max(0, Int(now.timeIntervalSince(restartSent)))
            return seconds < 60 ? "Sent \(seconds) s ago" : "Sent \(seconds / 60) min ago"
        }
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
                    if state == .restarting {
                        // A turning orange ring while Frigate starts again.
                        Circle().inset(by: 1.5).trim(from: 0, to: 0.75)
                            .stroke(colour, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .rotationEffect(.degrees(spin ? 360 : 0))
                            .animation(.linear(duration: 1.2).repeatForever(autoreverses: false), value: spin)
                            .onAppear { spin = true }
                            .onDisappear { spin = false }
                    } else {
                        Circle().strokeBorder(colour, lineWidth: 3)
                    }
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
                            if state == .restarting {
                                ProgressView().controlSize(.mini).tint(colour)
                            } else {
                                Circle().fill(colour).frame(width: 8, height: 8)
                            }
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
            .opacity(state == .restarting ? 0.5 : 1)
            .padding(.vertical, 10)
            .overlay(alignment: .top) { Theme.line.frame(height: 1) }
            .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
            .padding(.top, 14)
            // A little bigger (2.61): when it last checked, then a red Restart (admins) and Status.
            HStack(spacing: 8) {
                SwiftUI.TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(checkedText(context.date))
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(state == .restarting ? Theme.alert : Theme.muted)
                Spacer(minLength: 4)
                if client.isAdmin {
                    Button(action: onRestart) {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.clockwise").font(.system(size: 12, weight: .bold))
                            Text(state == .restarting ? "Restarting…" : "Restart")
                        }
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12).frame(height: 32)
                        .background(Theme.restart, in: Capsule())
                        .opacity(state == .restarting ? 0.45 : 1)
                    }
                    .buttonStyle(.plain)
                    .disabled(state == .restarting)
                    .accessibilityLabel(state == .restarting ? "Restarting Frigate" : "Restart Frigate")
                }
                Button(action: onStatus) {
                    HStack(spacing: 5) {
                        Image(systemName: "waveform.path.ecg").font(.system(size: 12, weight: .bold))
                        Text("Status ›")
                    }
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 12).frame(height: 32)
                    .background(Theme.accent.opacity(0.15), in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.accent.opacity(0.5)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Status")
                .accessibilityHint("Opens the Status page")
            }
            .padding(.top, 10)
        }
        .padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 12)
        .background(
            LinearGradient(colors: [Theme.accent.opacity(0.14), Theme.card], startPoint: .topLeading, endPoint: .center),
            in: RoundedRectangle(cornerRadius: 22)
        )
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Theme.line))
        .contentShape(RoundedRectangle(cornerRadius: 22))
        // The rest of the card still opens Status.
        .onTapGesture(perform: onStatus)
        .accessibilityElement(children: .contain)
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
