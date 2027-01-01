import SwiftUI

struct LiveView: View {
    @EnvironmentObject var client: FrigateClient
    @EnvironmentObject var router: Router
    @Environment(\.dismiss) private var dismiss
    let camera: String
    @StateObject private var live = WebLive()
    @State private var screenWidth: CGFloat = 393
    @State private var streamIndex = 0
    @State private var muted = true
    @State private var paused = false
    @State private var details = false
    @State private var stills = false
    @State private var recording: String?
    @State private var problem: String?
    @State private var moving = false
    @State private var share: ShareFile?
    @State private var settingUp = false
    @State private var notice: String?
    @EnvironmentObject var socket: FrigateSocket

    private var cameraOn: Bool {
        socket.states["\(camera)/enabled"] ?? (client.config["cameras"][camera]["enabled"].bool ?? true)
    }

    /// Cameras set up with ONVIF can be moved from the app.
    private var canMove: Bool { !(client.config["cameras"][camera]["onvif"]["host"].string ?? "").isEmpty }

    private var streams: [LiveStream] {
        client.streams[camera] ?? [LiveStream(label: "Main", name: camera)]
    }
    private var stream: LiveStream { streams[min(streamIndex, streams.count - 1)] }
    private var playing: Bool { live.phase == .playing }
    private var badge: String {
        switch live.phase {
        case .playing: return live.size.height > 0 ? "\(stream.label) \(Int(live.size.height))P" : stream.label
        case .connecting: return stream.label
        case .failed: return "Stills"
        }
    }

    /// The camera's width / height (a tall doorbell is below 1).
    private var videoAspect: CGFloat {
        let w = client.config["cameras"][camera]["detect"]["width"].double ?? 16
        let h = client.config["cameras"][camera]["detect"]["height"].double ?? 9
        return CGFloat(w / max(h, 1))
    }

    private var videoWidth: CGFloat { min(screenWidth - 16, (videoHeight * videoAspect).rounded()) }

    private var videoHeight: CGFloat {
        let w = client.config["cameras"][camera]["detect"]["width"].double ?? 16
        let h = client.config["cameras"][camera]["detect"]["height"].double ?? 9
        return min(300, ((screenWidth - 16) * CGFloat(h / max(w, 1))).rounded())
    }

    var body: some View {
        VStack(spacing: 18) {
            // Rounded like the tiles, 8 points in, as tall as the camera's picture (at most 300).
            // The rounded box is the picture itself: a tall doorbell is narrower and centred, with no black bands.
            // Pinch to zoom, drag to look around, double-tap for 2× or back (2.63).
            LiveVideo(live: live, camera: camera, paused: paused)
                .modifier(PinchZoom(resetKey: streamIndex, mapCamera: camera))
                .frame(width: videoWidth, height: videoHeight)
                .background(.black)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .frame(maxWidth: .infinity)
            actions
            if live.phase == .failed {
                Text("Live video did not start, so still pictures are shown. Tap \(stream.label) and choose Reconnect to try again.")
                    .font(.footnote).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }
            Spacer()
        }
        .background(Theme.background.ignoresSafeArea())
        .background(GeometryReader { geo in
            Color.clear
                .onAppear { screenWidth = geo.size.width }
                .onChange(of: geo.size.width) { screenWidth = geo.size.width }
        })
        // The system bar keeps these buttons tappable on iOS 26.
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { topBar }
        .sheet(item: $share) { ShareSheet(url: $0.url) }
        .navigationDestination(isPresented: $settingUp) { CameraSetupView(camera: camera) }
        .notice($notice)
        .onAppear { restart() }
        .onDisappear { if !stills { live.stop() } }
        .onChange(of: streamIndex) { restart() }
        .onChange(of: live.soundUnavailable) { if live.soundUnavailable { muted = true } }
        .sheet(isPresented: $moving) { PTZPad(camera: camera).presentationDetents([.medium]) }
        .alert("Could not do that", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(problem ?? "") }
        .alert("Stream details", isPresented: $details) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(detailText)
        }
        .fullScreenCover(isPresented: $stills) {
            FullScreenVideo { Snapshot(camera: camera, interval: 0.5).modifier(PinchZoom()) }
        }
    }

    private var detailText: String {
        switch live.phase {
        case .playing:
            var lines = ["\(stream.name) · \(live.mode)", "\(Int(live.size.width)) × \(Int(live.size.height))", live.codecs]
            if !live.note.isEmpty { lines.append(live.note) }
            lines.append(live.soundUnavailable ? "This camera sends no sound." : muted ? "Sound off" : "Sound on")
            return lines.joined(separator: "\n")
        case .connecting:
            return "Connecting to \(stream.name)…"
        case .failed:
            return "Live video did not start (\(live.reason)). Showing still pictures from Frigate."
        }
    }

    /// Keeps a recording from now until stopped, as Frigate's "on demand" event.
    private func startRecording() async {
        do {
            let reply = try await client.call("POST", "api/events/\(camera)/on_demand/create",
                                              ["duration": NSNull(), "include_recording": true])
            recording = reply["event_id"].string ?? "on"
        } catch { problem = error.localizedDescription }
    }

    private func stopRecording() async {
        guard let id = recording else { return }
        do {
            if id != "on" { try await client.call("PUT", "api/events/\(id)/end", ["end_time": Date().timeIntervalSince1970]) }
            recording = nil
        } catch { problem = error.localizedDescription }
    }

    private func restart() {
        paused = false
        live.start(client, stream: stream.name, muted: muted)
    }

    @ToolbarContentBuilder private var topBar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            VStack(spacing: 0) {
                Text(camera == "birdseye" ? "Birdseye" : client.title(camera)).font(.system(size: 16, weight: .bold)).lineLimit(1)
                Text(paused ? "paused" : playing ? "live" : "connecting")
                    .font(.system(size: 11)).foregroundStyle(playing && !paused ? Theme.live : Theme.muted)
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if recording != nil {
                Button { Task { await stopRecording() } } label: {
                    Image(systemName: "record.circle.fill").foregroundStyle(Theme.danger)
                }
                .accessibilityLabel("Stop recording")
            }
            streamMenu { Text(badge).font(.system(size: 12, weight: .bold)) }
        }
    }

    private func savePicture() async {
        do {
            let name = "\(camera) \(isoDay(Date())) \(clock(Date().timeIntervalSince1970).replacingOccurrences(of: ":", with: "-")).jpg"
            share = ShareFile(url: try await client.download("api/\(camera)/latest.jpg", query: ["quality": "95"], as: name))
        } catch { problem = error.localizedDescription }
    }

    private func setCameraOn(_ on: Bool) {
        socket.assume("\(camera)/enabled", on)
        socket.publish("\(camera)/enabled/set", on ? "ON" : "OFF")
        notice = on ? "Camera turned on" : "Camera turned off"
    }

    private func streamMenu<Label: View>(@ViewBuilder label: () -> Label) -> some View {
        Menu {
            ForEach(streams.indices, id: \.self) { index in
                Button(streams[index].label) { streamIndex = index }
            }
            Divider()
            Button("Reconnect", systemImage: "arrow.clockwise") { restart() }
        } label: { label() }
    }

    private func icon(_ name: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Theme.text).frame(width: 36, height: 44)
        }
        .accessibilityLabel(label)
    }

    /// One glass bar like the top bar's buttons: icons only, 44 points high.
    private var actions: some View {
        HStack(spacing: 2) {
            barIcon(paused ? "play.fill" : "pause.fill", paused ? "Play" : "Pause") {
                paused.toggle()
                if paused { live.pause() } else { live.resume() }
            }
            barIcon(muted ? "speaker.slash.fill" : "speaker.wave.2.fill", muted ? "Turn sound on" : "Mute") {
                muted.toggle()
                live.setMuted(muted)
            }
            .disabled(!playing || live.soundUnavailable)
            .opacity(!playing || live.soundUnavailable ? 0.45 : 1)
            barIcon("clock.arrow.circlepath", "History") { router.history(camera: camera) }
            barIcon("bell", "Alerts") { router.review(camera: camera) }
            Menu {
                if recording == nil {
                    Button("Record now", systemImage: "record.circle") { Task { await startRecording() } }
                } else {
                    Button("Stop recording", systemImage: "stop.circle") { Task { await stopRecording() } }
                }
                if canMove { Button("Move camera", systemImage: "move.3d") { moving = true } }
                Button("Save picture", systemImage: "camera") { Task { await savePicture() } }
                Button("Objects seen here", systemImage: "magnifyingglass") { router.objects(camera: camera) }
                if camera != "birdseye" {
                    if client.isAdmin {
                        Button(cameraOn ? "Turn camera off" : "Turn camera on", systemImage: "power") { setCameraOn(!cameraOn) }
                    }
                    Button("Camera settings", systemImage: "slider.horizontal.3") { settingUp = true }
                }
            } label: { barSymbol("slider.horizontal.3") }
            .accessibilityLabel("Camera actions")
            Menu {
                Button("Stream details", systemImage: "gauge.medium") { details = true }
                Button("Picture in picture", systemImage: "pip.enter") { live.pictureInPicture() }
                    .disabled(!playing)
            } label: { barSymbol("info.circle") }
            .accessibilityLabel("Stream details")
            barIcon("arrow.up.left.and.arrow.down.right", "Full screen") {
                if playing { live.fullScreen() } else { stills = true }
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 44)
        .modifier(GlassBar())
    }

    private func barSymbol(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 18, weight: .medium))
            .foregroundStyle(Theme.accent)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    private func barIcon(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { barSymbol(symbol) }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
    }
}

/// Liquid Glass capsule on iOS 26 (like the system bar buttons), the app's card colour before.
struct GlassBar: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Capsule())
        } else {
            content
                .background(Theme.card, in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.line))
        }
    }
}

struct RoundLabel: View {
    let symbol: String
    let title: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 19, weight: .medium))
                .foregroundStyle(Theme.text)
                .frame(width: 50, height: 50)
                .background(Theme.card, in: Circle())
                .overlay(Circle().strokeBorder(Theme.line, lineWidth: 1.5))
            Text(title).font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Theme.muted).lineLimit(1).minimumScaleFactor(0.8)
        }
    }
}
