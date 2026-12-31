import SwiftUI
import AVFoundation

/// "−  1 h  +" in one pill: minus shows more time, plus shows less. Used by History and Timeline.
/// Pinching can leave the zoom between two steps ("23 m"); − and + then go to the next step.
struct ZoomPill: View {
    /// How much of the day the timeline shows, from 5 minutes to 12 hours.
    static let steps: [(Double, String)] = [(300, "5 m"), (600, "10 m"), (1800, "30 m"), (3600, "1 h"), (21600, "6 h"), (43200, "12 h")]
    static var narrowest: Double { steps.first?.0 ?? 300 }
    static var widest: Double { steps.last?.0 ?? 43200 }
    let window: Double
    let change: (Double) -> Void

    /// "5 m", "23 m", "1 h", "2.5 h".
    static func label(_ window: Double) -> String {
        if let step = steps.first(where: { abs($0.0 - window) < 1 }) { return step.1 }
        if window < 5400 { return "\(Int((window / 60).rounded())) m" }
        let hours = (window / 360).rounded() / 10
        return hours == hours.rounded() ? "\(Int(hours)) h" : String(format: "%.1f h", hours)
    }

    var body: some View {
        let steps = ZoomPill.steps
        let wider = steps.first { $0.0 > window + 1 }
        let closer = steps.last { $0.0 < window - 1 }
        let text = ZoomPill.label(window)
        HStack(spacing: 0) {
            button("minus", "Show more time", enabled: wider != nil) { if let wider { change(wider.0) } }
            Text(text)
                .font(.system(size: 12, weight: .bold).monospacedDigit())
                .foregroundStyle(Theme.accent)
                .frame(minWidth: 34)
                .lineLimit(1)
            button("plus", "Show less time", enabled: closer != nil) { if let closer { change(closer.0) } }
        }
        .frame(height: 31)
        .background(Theme.selected, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.accent, lineWidth: 1.5))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Timeline zoom, \(text)")
    }

    private func button(_ symbol: String, _ label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(enabled ? Theme.accent : Theme.muted.opacity(0.5))
                .frame(width: 32, height: 31)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
    }
}

// MARK: - Model

/// A stretch of wall clock time and where it sits inside one camera's video.
/// Frigate joins the recorded segments together and leaves the gaps out.
private struct Stretch {
    let start: Double
    let length: Double
    let offset: Double
}

/// Footage and motion of one camera, joined into runs so long days draw quickly.
struct LaneRuns {
    var footage: [(Double, Double)] = []
    var motion: [(Double, Double)] = []
}

/// Every camera's recording played on one shared clock.
@MainActor
final class TimelineModel: ObservableObject {
    @Published var cameras: [String] = []
    @Published var center = Date().timeIntervalSince1970
    @Published var window: Double = 3600
    @Published var isLive = true
    @Published var paused = false
    @Published var speed: Float = 1
    @Published var lanes: [String: LaneRuns] = [:]
    @Published var reviews: [ReviewItem] = []
    /// Cameras with nothing recorded at the clock's time.
    @Published var missing: Set<String> = []
    @Published var message: String?
    @Published var busy = false
    var scrubbing = false

    private var players: [String: AVPlayer] = [:]
    private var stretches: [String: [Stretch]] = [:]
    private var chunk: ClosedRange<Double> = 0...0
    private var generation = 0
    private var waitingSince: Date?
    private var lastTick: Date?

    var now: Double { Date().timeIntervalSince1970 }

    func player(_ camera: String) -> AVPlayer {
        if let found = players[camera] { return found }
        let made = AVPlayer()
        made.isMuted = true
        players[camera] = made
        return made
    }

    // MARK: Data

    var dataKey: String { "\(cameras.joined(separator: ","))|\(Int(window))|\(Int(center / max(window / 2, 300)))" }

    func load(_ client: FrigateClient) async {
        let cams = cameras
        guard !cams.isEmpty else { return }
        let from = center - window * 0.75, to = min(center + window * 0.75, now)
        do {
            let found = try await withThrowingTaskGroup(of: (String, [Segment]).self) { group in
                for cam in cams {
                    group.addTask {
                        let list = try await client.segments(camera: cam, from: from, to: to)
                        return (cam, list)
                    }
                }
                var result: [String: [Segment]] = [:]
                for try await (cam, list) in group { result[cam] = list }
                return result
            }
            let items = try await client.reviews(after: center - max(window, 43200), before: min(center + max(window, 43200), now))
            if Task.isCancelled || cams != cameras { return }
            lanes = found.mapValues(TimelineModel.runs)
            reviews = items
        } catch {
            if !Task.isCancelled { message = error.localizedDescription }
        }
    }

    /// Neighbouring segments are joined so long ranges stay quick to draw.
    nonisolated private static func runs(_ list: [Segment]) -> LaneRuns {
        let sorted = list.sorted { $0.start_time < $1.start_time }
        func join(_ items: [Segment]) -> [(Double, Double)] {
            var result: [(Double, Double)] = []
            for s in items {
                if let last = result.last, s.start_time - last.1 < 2 {
                    result[result.count - 1].1 = max(last.1, s.end_time)
                } else {
                    result.append((s.start_time, s.end_time))
                }
            }
            return result
        }
        return LaneRuns(footage: join(sorted), motion: join(sorted.filter { ($0.motion ?? 0) > 0 }))
    }

    /// What is happening on a camera at the clock's time, if anything.
    func activity(_ camera: String) -> ReviewItem? {
        let at = isLive ? now : center
        return reviews.first { $0.camera == camera && $0.start_time - 1 <= at && at <= ($0.end_time ?? now) + 1 }
    }

    // MARK: Playback

    func goLive() {
        stopAll()
        isLive = true
        paused = false
        center = now
        missing = []
        message = nil
    }

    private func stopAll() {
        generation += 1
        for item in players.values {
            item.pause()
            item.replaceCurrentItem(with: nil)
        }
        stretches = [:]
        waitingSince = nil
        lastTick = nil
        busy = false
    }

    /// Loads half an hour of every camera from `time` and starts them together.
    func play(at time: Double, _ client: FrigateClient) async {
        stopAll()
        let mine = generation
        let start = min(time, now - 5).rounded(.down)
        let end = min(start + 1800, now).rounded(.up)
        isLive = false
        paused = false
        center = start
        message = nil
        chunk = start...end
        missing = Set(cameras)
        busy = true
        defer { if mine == generation { busy = false } }
        let cams = cameras
        let found = await withTaskGroup(of: (String, [Segment]).self) { group in
            for cam in cams {
                group.addTask {
                    let list = (try? await client.segments(camera: cam, from: start, to: end)) ?? []
                    return (cam, list)
                }
            }
            var result: [String: [Segment]] = [:]
            for await (cam, list) in group { result[cam] = list }
            return result
        }
        if mine != generation { return }
        var ready: [String: [Stretch]] = [:]
        for cam in cams {
            let parts = TimelineModel.stretches(found[cam] ?? [], from: start, to: end)
            guard !parts.isEmpty, let item = try? await client.recordingItem(camera: cam, from: start, to: end) else { continue }
            if mine != generation { return }
            // A short buffer: five cameras at once use a lot of data.
            item.preferredForwardBufferDuration = 8
            player(cam).replaceCurrentItem(with: item)
            ready[cam] = parts
        }
        if mine != generation { return }
        guard !ready.isEmpty else { message = "Nothing recorded at that time."; return }
        stretches = ready
        sync()
    }

    nonisolated private static func stretches(_ list: [Segment], from: Double, to: Double) -> [Stretch] {
        var offset = 0.0
        return list.sorted { $0.start_time < $1.start_time }.compactMap { segment in
            let begin = max(segment.start_time, from)
            let length = min(segment.end_time, to) - begin
            guard length > 0 else { return nil }
            defer { offset += length }
            return Stretch(start: begin, length: length, offset: offset)
        }
    }

    /// Where `time` is inside a camera's video, or nil when that camera recorded nothing then.
    nonisolated private static func position(_ time: Double, in list: [Stretch]) -> Double? {
        guard let piece = list.first(where: { time >= $0.start && time <= $0.start + $0.length }) else { return nil }
        return piece.offset + time - piece.start
    }

    private func rate(_ item: AVPlayer) -> Float {
        if speed <= 2 || item.currentItem?.canPlayFastForward == true { return speed }
        return 2
    }

    /// Keeps every camera on the shared clock: seeks one that drifts, holds one with a gap.
    private func sync(force: Bool = false) {
        var gaps: Set<String> = []
        for cam in cameras {
            guard let list = stretches[cam], let item = players[cam], let current = item.currentItem else {
                gaps.insert(cam)
                continue
            }
            guard let position = TimelineModel.position(center, in: list) else {
                if item.rate != 0 { item.pause() }
                gaps.insert(cam)
                continue
            }
            if current.status == .readyToPlay {
                let at = item.currentTime().seconds
                // Streams that cannot play faster than 2x are stepped forward by these seeks.
                let limit = max(1.5, Double(speed) * 0.6)
                if force || !at.isFinite || abs(at - position) > limit {
                    let tolerance = CMTime(seconds: 0.3, preferredTimescale: 600)
                    item.seek(to: CMTime(seconds: position, preferredTimescale: 600),
                              toleranceBefore: tolerance, toleranceAfter: tolerance)
                }
            }
            let wanted: Float = paused ? 0 : rate(item)
            if item.rate != wanted {
                if wanted == 0 { item.pause() } else { item.rate = wanted }
            }
        }
        if gaps != missing { missing = gaps }
    }

    /// Called twice a second: moves the shared clock and keeps the cameras with it.
    func tick(_ client: FrigateClient) {
        guard !scrubbing else { lastTick = nil; return }
        if isLive { center = now; return }
        guard !paused, !busy else { lastTick = nil; return }
        let moment = Date()
        let elapsed = min(moment.timeIntervalSince(lastTick ?? moment), 1)
        lastTick = moment
        // Waits for a camera that is still loading, but not for ever.
        let loading = cameras.contains { cam in
            guard !missing.contains(cam), let item = players[cam], item.currentItem != nil else { return false }
            return item.timeControlStatus == .waitingToPlayAtSpecifiedRate
        }
        if loading {
            if waitingSince == nil { waitingSince = moment }
            if moment.timeIntervalSince(waitingSince ?? moment) < 4 { return }
        } else {
            waitingSince = nil
        }
        center += elapsed * Double(speed)
        if center >= now - 3 {
            goLive()
        } else if center >= chunk.upperBound - 1 {
            Task { await play(at: center, client) }
        } else {
            sync()
        }
    }

    func jump(to target: Double, _ client: FrigateClient) async {
        if target >= now - 5 {
            goLive()
        } else if !isLive, !stretches.isEmpty, chunk.contains(target), target < chunk.upperBound - 2 {
            center = target
            lastTick = nil
            sync(force: true)
        } else {
            await play(at: target, client)
        }
    }

    func skip(_ seconds: Double, _ client: FrigateClient) async {
        await jump(to: center + seconds, client)
    }

    func togglePause(_ client: FrigateClient) async {
        if isLive {
            await play(at: now - 20, client)
            return
        }
        paused.toggle()
        lastTick = nil
        sync()
    }

    /// Stops the cameras while the tab is not on screen.
    func hold() {
        guard !isLive, !paused else { return }
        paused = true
        sync()
    }

    func setSpeed(_ value: Float) {
        speed = value
        sync()
    }
}

// MARK: - Screen

/// All cameras on one timeline, like the desktop app's multi-camera playback.
struct TimelineView: View {
    @EnvironmentObject var client: FrigateClient
    @EnvironmentObject var router: Router
    @StateObject private var model = TimelineModel()
    @AppStorage("group") private var group = ""
    @AppStorage("timelineOneColumn") private var oneColumn = false
    @State private var visible = false
    @State private var choosingDay = false
    @State private var day = Date()
    @State private var recordedDays: Set<String> = []
    @State private var gridWidth: CGFloat = 0
    @State private var ticks = 0

    private let clockTimer = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()
    private let gap: CGFloat = 8

    private var shown: [String] { client.members(of: client.groups.contains(group) ? group : "") }

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                ScrollView {
                    grid.padding(.horizontal, 16).padding(.bottom, 4)
                }
                .modifier(SoftTopEdge())
                panel.padding(.horizontal, 8).padding(.bottom, 6)
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Timeline")
            .toolbarTitleDisplayMode(.inlineLarge)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { oneColumn.toggle() } label: {
                        Image(systemName: oneColumn ? "square.grid.2x2" : "rectangle.grid.1x2")
                    }
                    .accessibilityLabel("Change layout")
                }
            }
            .sheet(isPresented: $choosingDay) { dayPicker }
        }
        .onAppear {
            visible = true
            if model.cameras != shown { model.cameras = shown }
        }
        .onDisappear {
            visible = false
            model.hold()
        }
        .onChange(of: shown) { model.cameras = shown }
        .task(id: model.dataKey) {
            try? await Task.sleep(for: .milliseconds(150))
            if !Task.isCancelled { await model.load(client) }
        }
        .onReceive(clockTimer) { _ in
            guard visible else { return }
            model.tick(client)
            ticks += 1
            if model.isLive && !model.scrubbing && ticks % 20 == 0 { Task { await model.load(client) } }
        }
        .task(id: shown) {
            guard !shown.isEmpty else { return }
            let q = ["timezone": TimeZone.current.identifier, "cameras": shown.joined(separator: ",")]
            let days = ((try? await client.json("api/recordings/summary", q)) ?? .null).object
            recordedDays = Set(days.filter { $0.value.bool ?? true }.map(\.key))
        }
    }

    // MARK: Pictures

    @ViewBuilder private var grid: some View {
        let names = model.cameras
        if oneColumn {
            VStack(spacing: gap) {
                ForEach(names, id: \.self) { tile($0, height: nil) }
            }
        } else {
            let width = gridWidth > 0 ? gridWidth : 358
            let picture = ((width - gap) / 2) * 10 / 16
            let tall = picture * 2 + gap
            let split = columns(names)
            HStack(alignment: .top, spacing: gap) {
                VStack(spacing: gap) {
                    ForEach(split.0, id: \.self) { tile($0, height: isTall($0) ? tall : picture) }
                }
                .frame(maxWidth: .infinity, alignment: .top)
                VStack(spacing: gap) {
                    ForEach(split.1, id: \.self) { tile($0, height: isTall($0) ? tall : picture) }
                }
                .frame(maxWidth: .infinity, alignment: .top)
            }
            .background(GeometryReader { geo in
                Color.clear
                    .onAppear { gridWidth = geo.size.width }
                    .onChange(of: geo.size.width) { gridWidth = geo.size.width }
            })
        }
    }

    private func tile(_ camera: String, height: CGFloat?) -> some View {
        let happening = model.activity(camera)
        let spoken = happening.map { "\(client.title(camera)), \($0.title)" } ?? client.title(camera)
        let picture = ZStack {
            if model.isLive {
                Snapshot(camera: camera, fill: true)
            } else {
                PlayerView(player: model.player(camera), fill: true)
                if model.missing.contains(camera) {
                    Color.black.opacity(0.6)
                    Text(model.busy ? "Loading" : "No recording")
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted)
                }
            }
        }
        .allowsHitTesting(false)
        return sized(picture, height: height, ratio: aspect(camera))
            // Tags sit on the picture, so they keep light text in the light theme too.
            .overlay(alignment: .bottomLeading) { tag(client.title(camera), color: .white) }
            .overlay(alignment: .topLeading) {
                if let happening { tag(happening.title, color: happening.pictureColor, dot: true) }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(happening?.color ?? Theme.line, lineWidth: 1.5))
            .contentShape(Rectangle())
            // Opens the camera in History at the same moment.
            .onTapGesture { router.history(camera: camera, at: model.isLive ? nil : model.center) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken)
            .accessibilityHint("Opens it in History")
            .accessibilityAddTraits(.isButton)
    }

    private func tag(_ text: String, color: Color, dot: Bool = false) -> some View {
        HStack(spacing: 4) {
            if dot { Circle().fill(color).frame(width: 5, height: 5) }
            Text(text).lineLimit(1)
        }
        .font(.system(size: dot ? 10 : 11, weight: .semibold))
        .foregroundStyle(color)
        .padding(.horizontal, dot ? 7 : 8)
        .frame(height: dot ? 18 : 20)
        .background(.black.opacity(0.72), in: Capsule())
        .padding(6)
    }

    @ViewBuilder private func sized<V: View>(_ view: V, height: CGFloat?, ratio: CGFloat) -> some View {
        if let height {
            view.frame(maxWidth: .infinity).frame(height: height)
        } else {
            view.aspectRatio(ratio, contentMode: .fit)
        }
    }

    /// Width / height of what the camera sends (portrait doorbells are taller than wide).
    private func aspect(_ camera: String) -> CGFloat {
        let w = client.config["cameras"][camera]["detect"]["width"].double ?? 16
        let h = client.config["cameras"][camera]["detect"]["height"].double ?? 10
        return CGFloat(w / max(h, 1))
    }

    private func isTall(_ camera: String) -> Bool { aspect(camera) < 1 }

    /// Each tile goes into the shorter column, keeping the camera order as far as possible.
    private func columns(_ names: [String]) -> ([String], [String]) {
        var left: [String] = [], right: [String] = []
        var leftSize = 0, rightSize = 0
        for name in names {
            let size = isTall(name) ? 2 : 1
            if leftSize <= rightSize {
                left.append(name)
                leftSize += size
            } else {
                right.append(name)
                rightSize += size
            }
        }
        return (left, right)
    }

    // MARK: Panel

    private var panel: some View {
        VStack(spacing: 8) {
            HStack(spacing: 4) {
                ZoomPill(window: model.window) { model.window = $0 }
                Pill(title: "LIVE ›", on: model.isLive, compact: true, scale: 1.2) { model.goLive() }
                    .padding(.leading, 4)
                Spacer(minLength: 0)
                if model.busy { ProgressView().controlSize(.small) }
                Button {
                    day = Date(timeIntervalSince1970: model.center)
                    choosingDay = true
                } label: {
                    RoundIcon(symbol: "calendar")
                }
                .accessibilityLabel("Choose day")
            }
            LaneTimeline(model: model)
            labels
            if let message = model.message {
                Text(message).font(.system(size: 12)).foregroundStyle(Theme.danger).lineLimit(2)
            } else {
                legend
            }
            controls
        }
        .padding(10)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Theme.line))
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
        .padding(.leading, LaneTimeline.nameWidth + LaneTimeline.nameGap)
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
            VStack(alignment: .leading, spacing: 0) {
                Text(clock(model.center))
                    .font(.system(size: 21, weight: .bold).monospacedDigit())
                    .foregroundStyle(Theme.accent)
                Text(Date(timeIntervalSince1970: model.center), format: .dateTime.weekday(.abbreviated).day().month(.abbreviated))
                    .font(.system(size: 10)).foregroundStyle(Theme.muted)
            }
            .padding(.leading, 4)
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            HStack(spacing: 0) {
                control("Back 5 minutes") { Task { await model.skip(-300, client) } } label: { Text("-5m") }
                control("Back 10 seconds") { Task { await model.skip(-10, client) } } label: { Text("-10") }
                control(model.paused && !model.isLive ? "Play" : "Pause") {
                    Task { await model.togglePause(client) }
                } label: {
                    Image(systemName: model.paused && !model.isLive ? "play.fill" : "pause.fill").font(.system(size: 17.6))
                }
                control("Forward 10 seconds") { Task { await model.skip(10, client) } } label: { Text("+10") }
                control("Forward 5 minutes") { Task { await model.skip(300, client) } } label: { Text("+5m") }
                // iOS's own menu, the same as in History.
                Menu {
                    Picker("Playback speed", selection: Binding(get: { Int(model.speed) }, set: { model.setSpeed(Float($0)) })) {
                        ForEach([1, 2, 4, 8, 16], id: \.self) { value in
                            Label("\(value)×", systemImage: value == 1 ? "play" : "forward").tag(value)
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Text("\(Int(model.speed))×")
                        .font(.system(size: 11.2, weight: .bold)).foregroundStyle(Theme.muted)
                        .frame(maxWidth: .infinity, minHeight: 40).contentShape(Rectangle())
                }
                .accessibilityLabel("Playback speed")
            }
            .frame(width: 252)
        }
        .frame(height: 40)
    }

    private func control<L: View>(_ name: String, action: @escaping () -> Void, @ViewBuilder label: () -> L) -> some View {
        Button(action: action) {
            label().font(.system(size: 11.2, weight: .bold)).foregroundStyle(Theme.muted)
                .frame(maxWidth: .infinity, minHeight: 40).contentShape(Rectangle())
        }
        .accessibilityLabel(name)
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
                        let target = min(day.timeIntervalSince1970, Date().timeIntervalSince1970)
                        Task { await model.jump(to: target, client) }
                    }
                }
            }
        }
        .presentationDetents([.large])
    }
}

// MARK: - Bars

/// One bar per camera: footage, motion in white, alerts and detections along the bottom edge.
struct LaneTimeline: View {
    @EnvironmentObject var client: FrigateClient
    @ObservedObject var model: TimelineModel
    @State private var dragStart: Double?

    static let nameWidth: CGFloat = 44
    static let nameGap: CGFloat = 8
    private let laneHeight: CGFloat = 13
    private let laneGap: CGFloat = 5

    var body: some View {
        let count = max(model.cameras.count, 1)
        let height = CGFloat(count) * laneHeight + CGFloat(count - 1) * laneGap
        HStack(alignment: .top, spacing: LaneTimeline.nameGap) {
            VStack(alignment: .leading, spacing: laneGap) {
                ForEach(model.cameras, id: \.self) { cam in
                    Text(client.title(cam))
                        .font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.muted)
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .frame(width: LaneTimeline.nameWidth, height: laneHeight, alignment: .leading)
                }
            }
            .padding(.top, 2)
            .accessibilityHidden(true)
            GeometryReader { geo in
                Canvas { context, size in draw(context, size) }
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { changed($0, width: geo.size.width) }
                        .onEnded { ended($0, width: geo.size.width) })
            }
            .frame(height: height + 4)
            .accessibilityElement()
            .accessibilityLabel("Timeline of all cameras at \(clock(model.center))")
            .accessibilityAdjustableAction { direction in
                Task { await model.skip(direction == .increment ? 30 : -30, client) }
            }
        }
    }

    private func time(at x: CGFloat, width: CGFloat) -> Double {
        model.center + (Double(x / max(width, 1)) - 0.5) * model.window
    }

    private func changed(_ drag: DragGesture.Value, width: CGFloat) {
        if dragStart == nil { dragStart = model.center }
        model.scrubbing = true
        let moved = Double(drag.translation.width / max(width, 1)) * model.window
        model.center = min((dragStart ?? model.center) - moved, model.now)
    }

    private func ended(_ drag: DragGesture.Value, width: CGFloat) {
        model.scrubbing = false
        let tapped = abs(drag.translation.width) < 4
        let target = tapped ? time(at: drag.location.x, width: width) : model.center
        dragStart = nil
        Task { await model.jump(to: target, client) }
    }

    private func draw(_ context: GraphicsContext, _ size: CGSize) {
        let low = model.center - model.window / 2
        let scale = size.width / model.window
        let now = model.now
        func x(_ t: Double) -> CGFloat { CGFloat((t - low) * scale) }
        func piece(_ a: Double, _ b: Double, y: CGFloat, height: CGFloat, color: Color, minimum: CGFloat, radius: CGFloat) {
            let left = x(a), right = x(b)
            guard right > 0, left < size.width else { return }
            let rect = CGRect(x: left, y: y, width: max(minimum, right - left), height: height)
            context.fill(Path(roundedRect: rect, cornerRadius: min(radius, height / 2, rect.width / 2)), with: .color(color))
        }
        for (index, cam) in model.cameras.enumerated() {
            let y = 2 + CGFloat(index) * (laneHeight + laneGap)
            let track = CGRect(x: 0, y: y, width: size.width, height: laneHeight)
            context.fill(Path(roundedRect: track, cornerRadius: 4), with: .color(Theme.line))
            let lane = model.lanes[cam] ?? LaneRuns()
            for (a, b) in lane.footage { piece(a, b, y: y, height: laneHeight, color: Theme.footage, minimum: 2, radius: 3) }
            for (a, b) in lane.motion { piece(a, b, y: y, height: laneHeight, color: Theme.text, minimum: 2, radius: 2) }
            for item in model.reviews where item.camera == cam {
                piece(item.start_time, item.end_time ?? now, y: y + laneHeight - 5, height: 5, color: item.color, minimum: 5, radius: 2)
            }
        }
        let middle = size.width / 2
        var head = Path()
        head.addRect(CGRect(x: middle - 1, y: 0, width: 2, height: size.height))
        head.move(to: CGPoint(x: middle - 6, y: 0))
        head.addLine(to: CGPoint(x: middle + 6, y: 0))
        head.addLine(to: CGPoint(x: middle, y: 6))
        head.closeSubpath()
        head.move(to: CGPoint(x: middle - 6, y: size.height))
        head.addLine(to: CGPoint(x: middle + 6, y: size.height))
        head.addLine(to: CGPoint(x: middle, y: size.height - 6))
        head.closeSubpath()
        context.fill(head, with: .color(Theme.accent))
    }
}
