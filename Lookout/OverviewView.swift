import SwiftUI

/// Health of the server and cameras at a glance, with the latest alerts.
struct OverviewView: View {
    @EnvironmentObject var client: FrigateClient
    @EnvironmentObject var socket: FrigateSocket
    @EnvironmentObject var router: Router
    @State private var polled: JSON = .null
    @State private var recent: [ReviewItem] = []

    private var stats: JSON { socket.stats.isNull ? polled : socket.stats }

    var body: some View {
        Page(title: "Overview") {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                StatTile(name: "Cameras", value: "\(onlineCount) of \(client.cameras.count) online",
                         note: onlineCount == client.cameras.count ? "All cameras send video" : "Check the cameras marked below")
                StatTile(name: "Processor", value: percentText(cpu), note: memory.map { "Memory " + percentText($0) } ?? "",
                         part: cpu.map { $0 / 100 })
                StatTile(name: "Detection", value: inference.map { String(format: "%.1f ms", $0) } ?? "–",
                         note: stats["detection_fps"].double.map { String(format: "per picture, %.1f a second", $0) } ?? "")
                StatTile(name: "Recordings disk", value: diskUsed.map { sizeText(megabytes: $0) } ?? "–",
                         note: diskTotal.map { "of " + sizeText(megabytes: $0) } ?? "",
                         part: diskUsed.flatMap { used in diskTotal.map { used / max($0, 1) } })
            }
            if !recent.isEmpty {
                Card(title: "Latest alerts") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(recent) { item in
                                Button { router.history(camera: item.camera, at: item.start_time - 3) } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Thumbnail(path: item.thumb_path, width: 132, height: 80)
                                        Text("\(item.title) · \(client.title(item.camera))")
                                            .font(.system(size: 12, weight: .semibold)).lineLimit(1)
                                        Text(dayTime(item.start_time)).font(.system(size: 11)).foregroundStyle(Theme.muted)
                                    }
                                    .frame(width: 132, alignment: .leading)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            Card(title: "Cameras") {
                VStack(spacing: 0) {
                    ForEach(client.cameras, id: \.self) { camera in
                        NavigationLink { LiveView(camera: camera) } label: { row(camera) }
                            .buttonStyle(.plain)
                        if camera != client.cameras.last { Divider().overlay(Theme.line) }
                    }
                }
            }
        }
        .task {
            while !Task.isCancelled {
                if socket.stats.isNull, let fresh = try? await client.json("api/stats") { polled = fresh }
                try? await Task.sleep(for: .seconds(5))
            }
        }
        .task(id: socket.reviewTick) {
            if let items: [ReviewItem] = try? await client.decoded("api/review", ["limit": "8", "severity": "alert"]) {
                recent = items
            }
        }
    }

    private func row(_ camera: String) -> some View {
        HStack(spacing: 10) {
            StatusDot(on: isOn(camera), trouble: !healthy(camera))
            VStack(alignment: .leading, spacing: 2) {
                Text(client.title(camera)).font(.system(size: 14, weight: .semibold))
                Text(nowText(camera)).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 4) {
                Text(stats["cameras"][camera]["camera_fps"].double.map { "\(Int($0.rounded())) fps" } ?? "")
                    .font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.muted)
                if let load = load(camera) {
                    HStack(spacing: 6) {
                        Meter(value: load / 100).frame(width: 54)
                        Text(percentText(load)).font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.muted)
                    }
                }
            }
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    // MARK: Figures

    private func isOn(_ camera: String) -> Bool {
        socket.states["\(camera)/enabled"] ?? (client.config["cameras"][camera]["enabled"].bool ?? true)
    }

    private func healthy(_ camera: String) -> Bool {
        let s = stats["cameras"][camera]
        return !isOn(camera) || s.isNull || (s["camera_fps"].double ?? 1) > 0
    }

    private var onlineCount: Int { client.cameras.filter { isOn($0) && healthy($0) }.count }
    private var cpu: Double? { stats["cpu_usages"]["frigate.full_system"]["cpu"].double }
    private var memory: Double? { stats["cpu_usages"]["frigate.full_system"]["mem"].double }
    private var inference: Double? { stats["detectors"].object.values.compactMap { $0["inference_speed"].double }.max() }
    private var disk: JSON { stats["service"]["storage"]["/media/frigate/recordings"] }
    private var diskUsed: Double? { disk["used"].double }
    private var diskTotal: Double? { disk["total"].double }

    private func nowText(_ camera: String) -> String {
        if !isOn(camera) { return "Off" }
        if !healthy(camera) { return "No video" }
        guard let a = socket.activity[camera] else { return "" }
        var counts: [String: Int] = [:]
        a.objects.forEach { counts[$0, default: 0] += 1 }
        let words = counts.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key.pretty.lowercased())" }
        return words.isEmpty ? (a.motion ? "Motion" : "Quiet") : words.joined(separator: ", ")
    }

    /// Processor use of the camera's own processes.
    private func load(_ camera: String) -> Double? {
        let s = stats["cameras"][camera]
        if s.isNull { return nil }
        let direct = ["ffmpeg_cpu", "capture_cpu", "detect_cpu"].compactMap { s[$0].double }
        if !direct.isEmpty { return direct.reduce(0, +) }
        let parts = ["pid", "capture_pid", "ffmpeg_pid"].compactMap { s[$0].int }
            .compactMap { stats["cpu_usages"][String($0)]["cpu"].double }
        return parts.isEmpty ? nil : parts.reduce(0, +)
    }
}
