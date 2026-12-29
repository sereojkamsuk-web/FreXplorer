import SwiftUI

/// Pan, tilt and zoom for cameras set up with ONVIF. Hold an arrow to move; let go to stop.
struct PTZPad: View {
    @EnvironmentObject var client: FrigateClient
    let camera: String
    @State private var features: [String] = []
    @State private var presets: [String] = []
    @State private var loaded = false

    private var canZoom: Bool { features.contains { $0.hasPrefix("zoom") } }

    var body: some View {
        VStack(spacing: 18) {
            Text("Move \(client.title(camera))").font(.headline).padding(.top, 18)
            VStack(spacing: 8) {
                hold("chevron.up", "Up", "MOVE_UP")
                HStack(spacing: 8) {
                    hold("chevron.left", "Left", "MOVE_LEFT")
                    Circle().fill(Theme.key).frame(width: 64, height: 64)
                    hold("chevron.right", "Right", "MOVE_RIGHT")
                }
                hold("chevron.down", "Down", "MOVE_DOWN")
            }
            if canZoom {
                HStack(spacing: 24) {
                    hold("minus.magnifyingglass", "Zoom out", "ZOOM_OUT")
                    hold("plus.magnifyingglass", "Zoom in", "ZOOM_IN")
                }
            }
            if !presets.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(presets, id: \.self) { preset in
                            Pill(title: preset.pretty) { send("preset_\(preset)") }
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
            if loaded && features.isEmpty {
                Note("The camera did not say what it can do. The arrows may still work.")
                    .padding(.horizontal, 16)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .background(Theme.card)
        .task {
            if let info = try? await client.json("api/\(camera)/ptz/info") {
                features = info["features"].strings
                presets = info["presets"].strings
            }
            loaded = true
        }
    }

    private func send(_ command: String) {
        client.socket.publish("\(camera)/ptz", command)
    }

    private func hold(_ symbol: String, _ label: String, _ command: String) -> some View {
        HoldButton(symbol: symbol, label: label, start: { send(command) }, stop: { send("STOP") })
    }
}

/// Acts while pressed: start on touch down, stop on release.
struct HoldButton: View {
    let symbol: String
    let label: String
    let start: () -> Void
    let stop: () -> Void
    @State private var down = false

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 22, weight: .semibold))
            .foregroundStyle(Theme.text)
            .frame(width: 64, height: 64)
            .background(down ? Theme.selected : Theme.key, in: Circle())
            .overlay(Circle().strokeBorder(down ? Theme.accent : Theme.line, lineWidth: 1.5))
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in if !down { down = true; start() } }
                .onEnded { _ in down = false; stop() })
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                start()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { stop() }
            }
    }
}
