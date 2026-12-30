import SwiftUI

struct CamerasView: View {
    @EnvironmentObject var client: FrigateClient
    @EnvironmentObject var socket: FrigateSocket
    @EnvironmentObject var router: Router
    @State private var addingServer = false
    @State private var items: [ReviewItem] = []
    @State private var ordering = false
    @AppStorage("singleColumn") private var singleColumn = false
    /// The desktop app's "Video" wall: live video in every tile instead of pictures.
    @AppStorage("gridVideo") private var gridVideo = false
    @AppStorage("group") private var group = ""
    @State private var gridWidth: CGFloat = 0

    private let gap: CGFloat = 10       // between the two columns
    private let rowGap: CGFloat = 14    // between tiles in a column
    private let labelHeight: CGFloat = 40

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
                    if !client.groups.isEmpty { groupPicker }
                    tiles
                    recent
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
            .modifier(SoftTopEdge())
            .background(Theme.background.ignoresSafeArea())
            // Real bar buttons: on iOS 26 a hidden navigation bar still swallows taps at the top.
            // The bar's own title is empty: the round switch button and the server's name are drawn
            // together as one leading item. With iOS's big title, iOS moved a separate leading button
            // into a "•••" overflow menu.
            .navigationTitle("")
            .toolbarTitleDisplayMode(.inline)
            .sheet(isPresented: $addingServer) {
                NavigationStack {
                    ServerForm(entry: nil)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { addingServer = false } }
                        }
                }
            }
            .toolbar {
                if #available(iOS 26.0, *) {
                    ToolbarItem(placement: .topBarLeading) { header }
                        .sharedBackgroundVisibility(.hidden)
                } else {
                    ToolbarItem(placement: .topBarLeading) { header }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { gridVideo.toggle() } label: {
                        Image(systemName: gridVideo ? "photo" : "play.rectangle")
                    }
                    .accessibilityLabel(gridVideo ? "Show pictures" : "Show live video")
                    Button { ordering = true } label: { Image(systemName: "arrow.up.arrow.down") }
                        .accessibilityLabel("Change places")
                    Button { singleColumn.toggle() } label: {
                        Image(systemName: singleColumn ? "square.grid.2x2" : "rectangle.grid.1x2")
                    }
                    .accessibilityLabel("Change layout")
                }
            }
            .sheet(isPresented: $ordering) { OrderSheet() }
            // Opened from an alert's "Watch live".
            .navigationDestination(item: $router.liveCamera) { LiveView(camera: $0) }
            .task(id: socket.reviewTick) {
                while !Task.isCancelled {
                    let now = Date().timeIntervalSince1970
                    if let result = try? await client.reviews(after: now - 86400, before: now) { items = result }
                    try? await Task.sleep(for: .seconds(socket.linked ? 60 : 10))
                }
            }
        }
    }

    /// Round switch button, then the server's name as the big title.
    /// With two or more servers the button switches to the next; with one, it adds another.
    private var header: some View {
        HStack(spacing: 10) {
            Button {
                if client.servers.count > 1 { Task { await client.switchToNext() } } else { addingServer = true }
            } label: {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 44, height: 44)
                    .modifier(GlassCircle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(client.servers.count > 1 ? "Switch server" : "Add a server")
            Text(client.serverName)
                .font(.system(size: 34, weight: .bold))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(maxWidth: 190, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
        }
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

    private func cell(_ camera: String, height: CGFloat?) -> some View {
        let state = status(camera)
        return NavigationLink { LiveView(camera: camera) } label: {
            VStack(alignment: .leading, spacing: 4) {
                sized(tilePicture(camera), height: height, ratio: singleColumn ? aspect(camera) : 16 / 10)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(state.trouble ? Theme.danger : state.active ? Theme.accent : Theme.line, lineWidth: 1.5))
                    .opacity(isOn(camera) ? 1 : 0.45)
                VStack(alignment: .leading, spacing: 2) {
                    Text(client.title(camera)).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    Text(state.text).font(.system(size: 12))
                        .foregroundStyle(state.trouble ? Theme.danger : state.active ? Theme.accent : Theme.muted).lineLimit(1)
                }
                .frame(height: labelHeight, alignment: .topLeading)
            }
            .foregroundStyle(Theme.text)
            // The whole tile opens the camera, also over live video.
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// A fixed height in the two-column grid, or the picture's own shape in one column.
    @ViewBuilder private func sized<V: View>(_ view: V, height: CGFloat?, ratio: CGFloat) -> some View {
        if let height {
            view.frame(maxWidth: .infinity).frame(height: height)
        } else {
            view.aspectRatio(ratio, contentMode: .fit)
        }
    }

    /// Width / height of what the camera sends (portrait doorbells are taller than wide).
    private func aspect(_ camera: String) -> CGFloat {
        let w = client.config["cameras"][camera]["detect"]["width"].double ?? 16
        let h = client.config["cameras"][camera]["detect"]["height"].double ?? 10
        return CGFloat(w / max(h, 1))
    }

    private func isTall(_ camera: String) -> Bool { aspect(camera) < 1 }

    // MARK: Grid

    /// Two columns where a portrait camera takes the room of two tiles; one column shows each camera's own shape.
    @ViewBuilder private var tiles: some View {
        let names = shown + (showBirdseye ? ["birdseye"] : [])
        if singleColumn {
            VStack(spacing: rowGap) {
                ForEach(names, id: \.self) { tile($0, height: nil) }
            }
        } else {
            let width = gridWidth > 0 ? gridWidth : 360
            let picture = ((width - gap) / 2) * 10 / 16
            let tall = picture * 2 + 4 + labelHeight + rowGap
            let split = columnsFor(names)
            HStack(alignment: .top, spacing: gap) {
                VStack(spacing: rowGap) {
                    ForEach(split.0, id: \.self) { tile($0, height: isTall($0) ? tall : picture) }
                }
                .frame(maxWidth: .infinity, alignment: .top)
                VStack(spacing: rowGap) {
                    ForEach(split.1, id: \.self) { tile($0, height: isTall($0) ? tall : picture) }
                }
                .frame(maxWidth: .infinity, alignment: .top)
            }
            .background(GeometryReader { geo in
                Color.clear
                    .onAppear { gridWidth = geo.size.width }
                    .onChange(of: geo.size.width) { gridWidth = geo.size.width }
            })
        }
    }

    @ViewBuilder private func tile(_ name: String, height: CGFloat?) -> some View {
        if name == "birdseye" { birdseye(height: height) } else { cell(name, height: height) }
    }

    /// Each tile goes into the shorter column, keeping the camera order as far as possible.
    private func columnsFor(_ names: [String]) -> ([String], [String]) {
        var left: [String] = [], right: [String] = []
        var leftSize = 0, rightSize = 0
        for name in names {
            let size = name != "birdseye" && isTall(name) ? 2 : 1
            if leftSize <= rightSize {
                left.append(name)
                leftSize += size
            } else {
                right.append(name)
                rightSize += size
            }
        }
        return (left, right)
    }

    @ViewBuilder private func tilePicture(_ camera: String) -> some View {
        if gridVideo && isOn(camera) {
            GridLive(camera: camera)
        } else {
            Snapshot(camera: camera, fill: true)
        }
    }

    private func birdseye(height: CGFloat?) -> some View {
        NavigationLink { LiveView(camera: "birdseye") } label: {
            VStack(alignment: .leading, spacing: 4) {
                sized(ZStack {
                    Theme.card
                    Image(systemName: "square.grid.3x3.fill").font(.system(size: 30)).foregroundStyle(Theme.accent)
                }, height: height, ratio: 16 / 10)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line, lineWidth: 1.5))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Birdseye").font(.system(size: 15, weight: .semibold))
                    Text("All cameras in one picture").font(.system(size: 12)).foregroundStyle(Theme.muted)
                }
                .frame(height: labelHeight, alignment: .topLeading)
            }
            .foregroundStyle(Theme.text)
            .contentShape(Rectangle())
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
                ToolbarItem(placement: .bottomBar) {
                    Button("Back to the server's order") { client.resetOrder(); dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { client.saveOrder(list); dismiss() }
                }
            }
            .onAppear { list = client.cameras }
        }
    }
}


/// Live video in a camera tile, on the camera's smallest stream, without sound.
struct GridLive: View {
    @EnvironmentObject var client: FrigateClient
    let camera: String
    @StateObject private var live = WebLive()

    private var stream: String {
        let list = client.streams[camera] ?? []
        let small = list.first { item in
            let name = item.label.lowercased()
            return name.contains("sub") || name.contains("low") || name.contains("sd")
        }
        return (small ?? list.last)?.name ?? camera
    }

    var body: some View {
        LiveVideo(live: live, camera: camera, fill: true)
            .allowsHitTesting(false)
            .onAppear {
                live.fills = true
                live.start(client, stream: stream, muted: true)
            }
            .onDisappear { live.stop() }
    }
}

/// Liquid Glass circle on iOS 26, like the bar's own buttons; the app's card colour before.
struct GlassCircle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Circle())
        } else {
            content
                .background(Theme.card, in: Circle())
                .overlay(Circle().strokeBorder(Theme.line))
        }
    }
}
