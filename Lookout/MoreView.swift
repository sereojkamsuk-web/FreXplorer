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
                    MenuSection(title: "Server") {
                        link("gauge.medium", "System", "Processor, detectors, cameras") { SystemView() }
                        if client.isAdmin {
                            link("internaldrive", "Storage", "Disk use and clean-up") { StorageView() }
                            link("doc.plaintext", "Logs", "Frigate, go2rtc and web server") { LogsView() }
                            link("arrow.counterclockwise", "Debug replay", "Play a recording through detection") { ReplayView() }
                            link("person.2", "Users", "Accounts and roles") { UsersView() }
                            // A warning first: a bad edit can stop Frigate.
                            button("doc.badge.gearshape", "Configuration", "Edit Frigate's settings file") {
                                confirm = Confirmation(title: "Edit Frigate's settings file?",
                                                       message: "Changes go straight to Frigate. A mistake can stop cameras recording or stop Frigate from starting. Save a copy first if you're not sure.",
                                                       button: "Open") { openConfig = true }
                            }
                        }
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
                        link("gearshape", "Settings", "Server address, sign in, playback") { SettingsView() }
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
        }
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
