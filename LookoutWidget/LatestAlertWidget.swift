import WidgetKit
import SwiftUI
import UIKit

// MARK: - The address built into this version

/// The widget has no settings of its own: on installs signed with a free Apple ID, iOS never asks a widget
/// with settings for its content. When the install can't share the app's sign-in either, the widget uses
/// the address in its Info.plist (FriXplorerServer, and FriXplorerCamera for one camera; empty means all).
enum BuiltIn {
    private static func value(_ key: String) -> String? {
        guard let text = (Bundle.main.object(forInfoDictionaryKey: key) as? String)?.trimmingCharacters(in: .whitespaces),
              !text.isEmpty else { return nil }
        return text
    }

    static var server: String? { value("FriXplorerServer") }
    static var camera: String? { value("FriXplorerCamera") }
}

// MARK: - What the widget shows

struct Shot {
    enum Kind { case alert, quiet, problem, setup }
    var kind: Kind
    var title: String
    var start: Date?
    var text: String
    var image: UIImage?
    var link: URL?

    static let setup = Shot(kind: .setup, title: "FriXplorer", start: nil,
                            text: "Open FriXplorer once to set up this widget.", image: nil, link: URL(string: "frexplorer://review"))
    static let sample = Shot(kind: .alert, title: "Person · Doorbell", start: Date().addingTimeInterval(-120),
                             text: "A person walks up the path to the front door.", image: nil, link: nil)
}

struct AlertEntry: TimelineEntry {
    let date: Date
    let shot: Shot
}

/// Reads the latest alert from Frigate and turns it into what the widget shows.
enum Loader {
    static func load() async -> Shot {
        guard let settings = WidgetSettings.read(server: BuiltIn.server) else { return .setup }
        let client = WidgetClient(settings)
        let camera = BuiltIn.camera
        do {
            try await client.connect()
            if settings.source != "address" { WidgetStore.reportSeen(settings.source) }
            // With its own address, the widget lists the cameras itself for its settings.
            if settings.source == "address", let config = try? await client.json("api/config") as? [String: Any],
               let cameras = config["cameras"] as? [String: Any] {
                WidgetStore.ownCameras = cameras.keys.sorted()
                WidgetStore.ownTitles = cameras.reduce(into: [:]) { titles, item in
                    if let name = (item.value as? [String: Any])?["friendly_name"] as? String, !name.isEmpty { titles[item.key] = name }
                }
            }
            var query = ["limit": "20", "severity": "alert", "after": String(Int(Date().timeIntervalSince1970 - 86400))]
            if let camera { query["cameras"] = camera }
            let items = (try await client.json("api/review", query) as? [[String: Any]]) ?? []
            let latest = items.max { ($0["start_time"] as? Double ?? 0) < ($1["start_time"] as? Double ?? 0) }
            if let latest { return await alert(latest, client, settings) }
            return await quiet(camera ?? settings.cameras.first, client, settings)
        } catch {
            return Shot(kind: .problem, title: "Can't reach Frigate", start: nil,
                        text: error.localizedDescription, image: nil, link: URL(string: "frexplorer://review"))
        }
    }

    private static func alert(_ item: [String: Any], _ client: WidgetClient, _ settings: WidgetSettings) async -> Shot {
        let camera = item["camera"] as? String ?? ""
        let start = item["start_time"] as? Double ?? Date().timeIntervalSince1970
        let end = item["end_time"] as? Double
        let data = item["data"] as? [String: Any] ?? [:]
        let objects = Array(Set((data["objects"] as? [String] ?? []).map(\.prettyName))).sorted()
        let names = (data["sub_labels"] as? [String] ?? []).filter { !$0.isEmpty }
        let zones = (data["zones"] as? [String] ?? []).map(\.prettyName)
        let detections = data["detections"] as? [String] ?? []
        let what = objects.isEmpty ? "Activity" : objects.joined(separator: " and ")
        let place = settings.title(of: camera)

        // What happened: Frigate's AI summary or description first, otherwise written from the detection.
        var text = ""
        if let summary = data["metadata"] as? [String: Any] {
            text = ["scene", "shortSummary", "description", "title"].lazy.compactMap { summary[$0] as? String }.first { !$0.isEmpty } ?? ""
        }
        if text.isEmpty, let first = detections.first,
           let event = try? await client.json("api/events/\(first)") as? [String: Any],
           let info = event["data"] as? [String: Any], let description = info["description"] as? String {
            text = description.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if text.isEmpty {
            text = "\(what) seen at the \(place)."
            if !names.isEmpty { text += " Recognised: \(names.joined(separator: ", "))." }
            if !zones.isEmpty { text += " In \(zones.joined(separator: ", "))." }
            if let end {
                let seconds = Int(end - start)
                text += seconds < 90 ? " About \(max(seconds, 1)) seconds." : " About \(seconds / 60) minutes."
            } else {
                text += " Still going on."
            }
        }

        var image: UIImage?
        if let first = detections.first {
            image = await client.picture("api/events/\(first)/snapshot.jpg", ["height": "360", "bbox": "0"])
        }
        if image == nil, let thumb = item["thumb_path"] as? String, !thumb.isEmpty {
            image = await client.picture(thumb.replacingOccurrences(of: "/media/frigate/", with: ""))
        }
        if image == nil { image = await client.picture("api/\(camera)/latest.jpg", ["h": "360"]) }

        return Shot(kind: .alert, title: "\(what) · \(place)", start: Date(timeIntervalSince1970: start), text: text, image: image,
                    link: URL(string: "frexplorer://history/\(camera)?at=\(Int(start - 3))"))
    }

    private static func quiet(_ camera: String?, _ client: WidgetClient, _ settings: WidgetSettings) async -> Shot {
        guard let camera else {
            return Shot(kind: .quiet, title: "FriXplorer", start: nil, text: "No alerts today", image: nil, link: URL(string: "frexplorer://review"))
        }
        let image = await client.picture("api/\(camera)/latest.jpg", ["h": "360"])
        return Shot(kind: .quiet, title: settings.title(of: camera), start: nil,
                    text: "Latest picture \(Self.clock(Date()))", image: image, link: URL(string: "frexplorer://live/\(camera)"))
    }

    static func clock(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> AlertEntry {
        WidgetLog.note("outline")
        return AlertEntry(date: Date(), shot: .sample)
    }

    func getSnapshot(in context: Context, completion: @escaping (AlertEntry) -> Void) {
        if context.isPreview {
            WidgetLog.note("preview")
            completion(AlertEntry(date: Date(), shot: .sample))
            return
        }
        Task { completion(AlertEntry(date: Date(), shot: await Self.loadAndLog())) }
    }

    /// Loads, and keeps a note of what happened for the test widget.
    private static func loadAndLog() async -> Shot {
        WidgetLog.note("content")
        let shot = await Loader.load()
        WidgetLog.note("result", shot.summary)
        WidgetCenter.shared.reloadTimelines(ofKind: "WidgetTest")
        return shot
    }

    /// One look at Frigate, then the "2 min ago" text moves on every five minutes for an hour.
    /// The app also asks for a fresh look whenever it hears about a new alert.
    func getTimeline(in context: Context, completion: @escaping (Timeline<AlertEntry>) -> Void) {
        Task {
            let shot = await Self.loadAndLog()
            let now = Date()
            let entries = (0..<12).map { AlertEntry(date: now.addingTimeInterval(Double($0) * 300), shot: shot) }
            let next = shot.kind == .problem ? now.addingTimeInterval(600) : now.addingTimeInterval(3600)
            completion(Timeline(entries: entries, policy: .after(next)))
        }
    }
}

// MARK: - Look

private let orange = Color(red: 0.984, green: 0.573, blue: 0.235)
private let muted = Color(red: 0.663, green: 0.678, blue: 0.722)

struct LatestAlertView: View {
    let entry: AlertEntry

    private var shot: Shot { entry.shot }

    /// "11:07 · 2 min ago", "No alerts today" and so on.
    private var timeLine: String {
        switch shot.kind {
        case .alert:
            guard let start = shot.start else { return "" }
            let minutes = max(0, Int(entry.date.timeIntervalSince(start) / 60))
            let ago = minutes < 1 ? "just now" : minutes < 60 ? "\(minutes) min ago" : "\(minutes / 60) h ago"
            return "\(Loader.clock(start)) · \(ago)"
        case .quiet: return "No alerts today"
        case .problem: return "Tried at \(Loader.clock(entry.date))"
        case .setup: return "Not set up yet"
        }
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .bottomLeading) {
                    picture
                        .frame(width: w, height: h * 0.5)
                        .clipped()
                    LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .center, endPoint: .bottom)
                    HStack(spacing: 5) {
                        if shot.kind == .alert { Circle().fill(orange).frame(width: 6, height: 6) }
                        Text(shot.title)
                            .font(.system(size: h * 0.08, weight: .heavy))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .shadow(color: .black.opacity(0.8), radius: 2, y: 1)
                    }
                    .padding(.horizontal, w * 0.07)
                    .padding(.bottom, h * 0.035)
                }
                .frame(width: w, height: h * 0.5)

                VStack(alignment: .leading, spacing: h * 0.015) {
                    Text(timeLine)
                        .font(.system(size: h * 0.062, weight: .bold))
                        .foregroundStyle(shot.kind == .alert ? orange : muted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(shot.text)
                        .font(.system(size: h * 0.066, weight: .medium))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(4)
                        .minimumScaleFactor(0.85)
                }
                .padding(.horizontal, w * 0.07)
                .padding(.top, h * 0.035)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .widgetURL(shot.link)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var picture: some View {
        if let image = shot.image {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .saturation(shot.kind == .quiet ? 0.6 : 1)
                .brightness(shot.kind == .quiet ? -0.1 : 0)
        } else {
            ZStack {
                LinearGradient(colors: [Color(red: 0.2, green: 0.22, blue: 0.3), Color(red: 0.09, green: 0.1, blue: 0.13)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: shot.kind == .problem ? "wifi.exclamationmark" : "video.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.35))
            }
        }
    }
}

struct LatestAlertWidget: Widget {
    var body: some WidgetConfiguration {
        // A new kind, so old copies of the widget (with settings) aren't mixed up with this one.
        StaticConfiguration(kind: "LatestAlertBuiltIn", provider: Provider()) { entry in
            LatestAlertView(entry: entry)
                .containerBackground(for: .widget) { Color(red: 0.086, green: 0.094, blue: 0.122) }
        }
        .configurationDisplayName("Latest alert")
        .description("The latest alert's picture and what happened. Also works on CarPlay.")
        .supportedFamilies([.systemSmall])
        .contentMarginsDisabled()
    }
}

@main
struct FriXplorerWidgets: WidgetBundle {
    var body: some Widget {
        LatestAlertWidget()
        TestWidget()
    }
}
