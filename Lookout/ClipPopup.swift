import SwiftUI
import AVFoundation

/// An alert's clip in a pop-up over the Review list: play, drag through it, go to the newer or
/// older alert, open it in History or share it. Swipe down, tap outside or tap ✕ to close.
struct ClipPopup: View {
    @EnvironmentObject var client: FrigateClient
    @AppStorage("preroll") private var preroll = 2.0
    let item: ReviewItem
    let hasNewer: Bool
    let hasOlder: Bool
    let close: () -> Void
    /// -1 for the newer alert, +1 for the older one.
    let move: (Int) -> Void
    let openInHistory: () -> Void
    /// In a camera's pop-up: goes back to the live picture (2.65).
    var backToLive: (() -> Void)? = nil
    /// In a camera's pop-up: its Recent alerts, under the buttons.
    var footer: AnyView? = nil

    @State private var player = AVPlayer()
    @State private var observer: Any?
    @State private var position: Double = 0
    @State private var duration: Double = 0
    @State private var playing = false
    @State private var scrubbing = false
    @State private var sound = false
    @State private var loading = true
    @State private var problem: String?
    @State private var ratio: CGFloat = 16 / 10
    @State private var share: ShareFile?
    @State private var preparing = false
    @State private var drag: CGSize = .zero

    private var start: Double { item.start_time - preroll }
    private var end: Double { (item.end_time ?? Date().timeIntervalSince1970) + 5 }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.62)
                .ignoresSafeArea()
                .onTapGesture { close() }
                .accessibilityLabel("Close")
                .accessibilityAddTraits(.isButton)
            card
                .padding(.horizontal, 12)
                .padding(.top, 70)
                .offset(x: drag.width * 0.35, y: max(0, drag.height))
                .gesture(DragGesture(minimumDistance: 18)
                    .onChanged { drag = $0.translation }
                    .onEnded { value in
                        let t = value.translation
                        if t.height > 110, abs(t.height) > abs(t.width) {
                            close()
                        } else if t.width < -80, hasOlder {
                            move(1)
                        } else if t.width > 80, hasNewer {
                            move(-1)
                        }
                        withAnimation(.spring(duration: 0.25)) { drag = .zero }
                    })
        }
        .task(id: item.id) { await load() }
        .onDisappear { stop() }
        .onChange(of: sound) { player.isMuted = !sound }
        .sheet(item: $share) { ShareSheet(url: $0.url) }
        .accessibilityAction(.escape) { close() }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            video
            controls.padding(.top, 10)
            Text(details)
                .font(.system(size: 12.5).monospacedDigit())
                .foregroundStyle(Theme.muted)
                .lineLimit(1)
                .padding(.horizontal, 4).padding(.top, 6)
            if let problem {
                Text(problem).font(.system(size: 12)).foregroundStyle(Theme.danger).lineLimit(2)
                    .padding(.horizontal, 4).padding(.top, 4)
            }
            HStack(spacing: 8) {
                action("Open in History", "film", Theme.accent) { openInHistory() }
                action(preparing ? "Preparing…" : "Share clip", "square.and.arrow.up", Theme.share, busy: preparing) {
                    Task { await shareClip() }
                }
                .disabled(preparing)
            }
            .padding(.top, 12)
            if let footer { footer }
            Text("Swipe down or tap outside to close")
                .font(.system(size: 11)).foregroundStyle(Theme.muted)
                .frame(maxWidth: .infinity).padding(.top, 8)
        }
        .padding(10)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 24))
        .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(Theme.line, lineWidth: 1))
        .shadow(color: .black.opacity(0.5), radius: 24, y: 12)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }

    // MARK: Video

    private var video: some View {
        ZStack {
            Color.black
            PlayerView(player: player)
                .aspectRatio(ratio, contentMode: .fit)
            if loading { ProgressView().tint(.white) }
            VStack {
                HStack(alignment: .top) {
                    HStack(spacing: 6) {
                        Circle().fill(item.pictureColor).frame(width: 7, height: 7)
                        Text("\(item.title) · \(client.title(item.camera))").font(.system(size: 12, weight: .bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(.black.opacity(0.72), in: Capsule())
                    Spacer()
                    glass("xmark", "Close") { close() }
                }
                Spacer()
            }
            .padding(10)
            HStack {
                if hasNewer { glass("chevron.left", "Newer alert", size: 32) { move(-1) } }
                Spacer()
                if hasOlder { glass("chevron.right", "Older alert", size: 32) { move(1) } }
            }
            .padding(.horizontal, 8)
            if let backToLive {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Button(action: backToLive) {
                            HStack(spacing: 6) {
                                Circle().fill(.white).frame(width: 7, height: 7)
                                Text("Back to live").font(.system(size: 12.5, weight: .bold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12).frame(height: 32)
                            .background(Color(red: 0.09, green: 0.64, blue: 0.29), in: Capsule())
                        }
                    }
                }
                .padding(10)
            }
        }
        .frame(height: ratio < 1 ? 330 : 230)
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private var controls: some View {
        HStack(spacing: 10) {
            glass(playing ? "pause.fill" : "play.fill", playing ? "Pause" : "Play", size: 36) { togglePlay() }
            Slider(value: Binding(get: { position }, set: { position = $0 }), in: 0...max(duration, 0.1)) { editing in
                scrubbing = editing
                if !editing { seek(to: position) }
            }
            .tint(Theme.accent)
            .accessibilityLabel("Position in the clip")
            Text("\(minutes(position)) / \(minutes(duration))")
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(Theme.muted)
                .fixedSize()
            Button { sound.toggle() } label: {
                RoundIcon(symbol: sound ? "speaker.wave.2.fill" : "speaker.slash", on: sound)
            }
            .accessibilityLabel(sound ? "Sound on" : "Sound off")
        }
        .padding(.horizontal, 4)
    }

    private func glass(_ symbol: String, _ label: String, size: CGFloat = 34, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.42, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(.black.opacity(0.55), in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.18), lineWidth: 1))
        }
        .accessibilityLabel(label)
    }

    private func action(_ title: String, _ symbol: String, _ colour: Color, busy: Bool = false, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            HStack(spacing: 7) {
                if busy { ProgressView().controlSize(.mini).tint(colour) } else { Image(systemName: symbol) }
                Text(title)
            }
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(colour)
            .frame(maxWidth: .infinity, minHeight: 40)
            .background(Theme.key, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    // MARK: Text

    /// "Today 13:10:40 · 22 s · Front path".
    private var details: String {
        let date = Date(timeIntervalSince1970: item.start_time)
        let day = Calendar.current.isDateInToday(date) ? "Today"
            : Calendar.current.isDateInYesterday(date) ? "Yesterday"
            : date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
        var parts = ["\(day) \(clock(item.start_time))", item.lengthText]
        let zones = (item.data?.zones ?? []).map(\.pretty)
        if !zones.isEmpty { parts.append(zones.joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }

    private func minutes(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.isFinite ? seconds : 0))
        return "\(s / 60):" + String(format: "%02d", s % 60)
    }

    // MARK: Playing

    private func load() async {
        stop()
        loading = true
        problem = nil
        position = 0
        duration = 0
        let aspect = (client.config["cameras"][item.camera]["detect"]["width"].double ?? 16)
            / max(client.config["cameras"][item.camera]["detect"]["height"].double ?? 10, 1)
        ratio = CGFloat(aspect)
        do {
            let video = try await client.recordingItem(camera: item.camera, from: start, to: end)
            guard !Task.isCancelled else { return }
            player.replaceCurrentItem(with: video)
            player.isMuted = !sound
            observer = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { time in
                MainActor.assumeIsolated { tick(time) }
            }
            player.play()
            playing = true
        } catch {
            problem = error.localizedDescription
        }
        loading = false
    }

    private func tick(_ time: CMTime) {
        if let item = player.currentItem {
            let length = item.duration.seconds
            if length.isFinite, length > 0 { duration = length }
            let size = item.presentationSize
            if size.width > 0, size.height > 0 { ratio = size.width / size.height }
        }
        if !scrubbing { position = time.seconds.isFinite ? time.seconds : 0 }
        if duration > 0, position >= duration - 0.15 { playing = false }
        loading = player.timeControlStatus == .waitingToPlayAtSpecifiedRate && position < 0.2
    }

    private func togglePlay() {
        if playing {
            player.pause()
            playing = false
        } else {
            if duration > 0, position >= duration - 0.3 { seek(to: 0) }
            player.play()
            playing = true
        }
    }

    private func seek(to seconds: Double) {
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func stop() {
        if let observer { player.removeTimeObserver(observer) }
        observer = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        playing = false
    }

    private func shareClip() async {
        preparing = true
        defer { preparing = false }
        problem = nil
        do {
            share = ShareFile(url: try await client.shareClip(camera: item.camera, from: start, to: min(end, Date().timeIntervalSince1970)))
        } catch {
            problem = error.localizedDescription
        }
    }
}
