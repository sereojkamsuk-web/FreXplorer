import SwiftUI

/// Everything about one camera that the desktop app shows in its camera menu.
struct CameraSetupView: View {
    @EnvironmentObject var client: FrigateClient
    @EnvironmentObject var router: Router
    let camera: String

    var body: some View {
        Page(title: client.title(camera)) {
            MenuSection(title: "Watch") {
                button("clock.arrow.circlepath", "History", "Recordings on a timeline") { router.history(camera: camera) }
                button("list.bullet.rectangle", "Review", "Alerts and detections") { router.review(camera: camera) }
                button("magnifyingglass", "Objects", "Everything tracked here") { router.objects(camera: camera) }
                link("viewfinder", "Motion search", "Find when something moved in one place") { MotionSearchView(camera: camera) }
            }
            MenuSection(title: "Check") {
                link("ladybug", "Debug view", "Boxes, zones and motion as Frigate sees them") { DebugView(camera: camera) }
                link("waveform.path.ecg", "Streams", "Video in, connections, camera inputs") { StreamsView(camera: camera) }
            }
            if client.isAdmin {
                MenuSection(title: "Set up") {
                    link("switch.2", "Features", "Detection, recording, alerts and more") { FeaturesView(camera: camera) }
                    link("pentagon", "Zones and masks", "Name parts of the picture or ignore them") { ZonesView(camera: camera) }
                    link("slider.horizontal.3", "Motion tuning", "How sensitive motion detection is") { TuningView(camera: camera) }
                    link("bolt", "Triggers", "Name objects that match a description") { TriggersView(camera: camera) }
                }
            }
        }
    }

    private func link<Destination: View>(_ symbol: String, _ title: String, _ detail: String,
                                         @ViewBuilder destination: @escaping () -> Destination) -> some View {
        NavigationLink { destination() } label: { MenuRow(symbol: symbol, title: title, detail: detail) }
            .buttonStyle(.plain)
    }

    private func button(_ symbol: String, _ title: String, _ detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { MenuRow(symbol: symbol, title: title, detail: detail) }
            .buttonStyle(.plain)
    }
}

// MARK: Features

private struct Feature {
    let key: String          // name in the activity snapshot
    let topic: String        // name on the socket
    let title: String
    let note: String
    let path: [String]       // where the configuration keeps it
    var shown: ((JSON) -> Bool)? = nil
}

/// Switches for one camera. They act at once and Frigate remembers them.
struct FeaturesView: View {
    @EnvironmentObject var client: FrigateClient
    @EnvironmentObject var socket: FrigateSocket
    let camera: String

    private var config: JSON { client.config["cameras"][camera] }

    private var features: [Feature] {
        [
            Feature(key: "enabled", topic: "enabled", title: "Camera", note: "Turn off to stop all processing of this camera.", path: ["enabled"]),
            Feature(key: "detect", topic: "detect", title: "Object detection", note: "Find people, cars and other objects.", path: ["detect", "enabled"]),
            Feature(key: "record", topic: "recordings", title: "Recording", note: "Keep video according to the retention settings.",
                    path: ["record", "enabled"], shown: { $0["record"]["enabled_in_config"].bool ?? true }),
            Feature(key: "snapshots", topic: "snapshots", title: "Snapshots", note: "Save a picture of each tracked object.", path: ["snapshots", "enabled"]),
            Feature(key: "motion", topic: "motion", title: "Motion detection", note: "Object detection needs this to be on.", path: ["motion", "enabled"]),
            Feature(key: "audio", topic: "audio", title: "Sound detection", note: "Listen for barking, speech and other sounds.",
                    path: ["audio", "enabled"], shown: { $0["audio"]["enabled_in_config"].bool ?? false }),
            Feature(key: "audio_transcription", topic: "audio_transcription", title: "Live transcription", note: "Turn speech into text.",
                    path: ["audio_transcription", "enabled"], shown: { $0["audio_transcription"]["enabled_in_config"].bool ?? false }),
            Feature(key: "autotracking", topic: "ptz_autotracker", title: "Autotracking", note: "Move the camera to follow objects.",
                    path: ["onvif", "autotracking", "enabled"], shown: { $0["onvif"]["autotracking"]["enabled_in_config"].bool ?? false }),
            Feature(key: "alerts", topic: "review_alerts", title: "Alerts", note: "Create review items for important activity.",
                    path: ["review", "alerts", "enabled"]),
            Feature(key: "detections", topic: "review_detections", title: "Detections", note: "Create review items for other activity.",
                    path: ["review", "detections", "enabled"]),
            Feature(key: "object_descriptions", topic: "object_descriptions", title: "Object descriptions",
                    note: "Let the AI provider describe tracked objects.",
                    path: ["objects", "genai", "enabled"], shown: { $0["objects"]["genai"]["enabled_in_config"].bool ?? false }),
            Feature(key: "review_descriptions", topic: "review_descriptions", title: "Review descriptions",
                    note: "Let the AI provider summarize review items.",
                    path: ["review", "genai", "enabled"], shown: { $0["review"]["genai"]["enabled_in_config"].bool ?? false }),
        ]
    }

    var body: some View {
        Page(title: "Features") {
            if !socket.linked {
                Note("No live connection to the server, so switches can't be changed right now.", color: Theme.danger)
            }
            Card {
                let list = features.filter { $0.shown?(config) ?? true }
                ForEach(list.indices, id: \.self) { i in
                    let f = list[i]
                    Toggle(isOn: binding(f)) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(f.title).font(.system(size: 15, weight: .semibold))
                            Text(f.note).font(.system(size: 12)).foregroundStyle(Theme.muted)
                        }
                    }
                    .tint(Theme.accent)
                    .disabled(!client.isAdmin || !socket.linked)
                    if i < list.count - 1 { Divider().overlay(Theme.line) }
                }
            }
        }
    }

    private func current(_ f: Feature) -> Bool {
        if let live = socket.states["\(camera)/\(f.key)"] { return live }
        var value = config
        for part in f.path { value = value[part] }
        return value.bool ?? false
    }

    private func binding(_ f: Feature) -> Binding<Bool> {
        Binding(get: { current(f) }, set: { on in
            socket.assume("\(camera)/\(f.key)", on)
            socket.publish("\(camera)/\(f.topic)/set", on ? "ON" : "OFF")
        })
    }
}

// MARK: Motion tuning

/// Changes act at once so the picture shows their effect; leaving without saving puts the old values back.
struct TuningView: View {
    @EnvironmentObject var client: FrigateClient
    @EnvironmentObject var socket: FrigateSocket
    let camera: String
    @State private var threshold: Double = 30
    @State private var area: Double = 10
    @State private var contrast = true
    @State private var ready = false
    @State private var notice: String?

    private var saved: JSON { client.config["cameras"][camera]["motion"] }
    private var savedThreshold: Double { saved["threshold"].double ?? 30 }
    private var savedArea: Double { saved["contour_area"].double ?? 10 }
    private var savedContrast: Bool { saved["improve_contrast"].bool ?? true }
    private var dirty: Bool { ready && (threshold != savedThreshold || area != savedArea || contrast != savedContrast) }

    var body: some View {
        Page(title: "Motion tuning") {
            LivePicture(camera: camera, query: ["motion": "1"], interval: 0.3)
                .aspectRatio(client.detectRatio(camera), contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 14))
            Note("Red boxes mark motion. Tune until people and cars show boxes and shadows do not.")
            Card {
                Text("Threshold  \(Int(threshold))").font(.system(size: 14, weight: .semibold))
                Slider(value: $threshold, in: 1...80, step: 1, onEditingChanged: { editing in
                    if !editing { send("motion_threshold", "\(Int(threshold))") }
                })
                Note("Higher ignores smaller changes in brightness.")
                Text("Smallest area  \(Int(area))").font(.system(size: 14, weight: .semibold))
                Slider(value: $area, in: 5...100, step: 1, onEditingChanged: { editing in
                    if !editing { send("motion_contour_area", "\(Int(area))") }
                })
                Note("Higher ignores smaller moving things.")
                Toggle("Improve contrast", isOn: $contrast).tint(Theme.accent)
                    .onChange(of: contrast) { if ready { send("improve_contrast", contrast ? "ON" : "OFF") } }
                HStack(spacing: 8) {
                    SmallButton(title: "Undo", symbol: "arrow.uturn.backward") { restore() }.disabled(!dirty)
                    SmallButton(title: "Save", symbol: "checkmark", tint: Color(hex: 0x14082C), fill: Theme.accent) {
                        Task { await save() }
                    }
                    .disabled(!dirty)
                }
            }
        }
        .notice($notice)
        .onAppear {
            threshold = savedThreshold
            area = savedArea
            contrast = savedContrast
            ready = true
        }
        .onDisappear { if dirty { restore() } }
    }

    private func send(_ topic: String, _ value: String) {
        socket.publish("\(camera)/\(topic)/set", value)
    }

    private func restore() {
        threshold = savedThreshold
        area = savedArea
        contrast = savedContrast
        send("motion_threshold", "\(Int(threshold))")
        send("motion_contour_area", "\(Int(area))")
        send("improve_contrast", contrast ? "ON" : "OFF")
    }

    private func save() async {
        do {
            try await client.setConfig(camera: camera, topic: "motion", [
                "motion": ["threshold": Int(threshold), "contour_area": Int(area), "improve_contrast": contrast]
            ])
            notice = "Motion settings saved"
        } catch { notice = error.localizedDescription }
    }
}

// MARK: Triggers

struct TriggersView: View {
    @EnvironmentObject var client: FrigateClient
    let camera: String
    @State private var status: JSON = .null
    @State private var adding = false
    @State private var confirm: Confirmation?
    @State private var notice: String?

    private var on: Bool { client.feature("semantic_search") }
    private var triggers: JSON { client.config["cameras"][camera]["semantic_search"]["triggers"] }

    var body: some View {
        Page(title: "Triggers") {
            if !on {
                EmptyState(symbol: "bolt", title: "Triggers need semantic search",
                           note: "Turn it on in the configuration with semantic_search: enabled: true, then restart Frigate.")
            } else {
                Note("When something matches the words, Frigate gives the object the name of the trigger, so you can find it under Objects.")
                Card(title: "Triggers") {
                    let names = triggers.object.keys.sorted()
                    if names.isEmpty { Text("No triggers on this camera.").font(.system(size: 13)) }
                    ForEach(names, id: \.self) { name in
                        let t = triggers[name]
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(t["friendly_name"].string ?? name.pretty).font(.system(size: 14, weight: .semibold))
                                Text(line(t, name)).font(.system(size: 12)).foregroundStyle(Theme.muted)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(get: { t["enabled"].bool ?? true },
                                                     set: { v in Task { await put(name, ["enabled": v]) } }))
                                .labelsHidden().tint(Theme.accent)
                            Button { askDelete(name) } label: { Image(systemName: "trash").foregroundStyle(Theme.danger) }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Delete")
                        }
                    }
                }
            }
        }
        .toolbar {
            if on {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { adding = true } label: { Image(systemName: "plus") }.accessibilityLabel("Add trigger")
                }
            }
        }
        .sheet(isPresented: $adding) { NewTriggerSheet(camera: camera, existing: Set(triggers.object.keys)) }
        .confirmation($confirm)
        .notice($notice)
        .task {
            if on && !triggers.object.isEmpty {
                status = ((try? await client.json("api/triggers/status/\(camera)")) ?? .null)["triggers"]
            }
        }
    }

    private func line(_ t: JSON, _ name: String) -> String {
        var text = t["type"].string == "description" ? "“\(t["data"].string ?? "")”" : "Like a picture"
        text += ", \(Int(((t["threshold"].double ?? 0) * 100).rounded()))% sure"
        if let last = status[name]["last_triggered"].double { text += ", last \(dayTime(last))" }
        return text
    }

    private func put(_ name: String, _ value: Any) async {
        do {
            try await client.setConfig(camera: camera, topic: "semantic_search",
                                       ["semantic_search": ["triggers": [name: value]]])
        } catch { notice = error.localizedDescription }
    }

    private func askDelete(_ name: String) {
        confirm = Confirmation(title: "Delete this trigger?", message: "Objects it already named keep their names.") {
            Task {
                do {
                    try await client.call("DELETE", "api/trigger/embedding/\(camera)/\(name)")
                } catch {}
                await put(name, NSNull())
                notice = "Trigger deleted"
            }
        }
    }
}

struct NewTriggerSheet: View {
    @EnvironmentObject var client: FrigateClient
    @Environment(\.dismiss) private var dismiss
    let camera: String
    let existing: Set<String>
    @State private var title = ""
    @State private var words = ""
    @State private var sure = 0.8
    @State private var problem: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") { TextField("Delivery", text: $title) }
                Section("What to look for") { TextField("a person carrying a box", text: $words) }
                Section("At least \(Int((sure * 100).rounded()))% sure") { Slider(value: $sure, in: 0.3...1, step: 0.05) }
                if let problem { Section { Text(problem).foregroundStyle(Theme.danger) } }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle("Add a trigger")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { Task { await add() } }
                        .disabled(busy || title.trimmingCharacters(in: .whitespaces).isEmpty || words.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private func add() async {
        busy = true
        defer { busy = false }
        let name = title.trimmingCharacters(in: .whitespaces)
        let text = words.trimmingCharacters(in: .whitespaces)
        var id = slug(name, fallback: "trigger")
        while existing.contains(id) { id += "_2" }
        let threshold = (sure * 100).rounded() / 100
        do {
            try await client.call("POST", "api/trigger/embedding", ["type": "description", "data": text, "threshold": threshold],
                                  query: ["camera_name": camera, "name": id])
            let trigger: [String: Any] = [
                "friendly_name": name, "enabled": true, "type": "description", "data": text,
                "threshold": threshold, "actions": ["sub_label"],
            ]
            let triggers: [String: Any] = [id: trigger]
            let tree: [String: Any] = ["semantic_search": ["triggers": triggers]]
            try await client.setConfig(camera: camera, topic: "semantic_search", tree)
            dismiss()
        } catch { problem = error.localizedDescription }
    }
}

/// Simple letters only, as Frigate uses names in its message topics.
func slug(_ text: String, fallback: String) -> String {
    let lower = text.lowercased()
    var out = ""
    var gap = false
    for ch in lower {
        if ch.isASCII && (ch.isLetter || ch.isNumber) {
            if gap && !out.isEmpty { out.append("_") }
            out.append(ch)
            gap = false
        } else {
            gap = true
        }
    }
    return out.isEmpty ? fallback : out
}

// MARK: Debug view

/// The camera picture with Frigate's own drawings, and what it tracks right now.
struct DebugPanel: View {
    @EnvironmentObject var client: FrigateClient
    @EnvironmentObject var socket: FrigateSocket
    let camera: String
    @State private var shown: Set<String> = ["bbox", "zones"]

    private let layers: [(String, String)] = [
        ("bbox", "Object boxes"), ("zones", "Zones"), ("motion", "Motion boxes"), ("regions", "Detection regions"),
        ("paths", "Object paths"), ("mask", "Motion masks"), ("timestamp", "Time"),
    ]

    private var query: [String: String] {
        var q: [String: String] = [:]
        for key in shown { q[key] = "1" }
        return q
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            LivePicture(camera: camera, query: query, interval: 0.3)
                .aspectRatio(client.detectRatio(camera), contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 14))
            Card(title: "Show") {
                ForEach(layers, id: \.0) { layer in
                    Toggle(layer.1, isOn: Binding(get: { shown.contains(layer.0) },
                                                  set: { v in if v { shown.insert(layer.0) } else { shown.remove(layer.0) } }))
                        .tint(Theme.accent)
                }
            }
            Card(title: "Tracked now") {
                let now = socket.activity[camera]?.details ?? []
                if now.isEmpty { Text("Nothing").font(.system(size: 13)).foregroundStyle(Theme.muted) }
                ForEach(now.indices, id: \.self) { i in
                    let o = now[i]
                    let name = (o["sub_label"].string ?? o["label"].string ?? "object").pretty
                    let score = Int(((o["score"].double ?? 0) * 100).rounded())
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(name)  \(score)%").font(.system(size: 13, weight: .semibold))
                        Text("Area \(o["area"].int ?? 0) px, ratio \(String(format: "%.2f", o["ratio"].double ?? 0))")
                            .font(.system(size: 12)).foregroundStyle(Theme.muted)
                    }
                }
            }
        }
    }
}

struct DebugView: View {
    let camera: String

    var body: some View {
        Page(title: "Debug view") { DebugPanel(camera: camera) }
    }
}

// MARK: Streams

struct StreamsView: View {
    @EnvironmentObject var client: FrigateClient
    @EnvironmentObject var socket: FrigateSocket
    let camera: String
    @State private var info: [String: JSON] = [:]
    @State private var probe: [JSON]?
    @State private var probing = false
    @State private var notice: String?

    private var s: JSON { socket.stats["cameras"][camera] }

    var body: some View {
        Page(title: "Streams") {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                StatTile(name: "Video", value: s["camera_fps"].double.map { String(format: "%.1f fps", $0) } ?? "–",
                         note: s["expected_fps"].double.map { "of \(Int($0)) expected" } ?? "")
                StatTile(name: "Detection", value: s["detection_fps"].double.map { String(format: "%.1f a second", $0) } ?? "–",
                         note: s["skipped_fps"].double.map { String(format: "%.1f pictures skipped a second", $0) } ?? "")
                StatTile(name: "Connection", value: (s["connection_quality"].string ?? "–").pretty,
                         note: "\(s["reconnects_last_hour"].int ?? 0) reconnects in the last hour")
            }
            ForEach(client.streams[camera] ?? [], id: \.self) { stream in
                Card(title: stream.label) {
                    let data = info[stream.name]
                    if let data {
                        let medias = data["producers"].array.flatMap { $0["medias"].strings }
                        if medias.isEmpty { Note("go2rtc has no source for this stream.") }
                        ForEach(medias, id: \.self) { m in
                            HStack(spacing: 8) {
                                Image(systemName: m.hasPrefix("audio") ? "speaker.wave.2" : "video").foregroundStyle(Theme.accent)
                                Text(mediaText(m)).font(.system(size: 13))
                            }
                        }
                        Text("\(data["consumers"].array.count) viewing now").font(.system(size: 12)).foregroundStyle(Theme.muted)
                    } else {
                        Note("Asking the server…")
                    }
                }
                .task {
                    info[stream.name] = (try? await client.json("api/go2rtc/streams/\(stream.name)")) ?? .object([:])
                }
            }
            if client.isAdmin {
                Card(title: "Camera inputs") {
                    if let probe {
                        ForEach(probe.indices, id: \.self) { i in
                            let r = probe[i]
                            let ok = (r["return_code"].int ?? 1) == 0
                            Text("Input \(i + 1)\(ok ? "" : ": no answer")").font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(ok ? Theme.text : Theme.danger)
                            if ok {
                                ForEach(r["stdout"]["streams"].array, id: \.self) { st in
                                    Text(probeText(st)).font(.system(size: 12)).foregroundStyle(Theme.muted)
                                }
                            }
                        }
                    } else {
                        Note("Ask the camera what video it sends.")
                    }
                    SmallButton(title: probing ? "Checking…" : "Check now", symbol: "waveform.path.ecg") {
                        Task { await runProbe() }
                    }
                    .disabled(probing)
                }
            }
        }
        .notice($notice)
    }

    private func mediaText(_ m: String) -> String {
        let p = m.components(separatedBy: ", ")
        guard let kind = p.first else { return m }
        let rest = p.dropFirst(2).joined(separator: ", ")
        let toCamera = p.count > 1 && p[1] == "sendonly" ? "  (to the camera)" : ""
        return "\(kind.pretty)  \(rest)\(toCamera)"
    }

    private func probeText(_ st: JSON) -> String {
        let codec = st["codec_long_name"].string ?? st["codec_name"].string ?? "?"
        if let w = st["width"].int, let h = st["height"].int {
            let fps = (st["avg_frame_rate"].string ?? "").replacingOccurrences(of: "/1", with: "")
            return "\(codec), \(w)×\(h), \(fps) fps"
        }
        if let rate = st["sample_rate"].string { return "\(codec), \(rate) Hz" }
        return codec
    }

    private func runProbe() async {
        probing = true
        defer { probing = false }
        do { probe = try await client.json("api/ffprobe", ["paths": "camera:\(camera)"]).array }
        catch { notice = error.localizedDescription }
    }
}
