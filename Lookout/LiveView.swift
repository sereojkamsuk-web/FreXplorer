import SwiftUI
import AVFoundation

/// go2rtc video when an address is set and it works, otherwise refreshing stills.
@MainActor
final class LiveModel: ObservableObject {
    @Published var player: AVPlayer?
    @Published var size = CGSize.zero
    private var watcher: Task<Void, Never>?

    func start(_ client: FrigateClient, stream: String, muted: Bool) {
        stop()
        guard let item = client.liveItem(stream: stream) else { return }
        let new = AVPlayer(playerItem: item)
        new.isMuted = muted
        new.play()
        player = new
        watcher = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                if item.status == .failed {
                    self?.player = nil
                    return
                }
                if item.presentationSize != .zero { self?.size = item.presentationSize }
            }
        }
    }

    func stop() {
        watcher?.cancel()
        player?.pause()
        player = nil
        size = .zero
    }
}

struct LiveView: View {
    @EnvironmentObject var client: FrigateClient
    @EnvironmentObject var router: Router
    @Environment(\.dismiss) private var dismiss
    let camera: String
    @StateObject private var live = LiveModel()
    @StateObject private var pip = PictureInPicture()
    @State private var streamIndex = 0
    @State private var muted = true
    @State private var paused = false
    @State private var details = false
    @State private var full = false

    private var streams: [LiveStream] {
        client.streams[camera] ?? [LiveStream(label: "Main", name: camera)]
    }
    private var stream: LiveStream { streams[min(streamIndex, streams.count - 1)] }
    private var badge: String {
        if live.player == nil { return "Stills" }
        return live.size.height > 0 ? "\(stream.label) \(Int(live.size.height))P" : stream.label
    }

    var body: some View {
        VStack(spacing: 18) {
            header
            video.frame(height: 292).background(.black)
            actions
            if live.player == nil {
                Text("Showing still pictures. Add your go2rtc address (port 1984) in Settings for video, sound and picture in picture.")
                    .font(.footnote).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }
            Spacer()
        }
        .background(Theme.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { restart() }
        .onDisappear { if !full { live.stop() } }
        .onChange(of: streamIndex) { restart() }
        .alert("Stream details", isPresented: $details) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(live.player == nil
                 ? "Still pictures from Frigate."
                 : "\(stream.name) from go2rtc\n\(Int(live.size.width)) x \(Int(live.size.height))")
        }
        .fullScreenCover(isPresented: $full) {
            FullScreenVideo { picture(pip: nil) }
        }
    }

    private func restart() {
        paused = false
        live.start(client, stream: stream.name, muted: muted)
    }

    private var header: some View {
        HStack(spacing: 4) {
            icon("chevron.left", "Back") { dismiss() }
            VStack(alignment: .leading, spacing: 1) {
                Text(camera.pretty).font(.system(size: 19, weight: .bold)).lineLimit(1)
                Text(paused ? "paused" : "live").font(.system(size: 13)).foregroundStyle(Theme.live)
            }
            Spacer(minLength: 4)
            streamMenu { PillLabel(title: badge, on: true) }
            icon(muted ? "speaker.slash.fill" : "speaker.wave.2.fill", muted ? "Turn sound on" : "Mute") {
                muted.toggle()
                live.player?.isMuted = muted
            }
            .disabled(live.player == nil)
            icon("gauge.medium", "Stream details") { details = true }
            icon("pip.enter", "Picture in picture") { pip.toggle() }
                .disabled(live.player == nil)
        }
        .padding(.horizontal, 8)
    }

    private func streamMenu<Label: View>(@ViewBuilder label: () -> Label) -> some View {
        Menu {
            ForEach(streams.indices, id: \.self) { index in
                Button(streams[index].label) { streamIndex = index }
            }
        } label: { label() }
    }

    private func icon(_ name: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Theme.text).frame(width: 36, height: 44)
        }
        .accessibilityLabel(label)
    }

    private var video: some View { picture(pip: pip) }

    @ViewBuilder private func picture(pip: PictureInPicture?) -> some View {
        if let player = live.player {
            PlayerView(player: player, pip: pip)
        } else {
            Snapshot(camera: camera, interval: 0.5, paused: paused)
        }
    }

    private var actions: some View {
        HStack(alignment: .top, spacing: 0) {
            round(paused ? "play.fill" : "pause.fill", paused ? "Play" : "Pause") {
                paused.toggle()
                if paused { live.player?.pause() } else if live.player != nil { restart() }
            }
            streamMenu { RoundLabel(symbol: "square.stack", title: stream.label) }
                .frame(maxWidth: .infinity)
            round("clock.arrow.circlepath", "History") { router.history(camera: camera) }
            round("bell", "Alerts") { router.review(camera: camera) }
            round("slider.horizontal.3", "Settings") { router.tab = .settings }
            round("arrow.up.left.and.arrow.down.right", "Full screen") { full = true }
        }
        .padding(.horizontal, 6)
    }

    private func round(_ symbol: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { RoundLabel(symbol: symbol, title: title) }
            .frame(maxWidth: .infinity)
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
