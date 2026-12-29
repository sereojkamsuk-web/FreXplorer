import SwiftUI
import AVKit

/// Still image that refreshes itself; stops when off screen.
struct Snapshot: View {
    @EnvironmentObject var client: FrigateClient
    let camera: String
    var interval: Double = 5
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            Color.black
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else if failed {
                Image(systemName: "video.slash").foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .task(id: camera) {
            while !Task.isCancelled {
                if let data = try? await client.data("api/\(camera)/latest.jpg", ["h": "720"]) {
                    image = UIImage(data: data)
                    failed = false
                } else {
                    failed = true
                }
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }
}

struct CamerasView: View {
    @EnvironmentObject var client: FrigateClient

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 320))], spacing: 12) {
                    ForEach(client.cameras, id: \.self) { camera in
                        NavigationLink { LiveView(camera: camera) } label: {
                            Snapshot(camera: camera)
                                .overlay(alignment: .bottomLeading) {
                                    Text(camera.pretty).font(.caption.bold())
                                        .padding(6).background(.ultraThinMaterial, in: Capsule()).padding(8)
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding()
            }
            .navigationTitle("Cameras")
        }
    }
}

struct LiveView: View {
    @EnvironmentObject var client: FrigateClient
    let camera: String
    @State private var player: AVPlayer?

    var body: some View {
        VStack {
            if let player {
                VideoPlayer(player: player).aspectRatio(16 / 9, contentMode: .fit)
            } else {
                Snapshot(camera: camera, interval: 0.5)
                Text("Refreshing stills. Add a go2rtc address in Server for video with sound.")
                    .font(.footnote).foregroundStyle(.secondary).padding()
            }
            Spacer()
        }
        .navigationTitle(camera.pretty)
        .onAppear {
            if let item = client.liveItem(camera: camera) {
                player = AVPlayer(playerItem: item)
                player?.play()
            }
        }
        .onDisappear { player?.pause(); player = nil }
    }
}

extension String {
    var pretty: String { replacingOccurrences(of: "_", with: " ").capitalized }
}
