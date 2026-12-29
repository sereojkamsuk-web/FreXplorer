import SwiftUI
import AVFoundation

@main
struct LookoutApp: App {
    @StateObject private var client = FrigateClient()
    @StateObject private var router = Router()

    init() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(client)
                .environmentObject(router)
                .tint(Theme.accent)
                .preferredColorScheme(.dark)
        }
    }
}

enum AppTab: Hashable { case cameras, review, history, more }

/// Lets one screen send the user to another with a camera already chosen.
@MainActor
final class Router: ObservableObject {
    struct Jump: Equatable {
        let id = UUID()
        let camera: String
        let time: Double?   // nil means live
    }

    @Published var tab = AppTab.cameras
    @Published var jump: Jump?
    @Published var reviewCamera: String?

    func history(camera: String, at time: Double? = nil) {
        jump = Jump(camera: camera, time: time)
        tab = .history
    }

    func review(camera: String) {
        reviewCamera = camera
        tab = .review
    }
}

struct RootView: View {
    @EnvironmentObject var client: FrigateClient
    @EnvironmentObject var router: Router

    var body: some View {
        if client.isConnected {
            // The system tab bar is used so iOS 26 draws it as Liquid Glass.
            TabView(selection: $router.tab) {
                CamerasView()
                    .tabItem { Label("Cameras", systemImage: "video.fill") }.tag(AppTab.cameras)
                ReviewView()
                    .tabItem { Label("Review", systemImage: "list.bullet.rectangle.fill") }.tag(AppTab.review)
                HistoryView()
                    .tabItem { Label("History", systemImage: "film.fill") }.tag(AppTab.history)
                MoreView()
                    .tabItem { Label("More", systemImage: "ellipsis.circle.fill") }.tag(AppTab.more)
            }
            .environmentObject(client.socket)
            .task { client.socket.start(client) }
        } else {
            NavigationStack { ConnectionView() }
                .task { if !client.homeURL.isEmpty { await client.connect() } }
        }
    }
}
