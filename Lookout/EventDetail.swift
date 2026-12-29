import SwiftUI
import AVKit

/// One tracked object: its pictures, video, what happened, and what can be done with it.
struct EventDetail: View {
    @EnvironmentObject var client: FrigateClient
    @EnvironmentObject var router: Router
    @Environment(\.dismiss) private var dismiss
    @State var event: JSON
    let onDeleted: (String) -> Void
    @State private var mode = "snapshot"
    @State private var stepTime: Double?
    @State private var steps: [JSON] = []
    @State private var player = AVPlayer()
    @State private var share: ShareFile?
    @State private var ask: TextRequest?
    @State private var confirm: Confirmation?
    @State private var notice: String?
    @State private var askingPlus = false

    init(event: JSON, onDeleted: @escaping (String) -> Void) {
        _event = State(initialValue: event)
        self.onDeleted = onDeleted
    }

    private var id: String { event["id"].string ?? "" }
    private var camera: String { event["camera"].string ?? "" }
    private var label: String { event["label"].string ?? "" }
    private var info: JSON { event["data"] }
    private var start: Double { event["start_time"].double ?? 0 }
    private var end: Double? { event["end_time"].double }
    private var hasSnapshot: Bool { event["has_snapshot"].bool ?? false }
    private var hasClip: Bool { event["has_clip"].bool ?? false }
    private var genai: Bool { !client.config["genai"].object.isEmpty }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                picture
                modes
                Card(title: "Details") {
                    ForEach(rows, id: \.0) { InfoRow(name: $0.0, value: $0.1) }
                    if let text = info["description"].string, !text.isEmpty {
                        Text(text).font(.system(size: 13))
                    }
                    if let text = info["transcription"].string, !text.isEmpty {
                        Text("“\(text)”").font(.system(size: 13))
                    }
                }
                if !steps.isEmpty {
                    Card(title: "What happened") {
                        ForEach(steps, id: \.self) { step in
                            let time = step["timestamp"].double ?? 0
                            Button {
                                mode = "thumbnail"
                                stepTime = time
                            } label: {
                                HStack {
                                    Circle().fill(stepTime == time ? Theme.accent : Theme.line).frame(width: 8, height: 8)
                                    Text(describe(step)).font(.system(size: 13))
                                    Spacer()
                                    Text(clock(time)).font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.muted)
                                }
                                .foregroundStyle(Theme.text)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if client.isAdmin { actions }
            }
            .padding(.horizontal, 16).padding(.bottom, 24)
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("\(objectName(event)) at \(client.title(camera))")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { Task { await shareCurrent() } } label: { Image(systemName: "square.and.arrow.up") }
                    .accessibilityLabel("Share")
                Button { router.history(camera: camera, at: start - 3) } label: { Image(systemName: "clock.arrow.circlepath") }
                    .accessibilityLabel("Show in history")
            }
        }
        .task {
            mode = hasSnapshot ? "snapshot" : hasClip ? "video" : "thumbnail"
            steps = ((try? await client.json("api/timeline", ["source_id": id])) ?? .null).array
        }
        .onChange(of: mode) { Task { await preparePlayer() } }
        .onDisappear { player.pause() }
        .sheet(item: $share) { ShareSheet(url: $0.url) }
        .textRequest($ask)
        .confirmation($confirm)
        .notice($notice)
        .confirmationDialog("Send to Frigate+", isPresented: $askingPlus, titleVisibility: .visible) {
            Button("Yes, it is a \(label.pretty.lowercased())") { change("POST", "plus", ["include_annotation": 1], "Sent to Frigate+") }
            Button("No, it's wrong") { change("PUT", "false_positive", nil, "Sent as a mistake") }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The snapshot is uploaded to your Frigate+ account to improve your model.")
        }
    }

    // MARK: Picture

    @ViewBuilder private var picture: some View {
        Group {
            if mode == "video" && stepTime == nil {
                VideoPlayer(player: player)
            } else if let stepTime {
                RemoteImage(path: "api/\(camera)/recordings/\(stepTime)/snapshot.jpg", fit: true)
            } else if mode == "snapshot" {
                RemoteImage(path: "api/events/\(id)/snapshot.jpg",
                            query: ["bbox": "1", "timestamp": "0", "quality": "90"], fit: true)
            } else {
                RemoteImage(path: "api/events/\(id)/thumbnail.webp", fit: true)
            }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .background(.black)
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private var modes: some View {
        HStack(spacing: 8) {
            if hasSnapshot { Pill(title: "Snapshot", on: mode == "snapshot" && stepTime == nil) { stepTime = nil; mode = "snapshot" } }
            if hasClip { Pill(title: "Video", on: mode == "video" && stepTime == nil) { stepTime = nil; mode = "video" } }
            Pill(title: "Close-up", on: mode == "thumbnail" && stepTime == nil) { stepTime = nil; mode = "thumbnail" }
        }
    }

    private func preparePlayer() async {
        guard mode == "video" else { player.pause(); return }
        let to = (end ?? Date().timeIntervalSince1970 - 5) + 2
        if let item = try? await client.recordingItem(camera: camera, from: start - 2, to: to) {
            player.replaceCurrentItem(with: item)
            player.play()
        }
    }

    // MARK: Details

    private var rows: [(String, String)] {
        var list: [(String, String)] = [("When", moment(start))]
        list.append(("Duration", end.map { lengthText($0 - start) } ?? "Still there"))
        if let score = info["top_score"].double ?? event["top_score"].double {
            list.append(("Best score", "\(Int((score * 100).rounded()))%"))
        }
        if event["sub_label"].string != nil || !event["sub_label"].array.isEmpty { list.append(("Object", label.pretty)) }
        if let plate = info["recognized_license_plate"].string, !plate.isEmpty { list.append(("Plate", plate)) }
        if let speed = info["average_estimated_speed"].double, speed > 0 {
            let unit = client.config["ui"]["unit_system"].string == "imperial" ? "mph" : "km/h"
            list.append(("Speed", "\(Int(speed.rounded())) \(unit)"))
        }
        let zones = event["zones"].strings
        if !zones.isEmpty { list.append(("Zones", zones.map(zoneTitle).joined(separator: ", "))) }
        let attributes = info["attributes"].array.compactMap { $0["label"].string ?? $0.string }
        if !attributes.isEmpty { list.append(("Details", attributes.map(\.pretty).joined(separator: ", "))) }
        if event["plus_id"].string != nil { list.append(("Frigate+", "Submitted")) }
        return list
    }

    private func zoneTitle(_ zone: String) -> String {
        client.config["cameras"][camera]["zones"][zone]["friendly_name"].string ?? zone.pretty
    }

    private func describe(_ step: JSON) -> String {
        let zones = step["data"]["zones"].strings.map(zoneTitle).joined(separator: ", ")
        switch step["class_type"].string ?? "" {
        case "visible": return "First seen"
        case "gone": return "Left"
        case "entered_zone": return "Entered \(zones)"
        case "stationary": return "Stopped moving"
        case "active": return "Moved again"
        case "attribute": return "Recognized \((step["data"]["attribute"].string ?? "").pretty)"
        case "heard": return "Heard"
        case "external": return "Recorded by hand"
        default: return (step["class_type"].string ?? "").pretty
        }
    }

    // MARK: Actions

    private var actions: some View {
        Card(title: "Actions") {
            let isVehicle = ["car", "truck", "motorcycle", "bus"].contains(label)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                SmallButton(title: "Name", symbol: "tag") {
                    ask = TextRequest(title: "Name this object", message: "Name, such as a person or a car",
                                      value: event["sub_label"].string ?? "") { text in
                        change("POST", "sub_label", ["subLabel": text], "Name saved")
                    }
                }
                if isVehicle {
                    SmallButton(title: "Plate", symbol: "textformat.abc") {
                        ask = TextRequest(title: "License plate", placeholder: "Plate",
                                          value: info["recognized_license_plate"].string ?? "") { text in
                            change("POST", "recognized_license_plate", ["recognizedLicensePlate": text], "Plate saved")
                        }
                    }
                }
                SmallButton(title: "Description", symbol: "text.alignleft") {
                    ask = TextRequest(title: "Description", placeholder: "What is in the picture",
                                      value: info["description"].string ?? "") { text in
                        change("POST", "description", ["description": text], "Description saved")
                    }
                }
                if genai {
                    SmallButton(title: "Describe with AI", symbol: "sparkles") {
                        Task {
                            do {
                                try await client.call("PUT", "api/events/\(id)/description/regenerate", query: ["force": "true"])
                                notice = "A new description is on its way"
                            } catch { notice = error.localizedDescription }
                        }
                    }
                }
                if label == "speech" && client.feature("audio_transcription") {
                    SmallButton(title: "Transcribe", symbol: "waveform") {
                        Task {
                            do {
                                try await client.call("PUT", "api/audio/transcribe", ["event_id": id])
                                notice = "Transcription started"
                            } catch { notice = error.localizedDescription }
                        }
                    }
                }
                if client.feature("semantic_search") {
                    SmallButton(title: "Find similar", symbol: "sparkle.magnifyingglass") {
                        router.objects(similar: id)
                        dismiss()
                    }
                }
                if label == "person" && client.feature("face_recognition") {
                    SmallButton(title: "Learn face", symbol: "person.crop.square") {
                        ask = TextRequest(title: "Whose face is this?", value: event["sub_label"].string ?? "") { name in
                            Task {
                                do {
                                    let path = "api/faces/train/\(name)/classify"
                                    try await client.call("POST", path, ["event_id": id])
                                    notice = "Face saved for \(name)"
                                } catch { notice = error.localizedDescription }
                            }
                        }
                    }
                }
                if event["plus_id"].string == nil && hasSnapshot && (client.config["plus"]["enabled"].bool ?? false) {
                    SmallButton(title: "Send to Frigate+", symbol: "arrow.up.circle") { askingPlus = true }
                }
                SmallButton(title: "Delete", symbol: "trash", tint: Theme.danger) {
                    confirm = Confirmation(title: "Delete this tracked object?",
                                           message: "Its snapshot is deleted. The recording stays until it expires. This can't be undone.") {
                        Task {
                            do {
                                try await client.call("DELETE", "api/events/\(id)")
                                onDeleted(id)
                                dismiss()
                            } catch { notice = error.localizedDescription }
                        }
                    }
                }
            }
        }
    }

    private func change(_ method: String, _ what: String, _ body: [String: Any]?, _ done: String) {
        Task {
            do {
                try await client.call(method, "api/events/\(id)/\(what)", body)
                notice = done
                if let fresh = try? await client.json("api/events/\(id)"), fresh["id"].string == id { event = fresh }
            } catch { notice = error.localizedDescription }
        }
    }

    private func shareCurrent() async {
        let stamp = "\(camera) \(label) \(isoDay(Date(timeIntervalSince1970: start))) \(clock(start).replacingOccurrences(of: ":", with: "-"))"
        notice = "Getting the file…"
        do {
            if mode == "video" && stepTime == nil {
                share = ShareFile(url: try await client.download("api/events/\(id)/clip.mp4", as: stamp + ".mp4"))
            } else if let stepTime {
                share = ShareFile(url: try await client.download("api/\(camera)/recordings/\(stepTime)/snapshot.jpg", as: stamp + ".jpg"))
            } else if mode == "snapshot" {
                share = ShareFile(url: try await client.download("api/events/\(id)/snapshot.jpg", as: stamp + ".jpg"))
            } else {
                share = ShareFile(url: try await client.download("api/events/\(id)/thumbnail.webp", as: stamp + ".webp"))
            }
            notice = nil
        } catch { notice = error.localizedDescription }
    }
}
