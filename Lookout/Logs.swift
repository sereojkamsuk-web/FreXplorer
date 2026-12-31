import SwiftUI

// The Logs page, and the Frigate log card on the Status page (2.59).

/// One line of a Frigate, go2rtc or web server log, read into its parts.
struct LogEntry: Identifiable, Hashable {
    enum Level { case info, warning, error }

    let id: Int
    /// "2026-12-31", or empty when the line has no date.
    let day: String
    /// "21:15:44", or empty.
    let time: String
    /// Where it came from, such as frigate.api.auth or [rtsp].
    let source: String
    let level: Level
    var message: String
    var raw: String

    var isToday: Bool { day == LogParser.today }
    var firstLine: String { message.components(separatedBy: "\n").first ?? message }
}

enum LogParser {
    // 2026-12-31 21:15:44.123456789  [2026-12-31 21:15:44] frigate.api.auth   INFO    : message
    private static let frigate = try! NSRegularExpression(
        pattern: #"^(\d{4}-\d{2}-\d{2})[ T](\d{2}:\d{2}:\d{2})\S*\s+(?:\[[^\]]*\]\s+)?(\S+)\s+(DEBUG|INFO|WARNING|ERROR|CRITICAL)\s*:\s?(.*)$"#)
    // 2026-12-31 21:15:44.123 INF [rtsp] message
    private static let go2rtc = try! NSRegularExpression(
        pattern: #"^(\d{4}-\d{2}-\d{2})[ T](\d{2}:\d{2}:\d{2})\S*\s+(TRC|DBG|INF|WRN|ERR|FTL|PNC)\s+(?:\[([^\]]+)\]\s*)?(.*)$"#)
    // Any other line that starts with a date and time.
    private static let stamped = try! NSRegularExpression(pattern: #"^(\d{4}-\d{2}-\d{2})[ T](\d{2}:\d{2}:\d{2})\S*\s+(.*)$"#)

    static var today: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }

    private static func groups(_ regex: NSRegularExpression, _ line: String) -> [String]? {
        let text = line as NSString
        guard let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: text.length)) else { return nil }
        return (1..<match.numberOfRanges).map { i in
            let range = match.range(at: i)
            return range.location == NSNotFound ? "" : text.substring(with: range)
        }
    }

    private static func level(_ word: String) -> LogEntry.Level {
        switch word.uppercased() {
        case "WARNING", "WRN": return .warning
        case "ERROR", "CRITICAL", "ERR", "FTL", "PNC": return .error
        default: return .info
        }
    }

    /// A level from the words in a line that has none of its own.
    private static func guessLevel(_ text: String) -> LogEntry.Level {
        let lower = text.lowercased()
        if lower.contains("[error]") || lower.contains(" error") || lower.contains("[crit]") || lower.contains("[emerg]") { return .error }
        if lower.contains("[warn]") || lower.contains(" warning") { return .warning }
        return .info
    }

    static func parse(_ lines: [String], service: String) -> [LogEntry] {
        var entries: [LogEntry] = []
        for line in lines {
            let clean = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { continue }
            let id = entries.count
            if let g = groups(frigate, clean) {
                entries.append(LogEntry(id: id, day: g[0], time: g[1], source: g[2], level: level(g[3]), message: g[4], raw: clean))
            } else if let g = groups(go2rtc, clean) {
                let source = g[3].isEmpty ? "go2rtc" : g[3]
                entries.append(LogEntry(id: id, day: g[0], time: g[1], source: source, level: level(g[2]), message: g[4], raw: clean))
            } else if let g = groups(stamped, clean) {
                entries.append(LogEntry(id: id, day: g[0], time: g[1], source: service == "nginx" ? "web server" : service,
                                        level: guessLevel(g[2]), message: g[2], raw: clean))
            } else if !entries.isEmpty {
                // A line without its own time, such as part of a traceback, belongs to the line before.
                entries[entries.count - 1].message += "\n" + clean
                entries[entries.count - 1].raw += "\n" + clean
            } else {
                entries.append(LogEntry(id: id, day: "", time: "", source: service, level: guessLevel(clean), message: clean, raw: clean))
            }
        }
        return entries
    }

    /// "Today", "Yesterday" or "Mon 29 Dec".
    static func dayTitle(_ day: String) -> String {
        let reader = DateFormatter()
        reader.locale = Locale(identifier: "en_US_POSIX")
        reader.dateFormat = "yyyy-MM-dd"
        guard let date = reader.date(from: day) else { return "Earlier" }
        if Calendar.current.isDateInToday(date) { return "Today" }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        let writer = DateFormatter()
        writer.dateFormat = "EEE d MMM"
        return writer.string(from: date)
    }
}

/// A ring for an ordinary line, a yellow triangle for a warning, a red dot for an error.
struct LevelIcon: View {
    let level: LogEntry.Level
    var size: CGFloat = 15

    var body: some View {
        switch level {
        case .error:
            Image(systemName: "exclamationmark.circle.fill").font(.system(size: size)).foregroundStyle(Theme.danger)
        case .warning:
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: size * 0.92)).foregroundStyle(Theme.warning)
        case .info:
            Circle().strokeBorder(Theme.muted.opacity(0.75), lineWidth: 2).frame(width: size * 0.62, height: size * 0.62)
        }
    }
}

/// A small count such as "1 error".
struct CountPill: View {
    let text: String
    let colour: Color

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(colour)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(colour.opacity(0.16), in: Capsule())
    }
}

// MARK: The Frigate log card on the Status page

struct LogPreview: View {
    @EnvironmentObject var client: FrigateClient
    @State private var entries: [LogEntry] = []
    @State private var loaded = false

    private var today: [LogEntry] { entries.filter(\.isToday) }

    var body: some View {
        let errors = today.filter { $0.level == .error }.count
        let warnings = today.filter { $0.level == .warning }.count
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("Frigate log").font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.text)
                Spacer(minLength: 4)
                if errors > 0 { CountPill(text: "\(errors) error\(errors == 1 ? "" : "s")", colour: Theme.danger) }
                if warnings > 0 { CountPill(text: "\(warnings) warning\(warnings == 1 ? "" : "s")", colour: Theme.warning) }
            }
            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 4)

            VStack(spacing: 0) {
                ForEach(Array(entries.suffix(6).enumerated()), id: \.element.id) { index, entry in
                    if index > 0 { Theme.line.frame(height: 1) }
                    HStack(spacing: 9) {
                        LevelIcon(level: entry.level, size: 14).frame(width: 16)
                        Text(entry.firstLine)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(String(entry.time.prefix(5)))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Theme.muted)
                    }
                    .padding(.vertical, 6)
                }
                if entries.isEmpty {
                    Text(loaded ? "No log lines yet" : "Reading the log…")
                        .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                }
            }
            .padding(.horizontal, 14).padding(.bottom, 4)

            Theme.line.frame(height: 1)
            NavigationLink { LogsView() } label: {
                HStack(spacing: 5) {
                    Text("Open live logs")
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.accent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18))
        .task(id: client.activeID) {
            while !Task.isCancelled {
                if let reply = try? await client.json("api/logs/frigate", ["start": "-300"]) {
                    entries = LogParser.parse(reply["lines"].strings, service: "frigate")
                }
                loaded = true
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }
}

// MARK: The Logs page

struct LogsView: View {
    @EnvironmentObject var client: FrigateClient
    @State private var service = "frigate"
    @State private var entries: [LogEntry] = []
    /// Today's warnings and errors in each log, for the counts on the buttons.
    @State private var problems: [String: Int] = [:]
    @State private var level: LogEntry.Level?
    @State private var word = ""
    @State private var live = true
    @State private var share: ShareFile?
    @State private var notice: String?

    private let services = [("frigate", "Frigate"), ("go2rtc", "go2rtc"), ("nginx", "Web server")]

    private var shown: [LogEntry] {
        let w = word.trimmingCharacters(in: .whitespaces)
        return entries.filter { (level == nil || $0.level == level) && (w.isEmpty || $0.raw.localizedCaseInsensitiveContains(w)) }
    }

    /// The shown lines by day, in the order the days first appear.
    private var days: [(day: String, entries: [LogEntry])] {
        var order: [String] = []
        var groups: [String: [LogEntry]] = [:]
        for entry in shown {
            if groups[entry.day] == nil { order.append(entry.day) }
            groups[entry.day, default: []].append(entry)
        }
        return order.map { ($0, groups[$0] ?? []) }
    }

    private func count(_ level: LogEntry.Level) -> Int { entries.filter { $0.level == level }.count }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(services, id: \.0) { id, title in serviceButton(id, title) }
                }
                .padding(.horizontal, 16)
            }
            .padding(.top, 6)
            HStack(spacing: 4) {
                levelButton(nil, "All", entries.count)
                levelButton(.warning, "Warnings", count(.warning))
                levelButton(.error, "Errors", count(.error))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            Theme.line.frame(height: 1)

            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(days, id: \.day) { group in
                            Text(LogParser.dayTitle(group.day).uppercased())
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(Theme.muted)
                                .padding(.horizontal, 10).padding(.vertical, 3)
                                .background(Theme.text.opacity(0.06), in: Capsule())
                                .frame(maxWidth: .infinity)
                                .padding(.top, 8).padding(.bottom, 2)
                            ForEach(group.entries) { row($0) }
                        }
                        if shown.isEmpty {
                            Text(entries.isEmpty ? "Reading the log…" : "Nothing matches")
                                .font(.system(size: 13)).foregroundStyle(Theme.muted)
                                .frame(maxWidth: .infinity).padding(.top, 40)
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(.horizontal, 6).padding(.bottom, 12)
                }
                .onChange(of: entries) { if live { reader.scrollTo("end", anchor: .bottom) } }
            }
        }
        .background(Theme.background.ignoresSafeArea())
        .searchable(text: $word, prompt: "Search the log")
        .navigationTitle("Logs")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 1) {
                    Text("Logs").font(.system(size: 17, weight: .bold)).foregroundStyle(Theme.text)
                    HStack(spacing: 5) {
                        Circle().fill(live ? Theme.online : Theme.muted).frame(width: 6, height: 6)
                        Text(live ? "Live" : "Paused")
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(live ? Theme.online : Theme.muted)
                }
                .accessibilityElement(children: .combine)
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { live.toggle() } label: { Image(systemName: live ? "pause.fill" : "play.fill") }
                    .accessibilityLabel(live ? "Pause" : "Follow new lines")
                Button { saveFile() } label: { Image(systemName: "square.and.arrow.up") }
                    .accessibilityLabel("Share")
            }
        }
        .sheet(item: $share) { ShareSheet(url: $0.url) }
        .notice($notice)
        .task(id: service) {
            entries = []
            while !Task.isCancelled {
                if live, let reply = try? await client.json("api/logs/\(service)", ["start": "-1000"]) {
                    let read = LogParser.parse(reply["lines"].strings, service: service)
                    entries = read
                    problems[service] = read.filter { $0.isToday && $0.level != .info }.count
                }
                try? await Task.sleep(for: .seconds(5))
            }
        }
        .task {
            // The other logs, now and then, for the counts on their buttons.
            while !Task.isCancelled {
                for (id, _) in services where id != service {
                    if let reply = try? await client.json("api/logs/\(id)", ["start": "-300"]) {
                        problems[id] = LogParser.parse(reply["lines"].strings, service: id).filter { $0.isToday && $0.level != .info }.count
                    }
                }
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private func serviceButton(_ id: String, _ title: String) -> some View {
        let on = id == service
        return Button { service = id } label: {
            HStack(spacing: 6) {
                Text(title)
                if let problems = problems[id], problems > 0 {
                    Text("\(problems)")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(Theme.onDanger)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Theme.danger, in: Capsule())
                }
            }
            .font(.system(size: 13.5, weight: .semibold))
            .foregroundStyle(on ? Theme.text : Theme.muted)
            .padding(.horizontal, 13).frame(height: 32)
            .background(on ? Theme.accent.opacity(0.18) : Theme.text.opacity(0.05), in: Capsule())
            .overlay(Capsule().strokeBorder(on ? Theme.accent.opacity(0.55) : Theme.text.opacity(0.1)))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func levelButton(_ value: LogEntry.Level?, _ title: String, _ count: Int) -> some View {
        let on = level == value
        return Button { level = value } label: {
            HStack(spacing: 5) {
                if let value { LevelIcon(level: value, size: 12) }
                Text(title)
                Text("\(count)").foregroundStyle(Theme.muted).fontWeight(.medium)
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(on ? Theme.text : Theme.muted)
            .padding(.horizontal, 10).frame(height: 26)
            .background(on ? Theme.text.opacity(0.08) : .clear, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func row(_ entry: LogEntry) -> some View {
        HStack(alignment: .top, spacing: 10) {
            LevelIcon(level: entry.level).frame(width: 18).padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(entry.source).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 6)
                    Text(entry.time).font(.system(size: 11.5, design: .monospaced))
                }
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Theme.muted)
                Text(entry.message)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 9)
        .background(tint(entry.level), in: RoundedRectangle(cornerRadius: 12))
        .contextMenu {
            Button("Copy line", systemImage: "doc.on.doc") { UIPasteboard.general.string = entry.raw }
        }
    }

    private func tint(_ level: LogEntry.Level) -> Color {
        switch level {
        case .error: Theme.danger.opacity(0.11)
        case .warning: Theme.warning.opacity(0.09)
        case .info: .clear
        }
    }

    private func saveFile() {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(service).log")
        do {
            try (shown.map(\.raw).joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
            share = ShareFile(url: file)
        } catch { notice = error.localizedDescription }
    }
}
