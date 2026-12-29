import SwiftUI
import PhotosUI

// MARK: Picture grid

/// Pictures that can be sorted into groups or deleted (faces, classification).
struct PictureGrid: View {
    @EnvironmentObject var client: FrigateClient
    let folder: String
    let files: [String]
    var describe: (String) -> (String, String) = { _ in ("", "") }
    var choices: [String] = []
    var canCreate = false
    var newTitle = "Who is this?"
    let assign: (String, String) -> Void
    let remove: (String) -> Void
    @State private var ask: TextRequest?

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                  spacing: 10) {
            ForEach(files, id: \.self) { file in
                let words = describe(file)
                Menu {
                    ForEach(choices, id: \.self) { choice in
                        Button("This is \(choice)") { assign(file, choice) }
                    }
                    if canCreate {
                        Button("Someone new", systemImage: "plus") {
                            ask = TextRequest(title: newTitle) { name in assign(file, name) }
                        }
                    }
                    Divider()
                    Button("Delete", systemImage: "trash", role: .destructive) { remove(file) }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        RemoteImage(path: folder + file)
                            .aspectRatio(1, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                        if !words.0.isEmpty {
                            Text(words.0).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                        }
                        if !words.1.isEmpty {
                            Text(words.1).font(.system(size: 10)).foregroundStyle(Theme.muted).lineLimit(1)
                        }
                    }
                    .foregroundStyle(Theme.text)
                }
                .disabled(!client.isAdmin)
            }
        }
        .textRequest($ask)
    }
}

/// Recent pictures are named <event>-<number>-<time>-<guess>-<score>.webp.
private func describeRecent(_ file: String) -> (String, String) {
    let stem = file.split(separator: ".").dropLast().joined(separator: ".")
    let p = stem.split(separator: "-").map(String.init)
    guard p.count >= 5 else { return ("", "") }
    let guess = p[3] == "unknown" ? "Unknown" : p[3].pretty
    let score = Int(((Double(p[4]) ?? 0) * 100).rounded())
    let when = Double(p[2]).map { moment($0) } ?? ""
    return ("\(guess)  \(score)%", when)
}

// MARK: Faces

struct FacesView: View {
    @EnvironmentObject var client: FrigateClient
    @State private var faces: JSON = .null
    @State private var name = "train"
    @State private var photo: PhotosPickerItem?
    @State private var ask: TextRequest?
    @State private var confirm: Confirmation?
    @State private var notice: String?

    private var on: Bool { client.feature("face_recognition") }
    private var names: [String] { faces.object.keys.filter { $0 != "train" }.sorted() }
    private var files: [String] { faces[name].strings.sorted(by: >) }

    var body: some View {
        Page(title: "Faces") {
            if !on {
                EmptyState(symbol: "person.crop.square", title: "Face recognition is off",
                           note: "Turn it on in the configuration with face_recognition: enabled: true, then restart Frigate.")
            } else {
                HStack(spacing: 8) {
                    Menu {
                        Button("Recent faces (\(faces["train"].array.count))") { name = "train" }
                        ForEach(names, id: \.self) { n in Button("\(n) (\(faces[n].array.count))") { name = n } }
                    } label: {
                        PillLabel(title: name == "train" ? "Recent faces" : name, on: true)
                    }
                    Spacer(minLength: 0)
                    if client.isAdmin && name != "train" {
                        PhotosPicker(selection: $photo, matching: .images) {
                            Image(systemName: "photo.badge.plus").font(.system(size: 18))
                        }
                        .accessibilityLabel("Add picture")
                        Menu {
                            Button("Rename", systemImage: "pencil") { rename() }
                            Button("Forget this person", systemImage: "trash", role: .destructive) { forget() }
                        } label: { Image(systemName: "ellipsis.circle").font(.system(size: 20)) }
                    }
                }
                Note(name == "train" ? "Tap a face to say who it is." : "Tap a picture to move or delete it.")
                PictureGrid(folder: "clips/faces/\(name)/", files: files,
                            describe: { name == "train" ? describeRecent($0) : ("", "") },
                            choices: names.filter { $0 != name }, canCreate: true,
                            assign: { file, choice in Task { await assign(file, choice) } },
                            remove: { file in Task { await act { try await client.call("POST", "api/faces/\(name)/delete", ["ids": [file]]) } } })
                if files.isEmpty { EmptyState(symbol: "photo", title: "No pictures yet") }
            }
        }
        .toolbar {
            if on && client.isAdmin {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        ask = TextRequest(title: "New person", button: "Create") { n in
                            Task {
                                await act { try await client.call("POST", "api/faces/\(n)/create") }
                                name = n
                            }
                        }
                    } label: { Image(systemName: "person.badge.plus") }
                    .accessibilityLabel("New person")
                }
            }
        }
        .task { if on { await load() } }
        .onChange(of: photo) { Task { await upload() } }
        .textRequest($ask)
        .confirmation($confirm)
        .notice($notice)
    }

    private func load() async {
        faces = (try? await client.json("api/faces")) ?? .null
        if name != "train" && faces[name].isNull { name = "train" }
    }

    private func act(_ work: () async throws -> Void) async {
        do { try await work(); await load() } catch { notice = error.localizedDescription }
    }

    private func assign(_ file: String, _ choice: String) async {
        if name == "train" {
            await act { try await client.call("POST", "api/faces/train/\(choice)/classify", ["training_file": file]) }
        } else {
            await act { try await client.call("POST", "api/faces/\(name)/reclassify", ["id": file, "new_name": choice]) }
        }
    }

    private func rename() {
        let old = name
        ask = TextRequest(title: "Rename \(old)", value: old) { fresh in
            Task {
                await act { try await client.call("PUT", "api/faces/\(old)/rename", ["new_name": fresh]) }
                name = fresh
            }
        }
    }

    private func forget() {
        let who = name, all = files
        confirm = Confirmation(title: "Forget \(who)?", message: "All \(all.count) pictures of this person are deleted.") {
            Task {
                await act { try await client.call("POST", "api/faces/\(who)/delete", ["ids": all]) }
                name = "train"
            }
        }
    }

    private func upload() async {
        guard let photo else { return }
        self.photo = nil
        do {
            guard let data = try await photo.loadTransferable(type: Data.self),
                  let image = UIImage(data: data), let jpeg = image.jpegData(compressionQuality: 0.9) else {
                notice = "Could not read that picture."
                return
            }
            try await client.upload("api/faces/\(name)/register", data: jpeg, filename: "picture.jpg", mime: "image/jpeg")
            notice = "Picture added"
            await load()
        } catch { notice = error.localizedDescription }
    }
}

// MARK: Classification

struct ModelsView: View {
    @EnvironmentObject var client: FrigateClient
    @State private var model = ""
    @State private var groups: JSON = .null
    @State private var fresh: [String] = []
    @State private var group = "train"
    @State private var ask: TextRequest?
    @State private var notice: String?

    private var models: [String] { client.config["classification"]["custom"].object.keys.sorted() }
    private var base: String { "api/classification/\(model)" }
    private var names: [String] { groups.object.keys.sorted() }
    private var files: [String] { (group == "train" ? fresh : groups[group].strings).sorted(by: >) }
    private var folder: String { group == "train" ? "clips/\(model)/train/" : "clips/\(model)/dataset/\(group)/" }

    var body: some View {
        Page(title: "Classification") {
            if models.isEmpty {
                EmptyState(symbol: "square.on.circle", title: "No classification models",
                           note: "Models learn to tell things apart, such as an open and a closed gate. Create one with the wizard on Frigate's web page.")
            } else {
                HStack(spacing: 8) {
                    Menu {
                        ForEach(models, id: \.self) { m in Button(m.pretty) { model = m } }
                    } label: { PillLabel(title: model.pretty, on: true) }
                    Menu {
                        Button("Recent pictures (\(fresh.count))") { group = "train" }
                        ForEach(names, id: \.self) { n in Button("\(n.pretty) (\(groups[n].array.count))") { group = n } }
                    } label: { PillLabel(title: group == "train" ? "Recent pictures" : group.pretty, on: group != "train") }
                    Spacer(minLength: 0)
                    if client.isAdmin && group != "train" {
                        Button { renameGroup() } label: { Image(systemName: "pencil") }.accessibilityLabel("Rename the group")
                    }
                }
                if client.isAdmin {
                    SmallButton(title: "Train", symbol: "sparkles", tint: Color(hex: 0x14082C), fill: Theme.accent) {
                        Task {
                            do {
                                try await client.call("POST", "\(base)/train")
                                notice = "Training started. It runs on the server and can take a while."
                            } catch { notice = error.localizedDescription }
                        }
                    }
                }
                PictureGrid(folder: folder, files: files,
                            describe: { group == "train" ? describeRecent($0) : ("", "") },
                            choices: names.filter { $0 != group }, canCreate: true, newTitle: "Which group is this?",
                            assign: { file, choice in Task { await assign(file, choice) } },
                            remove: { file in Task { await remove(file) } })
                if files.isEmpty { EmptyState(symbol: "photo", title: "No pictures yet") }
            }
        }
        .notice($notice)
        .textRequest($ask)
        .task(id: model) {
            if model.isEmpty { model = models.first ?? ""; return }
            group = "train"
            await load()
        }
    }

    private func load() async {
        guard !model.isEmpty else { return }
        groups = ((try? await client.json("\(base)/dataset")) ?? .null)["categories"]
        fresh = ((try? await client.json("\(base)/train")) ?? .null).strings
    }

    private func act(_ work: () async throws -> Void) async {
        do { try await work(); await load() } catch { notice = error.localizedDescription }
    }

    private func assign(_ file: String, _ choice: String) async {
        if group == "train" {
            await act { try await client.call("POST", "\(base)/dataset/categorize", ["category": choice, "training_file": file]) }
        } else {
            await act { try await client.call("POST", "\(base)/dataset/\(group)/reclassify", ["id": file, "new_category": choice]) }
        }
    }

    private func remove(_ file: String) async {
        let path = group == "train" ? "\(base)/train/delete" : "\(base)/dataset/\(group)/delete"
        await act { try await client.call("POST", path, ["ids": [file]]) }
    }

    private func renameGroup() {
        let old = group
        ask = TextRequest(title: "Rename the group", value: old) { name in
            Task {
                await act { try await client.call("PUT", "\(base)/dataset/\(old)/rename", ["new_category": name]) }
                group = "train"
            }
        }
    }
}

// MARK: Chat

private struct ChatLine: Identifiable {
    let id = UUID()
    let mine: Bool
    var text: String
}

struct ChatView: View {
    @EnvironmentObject var client: FrigateClient
    @State private var lines: [ChatLine] = []
    @State private var history: [Any] = []
    @State private var input = ""
    @State private var error: String?
    @State private var task: Task<Void, Never>?

    private var on: Bool {
        client.config["genai"].object.values.contains { $0["roles"].strings.contains("chat") }
    }
    private var busy: Bool { task != nil }

    var body: some View {
        VStack(spacing: 8) {
            if !on {
                EmptyState(symbol: "bubble.left.and.bubble.right", title: "Chat needs an AI provider",
                           note: "Set one up under genai in the configuration and give it the chat role.")
                Spacer()
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            if lines.isEmpty {
                                Note("Ask about what your cameras saw, for example “Who came to the door today?”")
                                    .padding(.top, 20)
                            }
                            ForEach(lines) { line in bubble(line).id(line.id) }
                            if let error { Note(error, color: Theme.danger) }
                        }
                        .padding(.horizontal, 16).padding(.vertical, 8)
                    }
                    .onChange(of: lines.last?.text) {
                        if let last = lines.last { reader.scrollTo(last.id, anchor: .bottom) }
                    }
                }
                HStack(spacing: 8) {
                    TextField("Ask something", text: $input, axis: .vertical)
                        .lineLimit(1...4)
                        .padding(.horizontal, 12).padding(.vertical, 10)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
                    Button {
                        if busy { task?.cancel(); task = nil } else { send() }
                    } label: {
                        Image(systemName: busy ? "stop.fill" : "arrow.up")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(Color(hex: 0x14082C))
                            .frame(width: 40, height: 40)
                            .background(Theme.accent, in: Circle())
                    }
                    .disabled(!busy && input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel(busy ? "Stop" : "Send")
                }
                .padding(.horizontal, 16).padding(.bottom, 8)
            }
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Chat")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { task?.cancel(); task = nil; lines = []; history = []; error = nil } label: { Image(systemName: "square.and.pencil") }
                    .accessibilityLabel("New chat")
                    .disabled(lines.isEmpty)
            }
        }
        .onDisappear { task?.cancel() }
    }

    private func bubble(_ line: ChatLine) -> some View {
        HStack {
            if line.mine { Spacer(minLength: 40) }
            Group {
                if line.text.isEmpty {
                    ProgressView()
                } else if let rich = try? AttributedString(markdown: line.text,
                                                           options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
                    Text(rich)
                } else {
                    Text(line.text)
                }
            }
            .font(.system(size: 14))
            .textSelection(.enabled)
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(line.mine ? Theme.selected : Theme.card, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(line.mine ? Theme.accent.opacity(0.5) : Theme.line))
            if !line.mine { Spacer(minLength: 40) }
        }
    }

    private func send() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        input = ""
        error = nil
        lines.append(ChatLine(mine: true, text: text))
        lines.append(ChatLine(mine: false, text: ""))
        history.append(["role": "user", "content": text])
        let body: [String: Any] = ["messages": history, "stream": true, "max_tool_iterations": 10]
        task = Task {
            do {
                for try await line in client.streamLines("api/chat/completion", body) {
                    guard let part = JSON.parse(line) else { continue }
                    switch part["type"].string ?? "" {
                    case "content":
                        if let last = lines.indices.last { lines[last].text += part["delta"].string ?? "" }
                    case "messages":
                        history = part["messages"].array.map { $0.any }
                    case "error":
                        error = part["error"].string ?? "The AI provider gave an error."
                    default:
                        break
                    }
                }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
            if let last = lines.last, !last.mine, last.text.isEmpty { lines.removeLast() }
            task = nil
        }
    }
}
