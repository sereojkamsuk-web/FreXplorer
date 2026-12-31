import SwiftUI
import AVFoundation

struct HistoryView: View {
    @EnvironmentObject var client: FrigateClient
    @EnvironmentObject var router: Router
    @StateObject private var model = HistoryModel()
    @StateObject private var live = WebLive()
    @State private var filter = "all"
    @State private var choosingDay = false
    @State private var choosingSpeed = false
    @State private var day = Date()
    @State private var share: ShareFile?
    @State private var exporting: ExportPreset?
    @State private var searching = false
    @State private var recordedDays: Set<String> = []
    @State private var notice: String?
    @State private var visible = false
    @State private var screenWidth: CGFloat = 393
    /// Sound for live and recordings: off every time History opens.
    @State private var sound = false

    private let second = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    @State private var ticks = 0

    var body: some View {
        VStack(spacing: 8) {
            header
            // As tall as the video itself (no black bands on a wide camera), at most 300 for a tall doorbell.
            // The rounded box is the picture itself: a tall doorbell is narrower and centred, with no black bands.
            video
                .frame(width: videoWidth, height: videoHeight)
                .background(.black)
                .overlay(alignment: .bottomLeading) {
                    if model.pinning {
                        let time = model.activePin == 1 ? model.pinOne : model.pinTwo
                        Text("Pin \(model.activePin) · \(clock(time))")
                            .font(.system(size: 11, weight: .bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(.black.opacity(0.6), in: Capsule())
                            .padding(10)
                    }
                }
                // While sliding the bar: how far, and where it will play from (2.61).
                .overlay(alignment: .bottom) {
                    if let from = model.scrubFrom, abs(model.center - from) >= 1 {
                        let back = model.center < from
                        let distance = distanceText(abs(model.center - from))
                        let live = model.center >= model.now - 5
                        VStack(spacing: 1) {
                            Text(back ? "‹‹ \(distance) back" : "\(distance) on ››")
                                .font(.system(size: 16, weight: .heavy).monospacedDigit())
                                .foregroundStyle(.white)
                            Text(live ? "Goes back to live" : "Plays from \(clock(model.center))")
                                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                .foregroundStyle(Theme.accent)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 7)
                        .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 14))
                        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.accent, lineWidth: 1.5))
                        .padding(.bottom, 12)
                        .allowsHitTesting(false)
                        .accessibilityElement(children: .combine)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .frame(maxWidth: .infinity)
            panel.padding(.horizontal, 8)
            eventList
        }
        .background(Theme.background.ignoresSafeArea())
        .background(GeometryReader { geo in
            Color.clear
                .onAppear { screenWidth = geo.size.width }
                .onChange(of: geo.size.width) { screenWidth = geo.size.width }
        })
        .onAppear {
            visible = true
            sound = false
            model.player.isMuted = true
            if let jump = router.jump { follow(jump) }
            if model.camera.isEmpty { model.show(camera: client.cameras.first ?? "") }
            restartLive()
        }
        .onDisappear {
            visible = false
            live.stop()
            if !model.isLive && !model.paused { model.togglePause() }
        }
        .onChange(of: router.jump) { if let jump = router.jump { follow(jump) } }
        .onChange(of: model.camera) { restartLive() }
        .onChange(of: sound) {
            model.player.isMuted = !sound
            if model.isLive { live.setMuted(!sound) }
        }
        .onChange(of: model.isLive) { restartLive() }
        .task(id: model.dataKey) {
            try? await Task.sleep(for: .milliseconds(150))
            if !Task.isCancelled { await model.load(client) }
        }
        .onReceive(second) { _ in
            guard visible, model.isLive, model.selection == nil, !model.scrubbing else { return }
            model.center = model.now
            ticks += 1
            if ticks % 10 == 0 { Task { await model.load(client) } }
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { note in
            if let item = note.object as? AVPlayerItem { Task { await model.finished(item, client) } }
        }
        .sheet(isPresented: $choosingDay) { dayPicker }
        .sheet(item: $share) { ShareSheet(url: $0.url) }
        .sheet(item: $model.plan) { DeleteSheet(plan: $0, model: model) }
        .sheet(item: $exporting, onDismiss: { if model.purpose == .export { model.selection = nil } }) { ExportSheet(preset: $0) }
        .sheet(isPresented: $searching) {
            NavigationStack {
                MotionSearchView(camera: model.camera)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { searching = false } } }
            }
        }
        .notice($notice)
        .task(id: model.camera) {
            guard !model.camera.isEmpty else { return }
            let q = ["timezone": TimeZone.current.identifier, "cameras": model.camera]
            let days = ((try? await client.json("api/recordings/summary", q)) ?? .null).object
            recordedDays = Set(days.filter { $0.value.bool ?? true }.map(\.key))
        }
    }

    /// The camera's width / height (a tall doorbell is below 1).
    private var videoAspect: CGFloat {
        let w = client.config["cameras"][model.camera]["detect"]["width"].double ?? 16
        let h = client.config["cameras"][model.camera]["detect"]["height"].double ?? 9
        return CGFloat(w / max(h, 1))
    }

    private var videoWidth: CGFloat { min(screenWidth - 16, (videoHeight * videoAspect).rounded()) }

    private var videoHeight: CGFloat {
        let w = client.config["cameras"][model.camera]["detect"]["width"].double ?? 16
        let h = client.config["cameras"][model.camera]["detect"]["height"].double ?? 9
        return min(300, ((screenWidth - 16) * CGFloat(h / max(w, 1))).rounded())
    }

    private func follow(_ jump: Router.Jump) {
        router.jump = nil
        searching = false
        model.show(camera: jump.camera)
        if let time = jump.time {
            Task { await model.play(at: time, client) }
        } else {
            model.goLive()
        }
    }

    private func restartLive() {
        guard visible, model.isLive, !model.camera.isEmpty else { live.stop(); return }
        let stream = client.streams[model.camera]?.first?.name ?? model.camera
        live.start(client, stream: stream, muted: !sound)
    }

    // MARK: Top

    private var header: some View {
        HStack(spacing: 10) {
            Button { router.tab = .cameras } label: {
                Image(systemName: "chevron.left").foregroundStyle(Theme.text)
                    .frame(width: 44, height: 44).background(Theme.card, in: Circle())
            }
            .accessibilityLabel("Back")
            Menu {
                ForEach(client.cameras, id: \.self) { camera in
                    Button(camera.pretty) { model.show(camera: camera); model.goLive() }
                }
            } label: {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(model.camera.pretty).font(.system(size: 19, weight: .bold))
                        Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold))
                    }
                    .foregroundStyle(Theme.text)
                    Text(Date(timeIntervalSince1970: model.center), format: .dateTime.day().month(.wide))
                        .font(.system(size: 12)).foregroundStyle(Theme.accent)
                }
            }
            Spacer()
            if model.busy { ProgressView() }
        }
        .padding(.horizontal, 16)
    }

    @ViewBuilder private var video: some View {
        if !model.isLive {
            PlayerView(player: model.player)
        } else {
            LiveVideo(live: live, camera: model.camera)
        }
    }

    // MARK: Panel

    private var panel: some View {
        VStack(spacing: 6) {
            ranges
            Timeline(model: model)
            labels
            if let message = model.message {
                Text(message).font(.system(size: 12)).foregroundStyle(Theme.danger).lineLimit(2)
            } else if model.selection != nil, model.purpose != .delete {
                Text(model.purpose == .share ? "Pin 1 is where you were watching. Drag pin 2 to where the part ends."
                                             : "Pin 1 is where you were watching. Drag pin 2 to where the part to keep ends.")
                    .font(.system(size: 11)).foregroundStyle(Theme.share).lineLimit(1).minimumScaleFactor(0.8)
            } else {
                legend
            }
            if model.selection == nil { controls } else { selectionControls }
        }
        .padding(8)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Theme.line))
    }

    private var ranges: some View {
        HStack(spacing: 4) {
            ZoomPill(window: model.window) { model.setWindow($0) }
            Pill(title: "LIVE ›", on: model.isLive, compact: true, scale: 1.2) { model.goLive() }
                .padding(.leading, 4)
            Spacer(minLength: 0)
            Button { sound.toggle() } label: {
                RoundIcon(symbol: sound ? "speaker.wave.2.fill" : "speaker.slash", on: sound)
            }
            .accessibilityLabel(sound ? "Sound on" : "Sound off")
            .accessibilityHint(sound ? "Turns the sound off" : "Turns the sound on")
            .padding(.trailing, 4)
            ShareMenu(isAdmin: client.isAdmin, disabled: model.preparing) { choice in
                switch choice {
                case .share: model.startSelecting(.share)
                case .export: model.startSelecting(.export)
                case .picture: Task { await savePicture() }
                case .search: searching = true
                case .replay: Task { await replay() }
                }
            }
            .equatable()
            // Round like LIVE; the calendar's edge lines up with the end of the timeline.
            small("calendar", "Choose day") {
                day = Date(timeIntervalSince1970: model.center)
                choosingDay = true
            }
            .padding(.leading, 4)
        }
    }

    private func small(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            RoundIcon(symbol: symbol)
        }
        .accessibilityLabel(label)
    }

    private var labels: some View {
        HStack {
            ForEach(-2...2, id: \.self) { step in
                let time = model.center + Double(step) * model.window / 4
                Text(clock(time, seconds: step == 0 || model.window <= 600))
                    .foregroundStyle(step == 0 ? Theme.accent : Theme.muted)
                if step < 2 { Spacer(minLength: 0) }
            }
        }
        .font(.system(size: 8.8).monospacedDigit())
    }

    private var legend: some View {
        HStack(spacing: 14) {
            ForEach([("Footage", Theme.footage), ("Motion", Theme.text), ("Alerts", Theme.alert), ("Detections", Theme.detection)], id: \.0) { name, color in
                HStack(spacing: 5) {
                    Capsule().fill(color).frame(width: 11, height: 4)
                    Text(name)
                }
            }
        }
        .font(.system(size: 8.8)).foregroundStyle(Theme.muted)
    }

    private var controls: some View {
        HStack(spacing: 0) {
            control("Select to delete") {
                if client.isAdmin { model.startSelecting(.delete) }
                else { model.message = "Deleting needs an admin account." }
            } label: { Image(systemName: "trash").foregroundStyle(Theme.danger) }
            clipButton("Prev clip", "backward.end") { Task { await model.clip(forward: false, client) } }
            control("Back 10 seconds") { Task { await model.skip(-10, client) } } label: { Text("-10") }
            control(model.paused ? "Play" : "Pause") {
                if model.isLive {
                    Task { await model.play(at: model.now - 20, client) }
                } else {
                    model.togglePause()
                }
            } label: { Image(systemName: model.paused && !model.isLive ? "play.fill" : "pause.fill").font(.system(size: 17.6)) }
            control("Forward 10 seconds") { Task { await model.skip(10, client) } } label: { Text("+10") }
            clipButton("Next clip", "forward.end") { Task { await model.clip(forward: true, client) } }
            // iOS's own menu, like the camera actions menu on the Live screen.
            SpeedMenu(speed: Int(model.speed)) { model.setSpeed(Float($0)) }
                .equatable()
        }
        .frame(height: 35)
    }

    private func control<L: View>(_ name: String, action: @escaping () -> Void, @ViewBuilder label: () -> L) -> some View {
        Button(action: action) {
            label().font(.system(size: 11.2, weight: .bold)).foregroundStyle(Theme.muted)
                .frame(maxWidth: .infinity, minHeight: 35).contentShape(Rectangle())
        }
        .accessibilityLabel(name)
    }

    private func clipButton(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 1.6) {
                Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                Text(title).font(.system(size: 8, weight: .semibold))
            }
            .foregroundStyle(Theme.text)
            .frame(width: 46, height: 35)
            .background(Theme.key, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line))
        }
    }

    private var speedMenu: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("PLAYBACK SPEED").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.muted)
            HStack(spacing: 6) {
                ForEach([1, 2, 4, 8, 16], id: \.self) { value in
                    let on = model.speed == Float(value)
                    Button {
                        model.setSpeed(Float(value))
                        choosingSpeed = false
                    } label: {
                        Text("\(value)×").font(.system(size: 14, weight: .bold)).foregroundStyle(Theme.text)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(on ? Theme.accent.opacity(0.35) : Theme.key, in: RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(on ? Theme.accent : .clear, lineWidth: 1.5))
                    }
                }
            }
        }
        .padding(10)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.accent))
        .shadow(color: .black.opacity(0.7), radius: 14, y: 8)
        .padding(.horizontal, 8).padding(.bottom, 56)
    }

    private var selectionControls: some View {
        let range = model.selection ?? 0...0
        return HStack(spacing: 8) {
            Button("Cancel") { model.selection = nil }
                .font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.text)
                .padding(.horizontal, 10).frame(height: 31)
                .background(Theme.key, in: RoundedRectangle(cornerRadius: 9))
            VStack(spacing: 1) {
                Text("\(clock(range.lowerBound)) to \(clock(range.upperBound))")
                    .font(.system(size: 13, weight: .bold).monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.8)
                if model.purpose != .delete {
                    Text(lengthText(range.upperBound - range.lowerBound))
                        .font(.system(size: 10).monospacedDigit()).foregroundStyle(Theme.muted)
                }
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
            switch model.purpose {
            case .delete:
                Button { Task { await model.preparePlan(client) } } label: {
                    Label("Delete", systemImage: "trash").font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Theme.onDanger)
                        .padding(.horizontal, 10).frame(height: 31)
                        .background(Theme.danger, in: RoundedRectangle(cornerRadius: 9))
                }
                .disabled(model.busy)
            case .share:
                Button {
                    Task { if let file = await model.shareClip(client) { share = file } }
                } label: {
                    HStack(spacing: 5) {
                        if model.preparing {
                            ProgressView().controlSize(.mini).tint(Theme.onShare)
                        } else {
                            Image(systemName: "square.and.arrow.up")
                        }
                        Text(model.preparing ? "Preparing…" : "Share")
                    }
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Theme.onShare)
                    .padding(.horizontal, 10).frame(height: 31)
                    .background(Theme.share, in: RoundedRectangle(cornerRadius: 9))
                }
                .disabled(model.preparing)
                .accessibilityLabel(model.preparing ? "Preparing the clip" : "Share this part")
            case .export:
                Button {
                    let a = range.lowerBound, b = min(range.upperBound, model.now)
                    exporting = ExportPreset(camera: model.camera, from: a, to: b,
                                             name: "\(client.title(model.camera)) \(clock(a, seconds: false))")
                } label: {
                    Label("Export", systemImage: "film").font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Theme.onShare)
                        .padding(.horizontal, 10).frame(height: 31)
                        .background(Theme.share, in: RoundedRectangle(cornerRadius: 9))
                }
                .accessibilityLabel("Export this part to Frigate")
            }
        }
        .frame(height: 44)
    }

    // MARK: Events

    private var shown: [ReviewItem] {
        let low = model.center - model.window / 2, high = model.center + model.window / 2
        return model.reviews.filter {
            $0.start_time <= high && ($0.end_time ?? model.now) >= low && (filter == "all" || $0.severity == filter)
        }
    }

    private var eventList: some View {
        ScrollView {
            LazyVStack(spacing: 7) {
                ForEach(shown) { item in
                    EventRow(item: item,
                             title: "\(item.title) · \(item.camera.pretty)",
                             detail: "\(clock(item.start_time)) · \(item.lengthText)",
                             selected: isPlaying(item)) { open(item) }
                }
                if shown.isEmpty {
                    Text("Nothing in this time range.").font(.footnote).foregroundStyle(Theme.muted).padding()
                }
            }
            // Room for the filters at the top; events then scroll up underneath them.
            .padding(.top, 34)
            .padding(.horizontal, 16).padding(.bottom, 12)
        }
        // The filters float on the right, with no band behind them, over the events.
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 4.3) {
                Pill(title: "Alerts", on: filter == "alert", color: Theme.alert, dot: Theme.alert,
                     compact: true, scale: 0.94, floating: true) { filter = "alert" }
                Pill(title: "Detections", on: filter == "detection", color: Theme.detection, dot: Theme.detection,
                     compact: true, scale: 0.94, floating: true) { filter = "detection" }
                Pill(title: "All", on: filter == "all", compact: true, scale: 0.94, floating: true) { filter = "all" }
            }
            .padding(.horizontal, 16)
        }
    }

    private func isPlaying(_ item: ReviewItem) -> Bool {
        !model.isLive && item.camera == model.camera
            && item.start_time - 3 <= model.center && model.center <= (item.end_time ?? model.now)
    }

    private func open(_ item: ReviewItem) {
        model.show(camera: item.camera)
        model.selection = nil
        Task { await model.play(at: item.start_time - 3, client) }
    }

    private var dayPicker: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 10) {
                MarkedCalendar(date: $day, marked: recordedDays)
                DatePicker("Time", selection: $day, displayedComponents: .hourAndMinute)
                    .padding(.horizontal, 16)
                Note("Days with recordings have a dot.").padding(.horizontal, 16)
                Spacer(minLength: 0)
            }
            .background(Theme.background)
            .navigationTitle("Go to")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { choosingDay = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Show") {
                        choosingDay = false
                        model.selection = nil
                        let target = min(day.timeIntervalSince1970, Date().timeIntervalSince1970)
                        Task { await model.play(at: target, client) }
                    }
                }
            }
        }
        .presentationDetents([.large])
    }

    private func savePicture() async {
        let at = model.isLive ? Date().timeIntervalSince1970 : model.center
        let name = "\(model.camera) \(isoDay(Date(timeIntervalSince1970: at))) \(clock(at).replacingOccurrences(of: ":", with: "-")).jpg"
        do {
            if model.isLive {
                share = ShareFile(url: try await client.download("api/\(model.camera)/latest.jpg", query: ["quality": "95"], as: name))
            } else {
                share = ShareFile(url: try await client.download("api/\(model.camera)/recordings/\(String(format: "%.3f", at))/snapshot.jpg", as: name))
            }
        } catch { notice = error.localizedDescription }
    }

    private func replay() async {
        let (a, b) = model.exportRange()
        do {
            try await client.call("POST", "api/debug_replay/start", ["camera": model.camera, "start_time": a, "end_time": b])
            notice = "Replay started. Open More, Debug replay to watch it."
        } catch { notice = error.localizedDescription }
    }
}

struct EventRow: View {
    let item: ReviewItem
    let title: String
    let detail: String
    var selected = false
    var unread = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Thumbnail(path: item.thumb_path)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 14, weight: .bold)).lineLimit(1)
                    Text(detail).font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.muted)
                }
                Spacer(minLength: 0)
                Circle().fill(unread ? item.color : .clear).frame(width: 9, height: 9)
                    .accessibilityLabel(item.isAlert ? "Alert" : "Detection")
            }
            .foregroundStyle(Theme.text)
            .padding(6).padding(.trailing, 8)
            .background(selected ? Theme.selected : Theme.card, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(selected ? Theme.accent : Theme.line, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
    }
}

struct DeleteSheet: View {
    @EnvironmentObject var client: FrigateClient
    @Environment(\.dismiss) private var dismiss
    let plan: DeletePlan
    let model: HistoryModel
    @State private var also: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Delete recordings?").font(.system(size: 22, weight: .bold))
            Text(also.isEmpty ? "\(client.title(plan.camera)) only" : "\(client.title(plan.camera)) and \(also.count) more")
                .font(.system(size: 14)).foregroundStyle(Theme.muted)
            Menu {
                ForEach(client.cameras.filter { $0 != plan.camera }, id: \.self) { cam in
                    Button {
                        if also.contains(cam) { also.remove(cam) } else { also.insert(cam) }
                    } label: {
                        Label(client.title(cam), systemImage: also.contains(cam) ? "checkmark.circle.fill" : "circle")
                    }
                }
            } label: { PillLabel(title: "Also delete on other cameras", on: !also.isEmpty) }
            HStack(spacing: 8) {
                box("Really removes from", plan.first)
                box("Until", plan.last)
            }
            Text("\(plan.count) segments. Frigate deletes whole segments, so this can be wider than your selection. Snapshots and exported clips are kept.")
                .font(.system(size: 13)).foregroundStyle(Theme.muted)
            Text("This cannot be undone.").font(.system(size: 14, weight: .bold)).foregroundStyle(Theme.danger)
            big("Delete permanently", "trash", Theme.danger, Theme.onDanger) {
                Task { await model.delete(plan, client, also: Array(also)) }
            }
            big("Cancel", "xmark", Theme.key, Theme.text) { dismiss() }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.card)
        .presentationDetents([.height(480), .large])
    }

    private func box(_ title: String, _ time: Double) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 11)).foregroundStyle(Theme.muted)
            Text(clock(time)).font(.system(size: 18, weight: .bold).monospacedDigit())
            Text(Date(timeIntervalSince1970: time), format: .dateTime.day().month())
                .font(.system(size: 11)).foregroundStyle(Theme.muted)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.background, in: RoundedRectangle(cornerRadius: 12))
    }

    private func big(_ title: String, _ symbol: String, _ fill: Color, _ text: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.system(size: 14, weight: .bold))
                .foregroundStyle(text)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(fill, in: RoundedRectangle(cornerRadius: 14))
        }
    }
}

/// What the share button's menu offers.
enum ShareChoice {
    case share, export, picture, search, replay
}

/// The share button and its menu. It only redraws when its own inputs change, so the open menu
/// doesn't blink while the History clock moves every second.
struct ShareMenu: View, Equatable {
    let isAdmin: Bool
    let disabled: Bool
    let choose: (ShareChoice) -> Void

    static func == (a: ShareMenu, b: ShareMenu) -> Bool { a.isAdmin == b.isAdmin && a.disabled == b.disabled }

    var body: some View {
        Menu {
            Button("Share clip…", systemImage: "square.and.arrow.up") { choose(.share) }
            Button("Export to Frigate…", systemImage: "film") { choose(.export) }
            Button("Save picture", systemImage: "camera") { choose(.picture) }
            Button("Motion search", systemImage: "viewfinder") { choose(.search) }
            if isAdmin {
                Button("Debug replay", systemImage: "arrow.counterclockwise") { choose(.replay) }
            }
        } label: {
            RoundIcon(symbol: "square.and.arrow.up")
        }
        .accessibilityLabel("Share and more")
        .disabled(disabled)
    }
}

/// The playback speed button and its menu, which also only redraws when the speed changes.
struct SpeedMenu: View, Equatable {
    let speed: Int
    let change: (Int) -> Void

    static func == (a: SpeedMenu, b: SpeedMenu) -> Bool { a.speed == b.speed }

    var body: some View {
        Menu {
            Picker("Playback speed", selection: Binding(get: { speed }, set: { change($0) })) {
                ForEach([1, 2, 4, 8, 16], id: \.self) { value in
                    Label("\(value)×", systemImage: value == 1 ? "play" : "forward").tag(value)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Text("\(speed)×")
                .font(.system(size: 11.2, weight: .bold)).foregroundStyle(Theme.muted)
                .frame(maxWidth: .infinity, minHeight: 35).contentShape(Rectangle())
        }
        .accessibilityLabel("Playback speed")
    }
}

/// "45 s", "2 min 30 s", "1 h 5 min": how far the History bar has been slid.
func distanceText(_ seconds: Double) -> String {
    let s = Int(seconds.rounded())
    if s < 60 { return "\(s) s" }
    if s < 3600 { return s % 60 == 0 ? "\(s / 60) min" : "\(s / 60) min \(s % 60) s" }
    let minutes = (s % 3600) / 60
    return minutes == 0 ? "\(s / 3600) h" : "\(s / 3600) h \(minutes) min"
}
