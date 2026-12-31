import SwiftUI
import AVFoundation

/// What a part chosen on the timeline is for.
enum SelectionPurpose {
    case delete, share, export
}

struct DeletePlan: Identifiable {
    let id = UUID()
    let camera: String
    let from: Double     // what is sent to the server
    let to: Double
    let first: Double    // what will actually disappear
    let last: Double
    let count: Int
}

/// A stretch of wall clock time and where it sits inside the playing video.
/// Frigate joins the recorded segments together and leaves the gaps out.
private struct Piece {
    let start: Double
    let length: Double
    let offset: Double
}

@MainActor
final class HistoryModel: ObservableObject {
    @Published var camera = ""
    @Published var center = Date().timeIntervalSince1970
    @Published var window: Double = 3600
    @Published var isLive = true
    @Published var paused = false
    @Published var speed: Float = 1
    @Published var segments: [Segment] = []
    @Published var reviews: [ReviewItem] = []
    @Published var selection: ClosedRange<Double>?
    @Published var purpose: SelectionPurpose = .delete
    /// Sharing and exporting choose their part with two pins: pin 1 starts at the playhead,
    /// pin 2 moves freely. The selection is always the stretch between them.
    @Published var pinOne: Double = 0
    @Published var pinTwo: Double = 0
    /// The pin last touched, whose moment the video shows.
    @Published var activePin = 1
    @Published var draggingPin: Int?
    /// A clip is being downloaded to share.
    @Published var preparing = false
    @Published var plan: DeletePlan?
    @Published var message: String?
    @Published var busy = false
    var scrubbing = false
    /// Where a slide of the bar started, so the bar and the video can show how far it has gone (2.61).
    @Published var scrubFrom: Double?

    let player = AVPlayer()
    private var pieces: [Piece] = []
    private var chunkEnd: Double = 0
    private var observer: Any?
    private var generation = 0

    var now: Double { Date().timeIntervalSince1970 }

    init() {
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
                                                  queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds) }
        }
    }

    // MARK: Data

    var dataKey: String { "\(camera)|\(Int(window))|\(Int(center / max(window / 2, 300)))" }

    func load(_ client: FrigateClient) async {
        let cam = camera
        guard !cam.isEmpty else { return }
        let (from, to) = (center - window, min(center + window, now))
        do {
            let found = try await client.segments(camera: cam, from: from, to: to)
            let items = try await client.reviews(after: center - max(window, 43200), before: min(center + max(window, 43200), now))
            if Task.isCancelled || cam != camera { return }
            segments = found.sorted { $0.start_time < $1.start_time }
            reviews = items
        } catch {
            if !Task.isCancelled { message = error.localizedDescription }
        }
    }

    func show(camera new: String) {
        guard new != camera else { return }
        stop()
        camera = new
        segments = []
        selection = nil
        plan = nil
        message = nil
    }

    // MARK: Playback

    func goLive() {
        stop()
        isLive = true
        center = now
        selection = nil
        message = nil
    }

    private func stop() {
        generation += 1
        player.pause()
        player.replaceCurrentItem(with: nil)
        pieces = []
    }

    func play(at time: Double, _ client: FrigateClient) async {
        stop()
        let mine = generation
        let start = min(time, now - 5).rounded(.down)
        isLive = false
        paused = false
        center = start
        message = nil
        let cam = camera
        do {
            var from = start
            var to = min(from + 1800, now).rounded(.up)
            var found = try await client.segments(camera: cam, from: from, to: to)
            if found.isEmpty, let next = segments.first(where: { $0.start_time > from }) {
                from = next.start_time.rounded(.down)
                to = min(from + 1800, now).rounded(.up)
                found = try await client.segments(camera: cam, from: from, to: to)
            }
            if mine != generation { return }
            guard !found.isEmpty else { message = "Nothing recorded at that time."; return }
            var offset = 0.0
            pieces = found.sorted { $0.start_time < $1.start_time }.compactMap { segment in
                let begin = max(segment.start_time, from)
                let length = min(segment.end_time, to) - begin
                guard length > 0 else { return nil }
                defer { offset += length }
                return Piece(start: begin, length: length, offset: offset)
            }
            let item = try await client.recordingItem(camera: cam, from: from, to: to)
            if mine != generation { return }
            chunkEnd = to
            player.replaceCurrentItem(with: item)
            applyRate()
        } catch {
            if mine == generation { message = error.localizedDescription }
        }
    }

    private func wall(_ playerTime: Double) -> Double? {
        if let piece = pieces.first(where: { playerTime < $0.offset + $0.length }) {
            return piece.start + max(0, playerTime - piece.offset)
        }
        return pieces.last.map { $0.start + $0.length }
    }

    private func playerTime(_ time: Double) -> Double? {
        guard let first = pieces.first, time >= first.start else { return nil }
        for piece in pieces {
            if time < piece.start { return piece.offset }
            if time <= piece.start + piece.length { return piece.offset + time - piece.start }
        }
        return nil
    }

    func skip(_ seconds: Double, _ client: FrigateClient) async {
        let target = center + seconds
        if !isLive, let position = playerTime(target) {
            center = target
            await player.seek(to: CMTime(seconds: position, preferredTimescale: 600),
                              toleranceBefore: .zero, toleranceAfter: .zero)
        } else if target < now - 5 {
            await play(at: target, client)
        } else {
            goLive()
        }
    }

    func clip(forward: Bool, _ client: FrigateClient) async {
        let mine = reviews.filter { $0.camera == camera }.sorted { $0.start_time < $1.start_time }
        let found = forward
            ? mine.first { $0.start_time - 2 > center + 1 }
            : mine.last { $0.start_time < center - 5 }
        guard let found else { message = forward ? "No later clip." : "No earlier clip."; return }
        await play(at: found.start_time - 2, client)
    }

    func togglePause() {
        paused.toggle()
        if paused { player.pause() } else { applyRate() }
    }

    func setSpeed(_ value: Float) {
        speed = value
        if !paused { applyRate() }
    }

    private var rate: Float {
        if speed <= 2 || player.currentItem?.canPlayFastForward == true { return speed }
        return 2
    }

    private func applyRate() {
        player.defaultRate = rate
        if !paused { player.rate = rate }
    }

    private func tick(_ time: Double) {
        guard !isLive, !paused, selection == nil, !scrubbing,
              player.timeControlStatus == .playing, let at = wall(time) else { return }
        center = at
        if player.rate != rate { applyRate() }
        // Streams that cannot play faster than 2x are stepped forward instead.
        if speed > 2 && rate == 2 {
            player.seek(to: CMTime(seconds: time + Double(speed - 2) * 0.5, preferredTimescale: 600))
        }
    }

    func finished(_ item: AVPlayerItem, _ client: FrigateClient) async {
        guard item === player.currentItem else { return }
        if chunkEnd < now - 15 { await play(at: chunkEnd, client) } else { goLive() }
    }

    // MARK: Selecting and deleting

    func startSelecting(_ purpose: SelectionPurpose = .delete) {
        player.pause()
        paused = true
        message = nil
        self.purpose = purpose
        if purpose == .delete {
            let end = min(center + window * 0.1, now)
            selection = (end - window * 0.2)...end
            return
        }
        // Pin 1 goes where you were watching and pin 2 a minute later (a minute earlier when that
        // would be in the future), zoomed so a minute fills at least a tenth of the timeline.
        let at = (isLive ? now : min(center, now)).rounded()
        pinOne = at
        pinTwo = at + 60 <= now ? at + 60 : at - 60
        activePin = 1
        draggingPin = nil
        if window > 600 {
            window = ZoomPill.steps.map(\.0).last { $0 <= 600 } ?? ZoomPill.steps[0].0
        }
        updatePinnedSelection()
    }

    var pinning: Bool { selection != nil && purpose != .delete }

    private func updatePinnedSelection() {
        let low = min(pinOne, pinTwo), high = max(pinOne, pinTwo)
        selection = low...max(high, low + 1)
    }

    /// Moves a pin to a moment on the timeline and shows that moment in the video.
    func movePin(_ number: Int, to time: Double) {
        let value = min(time, now).rounded()
        if number == 1 { pinOne = value } else { pinTwo = value }
        activePin = number
        updatePinnedSelection()
        show(moment: value)
    }

    /// Nudges pin 2, for VoiceOver.
    func nudgePin(by seconds: Double) {
        movePin(2, to: pinTwo + seconds)
    }

    private func show(moment time: Double) {
        guard !isLive, let position = playerTime(time) else { return }
        let tolerance = CMTime(seconds: 0.2, preferredTimescale: 600)
        player.seek(to: CMTime(seconds: position, preferredTimescale: 600),
                    toleranceBefore: tolerance, toleranceAfter: tolerance)
    }

    /// Moves whichever end of the selection is nearer to the finger.
    func drag(handle isStart: Bool, to time: Double) {
        guard let current = selection else { return }
        let value = min(time, now).rounded()
        if isStart {
            selection = min(value, current.upperBound - 1)...current.upperBound
        } else {
            selection = current.lowerBound...max(value, current.lowerBound + 1)
        }
    }

    func setWindow(_ value: Double) {
        window = value
        // Pins stay on their times when zooming.
        guard let current = selection, purpose == .delete else { return }
        let low = max(current.lowerBound, center - value / 2)
        let high = min(current.upperBound, center + value / 2, now)
        selection = high - low >= 1 ? low...high : (center - value * 0.1)...min(center + value * 0.1, now)
    }

    /// Asks the server what overlaps the selection, using the same rule as its delete.
    func preparePlan(_ client: FrigateClient) async {
        guard let selection, !camera.isEmpty else { return }
        busy = true
        defer { busy = false }
        let (cam, a, b) = (camera, selection.lowerBound, min(selection.upperBound, now))
        guard a < b else { message = "That time is in the future."; return }
        do {
            let hit = try await client.segments(camera: cam, from: a, to: b)
            guard cam == camera else { return }
            guard let first = hit.map(\.start_time).min(), let last = hit.map(\.end_time).max() else {
                message = "Nothing recorded in that selection."
                return
            }
            plan = DeletePlan(camera: cam, from: a, to: b, first: first, last: last, count: hit.count)
        } catch { message = error.localizedDescription }
    }

    func delete(_ plan: DeletePlan, _ client: FrigateClient, also: [String] = []) async {
        self.plan = nil
        busy = true
        defer { busy = false }
        stop()
        do {
            var reply = try await client.deleteRecordings(camera: plan.camera, from: plan.from, to: plan.to)
            for other in also where other != plan.camera {
                reply = try await client.deleteRecordings(camera: other, from: plan.from, to: plan.to)
            }
            selection = nil
            await load(client)
            message = reply
        } catch { message = error.localizedDescription }
    }

    // MARK: Sharing

    func exportRange() -> (Double, Double) {
        if let selection { return (selection.lowerBound, selection.upperBound) }
        if let item = reviews.first(where: {
            $0.camera == camera && $0.start_time - 2 <= center && center <= ($0.end_time ?? now)
        }) {
            return (item.start_time - 3, min((item.end_time ?? now) + 3, now))
        }
        return (center - 30, min(center + 30, now))
    }

    /// Downloads the chosen part as a clip for the share sheet.
    func shareClip(_ client: FrigateClient) async -> ShareFile? {
        guard let selection, !preparing else { return nil }
        let a = selection.lowerBound, b = min(selection.upperBound, now)
        guard b > a else { message = "That time is in the future."; return nil }
        preparing = true
        defer { preparing = false }
        message = nil
        do {
            let file = ShareFile(url: try await client.shareClip(camera: camera, from: a, to: b))
            self.selection = nil
            return file
        } catch {
            message = error.localizedDescription
            return nil
        }
    }
}
