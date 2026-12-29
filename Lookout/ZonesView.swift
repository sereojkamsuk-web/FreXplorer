import SwiftUI

/// An outline drawn on top of a camera picture, with corners from 0 to 1.
struct Outline {
    var points: [CGPoint]
    var color: Color
}

/// Reads Frigate's coordinates: "x,y,x,y…" as parts of the picture, or as pixels.
func parseOutline(_ value: JSON, width: Double, height: Double) -> [CGPoint] {
    let text: String
    if let s = value.string { text = s } else { text = value.strings.joined(separator: ",") }
    let numbers = text.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
    let pixels = numbers.contains { $0 > 1 }
    var list: [CGPoint] = []
    var i = 0
    while i + 1 < numbers.count {
        let x = pixels ? numbers[i] / max(width, 1) : numbers[i]
        let y = pixels ? numbers[i + 1] / max(height, 1) : numbers[i + 1]
        list.append(CGPoint(x: x, y: y))
        i += 2
    }
    return list
}

/// Writes an outline the way Frigate stores it.
func outlineText(_ points: [CGPoint]) -> String {
    points.map { String(format: "%.3f,%.3f", $0.x, $0.y) }.joined(separator: ",")
}

/// Tap to add corners, drag corners to move them.
struct PolyEditor: View {
    @EnvironmentObject var client: FrigateClient
    let camera: String
    @Binding var points: [CGPoint]
    var drawing = true
    var ink: Color = Theme.accent
    var others: [Outline] = []

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack {
                LivePicture(camera: camera, interval: 3)
                Canvas { context, canvasSize in
                    for o in others { draw(o.points, o.color, strong: false, in: context, size: canvasSize) }
                    draw(points, ink, strong: true, in: context, size: canvasSize)
                }
                .allowsHitTesting(false)
                if drawing {
                    ForEach(points.indices, id: \.self) { i in
                        Circle()
                            .fill(Color.white)
                            .overlay(Circle().strokeBorder(ink, lineWidth: 3))
                            .frame(width: 22, height: 22)
                            .position(x: points[i].x * size.width, y: points[i].y * size.height)
                            .gesture(DragGesture(coordinateSpace: .named("poly")).onChanged { v in
                                guard points.indices.contains(i) else { return }
                                points[i] = clamp(v.location, size)
                            })
                    }
                }
            }
            .coordinateSpace(name: "poly")
            .contentShape(Rectangle())
            .onTapGesture { location in
                if drawing { points.append(clamp(location, size)) }
            }
        }
        .aspectRatio(client.detectRatio(camera), contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func clamp(_ p: CGPoint, _ size: CGSize) -> CGPoint {
        CGPoint(x: min(max(p.x / max(size.width, 1), 0), 1), y: min(max(p.y / max(size.height, 1), 0), 1))
    }

    private func draw(_ list: [CGPoint], _ color: Color, strong: Bool, in context: GraphicsContext, size: CGSize) {
        guard !list.isEmpty else { return }
        var path = Path()
        for (i, p) in list.enumerated() {
            let at = CGPoint(x: p.x * size.width, y: p.y * size.height)
            if i == 0 { path.move(to: at) } else { path.addLine(to: at) }
        }
        if list.count > 2 { path.closeSubpath() }
        context.fill(path, with: .color(color.opacity(strong ? 0.3 : 0.18)))
        context.stroke(path, with: .color(color), lineWidth: strong ? 3 : 2)
    }
}

// MARK: Zones and masks

private struct MaskShape: Identifiable {
    let type: String
    let id: String
    let name: String
    let enabled: Bool
    let coordinates: JSON
    var key: String { type + "/" + id }
}

private let kinds: [String: (title: String, color: Color, note: String, topic: String)] = [
    "zone": ("Zones", Color(hex: 0x1F6FD1), "Name a part of the picture, such as the driveway.", "zones"),
    "motion_mask": ("Motion masks", Color(hex: 0xEF7A2D), "Ignore movement here, such as trees or a clock.", "motion"),
    "object_mask": ("Object masks", Color(hex: 0xA24BD1), "Never detect objects standing here.", "objects"),
]

struct ZonesView: View {
    @EnvironmentObject var client: FrigateClient
    let camera: String
    @State private var editing: (type: String, id: String, enabled: Bool)?
    @State private var points: [CGPoint] = []
    @State private var name = ""
    @State private var saving = false
    @State private var confirm: Confirmation?
    @State private var notice: String?

    private var config: JSON { client.config["cameras"][camera] }
    private var width: Double { config["detect"]["width"].double ?? 1 }
    private var height: Double { config["detect"]["height"].double ?? 1 }

    private func source(_ type: String) -> JSON {
        switch type {
        case "zone": return config["zones"]
        case "motion_mask": return config["motion"]["mask"]
        default: return config["objects"]["mask"]
        }
    }

    private func entries(_ type: String) -> [MaskShape] {
        source(type).object.keys.sorted().map { id in
            let v = source(type)[id]
            return MaskShape(type: type, id: id, name: v["friendly_name"].string ?? id.pretty,
                         enabled: v["enabled"].bool ?? true, coordinates: v["coordinates"])
        }
    }

    private var all: [MaskShape] { entries("zone") + entries("motion_mask") + entries("object_mask") }

    private var others: [Outline] {
        all.filter { s in s.enabled && !(editing?.type == s.type && editing?.id == s.id) }
            .map { Outline(points: parseOutline($0.coordinates, width: width, height: height), color: kinds[$0.type]?.color ?? Theme.accent) }
    }

    var body: some View {
        Page(title: "Zones and masks") {
            PolyEditor(camera: camera, points: $points, drawing: editing != nil,
                       ink: editing.flatMap { kinds[$0.type]?.color } ?? Theme.accent, others: others)
            if editing != nil {
                Card {
                    TextField("Name", text: $name)
                        .padding(.horizontal, 10).frame(height: 40)
                        .background(Theme.key, in: RoundedRectangle(cornerRadius: 10))
                    Note(points.count < 3 ? "Tap at least three corners on the picture." : "Drag corners to move them.")
                    HStack(spacing: 8) {
                        SmallButton(title: "Undo corner", symbol: "arrow.uturn.backward") { if !points.isEmpty { points.removeLast() } }
                            .disabled(points.isEmpty)
                        SmallButton(title: "Cancel") { editing = nil; points = [] }
                        Spacer(minLength: 0)
                        SmallButton(title: "Save", symbol: "checkmark", tint: Color(hex: 0x14082C), fill: Theme.accent) {
                            Task { await save() }
                        }
                        .disabled(saving || points.count < 3 || name.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            ForEach(["zone", "motion_mask", "object_mask"], id: \.self) { type in
                group(type)
            }
            if !config["motion"]["mask"].isNull && config["motion"]["mask"].object.isEmpty && !(config["motion"]["mask"].string ?? "x").isEmpty {
                Note("Masks without names can be changed under More, Configuration.")
            }
        }
        .confirmation($confirm)
        .notice($notice)
    }

    private func group(_ type: String) -> some View {
        let kind = kinds[type]
        return Card(title: kind?.title ?? type) {
            HStack {
                Note(kind?.note ?? "")
                Button {
                    editing = (type, "", true)
                    points = []
                    name = ""
                } label: { Image(systemName: "plus.circle.fill").font(.system(size: 22)).foregroundStyle(kind?.color ?? Theme.accent) }
                .disabled(editing != nil)
                .accessibilityLabel("New")
            }
            ForEach(entries(type)) { shape in
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 3).fill(kind?.color ?? Theme.accent).frame(width: 10, height: 10)
                    Text(shape.name).font(.system(size: 14))
                    Spacer()
                    Button { start(shape) } label: { Image(systemName: "pencil") }
                        .buttonStyle(.plain).disabled(editing != nil).accessibilityLabel("Change")
                    Button { askDelete(shape) } label: { Image(systemName: "trash").foregroundStyle(Theme.danger) }
                        .buttonStyle(.plain).disabled(editing != nil).accessibilityLabel("Delete")
                    Toggle("", isOn: Binding(get: { shape.enabled }, set: { v in Task { await put(shape.type, shape.id, ["enabled": v]) } }))
                        .labelsHidden().tint(Theme.accent)
                }
            }
        }
    }

    private func start(_ shape: MaskShape) {
        editing = (shape.type, shape.id, shape.enabled)
        points = parseOutline(shape.coordinates, width: width, height: height)
        name = shape.name
    }

    private func tree(_ type: String, _ id: String, _ value: Any) -> [String: Any] {
        let inside: [String: Any] = [id: value]
        switch type {
        case "zone": return ["zones": inside]
        case "motion_mask": return ["motion": ["mask": inside]]
        default: return ["objects": ["mask": inside]]
        }
    }

    private func put(_ type: String, _ id: String, _ value: Any) async {
        saving = true
        defer { saving = false }
        do {
            try await client.setConfig(camera: camera, topic: kinds[type]?.topic ?? "zones", tree(type, id, value))
        } catch { notice = error.localizedDescription }
    }

    private func save() async {
        guard let editing else { return }
        let title = name.trimmingCharacters(in: .whitespaces)
        var id = editing.id
        if id.isEmpty {
            id = slug(title, fallback: "\(editing.type)_\(Int(Date().timeIntervalSince1970))")
            while all.contains(where: { $0.type == editing.type && $0.id == id }) || (editing.type == "zone" && client.cameras.contains(id)) {
                id += "_2"
            }
        }
        let value: [String: Any] = ["friendly_name": title, "enabled": editing.enabled, "coordinates": outlineText(points)]
        await put(editing.type, id, value)
        if notice == nil {
            self.editing = nil
            points = []
            notice = "Saved. It is active now."
        }
    }

    private func askDelete(_ shape: MaskShape) {
        confirm = Confirmation(title: "Delete “\(shape.name)”?",
                               message: "Remove it from other settings that use it as well, such as required zones.") {
            Task {
                await put(shape.type, shape.id, NSNull())
                notice = "Deleted"
            }
        }
    }
}

// MARK: Motion search

/// Finds when something moved inside an outline, by going through the recordings on the server.
struct MotionSearchView: View {
    @EnvironmentObject var client: FrigateClient
    @EnvironmentObject var router: Router
    let camera: String
    @State private var points: [CGPoint] = []
    @State private var from = Date().addingTimeInterval(-3600)
    @State private var to = Date()
    @State private var area: Double = 2
    @State private var threshold: Double = 30
    @State private var job = ""
    @State private var result: JSON = .null
    @State private var notice: String?

    var body: some View {
        Page(title: "Motion search") {
            PolyEditor(camera: camera, points: $points, drawing: job.isEmpty)
            HStack {
                Note(points.count < 3 ? "Tap around the place where something moved." : "Drag corners to move them.")
                SmallButton(title: "Clear") { points = [] }.disabled(points.isEmpty || !job.isEmpty)
            }
            Card(title: "Find movement") {
                DatePicker("From", selection: $from, in: ...Date())
                DatePicker("To", selection: $to, in: ...Date())
                Text("Changed part: \(Int(area))% or more").font(.system(size: 13, weight: .semibold))
                Slider(value: $area, in: 1...100, step: 1)
                Text("Ignore changes below \(Int(threshold))").font(.system(size: 13, weight: .semibold))
                Slider(value: $threshold, in: 5...120, step: 1)
                if job.isEmpty {
                    WideButton(title: "Search", symbol: "viewfinder", fill: Theme.accent, text: Color(hex: 0x14082C)) {
                        Task { await start() }
                    }
                    .disabled(points.count < 3)
                } else {
                    Meter(value: max(result["progress"].double ?? 0.02, 0.02))
                    WideButton(title: "Stop", symbol: "stop.fill") { Task { await cancel() } }
                }
            }
            let found = result["results"].array
            if !result["results"].isNull {
                Card(title: "\(found.count) found") {
                    if job.isEmpty && found.isEmpty {
                        Note("Nothing moved there. Try a larger outline or a lower limit.")
                    }
                    ForEach(found, id: \.self) { hit in
                        let t = hit["timestamp"].double ?? 0
                        Button { router.history(camera: camera, at: t - 3) } label: {
                            HStack(spacing: 10) {
                                RemoteImage(path: "api/\(camera)/recordings/\(t)/snapshot.jpg", query: ["height": "120"])
                                    .frame(width: 104, height: 58)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(moment(t)).font(.system(size: 13, weight: .semibold))
                                    Text("\(Int((hit["change_percentage"].double ?? 0).rounded()))% changed")
                                        .font(.system(size: 12)).foregroundStyle(Theme.muted)
                                }
                                Spacer()
                            }
                            .foregroundStyle(Theme.text)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .notice($notice)
        .onDisappear { if !job.isEmpty { Task { await cancel() } } }
        .task(id: job) {
            guard !job.isEmpty else { return }
            while !Task.isCancelled && !job.isEmpty {
                try? await Task.sleep(for: .seconds(1))
                do {
                    let r = try await client.json("api/\(camera)/search/motion/\(job)")
                    result = r
                    let status = r["status"].string ?? ""
                    if status != "queued" && status != "running" {
                        if let e = r["error_message"].string, !e.isEmpty { notice = e }
                        job = ""
                    }
                } catch {
                    notice = error.localizedDescription
                    job = ""
                }
            }
        }
    }

    private func start() async {
        let a = from.timeIntervalSince1970, b = to.timeIntervalSince1970
        guard b > a else { notice = "The end has to be after the start."; return }
        result = .null
        let polygon: [[Double]] = points.map { [Double($0.x), Double($0.y)] }
        let body: [String: Any] = ["start_time": a, "end_time": b, "polygon_points": polygon,
                                   "threshold": Int(threshold), "min_area": area, "max_results": 100]
        do {
            let reply = try await client.call("POST", "api/\(camera)/search/motion", body)
            job = reply["job_id"].string ?? ""
            if job.isEmpty { notice = "The server did not start a search." }
        } catch { notice = error.localizedDescription }
    }

    private func cancel() async {
        let id = job
        job = ""
        guard !id.isEmpty else { return }
        _ = try? await client.call("POST", "api/\(camera)/search/motion/\(id)/cancel")
    }
}
