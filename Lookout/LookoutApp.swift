import SwiftUI

@main
struct LookoutApp: App {
    @StateObject private var client = FrigateClient()

    var body: some Scene {
        WindowGroup {
            RootView().environmentObject(client)
        }
    }
}

struct RootView: View {
    @EnvironmentObject var client: FrigateClient

    var body: some View {
        if client.isConnected {
            TabView {
                CamerasView().tabItem { Label("Cameras", systemImage: "video") }
                ReviewView().tabItem { Label("Review", systemImage: "bell") }
                RecordingsView().tabItem { Label("Recordings", systemImage: "film") }
                SettingsView().tabItem { Label("Server", systemImage: "gear") }
            }
        } else {
            NavigationStack { SettingsView() }
                .task { if !client.homeURL.isEmpty { await client.connect() } }
        }
    }
}
