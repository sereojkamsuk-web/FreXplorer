import WidgetKit
import SwiftUI
import UIKit

// MARK: - The address built into this version

/// The widgets have no settings of their own: on installs signed with a free Apple ID, iOS never asks a widget
/// with settings for its content. When the install can't share the app's sign-in either, the widgets use
/// the address in their Info.plist (FriXplorerServer, and FriXplorerCamera for one camera; empty means all).
enum BuiltIn {
    private static func value(_ key: String) -> String? {
        guard let text = (Bundle.main.object(forInfoDictionaryKey: key) as? String)?.trimmingCharacters(in: .whitespaces),
              !text.isEmpty else { return nil }
        return text
    }

    static var server: String? { value("FriXplorerServer") }
    static var camera: String? { value("FriXplorerCamera") }
}

// MARK: - What the widgets show

struct Shot {
    enum Kind { case alert, quiet, problem, setup }
    var kind: Kind
    var title: String
    var start: Date?
    var text: String
    var image: UIImage?
    /// Where the detected object is in the picture (0…1), so a cropped picture keeps it in view.
    var focus: CGPoint?
    var link: URL?
    /// The wide widget's bottom line, such as "3 alerts today".
    var footer: String? = nil

    static let setup = Shot(kind: .setup, title: "FriXplorer", start: nil,
                            text: "Open FriXplorer once to set up this widget.", image: nil, focus: nil, link: URL(string: "frexplorer://review"))
    static let sample = Shot(kind: .alert, title: "Person · Doorbell", start: Date().addingTimeInterval(-120),
                             text: "A person walks up the path to the front door.", image: nil, focus: nil, link: nil)

    static func problem(_ error: Error) -> Shot {
        Shot(kind: .problem, title: "Can't reach Frigate", start: nil, text: error.localizedDescription,
             image: nil, focus: nil, link: URL(string: "frexplorer://review"))
    }
}

struct AlertEntry: TimelineEntry {
    let date: Date
    let shot: Shot
}

/// One row of the Latest alerts widget.
struct AlertRow: Hashable {
    let title: String
    let start: Date
    let link: URL?
}

/// What the Latest alerts widget shows: the latest alert's picture, then it and the two before it.
struct AlertList {
    var rows: [AlertRow]
    var image: UIImage?
    var focus: CGPoint?
    var footer: String
    var problem: Shot?

    static let sample = AlertList(rows: [AlertRow(title: "Person · Doorbell", start: Date().addingTimeInterval(-120), link: nil),
                                         AlertRow(title: "Car · Front", start: Date().addingTimeInterval(-3000), link: nil)],
                                  image: nil, focus: nil, footer: "2 alerts today", problem: nil)
}

struct AlertsEntry: TimelineEntry {
    let date: Date
    let list: AlertList
}

/// Reads alerts from Frigate and turns them into what the widgets show.
enum Loader {
    /// The settings, a connected client and the camera, or what to show instead.
    private static func start() -> (client: WidgetClient, settings: WidgetSettings, camera: String?)? {
        guard let settings = WidgetSettings.read(server: BuiltIn.server) else { return nil }
        return (WidgetClient(settings), settings, BuiltIn.camera)
    }

    private static func connect(_ client: WidgetClient, _ settings: WidgetSettings) async throws {
        try await client.connect()
        if settings.source != "address" { WidgetStore.reportSeen(settings.source) }
        // With the built-in address, the widget fetches the camera names itself.
        if settings.source == "address", let config = try? await client.json("api/config") as? [String: Any],
           let cameras = config["cameras"] as? [String: Any] {
            WidgetStore.ownCameras = cameras.keys.sorted()
            WidgetStore.ownTitles = cameras.reduce(into: [:]) { titles, item in
                if let name = (item.value as? [String: Any])?["friendly_name"] as? String, !name.isEmpty { titles[item.key] = name }
            }
        }
    }

    /// Alerts of the last 24 hours, newest first.
    private static func alerts(_ client: WidgetClient, camera: String?) async throws -> [[String: Any]] {
        var query = ["limit": "20", "severity": "alert", "after": String(Int(Date().timeIntervalSince1970 - 86400))]
        if let camera { query["cameras"] = camera }
        let items = (try await client.json("api/review", query) as? [[String: Any]]) ?? []
        return items.sorted { ($0["start_time"] as? Double ?? 0) > ($1["start_time"] as? Double ?? 0) }
    }

    /// "Person · Garden" for an alert.
    private static func title(_ item: [String: Any], _ settings: WidgetSettings) -> String {
        let data = item["data"] as? [String: Any] ?? [:]
        let objects = Array(Set((data["objects"] as? [String] ?? []).map(\.prettyName))).sorted()
        return "\(objects.isEmpty ? "Activity" : objects.joined(separator: " and ")) · \(settings.title(of: item["camera"] as? String ?? ""))"
    }

    private static func link(_ item: [String: Any]) -> URL? {
        let camera = item["camera"] as? String ?? ""
        let start = item["start_time"] as? Double ?? Date().timeIntervalSince1970
        return URL(string: "frexplorer://history/\(camera)?at=\(Int(start - 3))")
    }

    /// The alert's Frigate event: its AI description and where the object was in the picture.
    private static func event(_ item: [String: Any], _ client: WidgetClient) async -> [String: Any]? {
        guard let first = ((item["data"] as? [String: Any])?["detections"] as? [String])?.first,
              let event = try? await client.json("api/events/\(first)") as? [String: Any] else { return nil }
        return event["data"] as? [String: Any]
    }

    /// The middle of the object's box, when Frigate gives it in 0…1 values.
    private static func focus(_ info: [String: Any]?) -> CGPoint? {
        guard let box = info?["box"] as? [Double], box.count == 4, box.allSatisfy({ (0...1).contains($0) }) else { return nil }
        return CGPoint(x: box[0] + box[2] / 2, y: box[1] + box[3] / 2)
    }

    /// The alert's snapshot (centred on the object), else its thumbnail, else the camera's latest picture.
    private static func picture(_ item: [String: Any], _ info: [String: Any]?, _ client: WidgetClient) async -> (UIImage?, CGPoint?) {
        let data = item["data"] as? [String: Any] ?? [:]
        if let first = (data["detections"] as? [String])?.first,
           let image = await client.picture("api/events/\(first)/snapshot.jpg", ["height": "540", "bbox": "0"]) {
            return (image, focus(info))
        }
        if let thumb = item["thumb_path"] as? String, !thumb.isEmpty,
           let image = await client.picture(thumb.replacingOccurrences(of: "/media/frigate/", with: "")) {
            return (image, nil)
        }
        let camera = item["camera"] as? String ?? ""
        return (await client.picture("api/\(camera)/latest.jpg", ["h": "540"]), nil)
    }

    // MARK: Latest alert

    static func load() async -> Shot {
        guard let started = start() else { return .setup }
        let (client, settings, camera) = started
        do {
            try await connect(client, settings)
            let items = try await alerts(client, camera: camera)
            if let latest = items.first {
                var shot = await alert(latest, client, settings)
                let today = todayCount(items)
                shot.footer = today == 0 ? nil : today == 1 ? "First alert today" : today >= 20 ? "20+ alerts today" : "\(today) alerts today"
                return shot
            }
            return await quiet(camera ?? settings.cameras.first, client, settings)
        } catch {
            return .problem(error)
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
        let what = objects.isEmpty ? "Activity" : objects.joined(separator: " and ")
        let place = settings.title(of: camera)
        let info = await event(item, client)

        // What happened: Frigate's AI summary or description first, otherwise written from the detection.
        var text = ""
        if let summary = data["metadata"] as? [String: Any] {
            text = ["scene", "shortSummary", "description", "title"].lazy.compactMap { summary[$0] as? String }.first { !$0.isEmpty } ?? ""
        }
        if text.isEmpty, let description = info?["description"] as? String {
            text = description.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if text.isEmpty {
            text = "\(what) seen at the \(place)."
            if !names.isEmpty { text += " Recognised: \(names.joined(separator: ", "))." }
            if !zones.isEmpty { text += " In \(zones.joined(separator: ", "))." }
            if let end {
                let seconds = max(Int(end - start), 1)
                let minutes = seconds / 60
                text += seconds < 90 ? " About \(seconds) second\(seconds == 1 ? "" : "s")."
                                     : " About \(minutes) minute\(minutes == 1 ? "" : "s")."
            } else {
                text += " Still going on."
            }
        }

        let (image, focus) = await picture(item, info, client)
        return Shot(kind: .alert, title: "\(what) · \(place)", start: Date(timeIntervalSince1970: start), text: text,
                    image: image, focus: focus, link: link(item))
    }

    private static func quiet(_ camera: String?, _ client: WidgetClient, _ settings: WidgetSettings) async -> Shot {
        guard let camera else {
            return Shot(kind: .quiet, title: "FriXplorer", start: nil, text: "No alerts today", image: nil, focus: nil,
                        link: URL(string: "frexplorer://review"))
        }
        let image = await client.picture("api/\(camera)/latest.jpg", ["h": "540"])
        return Shot(kind: .quiet, title: settings.title(of: camera), start: nil,
                    text: "Latest picture \(Self.clock(Date()))", image: image, focus: nil, link: URL(string: "frexplorer://live/\(camera)"))
    }

    // MARK: Latest alerts

    static func loadList() async -> AlertList {
        guard let started = start() else {
            return AlertList(rows: [], image: nil, focus: nil, footer: "", problem: .setup)
        }
        let (client, settings, camera) = started
        do {
            try await connect(client, settings)
            let items = try await alerts(client, camera: camera)
            let today = todayCount(items)
            let footer = today == 0 ? "No alerts today" : today >= 20 ? "20+ alerts today" : "\(today) alert\(today == 1 ? "" : "s") today"
            guard let latest = items.first else {
                let shot = await quiet(camera ?? settings.cameras.first, client, settings)
                return AlertList(rows: [], image: shot.image, focus: nil, footer: "No alerts in the last 24 hours", problem: nil)
            }
            let rows = items.prefix(3).map {
                AlertRow(title: title($0, settings),
                         start: Date(timeIntervalSince1970: $0["start_time"] as? Double ?? Date().timeIntervalSince1970), link: link($0))
            }
            let (image, focus) = await picture(latest, await event(latest, client), client)
            return AlertList(rows: Array(rows), image: image, focus: focus, footer: footer, problem: nil)
        } catch {
            return AlertList(rows: [], image: nil, focus: nil, footer: "", problem: .problem(error))
        }
    }

    /// How many of these alerts started today.
    private static func todayCount(_ items: [[String: Any]]) -> Int {
        let midnight = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
        return items.filter { ($0["start_time"] as? Double ?? 0) >= midnight }.count
    }

    static func clock(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }
}

// MARK: - Timelines

/// One look at Frigate, then the "2 min ago" text moves on every five minutes for an hour.
/// The app also asks for a fresh look whenever it hears about a new alert.
private func refresh(after problem: Bool) -> Date {
    Date().addingTimeInterval(problem ? 600 : 3600)
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> AlertEntry { AlertEntry(date: Date(), shot: .sample) }

    func getSnapshot(in context: Context, completion: @escaping (AlertEntry) -> Void) {
        if context.isPreview { completion(AlertEntry(date: Date(), shot: .sample)); return }
        Task { completion(AlertEntry(date: Date(), shot: await Loader.load())) }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<AlertEntry>) -> Void) {
        Task {
            let shot = await Loader.load()
            let now = Date()
            let entries = (0..<12).map { AlertEntry(date: now.addingTimeInterval(Double($0) * 300), shot: shot) }
            completion(Timeline(entries: entries, policy: .after(refresh(after: shot.kind == .problem))))
        }
    }
}

struct ListProvider: TimelineProvider {
    func placeholder(in context: Context) -> AlertsEntry { AlertsEntry(date: Date(), list: .sample) }

    func getSnapshot(in context: Context, completion: @escaping (AlertsEntry) -> Void) {
        if context.isPreview { completion(AlertsEntry(date: Date(), list: .sample)); return }
        Task { completion(AlertsEntry(date: Date(), list: await Loader.loadList())) }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<AlertsEntry>) -> Void) {
        Task {
            let list = await Loader.loadList()
            completion(Timeline(entries: [AlertsEntry(date: Date(), list: list)],
                                policy: .after(refresh(after: list.problem?.kind == .problem))))
        }
    }
}

// MARK: - Look

private let orange = Color(red: 0.984, green: 0.573, blue: 0.235)
private let muted = Color(red: 0.663, green: 0.678, blue: 0.722)
private let line = Color(red: 0.149, green: 0.169, blue: 0.212)
private let widgetBackground = Color(red: 0.086, green: 0.094, blue: 0.122)

/// A small bell before the wide widget's bottom line.
struct BellLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.font(.system(size: 10, weight: .semibold))
            configuration.title
        }
    }
}

/// A picture that fills its space, cropped so the detected object stays in view.
struct FocusedPicture: View {
    let image: UIImage
    let focus: CGPoint?

    var body: some View {
        GeometryReader { geo in
            let size = image.size
            let scale = max(geo.size.width / max(size.width, 1), geo.size.height / max(size.height, 1))
            let width = size.width * scale, height = size.height * scale
            let point = focus ?? CGPoint(x: 0.5, y: 0.5)
            let x = min(max(geo.size.width / 2 - point.x * width, geo.size.width - width), 0)
            let y = min(max(geo.size.height / 2 - point.y * height, geo.size.height - height), 0)
            Image(uiImage: image)
                .resizable()
                .frame(width: width, height: height)
                .offset(x: x, y: y)
        }
        .clipped()
    }
}

/// The picture, or a camera symbol when there is none.
struct AlertPicture: View {
    let image: UIImage?
    let focus: CGPoint?
    var quiet = false
    var problem = false

    var body: some View {
        if let image {
            FocusedPicture(image: image, focus: focus)
                .saturation(quiet ? 0.6 : 1)
                .brightness(quiet ? -0.1 : 0)
        } else {
            ZStack {
                LinearGradient(colors: [Color(red: 0.2, green: 0.22, blue: 0.3), Color(red: 0.09, green: 0.1, blue: 0.13)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: problem ? "wifi.exclamationmark" : "video.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.35))
            }
        }
    }
}

struct LatestAlertView: View {
    @Environment(\.widgetFamily) private var family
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

    private var picture: some View {
        AlertPicture(image: shot.image, focus: shot.focus, quiet: shot.kind == .quiet, problem: shot.kind == .problem)
    }

    var body: some View {
        Group {
            if family == .systemMedium { wide } else { small }
        }
        .widgetURL(shot.link)
        .accessibilityElement(children: .combine)
    }

    /// Picture on top, what happened underneath.
    private var small: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .bottomLeading) {
                    picture.frame(width: w, height: h * 0.5)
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
    }

    /// Picture on the left half, the details on the right.
    private var wide: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                picture.frame(width: geo.size.width * 0.5, height: geo.size.height)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        if shot.kind == .alert { Circle().fill(orange).frame(width: 7, height: 7) }
                        Text(shot.title)
                            .font(.system(size: 14, weight: .heavy))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    Text(timeLine)
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(shot.kind == .alert ? orange : muted)
                        .lineLimit(1)
                    Text(shot.text)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(shot.footer == nil ? 5 : 4)
                        .minimumScaleFactor(0.85)
                        .padding(.top, 2)
                    Spacer(minLength: 0)
                    if let footer = shot.footer {
                        Label(footer, systemImage: "bell.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(muted)
                            .labelStyle(BellLabel())
                            .lineLimit(1)
                    }
                }
                .padding(.leading, 13)
                .padding(.trailing, 14)
                .padding(.top, 14)
                .padding(.bottom, 11)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }
}

struct LatestAlertsView: View {
    let entry: AlertsEntry

    private var list: AlertList { entry.list }

    private func time(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? Loader.clock(date) : "Yest. \(Loader.clock(date))"
    }

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                AlertPicture(image: list.image, focus: list.focus, quiet: list.rows.isEmpty, problem: list.problem?.kind == .problem)
                    .frame(width: geo.size.width * 0.42, height: geo.size.height)
                VStack(alignment: .leading, spacing: 0) {
                    if let problem = list.problem {
                        Text(problem.title).font(.system(size: 13, weight: .heavy)).foregroundStyle(.white)
                        Text(problem.text)
                            .font(.system(size: 11.5, weight: .medium)).foregroundStyle(muted)
                            .lineLimit(4).padding(.top, 4)
                    } else {
                        ForEach(Array(list.rows.enumerated()), id: \.offset) { index, row in
                            Link(destination: row.link ?? URL(string: "frexplorer://review")!) {
                                HStack(spacing: 7) {
                                    Circle().fill(orange).frame(width: 6, height: 6)
                                    Text(row.title)
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.8)
                                    Spacer(minLength: 4)
                                    Text(time(row.start))
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(muted)
                                        .lineLimit(1)
                                }
                                .padding(.vertical, 7)
                            }
                            if index < list.rows.count - 1 { line.frame(height: 1) }
                        }
                        Text(list.footer)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(muted)
                            .padding(.top, 6)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, 12)
                .padding(.trailing, 14)
                .padding(.top, list.problem == nil ? 8 : 14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .widgetURL(list.problem?.link ?? URL(string: "frexplorer://review"))
    }
}

// MARK: - Widgets

struct LatestAlertWidget: Widget {
    var body: some WidgetConfiguration {
        // A new kind in 2.54, so old copies of the widget (with settings) aren't mixed up with this one.
        StaticConfiguration(kind: "LatestAlertBuiltIn", provider: Provider()) { entry in
            LatestAlertView(entry: entry)
                .containerBackground(for: .widget) { widgetBackground }
        }
        .configurationDisplayName("Latest alert")
        .description("The latest alert's picture and what happened. Also works on CarPlay.")
        .supportedFamilies([.systemSmall, .systemMedium])
        .contentMarginsDisabled()
    }
}

struct LatestAlertsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LatestAlertsBuiltIn", provider: ListProvider()) { entry in
            LatestAlertsView(entry: entry)
                .containerBackground(for: .widget) { widgetBackground }
        }
        .configurationDisplayName("Latest alerts")
        .description("The latest alert's picture, then it and the two before it. Tap one to open it.")
        .supportedFamilies([.systemMedium])
        .contentMarginsDisabled()
    }
}

@main
struct FriXplorerWidgets: WidgetBundle {
    var body: some Widget {
        LatestAlertWidget()
        LatestAlertsWidget()
    }
}
