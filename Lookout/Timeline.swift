import SwiftUI

/// Footage and motion on top, alerts and detections in the lower part.
struct Timeline: View {
    @EnvironmentObject var client: FrigateClient
    @ObservedObject var model: HistoryModel
    @State private var dragStart: Double?
    @State private var startHandle: Bool?
    /// The zoom when two fingers came down, while pinching.
    @State private var pinchStart: Double?
    /// A pinch happened during this touch, so lifting the fingers doesn't jump or play.
    @State private var pinched = false

    var body: some View {
        GeometryReader { geo in
            Canvas { context, size in draw(context, size) }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { changed($0, width: geo.size.width) }
                    .onEnded { ended($0, width: geo.size.width) })
                // Two fingers: pinch out to see less time, in to see more, around the playhead.
                .simultaneousGesture(MagnifyGesture()
                    .onChanged { value in
                        if pinchStart == nil {
                            pinchStart = model.window
                            pinched = true
                            // Undo any sliding the first finger started.
                            if let dragStart { model.center = dragStart }
                            model.scrubbing = false
                        }
                        let wanted = (pinchStart ?? model.window) / max(Double(value.magnification), 0.01)
                        model.setWindow(min(max(wanted, ZoomPill.narrowest), ZoomPill.widest).rounded())
                    }
                    .onEnded { _ in pinchStart = nil })
        }
        .frame(height: 37)
        .accessibilityElement()
        .accessibilityLabel("Timeline at \(clock(model.center))")
        .accessibilityAdjustableAction { direction in
            Task { await model.skip(direction == .increment ? 30 : -30, client) }
        }
    }

    private func time(at x: CGFloat, width: CGFloat) -> Double {
        model.center + (Double(x / max(width, 1)) - 0.5) * model.window
    }

    private func changed(_ drag: DragGesture.Value, width: CGFloat) {
        if pinched { return }
        if let selection = model.selection {
            let touched = time(at: drag.location.x, width: width)
            if startHandle == nil {
                let origin = time(at: drag.startLocation.x, width: width)
                startHandle = abs(origin - selection.lowerBound) < abs(origin - selection.upperBound)
            }
            model.drag(handle: startHandle ?? true, to: touched)
        } else {
            if dragStart == nil { dragStart = model.center }
            model.scrubbing = true
            let moved = Double(drag.translation.width / max(width, 1)) * model.window
            model.center = min((dragStart ?? model.center) - moved, model.now)
        }
    }

    private func ended(_ drag: DragGesture.Value, width: CGFloat) {
        startHandle = nil
        model.scrubbing = false
        if pinched {
            pinched = false
            dragStart = nil
            return
        }
        guard model.selection == nil else { return }
        let tapped = abs(drag.translation.width) < 4
        let target = tapped ? time(at: drag.location.x, width: width) : model.center
        dragStart = nil
        if target >= model.now - 5 {
            model.goLive()
        } else {
            Task { await model.play(at: target, client) }
        }
    }

    private func draw(_ context: GraphicsContext, _ size: CGSize) {
        let low = model.center - model.window / 2
        let scale = size.width / model.window
        func x(_ t: Double) -> CGFloat { CGFloat((t - low) * scale) }
        // Square pieces with small rounded corners.
        func piece(_ a: Double, _ b: Double, y: CGFloat, height: CGFloat, color: Color, minimum: CGFloat) {
            let left = x(a), right = x(b)
            guard right > 0, left < size.width else { return }
            let rect = CGRect(x: left, y: y, width: max(minimum, right - left), height: height)
            context.fill(Path(roundedRect: rect, cornerRadius: min(3, height / 2, rect.width / 2)), with: .color(color))
        }
        // Neighbouring segments are joined so long ranges stay quick to draw.
        func runs(_ list: [Segment]) -> [(Double, Double)] {
            var result: [(Double, Double)] = []
            for s in list {
                if let last = result.last, s.start_time - last.1 < 2 {
                    result[result.count - 1].1 = max(last.1, s.end_time)
                } else {
                    result.append((s.start_time, s.end_time))
                }
            }
            return result
        }

        let top: CGFloat = 3, upper: CGFloat = 20, lane: CGFloat = 26, laneHeight: CGFloat = 9
        for (a, b) in runs(model.segments) {
            piece(a, b, y: top, height: upper, color: Theme.footage, minimum: 2)
        }
        for (a, b) in runs(model.segments.filter { ($0.motion ?? 0) > 0 }) {
            piece(a, b, y: top, height: upper, color: Theme.text, minimum: 2)
        }
        piece(low, min(low + model.window, model.now), y: lane, height: laneHeight, color: Theme.line, minimum: 0)
        for item in model.reviews where item.camera == model.camera {
            piece(item.start_time, item.end_time ?? model.now, y: lane, height: laneHeight, color: item.color, minimum: 6)
        }

        if let selection = model.selection {
            // Red to delete, cyan to share or export.
            let tint = model.purpose == .delete ? Theme.danger : Theme.share
            let left = x(selection.lowerBound), right = x(selection.upperBound)
            let box = Path(roundedRect: CGRect(x: left, y: 2, width: max(2, right - left), height: size.height - 4), cornerRadius: 4)
            context.fill(box, with: .color(tint.opacity(0.3)))
            context.stroke(box, with: .color(tint), lineWidth: 2)
            for edge in [left, right] {
                let handle = CGRect(x: edge - 4, y: 8, width: 8, height: 21)
                context.fill(Path(roundedRect: handle, cornerRadius: 4), with: .color(tint))
            }
        } else {
            let middle = size.width / 2
            var head = Path()
            head.addRect(CGRect(x: middle - 1, y: 0, width: 2, height: size.height))
            head.move(to: CGPoint(x: middle - 6, y: 0))
            head.addLine(to: CGPoint(x: middle + 6, y: 0))
            head.addLine(to: CGPoint(x: middle, y: 7))
            head.closeSubpath()
            head.move(to: CGPoint(x: middle - 6, y: size.height))
            head.addLine(to: CGPoint(x: middle + 6, y: size.height))
            head.addLine(to: CGPoint(x: middle, y: size.height - 7))
            head.closeSubpath()
            context.fill(head, with: .color(Theme.accent))
        }
    }
}
