import SwiftUI

struct CamerasView: View {
    @EnvironmentObject var client: FrigateClient
    @EnvironmentObject var socket: FrigateSocket
    @EnvironmentObject var router: Router
    /// How far the cameras follow a sideways swipe, while it lasts.
    @State private var swipe: CGFloat = 0
    @State private var items: [ReviewItem] = []
    @State private var ordering = false
    @AppStorage("singleColumn") private var singleColumn = false
    /// The desktop app's "Video" wall: live video in every tile instead of pictures.
    @AppStorage("gridVideo") private var gridVideo = false
    @AppStorage("group") private var group = ""
    @State private var gridWidth: CGFloat = 0
    /// A Recent alerts picture playing in the same pop-up as Review (2.64).
    @State private var popup: ReviewItem?
    /// The alerts the pop-up's arrows step through: the Recent alerts row as it was when it opened.
    @State private var popupList: [ReviewItem] = []
    /// A camera open in a pop-up over Home (2.65).
    @State private var cameraPopup: String?
    /// A camera's settings, opened from its pop-up.
    @State private var setupCamera: String?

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
                    if client.servers.count > 1 { serverDots }
                    if !client.groups.isEmpty { groupPicker }
                    // Swipe left or right on the cameras for the next or previous server (2.57).
                    tiles
                        .offset(x: swipe)
                        .overlay(alignment: swipe < 0 ? .trailing : .leading) { edgeName }
                        .simultaneousGesture(serverSwipe)
                    recent
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
            .modifier(SoftTopEdge())
            .background(Theme.background.ignoresSafeArea())
            // Real bar buttons: on iOS 26 a hidden navigation bar still swallows taps at the top.
            // The server's name as iOS's own big title, on the same line as the bar buttons.
            // Every button sits in the one group on the right: iOS 26 hid a separate button on the left.
            .navigationTitle(client.serverName)
            .toolbarTitleDisplayMode(.inlineLarge)
            .sensoryFeedback(.selection, trigger: client.activeID)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { gridVideo.toggle() } label: {
                        Image(systemName: gridVideo ? "photo" : "play.rectangle")
                    }
                    .accessibilityLabel(gridVideo ? "Show pictures" : "Show live video")
                    // One menu for the view: grid or column, and sorting the cameras.
                    Menu {
                        Section("Layout") {
                            Picker("Layout", selection: $singleColumn) {
                                Label("Grid", systemImage: "square.grid.2x2").tag(false)
                                Label("Column", systemImage: "rectangle.grid.1x2").tag(true)
                            }
                            .pickerStyle(.inline)
                            .labelsHidden()
                        }
                        Section {
                            Button { ordering = true } label: {
                                Label("Sort", systemImage: "arrow.up.arrow.down")
                            }
                        }
                    } label: {
                        Image(systemName: singleColumn ? "square.grid.2x2" : "rectangle.grid.1x2")
                    }
                    .accessibilityLabel("View")
                }
            }
            .sheet(isPresented: $ordering) { OrderSheet() }
            // Opened from an alert's "Watch live".
            .navigationDestination(item: $router.liveCamera) { LiveView(camera: $0) }
            .navigationDestination(item: $setupCamera) { CameraSetupView(camera: $0) }
            .task(id: socket.reviewTick) {
                while !Task.isCancelled {
                    let now = Date().timeIntervalSince1970
                    if let result = try? await client.reviews(after: now - 86400, before: now) { items = result }
                    try? await Task.sleep(for: .seconds(socket.linked ? 60 : 10))
                }
            }
        }
        .overlay {
            if let id = cameraPopup {
                CameraPopup(camera: id,
                            close: { withAnimation(.easeOut(duration: 0.2)) { cameraPopup = nil } },
                            openPage: { cameraPopup = nil; router.liveCamera = id },
                            openSettings: { cameraPopup = nil; setupCamera = id })
                    .id(id)
                    .transition(.opacity)
            }
        }
        .overlay {
            if let item = popup, let index = popupList.firstIndex(where: { $0.id == item.id }) {
                ClipPopup(item: item, hasNewer: index > 0, hasOlder: index < popupList.count - 1,
                          close: { withAnimation(.easeOut(duration: 0.2)) { popup = nil } },
                          move: { step in
                              let next = index + step
                              if popupList.indices.contains(next) { open(popupList[next]) }
                          },
                          openInHistory: {
                              popup = nil
                              router.history(camera: item.camera, at: item.start_time - 3)
                          })
                .transition(.opacity)
            }
        }
    }

    /// Plays a Recent alerts picture in the pop-up and marks the alert seen, as Review does.
    private func open(_ item: ReviewItem) {
        if popup == nil { popupList = recentAlerts }
        withAnimation(.easeOut(duration: 0.2)) { popup = item }
        guard item.has_been_reviewed != true else { return }
        Task {
            try? await client.call("POST", "api/reviews/viewed", ["ids": [item.id], "reviewed": true])
            if let i = items.firstIndex(where: { $0.id == item.id }) { items[i].has_been_reviewed = true }
            if let i = popupList.firstIndex(where: { $0.id == item.id }) { popupList[i].has_been_reviewed = true }
        }
    }

    // MARK: Swiping between servers

    private var serverIndex: Int { client.servers.firstIndex { $0.id == client.activeID } ?? 0 }

    /// The server a swipe goes to: the next one for a swipe left, the one before for a swipe right.
    private func neighbour(forward: Bool) -> ServerEntry? {
        let count = client.servers.count
        guard count > 1 else { return nil }
        return client.servers[(serverIndex + (forward ? 1 : count - 1)) % count]
    }

    private var serverSwipe: some Gesture {
        DragGesture(minimumDistance: 20)
            .onChanged { value in
                let move = value.translation
                guard client.servers.count > 1, abs(move.width) > abs(move.height) * 1.4 else { return }
                swipe = move.width * 0.35
            }
            .onEnded { value in
                let move = value.translation
                let sideways = abs(move.width) > abs(move.height) * 1.4
                withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { swipe = 0 }
                guard client.servers.count > 1, sideways, abs(move.width) > 90 else { return }
                let forward = move.width < 0
                Task {
                    if forward { await client.switchToNext() } else { await client.switchToPrevious() }
                }
            }
    }

    /// How clearly the next server's name shows: fully after 30 points of swipe.
    private var edgeStrength: Double {
        let distance: CGFloat = abs(swipe) / 30
        return Double(Swift.min(distance, 1))
    }

    /// While swiping: the name of the server you'd go to, at the edge it comes from.
    @ViewBuilder private var edgeName: some View {
        if abs(swipe) > 8, let next = neighbour(forward: swipe < 0) {
            HStack(spacing: 6) {
                if swipe > 0 { Image(systemName: "chevron.left").foregroundStyle(Theme.accent) }
                Text(next.title).lineLimit(1)
                if swipe < 0 { Image(systemName: "chevron.right").foregroundStyle(Theme.accent) }
            }
            .font(.system(size: 14, weight: .bold))
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.18)))
            .opacity(edgeStrength)
            .offset(x: swipe < 0 ? 6 : -6)
            .allowsHitTesting(false)
        }
    }

    /// Dots under the server's name: which of the servers this is.
    private var serverDots: some View {
        let index = serverIndex
        return HStack(spacing: 6) {
            ForEach(client.servers.indices, id: \.self) { i in
                Capsule()
                    .fill(i == index ? Theme.accent : Theme.muted.opacity(0.5))
                    .frame(width: i == index ? 16 : 6, height: 6)
            }
            Text("\(index + 1) of \(client.servers.count) · swipe for \(neighbour(forward: true)?.title ?? "")")
                .font(.system(size: 12))
                .foregroundStyle(Theme.muted)
                .lineLimit(1)
                .padding(.leading, 4)
        }
        .padding(.top, -6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Server \(index + 1) of \(client.servers.count), \(client.serverName)")
        .accessibilityHint("Swipe up or down to change server")
        .accessibilityAdjustableAction { direction in
            Task {
                if direction == .increment { await client.switchToNext() } else { await client.switchToPrevious() }
            }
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
        // A camera opens in a pop-up over Home (2.65); its pop-up can open the full page.
        return Button { withAnimation(.easeOut(duration: 0.2)) { cameraPopup = camera } } label: {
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

    private var recentAlerts: [ReviewItem] { Array(items.filter { $0.isAlert && shown.contains($0.camera) }.prefix(10)) }

    @ViewBuilder private var recent: some View {
        let alerts = recentAlerts
        if !alerts.isEmpty {
            Text("RECENT ALERTS").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.muted)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(alerts) { item in
                        Button { open(item) } label: {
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
            .navigationTitle("Sort")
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
