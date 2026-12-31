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

    /// Room above the bar for the pin heads and below it for their times.
    private var above: CGFloat { model.pinning ? 22 : 0 }
    private var below: CGFloat { model.pinning ? 14 : 0 }
    private let bar: CGFloat = 37

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                Color.clear.frame(height: above)
                Canvas { context, size in draw(context, size) }
                    .frame(height: bar)
                Color.clear.frame(height: below)
            }
            .overlay(alignment: .topLeading) {
                if model.pinning { pins(width: geo.size.width) }
            }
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
                        model.scrubFrom = nil
                    }
                    let wanted = (pinchStart ?? model.window) / max(Double(value.magnification), 0.01)
                    model.setWindow(min(max(wanted, ZoomPill.narrowest), ZoomPill.widest).rounded())
                }
                .onEnded { _ in pinchStart = nil })
        }
        .frame(height: bar + above + below)
        .animation(.snappy(duration: 0.2), value: model.pinning)
        .accessibilityElement()
        .accessibilityLabel(model.pinning
            ? "Pin 1 at \(clock(model.pinOne)), pin 2 at \(clock(model.pinTwo))"
            : "Timeline at \(clock(model.center))")
        .accessibilityHint(model.pinning ? "Swipe up or down to move pin 2 by 5 seconds" : "")
        .accessibilityAdjustableAction { direction in
            if model.pinning {
                model.nudgePin(by: direction == .increment ? 5 : -5)
            } else {
                Task { await model.skip(direction == .increment ? 30 : -30, client) }
            }
        }
    }

    private func x(_ t: Double, width: CGFloat) -> CGFloat {
        CGFloat((t - (model.center - model.window / 2)) / model.window) * width
    }

    /// Pin heads with numbers, stems down through the bar, and each pin's time under the bar.
    /// The left pin's time sits left of its stem and the right one's right of it, so they never overlap.
    @ViewBuilder private func pins(width: CGFloat) -> some View {
        let one = x(model.pinOne, width: width), two = x(model.pinTwo, width: width)
        ZStack(alignment: .topLeading) {
            pin(1, at: one, leftSide: one <= two, width: width)
            pin(2, at: two, leftSide: two < one, width: width)
        }
        .frame(width: width, height: bar + above + below, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    @ViewBuilder private func pin(_ number: Int, at position: CGFloat, leftSide: Bool, width: CGFloat) -> some View {
        if position >= -1 && position <= width + 1 {
            let dragging = model.draggingPin == number
            let time = number == 1 ? model.pinOne : model.pinTwo
            Rectangle().fill(Theme.share)
                .frame(width: 2, height: bar + 4)
                .position(x: position, y: above + bar / 2)
            Text("\(number)")
                .font(.system(size: 11, weight: .heavy).monospacedDigit())
                .foregroundStyle(number == 1 ? Theme.onShare : Theme.share)
                .frame(width: 19, height: 19)
                .background(Circle().fill(number == 1 ? Theme.share : Theme.card))
                .overlay(Circle().strokeBorder(Theme.share, lineWidth: 2))
                .background(Circle().fill(Theme.share.opacity(dragging ? 0.3 : 0)).frame(width: 30, height: 30))
                .scaleEffect(dragging ? 1.15 : 1)
                .position(x: position, y: 10)
            Text(clock(time))
                .font(.system(size: 9, weight: .bold).monospacedDigit())
                .foregroundStyle(Theme.share)
                .fixedSize()
                .frame(width: 56, alignment: leftSide ? .trailing : .leading)
                .position(x: min(max(leftSide ? position - 31 : position + 31, 28), width - 28),
                          y: above + bar + 7)
        }
    }

    private func time(at x: CGFloat, width: CGFloat) -> Double {
        model.center + (Double(x / max(width, 1)) - 0.5) * model.window
    }

    private func changed(_ drag: DragGesture.Value, width: CGFloat) {
        if pinched { return }
        if model.pinning {
            // The pin nearer to where the finger came down follows it; pin 2 when they're equally near.
            let touched = time(at: drag.location.x, width: width)
            if model.draggingPin == nil {
                let origin = time(at: drag.startLocation.x, width: width)
                model.draggingPin = abs(origin - model.pinOne) < abs(origin - model.pinTwo) ? 1 : 2
            }
            model.movePin(model.draggingPin ?? 2, to: touched)
        } else if let selection = model.selection {
            let touched = time(at: drag.location.x, width: width)
            if startHandle == nil {
                let origin = time(at: drag.startLocation.x, width: width)
                startHandle = abs(origin - selection.lowerBound) < abs(origin - selection.upperBound)
            }
            model.drag(handle: startHandle ?? true, to: touched)
        } else {
            if dragStart == nil {
                dragStart = model.center
                model.scrubFrom = model.center
            }
            model.scrubbing = true
            let moved = Double(drag.translation.width / max(width, 1)) * model.window
            model.center = min((dragStart ?? model.center) - moved, model.now)
        }
    }

    private func ended(_ drag: DragGesture.Value, width: CGFloat) {
        startHandle = nil
        model.draggingPin = nil
        model.scrubbing = false
        model.scrubFrom = nil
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

        // While sliding: the stretch from where the slide started to the playhead, with a dashed line at the start (2.61).
        if let from = model.scrubFrom, abs(model.center - from) >= 1 {
            let start = x(from), middle = size.width / 2
            let left = min(start, middle), right = max(start, middle)
            if right > 0 && left < size.width {
                let band = Path(roundedRect: CGRect(x: left, y: 1, width: right - left, height: size.height - 2), cornerRadius: 4)
                context.fill(band, with: .color(Theme.accent.opacity(0.25)))
            }
            if start >= -2 && start <= size.width + 2 {
                var line = Path()
                line.move(to: CGPoint(x: start, y: 0))
                line.addLine(to: CGPoint(x: start, y: size.height))
                context.stroke(line, with: .color(Theme.accent), style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
                context.fill(Path(ellipseIn: CGRect(x: start - 3.5, y: -1, width: 7, height: 7)), with: .color(Theme.accent))
            }
        }

        if model.pinning, let selection = model.selection {
            // The part between the pins is shaded; the pins themselves are drawn over the bar.
            let left = x(selection.lowerBound), right = x(selection.upperBound)
            let band = Path(roundedRect: CGRect(x: left, y: 1, width: max(2, right - left), height: size.height - 2), cornerRadius: 3)
            context.fill(band, with: .color(Theme.share.opacity(0.28)))
        } else if let selection = model.selection {
            // Red to delete.
            let tint = Theme.danger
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
