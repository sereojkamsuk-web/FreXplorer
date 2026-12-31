import SwiftUI
import AVKit

/// Alerts, detections and motion for a day, as in Frigate's Review page.
struct ReviewView: View {
    @EnvironmentObject var client: FrigateClient
    @EnvironmentObject var router: Router
    @EnvironmentObject var socket: FrigateSocket
    @State private var items: [ReviewItem] = []
    @State private var severity = "alert"
    @State private var day = Date()
    @State private var label = ""
    @State private var showReviewed = false
    @State private var choosingDay = false
    @State private var path: [String] = []
    /// The alert whose clip plays in the pop-up over the list.
    @State private var popup: ReviewItem?
    /// The list as it was when the pop-up opened, so newer and older stay put while it is open.
    @State private var popupList: [ReviewItem] = []
    @State private var error: String?
    @State private var loading = false
    @State private var summary: JSON = .null
    @State private var picking = false
    @State private var picked: Set<String> = []
    @State private var confirm: Confirmation?
    @State private var notice: String?
    @State private var exporting: ExportPreset?

    private var today: Bool { Calendar.current.isDateInToday(day) }
    private var camera: String? { router.reviewCamera }
    private var loadKey: String {
        "\(isoDay(day))|\(severity)|\(camera ?? "")|\(label)|\(showReviewed)|\(socket.reviewTick)"
    }
    private var unreviewedAlerts: Int {
        let d = summary["last24Hours"]
        return max(0, (d["total_alert"].int ?? 0) - (d["reviewed_alert"].int ?? 0))
    }
    private var unreviewedDetections: Int {
        let d = summary["last24Hours"]
        return max(0, (d["total_detection"].int ?? 0) - (d["reviewed_detection"].int ?? 0))
    }
    private var markedDays: Set<String> {
        var days = Set<String>()
        for (key, value) in summary.object where key != "last24Hours" {
            if (value["total_alert"].int ?? 0) + (value["total_detection"].int ?? 0) > 0 { days.insert(key) }
        }
        return days
    }
    private var chosen: [ReviewItem] { items.filter { picked.contains($0.id) } }

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 10) {
                filters
                if severity == "motion" {
                    motionList
                } else {
                    if !items.isEmpty { actionRow }
                    list
                }
            }
            .background(Theme.background.ignoresSafeArea())
            .modifier(SoftTopEdge())
            .navigationTitle("Review")
            // iOS's own big title, on the same line as the bar buttons, like Cameras.
            .toolbarTitleDisplayMode(.inlineLarge)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    // One glass bar, with room between the three buttons.
                    HStack(spacing: 18) {
                        if picking { Button("Done") { picking = false; picked = [] } }
                        if severity != "motion" {
                            Button { showReviewed.toggle() } label: { ReviewMark(filled: showReviewed) }
                                .accessibilityLabel("Show reviewed")
                                .accessibilityValue(showReviewed ? "On" : "Off")
                            Button { askMarkAll() } label: { ReviewMark(double: true) }
                                .disabled(fresh.isEmpty)
                                .accessibilityLabel("Mark all reviewed")
                        }
                        // The same width as the ticks, so it sits as far from the edge as they do.
                        Button { choosingDay = true } label: { Image(systemName: "calendar").frame(width: 28, height: 28) }
                            .accessibilityLabel("Choose day")
                    }
                }
            }
            .navigationDestination(for: String.self) { id in
                if let item = items.first(where: { $0.id == id }) { ReviewPlayer(item: item) }
            }
            .task(id: loadKey) { await load() }
            .task(id: socket.reviewTick) { await loadSummary() }
            .sheet(isPresented: $choosingDay) {
                DayPickerSheet(title: "Day", day: $day, marked: markedDays, note: "Days with alerts or detections have a dot.")
            }
            .sheet(item: $exporting) { ExportSheet(preset: $0) }
            .confirmation($confirm)
            .notice($notice)
        }
        .overlay {
            if let item = popup, let index = popupList.firstIndex(where: { $0.id == item.id }) {
                ClipPopup(item: item, hasNewer: index > 0, hasOlder: index < popupList.count - 1,
                          close: {
                              withAnimation(.easeOut(duration: 0.2)) { popup = nil }
                              // Seen alerts leave the list now (unless Show reviewed is on).
                              Task { await load() }
                          },
                          move: { step in
                              let next = index + step
                              if popupList.indices.contains(next) { open(popupList[next]) }
                          },
                          openInHistory: {
                              popup = nil
                              router.history(camera: item.camera, at: item.start_time - 3)
                          })
                .transition(.opacity)
            }
        }
    }

    /// Plays an alert's clip in the pop-up and marks it seen (the list itself waits until the pop-up closes).
    private func open(_ item: ReviewItem) {
        if popup == nil { popupList = items }
        withAnimation(.easeOut(duration: 0.2)) { popup = item }
        guard item.has_been_reviewed != true else { return }
        Task {
            try? await client.call("POST", "api/reviews/viewed", ["ids": [item.id], "reviewed": true])
            if let i = items.firstIndex(where: { $0.id == item.id }) { items[i].has_been_reviewed = true }
            if let i = popupList.firstIndex(where: { $0.id == item.id }) { popupList[i].has_been_reviewed = true }
            await loadSummary()
        }
    }

    // MARK: Filters

    private var filters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Pill(title: badge("Alerts", unreviewedAlerts), on: severity == "alert", color: Theme.alert) { severity = "alert" }
                Pill(title: badge("Detections", unreviewedDetections), on: severity == "detection", color: Theme.detection) { severity = "detection" }
                Pill(title: "Motion", on: severity == "motion") { severity = "motion" }
                Menu {
                    Button("All cameras") { router.reviewCamera = nil }
                    ForEach(client.cameras, id: \.self) { cam in
                        Button(client.title(cam)) { router.reviewCamera = cam }
                    }
                } label: {
                    PillLabel(title: camera.map { client.title($0) } ?? "All cameras", on: camera != nil)
                }
                if severity != "motion" {
                    Menu {
                        Button("All objects") { label = "" }
                        ForEach(client.labels, id: \.self) { name in Button(name.pretty) { label = name } }
                    } label: {
                        PillLabel(title: label.isEmpty ? "All objects" : label.pretty, on: !label.isEmpty)
                    }
                }
                Text(today ? "Last 24 hours" : day.formatted(.dateTime.day().month(.wide)))
                    .font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            .padding(.horizontal, 16)
        }
    }

    private func badge(_ title: String, _ count: Int) -> String {
        count > 0 ? "\(title) \(count)" : title
    }

    // MARK: List

    private var actionRow: some View {
        HStack(spacing: 8) {
            Text(picking ? "\(picked.count) chosen" : "\(items.count) \(items.count == 1 ? "item" : "items")")
                .font(.system(size: 13)).foregroundStyle(Theme.muted)
            Spacer(minLength: 0)
            if picking && !picked.isEmpty {
                SmallButton(title: "Export", symbol: "film") { exportChosen() }
                if client.isAdmin {
                    SmallButton(title: "Delete", symbol: "trash", tint: Theme.danger) { askDelete() }
                }
            }
            markButton
        }
        .padding(.horizontal, 16)
    }

    /// Shown items not yet reviewed.
    private var fresh: [String] { items.filter { $0.has_been_reviewed != true }.map(\.id) }

    /// For the chosen items only; marking everything is the double tick in the top bar.
    @ViewBuilder private var markButton: some View {
        if picking && !picked.isEmpty {
            let new = chosen.filter { $0.has_been_reviewed != true }.map(\.id)
            if new.isEmpty {
                SmallButton(title: "Mark as new", symbol: "arrow.uturn.backward") { Task { await mark(Array(picked), false) } }
            } else {
                SmallButton(title: "Mark reviewed", symbol: "checkmark") { Task { await mark(new, true) } }
            }
        }
    }

    private func askMarkAll() {
        let ids = fresh
        guard !ids.isEmpty else { return }
        confirm = Confirmation(title: ids.count == 1 ? "Mark 1 item reviewed?" : "Mark all \(ids.count) reviewed?",
                               message: "You can still see them with Show reviewed.",
                               button: "Mark reviewed", destructive: false) {
            Task { await mark(ids, true) }
        }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                if let error { Note(error, color: Theme.danger) }
                ForEach(items) { item in
                    EventRow(item: item,
                             title: item.title,
                             detail: "\(client.title(item.camera)) · \(clock(item.start_time)) · \(item.lengthText)",
                             selected: picked.contains(item.id),
                             unread: item.has_been_reviewed != true) {
                        if picking {
                            if picked.contains(item.id) { picked.remove(item.id) } else { picked.insert(item.id) }
                        } else {
                            open(item)
                        }
                    }
                    .contextMenu {
                        if !picking {
                            Button("Select", systemImage: "checkmark.circle") { picking = true; picked = [item.id] }
                        }
                        Button("Show in history", systemImage: "film") { router.history(camera: item.camera, at: item.start_time - 3) }
                        if item.has_been_reviewed == true {
                            Button("Mark as new", systemImage: "arrow.uturn.backward") { Task { await mark([item.id], false) } }
                        } else {
                            Button("Mark reviewed", systemImage: "checkmark") { Task { await mark([item.id], true) } }
                        }
                        Button("Export", systemImage: "square.and.arrow.down") {
                            exporting = ExportPreset(camera: item.camera, from: item.start_time - 3,
                                                     to: (item.end_time ?? Date().timeIntervalSince1970) + 3)
                        }
                    }
                }
                if loading && items.isEmpty { ProgressView().padding() }
                if !loading && items.isEmpty && error == nil {
                    EmptyState(symbol: "checkmark.circle",
                               title: showReviewed ? "Nothing on this day" : "Nothing left to review",
                               note: showReviewed ? "" : "Turn on Show reviewed to see what you already looked at.")
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 16)
        }
        .refreshable { await load(); await loadSummary() }
    }

    // MARK: Motion

    private var motionList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Note("Movement over the day. Tap a bar to watch that moment.")
                ForEach(camera.map { [$0] } ?? client.cameras, id: \.self) { cam in
                    Card(title: client.title(cam)) {
                        MotionBars(camera: cam, day: dayRange.0, end: dayRange.1) { time in
                            router.history(camera: cam, at: time)
                        }
                    }
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 16)
        }
    }

    private var dayRange: (Double, Double) {
        let now = Date().timeIntervalSince1970
        if today { return (now - 86400, now) }
        let start = Calendar.current.startOfDay(for: day).timeIntervalSince1970
        return (start, start + 86400)
    }

    // MARK: Loading and actions

    private func load() async {
        guard severity != "motion" else { return }
        loading = true
        defer { loading = false }
        let (after, before) = dayRange
        var q: [String: String] = [
            "severity": severity,
            "after": "\(Int(after))",
            "before": "\(Int(before.rounded(.up)))",
            "reviewed": showReviewed ? "1" : "0",
            "cameras": camera ?? "all",
            "labels": label.isEmpty ? "all" : label,
        ]
        q["limit"] = "500"
        do {
            let result: [ReviewItem] = try await client.decoded("api/review", q)
            if Task.isCancelled { return }
            items = result.sorted { $0.start_time > $1.start_time }
            picked = picked.filter { id in items.contains { $0.id == id } }
            error = nil
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func loadSummary() async {
        if let s = try? await client.json("api/review/summary", ["timezone": TimeZone.current.identifier]) { summary = s }
    }

    private func mark(_ ids: [String], _ reviewed: Bool) async {
        guard !ids.isEmpty else { return }
        do {
            try await client.call("POST", "api/reviews/viewed", ["ids": ids, "reviewed": reviewed])
            picked = []
            await load()
            await loadSummary()
        } catch { notice = error.localizedDescription }
    }

    private func exportChosen() {
        let list = chosen
        let now = Date().timeIntervalSince1970
        if list.count == 1, let one = list.first {
            exporting = ExportPreset(camera: one.camera, from: one.start_time - 3, to: (one.end_time ?? now) + 3)
            return
        }
        let body: [[String: Any]] = list.prefix(50).map { (item: ReviewItem) -> [String: Any] in
            let stop: Double = (item.end_time ?? now) + 3
            return ["camera": item.camera, "start_time": item.start_time - 3, "end_time": stop]
        }
        Task {
            do {
                let reply = try await client.call("POST", "api/exports/batch", ["items": body])
                notice = "\(reply["export_ids"].array.count) exports started. Find them under More, Exports."
                picked = []
                picking = false
            } catch { notice = error.localizedDescription }
        }
    }

    private func askDelete() {
        let ids = Array(picked)
        confirm = Confirmation(title: "Delete \(ids.count) review items?",
                               message: "The recordings of these moments are deleted too. This can't be undone.") {
            Task {
                do {
                    try await client.call("POST", "api/reviews/delete", ["ids": ids])
                    picked = []
                    picking = false
                    await load()
                    notice = "Deleted"
                } catch { notice = error.localizedDescription }
            }
        }
    }
}

/// Movement over a stretch of time as bars. Tap to pick a time.
struct MotionBars: View {
    @EnvironmentObject var client: FrigateClient
    let camera: String
    let day: Double
    let end: Double
    let picked: (Double) -> Void
    @State private var points: [(Double, Double)] = []

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { geo in
                Canvas { context, size in
                    context.fill(Path(CGRect(x: 0, y: size.height - 2, width: size.width, height: 2)), with: .color(Theme.line))
                    let span = max(end - day, 1)
                    let step = points.count > 1 ? points[1].0 - points[0].0 : span / 100
                    let w = max(1, CGFloat(step / span) * size.width - 1)
                    for (time, motion) in points where motion > 0 {
                        let h = max(2, CGFloat(min(motion, 100) / 100) * size.height)
                        let x = CGFloat((time - day) / span) * size.width
                        context.fill(Path(CGRect(x: x, y: size.height - h, width: w, height: h)), with: .color(Theme.accent))
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { spot in
                    let fraction = max(0, min(1, Double(spot.x / max(geo.size.width, 1))))
                    picked(day + fraction * (end - day))
                }
            }
            .frame(height: 48)
            HStack {
                ForEach(0..<5, id: \.self) { i in
                    Text(clock(day + Double(i) * (end - day) / 4, seconds: false))
                    if i < 4 { Spacer(minLength: 0) }
                }
            }
            .font(.system(size: 10).monospacedDigit()).foregroundStyle(Theme.muted)
        }
        .task(id: "\(camera)|\(Int(day))") {
            let q = ["cameras": camera, "after": "\(Int(day))", "before": "\(Int(end))", "scale": "300"]
            let list = ((try? await client.json("api/review/activity/motion", q)) ?? .null).array
            points = list.compactMap { entry in
                guard let t = entry["start_time"].double else { return nil }
                return (t, entry["motion"].double ?? 0)
            }
        }
    }
}

struct ReviewPlayer: View {
    @EnvironmentObject var client: FrigateClient
    @EnvironmentObject var router: Router
    @AppStorage("preroll") private var preroll = 2.0
    let item: ReviewItem
    @State private var player = AVPlayer()

    var body: some View {
        VStack(spacing: 16) {
            VideoPlayer(player: player)
            Button("Show in history", systemImage: "film") {
                router.history(camera: item.camera, at: item.start_time - preroll)
            }
            .padding(.bottom, 12)
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("\(item.title) · \(item.camera.pretty)")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            let end = item.end_time ?? Date().timeIntervalSince1970
            if let video = try? await client.recordingItem(camera: item.camera, from: item.start_time - preroll, to: end + 5) {
                player.replaceCurrentItem(with: video)
                player.play()
                try? await client.markReviewed(item.id)
            }
        }
        .onDisappear { player.pause() }
    }
}

/// The Review bar's buttons: a ring with one tick (show reviewed) or two (mark all reviewed).
/// The long stroke breaks out of the ring at the top right, with a gap cut where it crosses.
struct ReviewMark: View {
    var double = false
    var filled = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Canvas { context, size in
            let k = min(size.width, size.height) / 30
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
            func line(_ points: [(CGFloat, CGFloat)]) -> Path {
                var path = Path()
                path.addLines(points.map { point($0.0, $0.1) })
                return path
            }
            let ring = Path(ellipseIn: CGRect(x: 3 * k, y: 6 * k, width: 20 * k, height: 20 * k))
            // Double: the two ticks about 1.5 points apart, and the short one ends before the ring (2.56).
            let long = double ? line([(11.5, 20.1), (12, 20.6), (26, 5.6)]) : line([(8, 16.4), (11.6, 20.1), (24.5, 5.6)])
            let short = line([(5.6, 16.7), (8, 19.15), (16.6, 9.9)])
            let round = { (width: CGFloat) in StrokeStyle(lineWidth: width * k, lineCap: .round, lineJoin: .round) }
            let accent = Theme.accent

            context.drawLayer { layer in
                if filled { layer.fill(ring, with: .color(accent)) } else { layer.stroke(ring, with: .color(accent), lineWidth: 2 * k) }
                layer.blendMode = .destinationOut
                layer.stroke(long, with: .color(.black), style: round(6.5))
            }
            if double { context.stroke(short, with: .color(accent), style: round(2.3)) }
            context.stroke(long, with: .color(accent), style: round(double ? 2.3 : 2.6))
            if filled {
                // Inside a filled ring the tick is dark, so it still shows.
                context.drawLayer { layer in
                    layer.clip(to: ring)
                    layer.stroke(long, with: .color(Theme.background), style: round(2.6))
                }
            }
        }
        .frame(width: 28, height: 28)
        .opacity(enabled ? 1 : 0.38)
    }
}
