import SwiftUI

/// Everything that does not have its own tab: server pages, setup and the app's settings.
struct MoreView: View {
    @EnvironmentObject var client: FrigateClient
    @EnvironmentObject var socket: FrigateSocket

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text("More").font(.system(size: 28, weight: .bold))
                        Spacer()
                        StatusDot(on: true, trouble: !socket.linked)
                        Text(socket.linked ? "Live updates on" : "Live updates off")
                            .font(.system(size: 12)).foregroundStyle(Theme.muted)
                    }
                    MenuSection(title: "Home") {
                        link("square.grid.2x2", "Overview", "Server and cameras at a glance") { OverviewView() }
                    }
                    MenuSection(title: "App") {
                        link("gearshape", "Settings", "Server address, sign in, playback") { SettingsView() }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
            .background(Theme.background.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    private func link<Destination: View>(_ symbol: String, _ title: String, _ detail: String,
                                         @ViewBuilder destination: @escaping () -> Destination) -> some View {
        NavigationLink { destination() } label: { MenuRow(symbol: symbol, title: title, detail: detail) }
            .buttonStyle(.plain)
    }
}
