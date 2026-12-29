import SwiftUI

enum Theme {
    static let background = Color(hex: 0x0B0A12)
    static let card = Color(hex: 0x171524)
    static let selected = Color(hex: 0x241C3A)
    static let line = Color(hex: 0x2A2740)
    static let key = Color(hex: 0x23203A)
    static let footage = Color(hex: 0x5B5878)
    static let text = Color(hex: 0xF1EFFA)
    static let muted = Color(hex: 0x9895AD)
    static let accent = Color(hex: 0xA57CF5)
    static let alert = Color(hex: 0xFB923C)
    static let detection = Color(hex: 0x3B82F6)
    static let danger = Color(hex: 0xF87171)
    static let live = Color(hex: 0x86EFAC)
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

extension String {
    var pretty: String { replacingOccurrences(of: "_", with: " ").capitalized }
}

extension ReviewItem {
    var isAlert: Bool { severity == "alert" }
    var color: Color { isAlert ? Theme.alert : Theme.detection }
    var title: String {
        let names = (data?.objects ?? []).map { $0.replacingOccurrences(of: "-verified", with: "") }
        return names.isEmpty ? "Activity" : Array(Set(names)).sorted().joined(separator: ", ").pretty
    }
    var lengthText: String {
        guard let end_time else { return "now" }
        let seconds = Int(end_time - start_time)
        return seconds < 90 ? "\(seconds) s" : "\(seconds / 60) min"
    }
}

func clock(_ time: Double, seconds: Bool = true) -> String {
    let formatter = DateFormatter()
    formatter.dateFormat = seconds ? "HH:mm:ss" : "HH:mm"
    return formatter.string(from: Date(timeIntervalSince1970: time))
}

/// Rounded pill with a purple surround when selected.
struct Pill: View {
    let title: String
    var on = false
    var color = Theme.accent
    var dot: Color?
    /// Smaller pill (75% size), used in the History range row.
    var compact = false
    /// Grows a compact pill, such as LIVE in History.
    var scale: CGFloat = 1
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            PillLabel(title: title, on: on, color: color, dot: dot, compact: compact, scale: scale)
                // Keeps the small pill easy to tap.
                .padding(.vertical, compact ? 6 : 0)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct PillLabel: View {
    let title: String
    var on = false
    var color = Theme.accent
    var dot: Color?
    var compact = false
    var scale: CGFloat = 1

    var body: some View {
        HStack(spacing: compact ? 4 * scale : 5) {
            if let dot { Circle().fill(dot).frame(width: compact ? 4.5 * scale : 6, height: compact ? 4.5 * scale : 6) }
            Text(title).font(.system(size: compact ? 10 * scale : 13, weight: .semibold)).lineLimit(1).fixedSize()
        }
        .foregroundStyle(on ? color : Theme.muted)
        .padding(.horizontal, compact ? 7.5 * scale : 10)
        .frame(minWidth: compact ? 30 * scale : 40, minHeight: compact ? 26 * scale : 34)
        .background(on ? color.opacity(0.16) : .clear, in: Capsule())
        .overlay(Capsule().strokeBorder(on ? color : Theme.line, lineWidth: compact && scale < 1 ? 1 : 1.5))
        .contentShape(Capsule())
    }
}
