import SwiftUI
import AVKit

struct ReviewView: View {
    @EnvironmentObject var client: FrigateClient
    @State private var items: [ReviewItem] = []
    @State private var severity = "alert"
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if let error { Text(error).foregroundStyle(.red) }
                ForEach(items.filter { $0.severity == severity }) { item in
                    NavigationLink { ReviewPlayer(item: item) } label: { row(item) }
                }
            }
            .navigationTitle("Last 24 hours")
            .toolbar {
                Picker("Type", selection: $severity) {
                    Text("Alerts").tag("alert")
                    Text("Detections").tag("detection")
                }
                .pickerStyle(.segmented)
            }
            .refreshable { await load() }
            .task { await load() }
        }
    }

    private func row(_ item: ReviewItem) -> some View {
        HStack {
            Thumbnail(path: item.thumb_path)
            VStack(alignment: .leading) {
                Text(item.data?.objects?.joined(separator: ", ").pretty ?? "Activity").font(.headline)
                Text(item.camera.pretty)
                Text(Date(timeIntervalSince1970: item.start_time), format: .dateTime.weekday().hour().minute().second())
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if item.has_been_reviewed != true { Circle().fill(.blue).frame(width: 8, height: 8) }
        }
    }

    private func load() async {
        do {
            items = try await client.reviews(hours: 24).sorted { $0.start_time > $1.start_time }
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}

struct Thumbnail: View {
    @EnvironmentObject var client: FrigateClient
    let path: String?
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color.gray.opacity(0.2)
            if let image { Image(uiImage: image).resizable().scaledToFill() }
        }
        .frame(width: 90, height: 56)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .task {
            guard let path else { return }
            let relative = path.replacingOccurrences(of: "/media/frigate/", with: "")
            if let data = try? await client.data(relative) { image = UIImage(data: data) }
        }
    }
}

struct ReviewPlayer: View {
    @EnvironmentObject var client: FrigateClient
    let item: ReviewItem
    @State private var player = AVPlayer()

    var body: some View {
        VideoPlayer(player: player)
            .navigationTitle(item.camera.pretty)
            .task {
                let end = item.end_time ?? Date().timeIntervalSince1970
                if let video = try? client.recordingItem(camera: item.camera, from: item.start_time - 5, to: end + 5) {
                    player.replaceCurrentItem(with: video)
                    player.play()
                    try? await client.markReviewed(item.id)
                }
            }
            .onDisappear { player.pause() }
    }
}
