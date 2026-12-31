import SwiftUI
import UIKit

/// The six colours the app can be drawn in. Purple is the original look.
enum ThemeColour: String, CaseIterable, Identifiable {
    case purple, blue, green, orange, pink, yellow
    var id: String { rawValue }
    var title: String { rawValue.capitalized }

    /// background, card, selected, line, key, footage, text, muted, accent
    fileprivate var dark: [UInt32] {
        switch self {
        case .purple: [0x0B0A12, 0x171524, 0x241C3A, 0x2A2740, 0x23203A, 0x5B5878, 0xF1EFFA, 0x9895AD, 0xA57CF5]
        case .blue: [0x0A0D12, 0x151B24, 0x1C283A, 0x273140, 0x202A3A, 0x586478, 0xEFF3FA, 0x959EAD, 0x6BA6FF]
        case .green: [0x0A120E, 0x15241C, 0x1C3A2A, 0x274033, 0x203A2C, 0x587867, 0xEFFAF4, 0x95ADA0, 0x5FD38D]
        case .orange: [0x120D0A, 0x241B15, 0x3A291C, 0x403227, 0x3A2B20, 0x786658, 0xFAF4EF, 0xAD9F95, 0xFFA05C]
        case .pink: [0x120A0E, 0x24151D, 0x3A1C2C, 0x402734, 0x3A202E, 0x785869, 0xFAEFF5, 0xAD95A2, 0xF57CC4]
        case .yellow: [0x12110A, 0x242115, 0x3A341C, 0x403A27, 0x3A3420, 0x787158, 0xFAF8EF, 0xADA895, 0xF2CC5C]
        }
    }

    fileprivate var light: [UInt32] {
        switch self {
        case .purple: [0xF4F3F9, 0xFFFFFF, 0xECE6FB, 0xE2DFEC, 0xF0EEF6, 0xCFCBE0, 0x17151F, 0x6B6780, 0x7C4DDB]
        case .blue: [0xF3F5F9, 0xFFFFFF, 0xE6EEFB, 0xDFE4EC, 0xEEF1F6, 0xCBD3E0, 0x15191F, 0x677180, 0x2F6FDB]
        case .green: [0xF3F9F6, 0xFFFFFF, 0xE6FBF0, 0xDFECE5, 0xEEF6F2, 0xCBE0D5, 0x151F1A, 0x678073, 0x1E8A4C]
        case .orange: [0xF9F6F3, 0xFFFFFF, 0xFBEFE6, 0xECE5DF, 0xF6F1EE, 0xE0D4CB, 0x1F1915, 0x807267, 0xC2560C]
        case .pink: [0xF9F3F6, 0xFFFFFF, 0xFBE6F1, 0xECDFE6, 0xF6EEF2, 0xE0CBD6, 0x1F151A, 0x806774, 0xC2378A]
        // A deeper gold in light mode, so white text on it and the accent on white stay readable.
        case .yellow: [0xF9F8F3, 0xFFFFFF, 0xFBF5E1, 0xECE9DF, 0xF6F4EE, 0xE0DBCB, 0x1F1D15, 0x807A67, 0x9A6B00]
        }
    }

    /// This colour's accent, as it looks in the current appearance (for the colour swatches).
    var swatch: Color { Theme.dynamic(dark: dark[8], light: light[8]) }
}

/// Colours of the whole app. They follow the chosen colour and Appearance (dark, light or the iPhone's).
/// Changing the colour rebuilds the screens (see LookoutApp), so these are read fresh each time.
enum Theme {
    static var colour: ThemeColour {
        ThemeColour(rawValue: UserDefaults.standard.string(forKey: "themeColour") ?? "") ?? .purple
    }

    static func dynamic(dark: UInt32, light: UInt32) -> Color {
        Color(UIColor { traits in UIColor(hex: traits.userInterfaceStyle == .light ? light : dark) })
    }

    private static func pick(_ index: Int) -> Color {
        Color(UIColor { traits in
            let set = traits.userInterfaceStyle == .light ? colour.light : colour.dark
            return UIColor(hex: set[index])
        })
    }

    static var background: Color { pick(0) }
    static var card: Color { pick(1) }
    static var selected: Color { pick(2) }
    static var line: Color { pick(3) }
    static var key: Color { pick(4) }
    static var footage: Color { pick(5) }
    static var text: Color { pick(6) }
    static var muted: Color { pick(7) }
    static var accent: Color { pick(8) }
    static var alert: Color { dynamic(dark: 0xFB923C, light: 0xC2410C) }
    static var detection: Color { dynamic(dark: 0x3B82F6, light: 0x2563EB) }
    static var danger: Color { dynamic(dark: 0xF87171, light: 0xDC2626) }
    /// Log warnings.
    static var warning: Color { dynamic(dark: 0xFACC15, light: 0xA16207) }
    static var live: Color { dynamic(dark: 0x86EFAC, light: 0x16A34A) }
    /// Text and icons on an accent fill.
    static var onAccent: Color {
        Color(UIColor { traits in
            traits.userInterfaceStyle == .light ? .white : UIColor(hex: colour.dark[0])
        })
    }
    /// Text and icons on a red fill.
    static var onDanger: Color { dynamic(dark: 0x1C0606, light: 0xFFFFFF) }
    /// Choosing a part of a recording to share or export.
    static var share: Color { dynamic(dark: 0x22D3EE, light: 0x0891B2) }
    static var onShare: Color { dynamic(dark: 0x062A33, light: 0xFFFFFF) }
    static var online: Color { dynamic(dark: 0x34C759, light: 0x16A34A) }
    /// A true red fill with white text, for the Restart button (2.61).
    static var restart: Color { dynamic(dark: 0xEF4444, light: 0xDC2626) }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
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
    /// For tags drawn on top of camera pictures, which stay dark in the light theme too.
    var pictureColor: Color { isAlert ? Color(hex: 0xFB923C) : Color(hex: 0x3B82F6) }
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
    /// Sits over scrolling content, so it gets a frosted backing to stay readable.
    var floating = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            PillLabel(title: title, on: on, color: color, dot: dot, compact: compact, scale: scale, floating: floating)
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
    var floating = false

    var body: some View {
        HStack(spacing: compact ? 4 * scale : 5) {
            if let dot { Circle().fill(dot).frame(width: compact ? 4.5 * scale : 6, height: compact ? 4.5 * scale : 6) }
            Text(title).font(.system(size: compact ? 10 * scale : 13, weight: .semibold)).lineLimit(1).fixedSize()
        }
        .foregroundStyle(on ? color : Theme.muted)
        .padding(.horizontal, compact ? 7.5 * scale : 10)
        .frame(minWidth: compact ? 30 * scale : 40, minHeight: compact ? 26 * scale : 34)
        .background(on ? color.opacity(0.16) : .clear, in: Capsule())
        .background(floating ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(Color.clear), in: Capsule())
        .shadow(color: .black.opacity(floating ? 0.25 : 0), radius: 4, y: 1)
        .overlay(Capsule().strokeBorder(on ? color : Theme.line, lineWidth: compact && scale < 1 ? 1 : 1.5))
        .contentShape(Capsule())
    }
}

/// A round button face in the LIVE pill's style: the same height and ring, with an icon in the middle.
struct RoundIcon: View {
    let symbol: String
    /// Switched on (like sound): accent colour with a tinted fill.
    var on = false

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(on ? Theme.accent : Theme.muted)
            .frame(width: 31.2, height: 31.2)
            .background(on ? Theme.selected : .clear, in: Circle())
            .overlay(Circle().strokeBorder(on ? Theme.accent : Theme.line, lineWidth: 1.5))
            .contentShape(Circle().inset(by: -6))
    }
}
