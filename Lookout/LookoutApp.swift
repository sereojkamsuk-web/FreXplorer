import SwiftUI
import AVFoundation

@main
struct LookoutApp: App {
    @StateObject private var client = FrigateClient()
    @StateObject private var router = Router()
    @AppStorage("appearance") private var appearance = "dark"
    @AppStorage("themeColour") private var themeColour = "purple"

    init() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                // A new colour or another server redraws every screen.
                .id("\(themeColour)|\(client.activeID)")
                .alert("Trust this server?", isPresented: Binding(get: { client.trustRequest != nil },
                                                                 set: { if !$0 { client.trustRequest = nil } }),
                       presenting: client.trustRequest) { request in
                    Button("Cancel", role: .cancel) {}
                    Button("Trust") { Task { await client.trustCertificate(request) } }
                } message: { request in
                    Text("\(request.host) uses its own security certificate, the kind Frigate makes for itself. Only trust it if this is your server.\n\n\(request.rows)")
                }
                .environmentObject(client)
                .environmentObject(router)
                .onOpenURL { router.open($0) }
                .tint(Theme.accent)
                .preferredColorScheme(appearance == "light" ? .light : appearance == "dark" ? .dark : nil)
        }
    }
}

enum AppTab: Hashable { case cameras, review, history, timeline, more }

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
    /// Filter the Objects tab opens with.
    struct ObjectsJump: Equatable {
        let id = UUID()
        var camera: String? = nil
        var label: String? = nil
        var similar: String? = nil
    }
    @Published var objectsJump: ObjectsJump?
    /// Objects is a page in More; this opens it there.
    @Published var showObjects = false
    /// A camera whose live view should open on the Cameras tab.
    @Published var liveCamera: String?

    /// Links from alerts, such as frexplorer://live/doorbell or frexplorer://history/front?at=1767040200.
    func open(_ url: URL) {
        guard url.scheme?.lowercased() == "frexplorer" else { return }
        let kind = (url.host ?? "").lowercased()
        let camera = url.pathComponents.first { $0 != "/" } ?? ""
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let at = items.first { $0.name == "at" }?.value.flatMap(Double.init)
        switch kind {
        case "live" where !camera.isEmpty:
            tab = .cameras
            liveCamera = camera
        case "history" where !camera.isEmpty:
            history(camera: camera, at: at)
        case "review":
            reviewCamera = camera.isEmpty ? nil : camera
            tab = .review
        case "objects":
            objects(camera: camera.isEmpty ? nil : camera)
        default:
            break
        }
    }

    func history(camera: String, at time: Double? = nil) {
        jump = Jump(camera: camera, time: time)
        tab = .history
    }

    func review(camera: String) {
        reviewCamera = camera
        tab = .review
    }

    func objects(camera: String? = nil, label: String? = nil, similar: String? = nil) {
        objectsJump = ObjectsJump(camera: camera, label: label, similar: similar)
        tab = .more
        showObjects = true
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
                TimelineView()
                    .tabItem { Label("Timeline", systemImage: "squares.below.rectangle") }.tag(AppTab.timeline)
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
