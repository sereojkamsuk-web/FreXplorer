import SwiftUI

/// Picture from the server that fills (or fits) whatever room it gets.
struct RemoteImage: View {
    @EnvironmentObject var client: FrigateClient
    let path: String
    var query: [String: String] = [:]
    var fit = false
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Theme.key
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: fit ? .fit : .fill)
                } else if failed {
                    Image(systemName: "photo").foregroundStyle(Theme.muted)
                } else {
                    ProgressView()
                }
            }
            .clipped()
            .task(id: path + query.description) {
                image = nil
                failed = false
                if let data = try? await client.data(path, query), let picture = UIImage(data: data) {
                    image = picture
                } else {
                    failed = true
                }
            }
    }
}

struct ObjectFilters: Equatable {
    var camera = ""
    var label = ""
    var zone = ""
    var sub = ""
    var day: Date?
    var order = "date_desc"
    var minScore = 0.0
    var hours = ""
    var plate = ""
    var hasClip = false
    var hasSnapshot = false
    var words = ""
    var similar = ""

    var extraCount: Int {
        [minScore > 0, !hours.isEmpty, !plate.isEmpty, hasClip, hasSnapshot, order != "date_desc"].filter { $0 }.count
    }
}

/// Name an object goes by: its sub label (a person's name, say) or its label.
func objectName(_ event: JSON) -> String {
    let sub = event["sub_label"].string ?? event["sub_label"][0].string
    return (sub?.isEmpty == false ? sub! : event["label"].string ?? "object").pretty
}

/// Tracked objects: search, filter, open, delete.
struct ObjectsView: View {
    @EnvironmentObject var client: FrigateClient
    @EnvironmentObject var router: Router
    @State private var filters = ObjectFilters()
    @State private var items: [JSON] = []
    @State private var ended = false
    @State private var loading = false
    @State private var problem: String?
    @State private var showFilters = false
    @State private var choosingDay = false
    @State private var picking = false
    @State private var picked: Set<String> = []
    @State private var confirmDelete = false
    @State private var search = ""
    @State private var subs: [String] = []
    @State private var plates: [String] = []

    private var smart: Bool { client.feature("semantic_search") }
    private var searching: Bool { smart && (!filters.words.isEmpty || !filters.similar.isEmpty) }
    private var zones: [String] {
        let cams = filters.camera.isEmpty ? client.cameras : [filters.camera]
        return Array(Set(cams.flatMap { client.zones(of: $0) })).sorted()
    }

    /// True inside More, which already has its own navigation.
    var embedded = false

    var body: some View {
        if embedded {
            content
        } else {
            NavigationStack { content }
        }
    }

    private var content: some View {
            VStack(spacing: 10) {
                if smart { searchField }
                chips
                ScrollView {
                    if let problem { Note(problem, color: Theme.danger).padding(.horizontal, 16) }
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 12) {
                        ForEach(items, id: \.self["id"].string) { event in
                            tile(event)
                                .onAppear {
                                    if event["id"] == items.last?["id"], !ended, !loading { Task { await loadMore() } }
                                }
                        }
                    }
                    .padding(.horizontal, 16)
                    if loading { ProgressView().padding() }
                    if !loading && items.isEmpty && problem == nil {
                        Note("No tracked objects. Try fewer filters or another day.").padding(16)
                    }
                }
                .refreshable { await load() }
                if picking { pickBar }
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Objects")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if client.isAdmin && !items.isEmpty {
                        Button(picking ? "Done" : "Select") { picking.toggle(); picked = [] }
                    }
                    Button { showFilters = true } label: {
                        Image(systemName: "line.3.horizontal.decrease.circle\(filters.extraCount > 0 ? ".fill" : "")")
                    }
                    .accessibilityLabel("More filters")
                }
            }
            .navigationDestination(for: String.self) { id in
                if let event = items.first(where: { $0["id"].string == id }) {
                    EventDetail(event: event) { gone in items.removeAll { $0["id"].string == gone } }
                }
            }
            .sheet(isPresented: $showFilters) { FilterSheet(filters: $filters, plates: plates) }
            .sheet(isPresented: $choosingDay) { DaySheet(day: $filters.day) }
            .confirmationDialog("Delete \(picked.count) tracked objects?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { Task { await deletePicked() } }
            } message: {
                Text("Their snapshots are deleted. Recordings stay until they expire. This can't be undone.")
            }
            .task(id: filters) { await load() }
            .task {
                subs = ((try? await client.json("api/sub_labels")) ?? .null).strings
                plates = ((try? await client.json("api/recognized_license_plates")) ?? .null).strings
            }
            .onAppear { takeJump() }
            .onChange(of: router.objectsJump) { takeJump() }
    }

    private func takeJump() {
        guard let jump = router.objectsJump else { return }
        router.objectsJump = nil
        var next = ObjectFilters()
        next.camera = jump.camera ?? ""
        next.label = jump.label ?? ""
        next.similar = jump.similar ?? ""
        filters = next
        search = ""
    }

    // MARK: Top

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkle.magnifyingglass").foregroundStyle(Theme.muted)
            TextField("Describe what to find", text: $search)
                .submitLabel(.search)
                .onSubmit { filters.similar = ""; filters.words = search.trimmingCharacters(in: .whitespaces) }
            if !search.isEmpty || !filters.words.isEmpty {
                Button { search = ""; filters.words = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.muted) }
                    .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 42)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 16)
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if !filters.similar.isEmpty {
                    Pill(title: "Similar objects ✕", on: true) { filters.similar = "" }
                }
                Menu {
                    Button("All cameras") { filters.camera = ""; filters.zone = "" }
                    ForEach(client.cameras, id: \.self) { cam in
                        Button(client.title(cam)) { filters.camera = cam; filters.zone = "" }
                    }
                } label: { PillLabel(title: filters.camera.isEmpty ? "All cameras" : client.title(filters.camera), on: !filters.camera.isEmpty) }
                Menu {
                    Button("All objects") { filters.label = "" }
                    ForEach(client.labels, id: \.self) { label in Button(label.pretty) { filters.label = label } }
                } label: { PillLabel(title: filters.label.isEmpty ? "All objects" : filters.label.pretty, on: !filters.label.isEmpty) }
                if !zones.isEmpty {
                    Menu {
                        Button("All zones") { filters.zone = "" }
                        ForEach(zones, id: \.self) { zone in Button(zone.pretty) { filters.zone = zone } }
                    } label: { PillLabel(title: filters.zone.isEmpty ? "All zones" : filters.zone.pretty, on: !filters.zone.isEmpty) }
                }
                if !subs.isEmpty {
                    Menu {
                        Button("Anyone") { filters.sub = "" }
                        ForEach(subs, id: \.self) { sub in Button(sub) { filters.sub = sub } }
                    } label: { PillLabel(title: filters.sub.isEmpty ? "Anyone" : filters.sub, on: !filters.sub.isEmpty) }
                }
                Button { choosingDay = true } label: {
                    PillLabel(title: filters.day.map { $0.formatted(.dateTime.day().month(.abbreviated)) } ?? "Any day", on: filters.day != nil)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
        }
    }

    private func tile(_ event: JSON) -> some View {
        let id = event["id"].string ?? ""
        let on = picked.contains(id)
        let score = (event["data"]["top_score"].double ?? event["top_score"].double).map { " · \(Int(($0 * 100).rounded()))%" } ?? ""
        let content = VStack(alignment: .leading, spacing: 4) {
            RemoteImage(path: "api/events/\(id)/thumbnail.webp")
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(on ? Theme.accent : Theme.line, lineWidth: on ? 3 : 1))
                .overlay(alignment: .topTrailing) {
                    if picking {
                        Image(systemName: on ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 22)).foregroundStyle(on ? Theme.accent : .white).padding(6)
                    }
                }
            Text(objectName(event) + score).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            Text("\(client.title(event["camera"].string ?? "")) · \(dayTime(event["start_time"].double ?? 0))")
                .font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(1)
        }
        .foregroundStyle(Theme.text)
        return Group {
            if picking {
                Button {
                    if on { picked.remove(id) } else { picked.insert(id) }
                } label: { content }
                .buttonStyle(.plain)
            } else {
                NavigationLink(value: id) { content }.buttonStyle(.plain)
            }
        }
    }

    private var pickBar: some View {
        HStack(spacing: 10) {
            Text("\(picked.count) chosen").font(.system(size: 14, weight: .semibold))
            Spacer()
            Button { confirmDelete = true } label: {
                Label("Delete", systemImage: "trash").font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Color(hex: 0x1C0606))
                    .padding(.horizontal, 14).frame(height: 38)
                    .background(Theme.danger, in: RoundedRectangle(cornerRadius: 11))
            }
            .disabled(picked.isEmpty)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(Theme.card)
    }

    // MARK: Loading

    private func query() -> [String: String] {
        var q: [String: String] = ["timezone": TimeZone.current.identifier]
        q["cameras"] = filters.camera.isEmpty ? "all" : filters.camera
        q["labels"] = filters.label.isEmpty ? "all" : filters.label
        q["zones"] = filters.zone.isEmpty ? "all" : filters.zone
        q["sub_labels"] = filters.sub.isEmpty ? "all" : filters.sub
        if let day = filters.day {
            let start = Int(Calendar.current.startOfDay(for: day).timeIntervalSince1970)
            q["after"] = "\(start)"
            q["before"] = "\(start + 86400)"
        }
        if filters.minScore > 0 { q["min_score"] = String(format: "%.2f", filters.minScore) }
        if filters.hasClip { q["has_clip"] = "1" }
        if filters.hasSnapshot { q["has_snapshot"] = "1" }
        if !filters.plate.isEmpty { q["recognized_license_plate"] = filters.plate }
        if let range = FilterSheet.timeRange(filters.hours) { q["time_range"] = range }
        return q
    }

    private func load() async {
        loading = true
        problem = nil
        var q = query()
        do {
            if searching {
                q["limit"] = "100"
                if filters.similar.isEmpty {
                    q["query"] = filters.words
                    q["search_type"] = "thumbnail,description"
                } else {
                    q["event_id"] = filters.similar
                    q["search_type"] = "similarity"
                }
                items = try await client.json("api/events/search", q).array
                ended = true
            } else {
                q["limit"] = "60"
                q["sort"] = filters.order
                let list = try await client.json("api/events", q).array
                items = list
                ended = list.count < 60
            }
        } catch {
            if !Task.isCancelled {
                items = []
                problem = error.localizedDescription
            }
        }
        loading = false
    }

    private func loadMore() async {
        guard !searching, let last = items.last else { return }
        loading = true
        var q = query()
        q["limit"] = "60"
        q["sort"] = filters.order
        if filters.order == "date_desc" {
            q["before"] = last["start_time"].double.map { String($0) } ?? q["before"]
        } else {
            q["offset"] = "\(items.count)"
        }
        if let list = try? await client.json("api/events", q).array {
            let known = Set(items.compactMap { $0["id"].string })
            items += list.filter { !known.contains($0["id"].string ?? "") }
            ended = list.count < 60
        } else {
            ended = true
        }
        loading = false
    }

    private func deletePicked() async {
        let ids = Array(picked)
        do {
            try await client.call("DELETE", "api/events/", ["event_ids": ids])
            items.removeAll { ids.contains($0["id"].string ?? "") }
            picked = []
            picking = false
        } catch { problem = error.localizedDescription }
    }
}

/// The less common object filters.
struct FilterSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var filters: ObjectFilters
    let plates: [String]
    @State private var draft = ObjectFilters()
    @State private var bad = false

    /// "08:00 - 18:30" → "08:00,18:30"; nil when empty or not understood.
    static func timeRange(_ text: String) -> String? {
        let parts = text.split(separator: "-").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2 else { return nil }
        func fix(_ s: String) -> String? {
            let hm = s.split(separator: ":")
            guard hm.count == 2, let h = Int(hm[0]), let m = Int(hm[1]), (0...24).contains(h), (0..<60).contains(m) else { return nil }
            return String(format: "%02d:%02d", h, m)
        }
        guard let a = fix(parts[0]), let b = fix(parts[1]) else { return nil }
        return a + "," + b
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Order") {
                    Picker("Order", selection: $draft.order) {
                        Text("Newest first").tag("date_desc")
                        Text("Oldest first").tag("date_asc")
                        Text("Surest first").tag("score_desc")
                        Text("Fastest first").tag("speed_desc")
                    }
                    .pickerStyle(.menu)
                }
                Section("At least \(Int((draft.minScore * 100).rounded()))% sure") {
                    Slider(value: $draft.minScore, in: 0...1, step: 0.05)
                }
                Section("Time of day") {
                    TextField("08:00 - 18:30", text: $draft.hours).keyboardType(.numbersAndPunctuation)
                    if bad { Text("Write the time of day like 08:00 - 18:30").foregroundStyle(Theme.danger).font(.footnote) }
                }
                Section("License plate") {
                    TextField(plates.prefix(3).joined(separator: ", "), text: $draft.plate)
                        .textInputAutocapitalization(.characters).autocorrectionDisabled()
                }
                Section {
                    Toggle("Has video", isOn: $draft.hasClip)
                    Toggle("Has a snapshot", isOn: $draft.hasSnapshot)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle("Filters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Clear") {
                        var next = filters
                        next.order = "date_desc"; next.minScore = 0; next.hours = ""; next.plate = ""
                        next.hasClip = false; next.hasSnapshot = false
                        filters = next
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Show results") {
                        let hours = draft.hours.trimmingCharacters(in: .whitespaces)
                        if !hours.isEmpty && FilterSheet.timeRange(hours) == nil { bad = true; return }
                        draft.hours = hours
                        draft.plate = draft.plate.trimmingCharacters(in: .whitespaces)
                        filters = draft
                        dismiss()
                    }
                }
            }
            .onAppear { draft = filters }
        }
        .presentationDetents([.large])
    }
}

/// Choose one day, or any day.
struct DaySheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var day: Date?
    @State private var picked = Date()

    var body: some View {
        NavigationStack {
            DatePicker("Day", selection: $picked, in: ...Date(), displayedComponents: .date)
                .datePickerStyle(.graphical)
                .padding()
                .navigationTitle("Day")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Any day") { day = nil; dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("Show") { day = picked; dismiss() } }
                }
                .onAppear { picked = day ?? Date() }
        }
        .presentationDetents([.medium, .large])
    }
}
