import SwiftUI

struct CamerasView: View {
    @EnvironmentObject var client: FrigateClient
    @EnvironmentObject var socket: FrigateSocket
    @State private var items: [ReviewItem] = []
    @State private var ordering = false
    @AppStorage("singleColumn") private var singleColumn = false
    @AppStorage("group") private var group = ""

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 10), count: singleColumn ? 1 : 2)
    }

    private var shown: [String] { client.members(of: client.groups.contains(group) ? group : "") }

    /// Birdseye has its own live stream only when the server restreams it.
    private var showBirdseye: Bool {
        let b = client.config["birdseye"]
        guard b["enabled"].bool ?? false, b["restream"].bool ?? false else { return false }
        return group.isEmpty || client.config["camera_groups"][group]["cameras"].strings.contains("birdseye")
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    if !client.groups.isEmpty { groupPicker }
                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(shown, id: \.self) { cell($0) }
                        if showBirdseye { birdseye }
                    }
                    recent
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
            .background(Theme.background.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $ordering) { OrderSheet() }
            .task(id: socket.reviewTick) {
                while !Task.isCancelled {
                    let now = Date().timeIntervalSince1970
                    if let result = try? await client.reviews(after: now - 86400, before: now) { items = result }
                    try? await Task.sleep(for: .seconds(socket.linked ? 60 : 10))
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Cameras").font(.system(size: 28, weight: .bold))
            Spacer()
            circle("arrow.up.arrow.down", "Change places") { ordering = true }
            circle(singleColumn ? "square.grid.2x2" : "rectangle.grid.1x2", "Change layout") { singleColumn.toggle() }
        }
    }

    private func circle(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .foregroundStyle(Theme.accent)
                .frame(width: 44, height: 44)
                .background(Theme.card, in: Circle())
        }
        .accessibilityLabel(label)
    }

    private var groupPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Pill(title: "All cameras", on: !client.groups.contains(group)) { group = "" }
                ForEach(client.groups, id: \.self) { name in
                    Pill(title: name.pretty, on: group == name) { group = name }
                }
            }
        }
    }

    private func isOn(_ camera: String) -> Bool {
        socket.states["\(camera)/enabled"] ?? (client.config["cameras"][camera]["enabled"].bool ?? true)
    }

    private func status(_ camera: String) -> (text: String, active: Bool, trouble: Bool) {
        if !isOn(camera) { return ("Camera off", false, false) }
        if let fps = socket.stats["cameras"][camera]["camera_fps"].double, fps == 0 { return ("No video from the camera", false, true) }
        if let now = socket.activity[camera], !now.objects.isEmpty {
            return (Array(Set(now.objects)).sorted().joined(separator: ", ").pretty + " now", true, false)
        }
        guard let item = items.first(where: { $0.camera == camera }) else { return ("No recent activity", false, false) }
        guard let end = item.end_time else { return ("\(item.title) now", true, false) }
        let minutes = Int((Date().timeIntervalSince1970 - end) / 60)
        if minutes < 1 { return ("\(item.title) now", true, false) }
        let ago = minutes < 60 ? "\(minutes) min ago" : "\(minutes / 60) h ago"
        return ("\(item.title), \(ago)", false, false)
    }

    private func cell(_ camera: String) -> some View {
        let state = status(camera)
        return NavigationLink { LiveView(camera: camera) } label: {
            VStack(alignment: .leading, spacing: 4) {
                Snapshot(camera: camera, fill: true)
                    .aspectRatio(16 / 10, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14)
                        .strokeBorder(state.trouble ? Theme.danger : state.active ? Theme.accent : Theme.line, lineWidth: 1.5))
                    .opacity(isOn(camera) ? 1 : 0.45)
                Text(client.title(camera)).font(.system(size: 15, weight: .semibold))
                Text(state.text).font(.system(size: 12))
                    .foregroundStyle(state.trouble ? Theme.danger : state.active ? Theme.accent : Theme.muted).lineLimit(1)
            }
            .foregroundStyle(Theme.text)
        }
        .buttonStyle(.plain)
    }

    private var birdseye: some View {
        NavigationLink { LiveView(camera: "birdseye") } label: {
            VStack(alignment: .leading, spacing: 4) {
                ZStack {
                    Theme.card
                    Image(systemName: "square.grid.3x3.fill").font(.system(size: 30)).foregroundStyle(Theme.accent)
                }
                .aspectRatio(16 / 10, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.line, lineWidth: 1.5))
                Text("Birdseye").font(.system(size: 15, weight: .semibold))
                Text("All cameras in one picture").font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            .foregroundStyle(Theme.text)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var recent: some View {
        let alerts = Array(items.filter { $0.isAlert && shown.contains($0.camera) }.prefix(10))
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
                        .accessibilityLabel("\(item.title) on \(client.title(item.camera))")
                    }
                }
            }
        }
    }
}

/// Drag cameras into the order the app shows them in.
struct OrderSheet: View {
    @EnvironmentObject var client: FrigateClient
    @Environment(\.dismiss) private var dismiss
    @State private var list: [String] = []

    var body: some View {
        NavigationStack {
            List {
                ForEach(list, id: \.self) { camera in
                    Text(client.title(camera)).listRowBackground(Theme.card)
                }
                .onMove { list.move(fromOffsets: $0, toOffset: $1) }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Change places")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { client.saveOrder(list); dismiss() }
                }
            }
            .onAppear { list = client.cameras }
        }
    }
}
