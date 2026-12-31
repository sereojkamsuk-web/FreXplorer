import SwiftUI
import AVKit

/// What an export form starts with.
struct ExportPreset: Identifiable {
    let id = UUID()
    var camera = ""
    var from: Double = Date().timeIntervalSince1970 - 600
    var to: Double = Date().timeIntervalSince1970
    var name = ""
}

/// Keeps a piece of a recording on the server for good, as Frigate's Export.
struct ExportSheet: View {
    @EnvironmentObject var client: FrigateClient
    @Environment(\.dismiss) private var dismiss
    let preset: ExportPreset
    @State private var camera = ""
    @State private var from = Date()
    @State private var to = Date()
    @State private var name = ""
    @State private var caseID = ""
    @State private var cases: [JSON] = []
    @State private var problem: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Camera", selection: $camera) {
                        ForEach(client.cameras, id: \.self) { Text(client.title($0)).tag($0) }
                    }
                    DatePicker("From", selection: $from, in: ...Date())
                    DatePicker("To", selection: $to, in: ...Date())
                } footer: {
                    // The pickers show minutes; the seconds of a part chosen on the timeline are kept.
                    let a = from.timeIntervalSince1970, b = to.timeIntervalSince1970
                    if b > a {
                        Text("\(clock(a)) to \(clock(b)), \(lengthText(b - a)).")
                    }
                }
                Section("Name (optional)") {
                    TextField("Name", text: $name)
                }
                if client.isAdmin && !cases.isEmpty {
                    Section("Case") {
                        Picker("Case", selection: $caseID) {
                            Text("No case").tag("")
                            ForEach(cases, id: \.self) { c in
                                Text(c["name"].string ?? "Case").tag(c["id"].string ?? "")
                            }
                        }
                    }
                }
                if let problem {
                    Section { Text(problem).foregroundStyle(Theme.danger) }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle("Export a recording")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Export") { Task { await send() } }.disabled(busy)
                }
            }
            .task {
                camera = preset.camera.isEmpty ? (client.cameras.first ?? "") : preset.camera
                from = Date(timeIntervalSince1970: preset.from)
                to = Date(timeIntervalSince1970: min(preset.to, Date().timeIntervalSince1970))
                name = preset.name
                cases = ((try? await client.json("api/cases")) ?? .null).array
            }
        }
    }

    private func send() async {
        let a = Int(from.timeIntervalSince1970), b = Int(to.timeIntervalSince1970)
        guard b > a else { problem = "The end has to be after the start."; return }
        busy = true
        defer { busy = false }
        var body: [String: Any] = ["source": "recordings"]
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        body["name"] = trimmed.isEmpty ? NSNull() : trimmed
        if !caseID.isEmpty { body["export_case_id"] = caseID }
        do {
            try await client.call("POST", "api/export/\(camera)/start/\(a)/end/\(b)", body)
            dismiss()
        } catch { problem = error.localizedDescription }
    }
}

/// Exported recordings and the cases that group them.
struct ExportsView: View {
    @EnvironmentObject var client: FrigateClient
    @State private var items: [JSON] = []
    @State private var cases: [JSON] = []
    @State private var jobs: [JSON] = []
    @State private var group = "all"
    @State private var loaded = false
    @State private var playing: JSON?
    @State private var share: ShareFile?
    @State private var newExport: ExportPreset?
    @State private var ask: TextRequest?
    @State private var confirm: Confirmation?
    @State private var notice: String?
    @State private var busy = false

    private var current: JSON? { cases.first { $0["id"].string == group } }
    private var shown: [JSON] {
        items.filter { item in
            let owner = item["export_case"].string ?? item["export_case_id"].string ?? ""
            switch group {
            case "all": return true
            case "none": return owner.isEmpty
            default: return owner == group
            }
        }
    }
    private var running: [JSON] {
        jobs.filter { ["queued", "running"].contains($0["status"].string ?? "") }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                caseBar
                if let note = current?["description"].string, !note.isEmpty { Note(note) }
                if !running.isEmpty {
                    Card(title: "Exporting now") {
                        ForEach(running, id: \.self) { job in
                            HStack {
                                ProgressView()
                                Text(job["name"].string ?? "Export of \(client.title(job["camera"].string ?? ""))")
                                    .font(.system(size: 13))
                                Spacer()
                                Text((job["status"].string ?? "").pretty).font(.system(size: 12)).foregroundStyle(Theme.muted)
                            }
                        }
                    }
                }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 12) {
                    ForEach(shown, id: \.self) { tile($0) }
                }
                if loaded && shown.isEmpty {
                    EmptyState(symbol: "film", title: "No exports here",
                               note: "Use the + button to keep a piece of a recording for good.")
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 24)
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Exports")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { newExport = ExportPreset() } label: { Image(systemName: "plus") }
                    .accessibilityLabel("New export")
            }
        }
        .refreshable { await load() }
        .task {
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(for: .seconds(running.isEmpty ? 30 : 3))
            }
        }
        .sheet(item: $newExport, onDismiss: { Task { await load() } }) { ExportSheet(preset: $0) }
        .sheet(item: $share) { ShareSheet(url: $0.url) }
        .fullScreenCover(item: Binding(get: { playing.map { PlayItem(json: $0) } }, set: { playing = $0?.json })) { item in
            ExportPlayer(path: client.mediaPath(item.json["video_path"].string ?? ""))
        }
        .textRequest($ask)
        .confirmation($confirm)
        .notice($notice)
    }

    private struct PlayItem: Identifiable {
        let json: JSON
        var id: String { json["id"].string ?? "" }
    }

    // MARK: Cases

    private var caseBar: some View {
        HStack(spacing: 8) {
            Menu {
                Button("All exports") { group = "all" }
                Button("Without a case") { group = "none" }
                ForEach(cases, id: \.self) { c in
                    Button(c["name"].string ?? "Case") { group = c["id"].string ?? "all" }
                }
            } label: {
                PillLabel(title: group == "all" ? "All exports" : group == "none" ? "Without a case" : (current?["name"].string ?? "Case"),
                          on: group != "all")
            }
            Spacer(minLength: 0)
            if let current {
                Menu {
                    Button("Download the whole case", systemImage: "square.and.arrow.down") {
                        Task { await download("api/cases/\(group)/download", "\(current["name"].string ?? "case").zip") }
                    }
                    if client.isAdmin {
                        Button("Rename the case", systemImage: "pencil") { renameCase(current) }
                        Button("Delete the case", systemImage: "trash", role: .destructive) { deleteCase(current) }
                    }
                } label: { Image(systemName: "ellipsis.circle").font(.system(size: 20)) }
            }
            if client.isAdmin {
                SmallButton(title: "New case", symbol: "folder.badge.plus") {
                    ask = TextRequest(title: "New case", button: "Create") { name in
                        Task {
                            do {
                                let made = try await client.call("POST", "api/cases", ["name": name])
                                await load()
                                group = made["id"].string ?? "all"
                            } catch { notice = error.localizedDescription }
                        }
                    }
                }
            }
        }
    }

    private func renameCase(_ c: JSON) {
        let id = c["id"].string ?? ""
        ask = TextRequest(title: "Rename the case", value: c["name"].string ?? "") { name in
            Task { await act { try await client.call("PATCH", "api/cases/\(id)", ["name": name]) } }
        }
    }

    private func deleteCase(_ c: JSON) {
        let id = c["id"].string ?? ""
        confirm = Confirmation(title: "Delete the case “\(c["name"].string ?? "")”?",
                               message: "Its exports are kept and no longer belong to a case.") {
            Task {
                await act { try await client.call("DELETE", "api/cases/\(id)") }
                group = "all"
            }
        }
    }

    // MARK: Exports

    private func tile(_ item: JSON) -> some View {
        let busyItem = item["in_progress"].bool ?? false
        let name = item["name"].string ?? "Export"
        return VStack(alignment: .leading, spacing: 4) {
            Button { if !busyItem { playing = item } } label: {
                RemoteImage(path: client.mediaPath(item["thumb_path"].string ?? ""))
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay {
                        Image(systemName: busyItem ? "hourglass" : "play.fill")
                            .font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 40, height: 40).background(.black.opacity(0.6), in: Circle())
                    }
            }
            .buttonStyle(.plain)
            HStack(alignment: .top, spacing: 4) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                    Text(busyItem ? "In progress" : "\(client.title(item["camera"].string ?? "")) · \(dayTime(item["date"].double ?? 0))")
                        .font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
                Menu {
                    Button("Share", systemImage: "square.and.arrow.up") {
                        let file = name.hasSuffix(".mp4") ? name : name + ".mp4"
                        Task { await download(client.mediaPath(item["video_path"].string ?? ""), file) }
                    }
                    .disabled(busyItem)
                    if client.isAdmin { adminMenu(item) }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Theme.muted).frame(width: 30, height: 30)
                }
            }
        }
        .foregroundStyle(Theme.text)
    }

    @ViewBuilder private func adminMenu(_ item: JSON) -> some View {
        let id = item["id"].string ?? ""
        Button("Rename", systemImage: "pencil") {
            ask = TextRequest(title: "Rename the export", value: item["name"].string ?? "") { name in
                Task { await act { try await client.call("PATCH", "api/export/\(id)/rename", ["name": name]) } }
            }
        }
        if !cases.isEmpty {
            Menu("Move to a case") {
                Button("No case") {
                    Task { await act { try await client.call("POST", "api/exports/reassign", ["ids": [id], "export_case_id": NSNull()]) } }
                }
                ForEach(cases, id: \.self) { c in
                    Button(c["name"].string ?? "Case") {
                        Task { await act { try await client.call("POST", "api/exports/reassign", ["ids": [id], "export_case_id": c["id"].string ?? ""]) } }
                    }
                }
            }
        }
        Button("Debug replay", systemImage: "arrow.counterclockwise") {
            Task {
                await act { try await client.call("POST", "api/debug_replay/start_from_export", ["export_id": id]) }
                notice = "Replay started. Open More, Debug replay to watch it."
            }
        }
        Button("Delete", systemImage: "trash", role: .destructive) {
            confirm = Confirmation(title: "Delete “\(item["name"].string ?? "")”?",
                                   message: "The exported video is deleted. This can't be undone.") {
                Task { await act { try await client.call("POST", "api/exports/delete", ["ids": [id]]) } }
            }
        }
    }

    // MARK: Loading

    private func load() async {
        if let list = try? await client.json("api/exports") {
            items = list.array.sorted { ($0["date"].double ?? 0) > ($1["date"].double ?? 0) }
        }
        cases = ((try? await client.json("api/cases")) ?? .null).array
        jobs = ((try? await client.json("api/jobs/export")) ?? .null).array
        if group != "all" && group != "none" && current == nil { group = "all" }
        loaded = true
    }

    private func act(_ work: () async throws -> Void) async {
        do {
            try await work()
            await load()
        } catch { notice = error.localizedDescription }
    }

    private func download(_ path: String, _ name: String) async {
        busy = true
        defer { busy = false }
        notice = "Downloading…"
        do { share = ShareFile(url: try await client.download(path, as: name)) }
        catch { notice = error.localizedDescription }
    }
}

/// Plays an exported video from the server.
struct ExportPlayer: View {
    @EnvironmentObject var client: FrigateClient
    let path: String
    @State private var player = AVPlayer()

    var body: some View {
        FullScreenVideo {
            VideoPlayer(player: player)
        }
        .task {
            if let url = try? client.url(path) {
                player.replaceCurrentItem(with: await client.playerItem(url))
                player.play()
            }
        }
        .onDisappear { player.pause() }
    }
}
