import SwiftUI
import Charts

/// A number from Frigate's stats, which sometimes come as text like "12.5%".
func statNumber(_ value: JSON) -> Double? {
    if let d = value.double { return d }
    guard let text = value.string else { return nil }
    return Double(text.filter { "0123456789.-".contains($0) })
}

// MARK: System

private struct ChartPoint: Identifiable {
    let id: Int
    let series: String
    let time: Date
    let value: Double
}

/// How a measurement is doing, in a word and a colour (2.62).
private typealias Judge = (Double) -> (String, Color)

private let busyJudge: Judge = { v in v < 50 ? ("Normal", Theme.online) : v < 80 ? ("Busy", Theme.alert) : ("Very busy", Theme.danger) }
private let memoryJudge: Judge = { v in v < 80 ? ("Normal", Theme.online) : v < 90 ? ("High", Theme.alert) : ("Very high", Theme.danger) }
private let speedJudge: Judge = { v in v < 20 ? ("Fast", Theme.online) : v < 50 ? ("OK", Theme.warning) : ("Slow", Theme.alert) }
private let detectionsJudge: Judge = { v in v < 10 ? ("Quiet", Theme.online) : v < 40 ? ("Active", Theme.accent) : ("Busy", Theme.alert) }

/// One colour per camera on the detections chart.
private let seriesColours: [Color] = [0xFB923C, 0x60A5FA, 0x34D399, 0xF472B6, 0xFBBF24, 0x2DD4BF, 0xA78BFA, 0xF87171]
    .map { Color(UIColor(hex: $0)) }

/// A round top for a chart's scale: 1, 2 or 5 times a power of ten, a quarter above the highest value.
private func niceTop(_ value: Double, cap: Double?) -> Double {
    let wanted = max(value * 1.25, 1)
    let power = pow(10, floor(log10(wanted)))
    let step = [1.0, 2, 5, 10].first { $0 * power >= wanted } ?? 10
    let top = step * power
    if let cap { return min(top, cap) }
    return top
}

private func figure(_ value: Double, _ decimals: Int) -> String {
    String(format: "%.\(decimals)f", value)
}

/// A measurement over time, lower than before (62 points), with its number now, a word for how it's doing,
/// the average and peak, and a finger held on the chart to read any moment (2.62).
private struct StatCard: View {
    let title: String
    let points: [ChartPoint]
    var unit = ""
    var decimals = 0
    var cap: Double? = nil
    var colour: Color = Theme.accent
    var judge: Judge? = nil
    var peakWord = "peak"
    /// Several lines are added up for the number now (detections); otherwise averaged (detector speed).
    var adds = true
    var chips: [(String, String)] = []
    @State private var selected: Date?

    private var names: [String] {
        var seen: [String] = []
        for p in points where !seen.contains(p.series) { seen.append(p.series) }
        return seen
    }
    private var single: Bool { names.count <= 1 }
    private func tint(of name: String) -> Color {
        single ? colour : seriesColours[(names.firstIndex(of: name) ?? 0) % seriesColours.count]
    }
    private func line(_ name: String) -> [ChartPoint] { points.filter { $0.series == name } }
    private var latest: [String: Double] {
        var values: [String: Double] = [:]
        for name in names { values[name] = line(name).last?.value }
        return values
    }
    /// The number now: the value, or the total of all lines.
    private var now: Double? {
        if single { return points.last?.value }
        let values = Array(latest.values)
        guard !values.isEmpty else { return nil }
        return adds ? values.reduce(0, +) : values.reduce(0, +) / Double(values.count)
    }

    /// The value at a held moment: the nearest point of each line, added up when there are several.
    private func value(at date: Date) -> Double? {
        let values = names.compactMap { name in line(name).min { abs($0.time.timeIntervalSince(date)) < abs($1.time.timeIntervalSince(date)) }?.value }
        guard !values.isEmpty else { return nil }
        return adds ? values.reduce(0, +) : values.reduce(0, +) / Double(values.count)
    }

    private var top: Double { niceTop(points.map(\.value).max() ?? 1, cap: cap) }

    private var note: String {
        if single || !adds {
            let values = points.map(\.value)
            guard !values.isEmpty else { return "" }
            let average = values.reduce(0, +) / Double(values.count)
            return "Average \(figure(average, decimals))\(unit) · \(peakWord) \(figure(values.max() ?? 0, decimals))\(unit)"
        }
        guard let busiest = points.max(by: { $0.value < $1.value }), busiest.value > 0 else { return "Nothing detected lately" }
        return "Busiest: \(busiest.series), \(figure(busiest.value, 0)) at \(clock(busiest.time.timeIntervalSince1970, seconds: false))"
    }

    var body: some View {
        let held = selected.flatMap { date in value(at: date).map { (date, $0) } }
        let shown = held?.1 ?? now
        let word = held.map { (clock($0.0.timeIntervalSince1970, seconds: false), Theme.text) } ?? shown.flatMap { judge?($0) }
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.text)
                    Group {
                        if let held {
                            Text("At \(clock(held.0.timeIntervalSince1970, seconds: false))").fontWeight(.bold).foregroundStyle(Theme.text)
                            + Text(" · let go to see now")
                        } else {
                            Text(note)
                        }
                    }
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1).minimumScaleFactor(0.8)
                }
                Spacer(minLength: 4)
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(shown.map { figure($0, decimals) } ?? "–")
                        .font(.system(size: 22, weight: .heavy).monospacedDigit())
                        .foregroundStyle(Theme.text)
                    Text(unit.trimmingCharacters(in: .whitespaces))
                        .font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.muted)
                    if let word {
                        Text(word.0)
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(word.1)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(word.1.opacity(0.15), in: Capsule())
                            .padding(.leading, 4)
                    }
                }
                .lineLimit(1)
            }
            if !single { legend.padding(.top, 8) }
            if !chips.isEmpty {
                HStack(spacing: 6) {
                    ForEach(chips, id: \.0) { chip in
                        (Text("\(chip.0) ") + Text(chip.1).fontWeight(.bold))
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Theme.text)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Theme.text.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
                .padding(.top, 8)
            }
            if points.isEmpty {
                Note("Collecting…").padding(.top, 10)
            } else {
                chart.frame(height: 62).padding(.top, 10)
                times.padding(.top, 4)
            }
        }
        .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.line))
        .accessibilityElement(children: .combine)
    }

    private var chart: some View {
        let scale = top
        let last = single ? points.last : nil
        let held = selected.flatMap { date in value(at: date).map { (date, $0) } }
        return Chart {
            ForEach(points) { p in
                if single {
                    AreaMark(x: .value("Time", p.time), yStart: .value("Bottom", 0.0), yEnd: .value("Value", min(p.value, scale)))
                        .foregroundStyle(LinearGradient(colors: [colour.opacity(0.35), colour.opacity(0)], startPoint: .top, endPoint: .bottom))
                        .interpolationMethod(.monotone)
                }
                LineMark(x: .value("Time", p.time), y: .value("Value", min(p.value, scale)), series: .value("Series", p.series))
                    .foregroundStyle(tint(of: p.series))
                    .lineStyle(StrokeStyle(lineWidth: single ? 2 : 1.6, lineJoin: .round))
                    .interpolationMethod(.monotone)
            }
            if let last {
                PointMark(x: .value("Time", last.time), y: .value("Value", min(last.value, scale)))
                    .foregroundStyle(colour).symbolSize(36)
            }
            if let held {
                RuleMark(x: .value("Held", held.0)).foregroundStyle(Theme.text.opacity(0.6)).lineStyle(StrokeStyle(lineWidth: 1.2))
                if single {
                    PointMark(x: .value("Held", held.0), y: .value("Value", min(held.1, scale)))
                        .foregroundStyle(colour).symbolSize(60)
                }
            }
        }
        .chartYScale(domain: 0...scale)
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(position: .trailing, values: [scale / 2, scale]) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6, dash: [3, 4])).foregroundStyle(Theme.line)
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        Text("\(v.rounded() == v ? String(Int(v)) : String(format: "%.1f", v))\(unit == "/s" ? "" : unit)")
                            .font(.system(size: 9.5)).foregroundStyle(Theme.muted)
                    }
                }
            }
        }
        .chartLegend(.hidden)
        .chartXSelection(value: $selected)
    }

    /// Three times under the chart: the start, the middle and now.
    private var times: some View {
        let first = points.map(\.time).min() ?? .now, end = points.map(\.time).max() ?? .now
        let middle = first.addingTimeInterval(end.timeIntervalSince(first) / 2)
        return HStack {
            Text(clock(first.timeIntervalSince1970, seconds: false))
            Spacer()
            Text(clock(middle.timeIntervalSince1970, seconds: false))
            Spacer()
            Text("now")
        }
        .font(.system(size: 10, weight: .medium).monospacedDigit())
        .foregroundStyle(Theme.muted)
    }

    /// Each line's name and colour with its number now.
    private var legend: some View {
        FlowRow(spacing: 12, lineSpacing: 4) {
            ForEach(names, id: \.self) { name in
                HStack(spacing: 4) {
                    Circle().fill(tint(of: name)).frame(width: 8, height: 8)
                    Text(name).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.text)
                    Text(figure(latest[name] ?? 0, 1)).font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.muted)
                }
            }
        }
    }
}

/// Lays its views out in rows, starting a new row when one is full.
private struct FlowRow: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width { y += row + lineSpacing; x = 0; row = 0 }
            x += size.width + spacing
            row = max(row, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX { y += row + lineSpacing; x = bounds.minX; row = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            row = max(row, size.height)
        }
    }
}

/// The graphics card when Frigate sends no numbers for it, and why (2.62).
private struct NoGraphicsCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Graphics · iGPU").font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.text)
                Spacer()
                Text("–").font(.system(size: 22, weight: .heavy)).foregroundStyle(Theme.muted)
                Text("No numbers")
                    .font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.muted)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Theme.muted.opacity(0.15), in: Capsule())
            }
            Text("Frigate isn't sending iGPU numbers. They appear once the cameras decode video on it, with hwaccel_args set to an Intel preset in the configuration.")
                .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            NavigationLink { ConfigView() } label: {
                Text("Open configuration ›").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.accent)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.line))
    }
}

struct SystemView: View {
    @EnvironmentObject var client: FrigateClient
    @EnvironmentObject var socket: FrigateSocket
    @State private var past: [JSON] = []
    @State private var fetched: JSON = .null

    private var now: JSON { socket.stats.isNull ? fetched : socket.stats }
    private var detectors: [String] { now["detectors"].object.keys.sorted() }
    private var gpus: [String] { now["gpu_usages"].object.keys.sorted() }

    var body: some View {
        Page(title: client.serverName) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                StatTile(name: "Frigate", value: (now["service"]["version"].string ?? "–").components(separatedBy: "-").first ?? "–",
                         note: versionNote)
                StatTile(name: "Running for", value: now["service"]["uptime"].double.map { lengthText($0) } ?? "–")
                StatTile(name: "Video in", value: now["camera_fps"].double.map { "\(Int($0.rounded())) fps" } ?? "–", note: "from all cameras")
                StatTile(name: "Skipped", value: now["skipped_fps"].double.map { String(format: "%.1f fps", $0) } ?? "–", note: "Should stay near zero")
            }
            // Frigate's latest log lines, with Open live logs (2.59).
            if client.isAdmin { LogPreview() }
            if client.isAdmin {
                // Lower charts with the number now and how it's doing (2.62), and the iGPU between Memory and Detector speed.
                StatCard(title: "Processor", points: series(["Processor"]) { p, _ in statNumber(p["cpu_usages"]["frigate.full_system"]["cpu"]) },
                         unit: "%", cap: 100, colour: Color(UIColor(hex: 0x60A5FA)), judge: busyJudge)
                StatCard(title: "Memory", points: series(["Memory"]) { p, _ in statNumber(p["cpu_usages"]["frigate.full_system"]["mem"]) },
                         unit: "%", cap: 100, colour: Color(UIColor(hex: 0x2DD4BF)), judge: memoryJudge)
                let graphics = gpus.filter { !graphicsPoints($0).isEmpty }
                if graphics.isEmpty {
                    NoGraphicsCard()
                } else {
                    ForEach(graphics, id: \.self) { name in
                        StatCard(title: graphicsTitle(name), points: graphicsPoints(name), unit: "%", cap: 100,
                                 colour: Color(UIColor(hex: 0xFBBF24)), judge: busyJudge, chips: graphicsChips(name))
                    }
                }
                StatCard(title: "Detector speed", points: series(detectors) { p, n in statNumber(p["detectors"][n]["inference_speed"]) },
                         unit: " ms", decimals: 1, colour: Theme.accent, judge: speedJudge, peakWord: "slowest", adds: false)
                StatCard(title: "Detections a second",
                         points: series(Array(client.cameras.prefix(8))) { p, n in statNumber(p["cameras"][n]["detection_fps"]) },
                         unit: "/s", judge: detectionsJudge)
            }
            Card(title: "Cameras") {
                ForEach(client.cameras, id: \.self) { cam in
                    let s = now["cameras"][cam]
                    let health = cameraHealth(cam, s)
                    NavigationLink { StreamsView(camera: cam) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            // A green, orange or red dot from how the camera is doing (2.63).
                            HStack(spacing: 9) {
                                Circle().fill(health.colour).frame(width: 10, height: 10)
                                    .background(Circle().fill(health.colour.opacity(health.ring ? 0.25 : 0)).frame(width: 16, height: 16))
                                    .accessibilityHidden(true)
                                Text(client.title(cam)).font(.system(size: 14, weight: .semibold))
                                Spacer()
                                Text(health.word).font(.system(size: 12, weight: health.ring ? .semibold : .regular))
                                    .foregroundStyle(health.ring ? health.colour : Theme.muted)
                                Image(systemName: "chevron.right").font(.system(size: 11)).foregroundStyle(Theme.muted)
                            }
                            Text(health.noVideo ? "Not sending video · check the camera and its connection" : cameraLine(s))
                                .font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.muted)
                                .padding(.leading, 19)
                        }
                        .accessibilityElement(children: .combine)
                        .foregroundStyle(Theme.text)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if cam != client.cameras.last { Divider().overlay(Theme.line) }
                }
            }
            Card(title: "Detectors") {
                ForEach(detectors, id: \.self) { name in
                    let d = now["detectors"][name]
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name).font(.system(size: 14, weight: .semibold))
                        Text(detectorLine(d)).font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.muted)
                    }
                }
            }
            let processes = now["processes"].object.keys.sorted()
            if !processes.isEmpty {
                Card(title: "Processes") {
                    ForEach(processes, id: \.self) { name in
                        let pid = now["processes"][name]["pid"].string ?? ""
                        let usage = now["cpu_usages"][pid]
                        HStack {
                            Text(name.pretty).font(.system(size: 13))
                            Spacer()
                            Text("\(percentText(statNumber(usage["cpu"]))) · \(percentText(statNumber(usage["mem"])))")
                                .font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.muted)
                        }
                    }
                }
            }
        }
        .task {
            if client.isAdmin {
                let keys = "service.last_updated,cpu_usages.cpu,cpu_usages.mem,detectors.inference_speed,cameras.detection_fps,gpu_usages"
                past = ((try? await client.json("api/stats/history", ["keys": keys])) ?? .null).array
            }
            while !Task.isCancelled {
                if socket.stats.isNull, let s = try? await client.json("api/stats") { fetched = s }
                let latest = now
                if !latest.isNull, latest["service"]["last_updated"] != past.last?["service"]["last_updated"] {
                    past = Array((past + [latest]).suffix(960))
                }
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    private func graphicsPoints(_ name: String) -> [ChartPoint] {
        series([name]) { p, n in statNumber(p["gpu_usages"][n]["gpu"]) }
    }

    /// "Graphics · Intel iGPU" for Frigate's intel-vaapi or intel-qsv, otherwise the name it gives.
    private func graphicsTitle(_ name: String) -> String {
        let lower = name.lowercased()
        if lower.contains("intel") { return "Graphics · Intel iGPU" }
        if lower.contains("amd") { return "Graphics · AMD" }
        if lower.contains("nvidia") || lower.contains("nvenc") { return "Graphics · NVIDIA" }
        return "Graphics · \(name)"
    }

    /// Video decode, encode and memory, when Frigate sends them.
    private func graphicsChips(_ name: String) -> [(String, String)] {
        let g = now["gpu_usages"][name]
        return [("Video decode", "dec"), ("Encode", "enc"), ("Memory", "mem")].compactMap { label, key in
            guard let v = statNumber(g[key]) else { return nil }
            return (label, "\(Int(v.rounded()))%")
        }
    }

    private var versionNote: String {
        let mine = (now["service"]["version"].string ?? "").components(separatedBy: "-").first ?? ""
        guard let latest = now["service"]["latest_version"].string, latest != "unknown", !latest.isEmpty else { return "" }
        return latest == mine ? "Up to date" : "\(latest) is available"
    }

    private func series(_ names: [String], _ read: (JSON, String) -> Double?) -> [ChartPoint] {
        var list: [ChartPoint] = []
        for name in names {
            for p in past {
                guard let t = p["service"]["last_updated"].double, let v = read(p, name) else { continue }
                list.append(ChartPoint(id: list.count, series: name.pretty, time: Date(timeIntervalSince1970: t), value: v))
            }
        }
        return list
    }

    /// Green for a good connection with no skipped frames, orange for Fair or skipping, red for Poor or no video,
    /// grey when the camera is turned off or has no numbers yet.
    private func cameraHealth(_ cam: String, _ s: JSON) -> (colour: Color, word: String, ring: Bool, noVideo: Bool) {
        let on = socket.states["\(cam)/enabled"] ?? (client.config["cameras"][cam]["enabled"].bool ?? true)
        if !on { return (Theme.muted, "Off", false, false) }
        guard !s.isNull else { return (Theme.muted, "–", false, false) }
        let quality = (s["connection_quality"].string ?? "").lowercased()
        let word = quality.pretty
        if (s["camera_fps"].double ?? 0) < 0.1 { return (Theme.restart, "No video", true, true) }
        if quality == "poor" || quality == "unusable" || quality == "bad" { return (Theme.restart, word, true, false) }
        if quality == "fair" { return (Theme.alert, word, true, false) }
        if (s["skipped_fps"].double ?? 0) > 0.5 { return (Theme.alert, "Skipping", true, false) }
        return (Theme.online, word.isEmpty ? "OK" : word, false, false)
    }

    private func cameraLine(_ s: JSON) -> String {
        guard !s.isNull else { return "No numbers yet" }
        let fps = String(format: "%.1f", s["camera_fps"].double ?? 0)
        let det = String(format: "%.1f", s["detection_fps"].double ?? 0)
        let skip = String(format: "%.1f", s["skipped_fps"].double ?? 0)
        return "\(fps) fps · \(det) detections · \(skip) skipped · decoding \(percentText(statNumber(s["ffmpeg_cpu"]))) · detecting \(percentText(statNumber(s["detect_cpu"])))"
    }

    private func detectorLine(_ d: JSON) -> String {
        let speed = String(format: "%.1f ms", d["inference_speed"].double ?? 0)
        var text = "\(speed) · processor \(percentText(statNumber(d["cpu"]))) · memory \(percentText(statNumber(d["mem"])))"
        if let t = d["temperature"].double { text += " · \(Int(t.rounded())) °C" }
        return text
    }
}

// MARK: Storage

struct StorageView: View {
    @EnvironmentObject var client: FrigateClient
    @EnvironmentObject var socket: FrigateSocket
    @State private var use: JSON = .null
    @State private var stats: JSON = .null
    @State private var confirm: Confirmation?
    @State private var notice: String?

    private let names = ["/media/frigate/recordings": "Recordings", "/media/frigate/clips": "Snapshots and previews",
                         "/tmp/cache": "Cache", "/dev/shm": "Shared memory"]
    private var disks: JSON { (socket.stats.isNull ? stats : socket.stats)["service"]["storage"] }
    private var total: Double { use.object.values.reduce(0) { $0 + ($1["usage"].double ?? 0) } }
    private var rate: Double { use.object.values.reduce(0) { $0 + ($1["bandwidth"].double ?? 0) } }
    private var sync: JSON { socket.jobs["media_sync"] }

    var body: some View {
        Page(title: "Storage") {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(disks.object.keys.sorted(), id: \.self) { mount in
                    let d = disks[mount]
                    let used = d["used"].double ?? 0, all = d["total"].double ?? 0
                    StatTile(name: names[mount] ?? mount, value: sizeText(megabytes: used),
                             note: all > 0 ? "of \(sizeText(megabytes: all))" : "", part: all > 0 ? used / all : nil)
                }
            }
            Card(title: "Recordings by camera") {
                if rate > 0 { Note(rateNote) }
                let order = use.object.keys.sorted { (use[$0]["usage"].double ?? 0) > (use[$1]["usage"].double ?? 0) }
                ForEach(order, id: \.self) { cam in
                    let usage = use[cam]["usage"].double ?? 0
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(client.title(cam)).font(.system(size: 14, weight: .semibold))
                            Spacer()
                            Text(sizeText(megabytes: usage)).font(.system(size: 13).monospacedDigit())
                        }
                        Meter(value: total > 0 ? usage / total : 0)
                        if let b = use[cam]["bandwidth"].double, b > 0 {
                            Text("\(sizeText(megabytes: b)) an hour").font(.system(size: 11)).foregroundStyle(Theme.muted)
                        }
                    }
                }
            }
            Card(title: "Clean up lost files") {
                Note("Files can stay on the disk that Frigate no longer knows, for example after a crash. Check first, then delete what was found.")
                if !sync.isNull { Text(syncText).font(.system(size: 13)) }
                HStack(spacing: 8) {
                    SmallButton(title: "Check", symbol: "magnifyingglass") {
                        Task {
                            do { try await client.call("POST", "api/media/sync", ["dry_run": true]); notice = "Checking the files" }
                            catch { notice = error.localizedDescription }
                        }
                    }
                    SmallButton(title: "Delete lost files", symbol: "trash", tint: Theme.danger) {
                        confirm = Confirmation(title: "Delete lost files?",
                                               message: "Files that Frigate no longer knows are deleted from the server. This can't be undone.") {
                            Task {
                                do { try await client.call("POST", "api/media/sync", ["dry_run": false]); notice = "Cleaning up" }
                                catch { notice = error.localizedDescription }
                            }
                        }
                    }
                }
            }
        }
        .confirmation($confirm)
        .notice($notice)
        .task {
            use = (try? await client.json("api/recordings/storage")) ?? .null
            if socket.stats.isNull { stats = (try? await client.json("api/stats")) ?? .null }
        }
    }

    private var rateNote: String {
        var text = "Recording \(sizeText(megabytes: rate)) an hour."
        let d = disks["/media/frigate/recordings"]
        if let used = d["used"].double, let all = d["total"].double, all > used, rate > 0 {
            let days = (all - used) / rate / 24
            text += " The free space lasts about \(days < 2 ? "\(Int((days * 24).rounded())) hours" : "\(Int(days.rounded())) days")."
        }
        return text
    }

    private var syncText: String {
        let status = sync["status"].string ?? ""
        if status == "running" || status == "queued" { return "Checking files…" }
        if let e = sync["error_message"].string, !e.isEmpty { return e }
        let t = sync["results"]["totals"]
        return "\(t["files_checked"].int ?? 0) files checked, \(t["orphans_found"].int ?? 0) lost files found, \(t["orphans_deleted"].int ?? 0) deleted"
    }
}

// MARK: Users

struct UsersView: View {
    @EnvironmentObject var client: FrigateClient
    @State private var users: [JSON] = []
    @State private var adding = false
    @State private var password: String?
    @State private var confirm: Confirmation?
    @State private var notice: String?

    private var roles: [String] {
        var list = client.config["auth"]["roles"].object.keys.sorted()
        for r in ["admin", "viewer"] where !list.contains(r) { list.append(r) }
        return list
    }

    var body: some View {
        Page(title: "Users") {
            Card(title: "Users") {
                ForEach(users, id: \.self) { user in
                    let name = user["username"].string ?? ""
                    let role = user["role"].string ?? "viewer"
                    HStack(spacing: 8) {
                        Image(systemName: "person.circle").foregroundStyle(Theme.accent)
                        Text(name).font(.system(size: 14, weight: .semibold))
                        Spacer()
                        Menu {
                            ForEach(roles, id: \.self) { r in
                                Button(r.pretty) { Task { await setRole(name, r) } }
                            }
                        } label: { PillLabel(title: role.pretty, on: true) }
                        .disabled(name == "admin")
                        Menu {
                            Button("Change password", systemImage: "key") { password = name }
                            if name != "admin" {
                                Button("Delete", systemImage: "trash", role: .destructive) { askDelete(name) }
                            }
                        } label: { Image(systemName: "ellipsis.circle").font(.system(size: 20)) }
                    }
                }
            }
            Card(title: "Roles") {
                Note("Admin can change everything. Viewer can watch all cameras. Other roles see only the cameras listed here. Add them under auth, roles in the configuration.")
                ForEach(roles.filter { $0 != "admin" && $0 != "viewer" }, id: \.self) { r in
                    let cams = client.config["auth"]["roles"][r].strings.map { client.title($0) }.joined(separator: ", ")
                    InfoRow(name: r.pretty, value: cams.isEmpty ? "All cameras" : cams)
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { adding = true } label: { Image(systemName: "person.badge.plus") }.accessibilityLabel("Add user")
            }
        }
        .task { await load() }
        .sheet(isPresented: $adding, onDismiss: { Task { await load() } }) { NewUserSheet(roles: roles) }
        .sheet(item: Binding(get: { password.map { UserName(name: $0) } }, set: { password = $0?.name })) { user in
            PasswordSheet(user: user.name, own: user.name == client.username)
        }
        .confirmation($confirm)
        .notice($notice)
    }

    private struct UserName: Identifiable {
        let name: String
        var id: String { name }
    }

    private func load() async {
        users = ((try? await client.json("api/users")) ?? .null).array
    }

    private func setRole(_ name: String, _ role: String) async {
        do {
            try await client.call("PUT", "api/users/\(name)/role", ["role": role])
            notice = "\(name) is now \(role)"
            await load()
        } catch { notice = error.localizedDescription }
    }

    private func askDelete(_ name: String) {
        confirm = Confirmation(title: "Delete the user \(name)?", message: "They can no longer sign in.") {
            Task {
                do { try await client.call("DELETE", "api/users/\(name)"); await load() }
                catch { notice = error.localizedDescription }
            }
        }
    }
}

struct NewUserSheet: View {
    @EnvironmentObject var client: FrigateClient
    @Environment(\.dismiss) private var dismiss
    let roles: [String]
    @State private var name = ""
    @State private var secret = ""
    @State private var role = "viewer"
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                TextField("User name", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Password (at least 12 characters)", text: $secret)
                Picker("Role", selection: $role) { ForEach(roles, id: \.self) { Text($0.pretty).tag($0) } }
                if let problem { Text(problem).foregroundStyle(Theme.danger) }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle("Add a user")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { Task { await add() } }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || secret.count < 12)
                }
            }
        }
    }

    private func add() async {
        do {
            try await client.call("POST", "api/users", ["username": name.trimmingCharacters(in: .whitespaces), "password": secret, "role": role])
            dismiss()
        } catch { problem = error.localizedDescription }
    }
}

/// Change a password: your own (asks for the current one) or another user's.
struct PasswordSheet: View {
    @EnvironmentObject var client: FrigateClient
    @Environment(\.dismiss) private var dismiss
    let user: String
    let own: Bool
    @State private var old = ""
    @State private var fresh = ""
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                if own { SecureField("Current password", text: $old) }
                SecureField("New password (at least 12 characters)", text: $fresh)
                if let problem { Text(problem).foregroundStyle(Theme.danger) }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle(own ? "Change my password" : "New password for \(user)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }.disabled(fresh.count < 12)
                }
            }
        }
    }

    private func save() async {
        var body: [String: Any] = ["password": fresh]
        if !old.isEmpty { body["old_password"] = old }
        do {
            try await client.call("PUT", "api/users/\(user)/password", body)
            if own {
                client.password = fresh
                Keychain.save(fresh, account: client.activeID)
            }
            dismiss()
        } catch { problem = error.localizedDescription }
    }
}

// MARK: Profiles

struct ProfilesView: View {
    @EnvironmentObject var client: FrigateClient
    @State private var data: JSON = .null
    @State private var notice: String?

    private var list: [(String, String)] {
        data["profiles"].array.map { (p: JSON) -> (String, String) in
            if let name = p.string { return (name, name.pretty) }
            let name = p["name"].string ?? ""
            return (name, p["friendly_name"].string ?? name.pretty)
        }
    }
    private var active: String { data["active_profile"].string ?? "" }

    var body: some View {
        Page(title: "Profiles") {
            Card(title: "Profiles") {
                Note("A profile changes several camera settings at once, for example when you leave home. Create profiles in the configuration or in Frigate's web page.")
                if list.isEmpty {
                    Text("This server has no profiles yet.").font(.system(size: 13))
                } else {
                    ForEach([("", "Normal settings")] + list, id: \.0) { item in
                        HStack {
                            Image(systemName: "square.3.layers.3d").foregroundStyle(Theme.accent)
                            Text(item.1).font(.system(size: 14, weight: .semibold))
                            Spacer()
                            if item.0 == active {
                                Text("In use").font(.system(size: 13)).foregroundStyle(Theme.live)
                            } else {
                                SmallButton(title: "Use") { Task { await use(item.0) } }
                            }
                        }
                    }
                }
            }
        }
        .notice($notice)
        .task { data = (try? await client.json("api/profiles")) ?? .null }
    }

    private func use(_ name: String) async {
        do {
            try await client.call("PUT", "api/camera/*/set/profile", ["value": name.isEmpty ? "none" : name])
            data = (try? await client.json("api/profiles")) ?? data
            await client.reloadConfig()
            notice = name.isEmpty ? "Back to the normal settings" : "Profile switched"
        } catch { notice = error.localizedDescription }
    }
}

// MARK: Configuration

struct ConfigView: View {
    @EnvironmentObject var client: FrigateClient
    @State private var saved = ""
    @State private var text = ""
    @State private var loaded = false
    @State private var busy = false
    @State private var problem: String?
    @State private var notice: String?
    @State private var share: ShareFile?
    @State private var confirm: Confirmation?

    private var dirty: Bool { loaded && text != saved }

    var body: some View {
        VStack(spacing: 8) {
            Note(dirty ? "Not saved yet" : "Frigate checks the file before it is saved, so a mistake can't break the server.")
                .padding(.horizontal, 16)
            if let problem {
                ScrollView {
                    Text(problem).font(.system(size: 12)).foregroundStyle(Theme.danger).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 120)
                .padding(10)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.danger))
                .padding(.horizontal, 16)
            }
            if loaded {
                TextEditor(text: $text)
                    .font(.system(size: 12, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal, 16)
            } else {
                ProgressView().frame(maxHeight: .infinity)
            }
            HStack(spacing: 8) {
                SmallButton(title: "Undo", symbol: "arrow.uturn.backward") { text = saved; problem = nil }.disabled(!dirty)
                SmallButton(title: "Save", symbol: "square.and.arrow.down") { Task { await save("saveonly") } }.disabled(!dirty || busy)
                SmallButton(title: "Save and restart", symbol: "power", tint: Theme.onAccent, fill: Theme.accent) {
                    confirm = Confirmation(title: "Save and restart Frigate?", message: "Recording and detection stop for a moment.",
                                           button: "Save and restart", destructive: false) {
                        Task { await save("restart") }
                    }
                }
                .disabled(!dirty || busy)
            }
            .padding(.bottom, 8)
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Configuration")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { saveCopy() } label: { Image(systemName: "square.and.arrow.up") }.accessibilityLabel("Save a copy")
            }
        }
        .sheet(item: $share) { ShareSheet(url: $0.url) }
        .confirmation($confirm)
        .notice($notice)
        .task {
            guard let raw = try? await client.text("api/config/raw") else { problem = "Could not read the configuration."; return }
            // The server may send the file as a JSON string.
            if raw.hasPrefix("\""), let decoded = JSON.parse(raw)?.string { saved = decoded } else { saved = raw }
            text = saved
            loaded = true
        }
    }

    private func save(_ option: String) async {
        busy = true
        problem = nil
        defer { busy = false }
        do {
            try await client.sendText("POST", "api/config/save", text, query: ["save_option": option])
            saved = text
            notice = option == "restart" ? "Saved. Frigate is restarting." : "Saved. Restart Frigate to use the changes."
        } catch { problem = error.localizedDescription }
    }

    private func saveCopy() {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("frigate-config.yml")
        do {
            try text.write(to: file, atomically: true, encoding: .utf8)
            share = ShareFile(url: file)
        } catch { notice = error.localizedDescription }
    }
}

// MARK: Debug replay

struct ReplayView: View {
    @EnvironmentObject var client: FrigateClient
    @EnvironmentObject var router: Router
    @EnvironmentObject var socket: FrigateSocket
    @State private var state: JSON = .null
    @State private var notice: String?

    private var active: Bool { state["active"].bool ?? false }

    var body: some View {
        Page(title: "Debug replay") {
            if active {
                Card(title: "Replaying") {
                    Text(replayText).font(.system(size: 13))
                    SmallButton(title: "Stop the replay", symbol: "stop.fill", tint: Theme.danger) {
                        Task {
                            do { try await client.call("POST", "api/debug_replay/stop"); await load() }
                            catch { notice = error.localizedDescription }
                        }
                    }
                }
                if state["live_ready"].bool ?? false, let cam = state["replay_camera"].string {
                    DebugPanel(camera: cam)
                } else {
                    ProgressView("Starting…").frame(maxWidth: .infinity)
                }
            } else if !state.isNull {
                Card(title: "Replay a recording through detection") {
                    Note("Frigate plays an old recording as if it were live, so you can see why something was or wasn't detected. Open a camera's History, select a stretch of the timeline and choose Debug replay.")
                    if let e = socket.jobs["debug_replay"]["error_message"].string, !e.isEmpty {
                        Text(e).font(.system(size: 13)).foregroundStyle(Theme.danger)
                    }
                    Menu {
                        ForEach(client.cameras, id: \.self) { cam in
                            Button(client.title(cam)) { router.history(camera: cam) }
                        }
                    } label: { PillLabel(title: "Open a camera's History", on: true) }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .notice($notice)
        .task {
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private var replayText: String {
        let cam = client.title(state["source_camera"].string ?? "")
        let a = state["start_time"].double ?? 0, b = state["end_time"].double ?? 0
        return "\(cam), \(moment(a)) to \(clock(b))"
    }

    private func load() async {
        if let s = try? await client.json("api/debug_replay/status") { state = s }
    }
}
