import SwiftUI

/// Rounded panel with an optional small heading, in the app's card colours.
struct Card<Content: View>: View {
    var title: String? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                Text(title.uppercased()).font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.muted)
            }
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.line))
    }
}

struct StatTile: View {
    let name: String
    let value: String
    var note: String = ""
    var part: Double? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted)
            Text(value).font(.system(size: 19, weight: .bold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
            if let part { Meter(value: part) }
            if !note.isEmpty {
                Text(note).font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(2)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.line))
    }
}

struct Meter: View {
    let value: Double
    var color: Color = Theme.accent

    var body: some View {
        GeometryReader { geo in
            Capsule().fill(Theme.key)
                .overlay(alignment: .leading) {
                    Capsule().fill(value > 0.85 ? Theme.danger : color)
                        .frame(width: geo.size.width * min(max(value.isFinite ? value : 0, 0), 1))
                }
        }
        .frame(height: 6)
    }
}

struct StatusDot: View {
    let on: Bool
    var trouble = false

    var body: some View {
        Circle().fill(!on ? Theme.muted : trouble ? Theme.danger : Theme.live).frame(width: 8, height: 8)
    }
}

/// A row in a menu list: icon, title, optional detail, chevron.
struct MenuRow: View {
    let symbol: String
    let title: String
    var detail: String = ""
    var tint: Color = Theme.accent
    /// A short state on the right, with a dot, such as "Running".
    var badge: String = ""
    var badgeColour: Color = Theme.online
    /// A thin bar under the detail, such as how full the recordings disk is (0…1).
    var fraction: Double? = nil

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 16, weight: .semibold))
                .foregroundStyle(tint).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                if !detail.isEmpty {
                    Text(detail).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(2)
                }
                if let fraction {
                    Capsule().fill(Theme.key)
                        .frame(width: 150, height: 5)
                        .overlay(alignment: .leading) {
                            Capsule().fill(Theme.accent).frame(width: 150 * min(max(fraction, 0), 1), height: 5)
                        }
                        .padding(.top, 4)
                }
            }
            Spacer(minLength: 4)
            if !badge.isEmpty {
                HStack(spacing: 5) {
                    Circle().fill(badgeColour).frame(width: 7, height: 7)
                    Text(badge).font(.system(size: 13, weight: .semibold)).foregroundStyle(badgeColour)
                }
            }
            Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }
}

/// A titled block of rows, like the app's Settings groups.
struct MenuSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased()).font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.muted)
            VStack(spacing: 0) { content() }
                .frame(maxWidth: .infinity)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
        }
    }
}

/// Screen body for pushed pages: scrolls, keeps the app background.
struct Page<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) { content() }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .padding(.bottom, 24)
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct Note: View {
    let text: String
    var color: Color = Theme.muted

    init(_ text: String, color: Color = Theme.muted) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(text).font(.footnote).foregroundStyle(color)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Full-width button in the app's style.
struct WideButton: View {
    let title: String
    var symbol: String? = nil
    var fill: Color = Theme.key
    var text: Color = Theme.text
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol) }
                Text(title)
            }
            .font(.system(size: 14, weight: .bold))
            .foregroundStyle(text)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(fill, in: RoundedRectangle(cornerRadius: 13))
        }
        .buttonStyle(.plain)
    }
}

func sizeText(megabytes: Double) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(megabytes * 1_048_576), countStyle: .binary)
}

func percentText(_ value: Double?) -> String {
    guard let value, value.isFinite else { return "–" }
    return "\(Int(value.rounded()))%"
}

func dayTime(_ time: Double) -> String {
    let date = Date(timeIntervalSince1970: time)
    if Calendar.current.isDateInToday(date) { return clock(time, seconds: false) }
    return date.formatted(.dateTime.day().month(.abbreviated).hour().minute())
}

func lengthText(_ seconds: Double) -> String {
    let s = Int(seconds.rounded())
    if s < 90 { return "\(s) s" }
    if s < 5400 { return "\(s / 60) min" }
    return String(format: "%d h %02d min", s / 3600, (s % 3600) / 60)
}
