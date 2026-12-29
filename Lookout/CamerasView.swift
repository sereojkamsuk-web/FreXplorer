import SwiftUI

struct CamerasView: View {
    @EnvironmentObject var client: FrigateClient
    @State private var items: [ReviewItem] = []
    @AppStorage("singleColumn") private var singleColumn = false

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 10), count: singleColumn ? 1 : 2)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(client.cameras, id: \.self) { cell($0) }
                    }
                    recent
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
            .background(Theme.background.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .task {
                while !Task.isCancelled {
                    let now = Date().timeIntervalSince1970
                    if let result = try? await client.reviews(after: now - 86400, before: now) { items = result }
                    try? await Task.sleep(for: .seconds(10))
                }
            }
        }
    }

    private var header: some View {
        HStack {
            Text("Cameras").font(.system(size: 28, weight: .bold))
            Spacer()
            Button { singleColumn.toggle() } label: {
                Image(systemName: singleColumn ? "square.grid.2x2" : "rectangle.grid.1x2")
                    .foregroundStyle(Theme.accent)
                    .frame(width: 44, height: 44)
                    .background(Theme.card, in: Circle())
            }
            .accessibilityLabel("Change layout")
        }
    }

    private func status(_ camera: String) -> (text: String, active: Bool) {
        guard let item = items.first(where: { $0.camera == camera }) else { return ("No recent activity", false) }
        guard let end = item.end_time else { return ("\(item.title) now", true) }
        let minutes = Int((Date().timeIntervalSince1970 - end) / 60)
        if minutes < 1 { return ("\(item.title) now", true) }
        let ago = minutes < 60 ? "\(minutes) min ago" : "\(minutes / 60) h ago"
        return ("\(item.title), \(ago)", false)
    }

    private func cell(_ camera: String) -> some View {
        let state = status(camera)
        return NavigationLink { LiveView(camera: camera) } label: {
            VStack(alignment: .leading, spacing: 4) {
                Snapshot(camera: camera, fill: true)
                    .aspectRatio(16 / 10, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14)
                        .strokeBorder(state.active ? Theme.accent : Theme.line, lineWidth: 1.5))
                Text(camera.pretty).font(.system(size: 15, weight: .semibold))
                Text(state.text).font(.system(size: 12))
                    .foregroundStyle(state.active ? Theme.accent : Theme.muted).lineLimit(1)
            }
            .foregroundStyle(Theme.text)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var recent: some View {
        let alerts = Array(items.filter(\.isAlert).prefix(10))
        if !alerts.isEmpty {
            Text("RECENT ALERTS").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.muted)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(alerts) { item in
                        NavigationLink { ReviewPlayer(item: item) } label: {
                            Thumbnail(path: item.thumb_path, width: 112, height: 68)
                                .overlay(alignment: .bottomLeading) {
                                    Text(clock(item.start_time, seconds: false))
                                        .font(.system(size: 11)).foregroundStyle(.white)
                                        .padding(.horizontal, 5).background(.black.opacity(0.75), in: Capsule())
                                        .padding(5)
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(item.title) on \(item.camera.pretty)")
                    }
                }
            }
        }
    }
}
