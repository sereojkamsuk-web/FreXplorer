import SwiftUI

/// Pinch to zoom a picture up to 6×, drag with one finger to look around while zoomed,
/// and double-tap for 2× on that spot or back to the whole picture (2.63).
/// While zoomed, a label shows how far in and a small map shows the part being looked at.
struct PinchZoom: ViewModifier {
    /// Zoom goes back to the whole picture when this changes (another stream).
    var resetKey: Int = 0
    /// The camera whose still picture fills the small map; no map without one.
    var mapCamera: String? = nil
    var maximum: CGFloat = 6

    @State private var zoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var pinchStart: (zoom: CGFloat, offset: CGSize)?
    @State private var dragStart: CGSize?

    func body(content: Content) -> some View {
        GeometryReader { geo in
            let size = geo.size
            content
                .frame(width: size.width, height: size.height)
                .scaleEffect(zoom)
                .offset(offset)
                .frame(width: size.width, height: size.height)
                .clipped()
                .contentShape(Rectangle())
                .gesture(MagnifyGesture()
                    .onChanged { value in
                        let start = pinchStart ?? (zoom, offset)
                        if pinchStart == nil { pinchStart = start }
                        let newZoom = min(max(start.zoom * value.magnification, 1), maximum)
                        // Keep the spot between the fingers where it is.
                        let anchor = CGSize(width: value.startLocation.x - size.width / 2, height: value.startLocation.y - size.height / 2)
                        let ratio = newZoom / start.zoom
                        zoom = newZoom
                        offset = clamp(CGSize(width: anchor.width - (anchor.width - start.offset.width) * ratio,
                                              height: anchor.height - (anchor.height - start.offset.height) * ratio), newZoom, size)
                    }
                    .onEnded { _ in
                        pinchStart = nil
                        if zoom < 1.05 { withAnimation(.snappy) { zoom = 1; offset = .zero } }
                    })
                .simultaneousGesture(DragGesture(minimumDistance: 4)
                    .onChanged { value in
                        guard zoom > 1, pinchStart == nil else { return }
                        let start = dragStart ?? offset
                        if dragStart == nil { dragStart = start }
                        offset = clamp(CGSize(width: start.width + value.translation.width,
                                              height: start.height + value.translation.height), zoom, size)
                    }
                    .onEnded { _ in dragStart = nil },
                    including: zoom > 1 ? .all : .subviews)
                .onTapGesture(count: 2) { location in
                    withAnimation(.snappy) {
                        if zoom > 1 {
                            zoom = 1
                            offset = .zero
                        } else {
                            zoom = 2
                            offset = clamp(CGSize(width: size.width / 2 - location.x, height: size.height / 2 - location.y), 2, size)
                        }
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if zoom > 1.01 {
                        Text(String(format: "%.1f×", zoom))
                            .font(.system(size: 12, weight: .heavy).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9).padding(.vertical, 3)
                            .background(.black.opacity(0.65), in: Capsule())
                            .padding(8)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if zoom > 1.01, let mapCamera { map(mapCamera, size) }
                }
                .accessibilityZoomAction { action in
                    withAnimation(.snappy) {
                        zoom = action.direction == .zoomIn ? min(zoom + 1, maximum) : max(zoom - 1, 1)
                        offset = zoom == 1 ? .zero : clamp(offset, zoom, size)
                    }
                }
                .accessibilityValue(zoom > 1.01 ? String(format: "Zoomed in %.1f times", zoom) : "")
        }
        .onChange(of: resetKey) {
            zoom = 1
            offset = .zero
        }
    }

    /// Stops the picture at its edges.
    private func clamp(_ value: CGSize, _ zoom: CGFloat, _ size: CGSize) -> CGSize {
        let x = (zoom - 1) * size.width / 2, y = (zoom - 1) * size.height / 2
        return CGSize(width: min(max(value.width, -x), x), height: min(max(value.height, -y), y))
    }

    /// The whole picture, small, with a box round the part on screen.
    private func map(_ camera: String, _ size: CGSize) -> some View {
        let width: CGFloat = 64
        let height = max(24, min(80, width * size.height / max(size.width, 1)))
        let boxWidth = width / zoom, boxHeight = height / zoom
        let middleX = 0.5 - offset.width / (zoom * size.width), middleY = 0.5 - offset.height / (zoom * size.height)
        return ZStack(alignment: .topLeading) {
            Snapshot(camera: camera, interval: 5, fill: true)
                .frame(width: width, height: height)
            Rectangle()
                .fill(Theme.accent.opacity(0.15))
                .overlay(Rectangle().strokeBorder(Theme.accent, lineWidth: 1.5))
                .frame(width: boxWidth, height: boxHeight)
                .offset(x: middleX * width - boxWidth / 2, y: middleY * height - boxHeight / 2)
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.white.opacity(0.5)))
        .padding(8)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
