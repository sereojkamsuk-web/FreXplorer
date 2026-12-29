import SwiftUI
import AVKit

/// Still image that refreshes itself; stops when off screen.
struct Snapshot: View {
    @EnvironmentObject var client: FrigateClient
    let camera: String
    var interval: Double = 5
    var fill = false
    var paused = false
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            Color.black
            if let image {
                Color.clear.overlay {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: fill ? .fill : .fit)
                }
                .clipped()
            } else if failed {
                Image(systemName: "video.slash").foregroundStyle(Theme.muted)
            } else {
                ProgressView()
            }
        }
        .task(id: "\(camera)|\(paused)") {
            while !Task.isCancelled && !paused {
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

struct Thumbnail: View {
    @EnvironmentObject var client: FrigateClient
    let path: String?
    var width: CGFloat = 84
    var height: CGFloat = 52
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Theme.key
            if let image { Image(uiImage: image).resizable().scaledToFill() }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 11))
        .task(id: path) {
            image = nil
            guard let path else { return }
            let relative = path.replacingOccurrences(of: "/media/frigate/", with: "")
            if let data = try? await client.data(relative) { image = UIImage(data: data) }
        }
    }
}

struct PlayerView: UIViewRepresentable {
    let player: AVPlayer
    /// Fills the frame (cropping the edges) instead of showing the whole picture.
    var fill = false

    final class Surface: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.backgroundColor = .black
        view.playerLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        view.playerLayer.player = player
        // Taps go to the SwiftUI view around it, such as a camera tile.
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: Surface, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
        let gravity: AVLayerVideoGravity = fill ? .resizeAspectFill : .resizeAspect
        if view.playerLayer.videoGravity != gravity { view.playerLayer.videoGravity = gravity }
    }
}

struct FullScreenVideo<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    @ViewBuilder let content: Content

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.headline).foregroundStyle(.white)
                    .frame(width: 44, height: 44).background(.ultraThinMaterial, in: Circle())
            }
            .padding()
            .accessibilityLabel("Close full screen")
        }
    }
}

struct ShareFile: Identifiable {
    let url: URL
    var id: String { url.path }
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
